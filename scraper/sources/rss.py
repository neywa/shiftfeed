from __future__ import annotations

import calendar
import logging
import time
from datetime import datetime, timezone
from typing import NotRequired, TypedDict

import feedparser
from bs4 import BeautifulSoup

from scraper.models import Article
from scraper.sources.relevance import evaluate_relevance
from scraper.sources.safe_fetch import FeedFetchError, fetch_feed_bytes

_logger = logging.getLogger(__name__)


class RSSSource(TypedDict):
    url: str
    source: str
    tags: list[str]
    # Opt-in for broad feeds: when True, entries whose title+summary match
    # no relevance keyword are dropped. Omit (the default) for narrow,
    # all-relevant feeds where every entry is on-topic by construction.
    content_filter: NotRequired[bool]


RSS_SOURCES: list[RSSSource] = [
    {
        "url": "https://www.redhat.com/en/rss/blog/channel/red-hat-openshift",
        "source": "Red Hat Blog",
        "tags": ["blog", "openshift"],
    },
    {
        "url": "https://developers.redhat.com/blog/feed",
        "source": "Red Hat Developer",
        "tags": ["blog", "developer"],
    },
    {
        "url": (
            "https://azure.microsoft.com/en-us/blog/product/"
            "azure-red-hat-openshift/feed/"
        ),
        "source": "Azure Red Hat OpenShift",
        "tags": ["blog", "openshift"],
    },
    {
        "url": "https://kubernetes.io/feed.xml",
        "source": "Kubernetes Blog",
        "tags": ["blog", "kubernetes"],
    },
    {
        "url": "https://www.cncf.io/feed/",
        "source": "CNCF Blog",
        "tags": ["blog", "cncf", "kubernetes"],
    },
    {
        "url": "https://hnrss.org/newest?q=openshift",
        "source": "Hacker News",
        "tags": ["community", "hackernews"],
    },
    {
        "url": "https://hnrss.org/newest?q=kubernetes+openshift",
        "source": "Hacker News",
        "tags": ["community", "hackernews", "kubernetes"],
    },
    {
        "url": "https://hackernoon.com/tagged/kubernetes/feed",
        "source": "HackerNoon",
        "tags": ["blog", "kubernetes", "hackernoon"],
    },
    {
        "url": "https://hackernoon.com/tagged/devops/feed",
        "source": "HackerNoon",
        "tags": ["blog", "devops", "hackernoon"],
    },
    {
        "url": "https://istio.io/feed.xml",
        "source": "Istio Blog",
        "tags": ["blog", "istio", "servicemesh"],
    },
    # Broad sources — most of what they publish is outside this app's scope
    # (AI/LLM security, cloud IAM, general vulns), so they self-filter on
    # content instead of being trusted wholesale like the feeds above.
    {
        "url": "https://sysdig.com/feed/",
        "source": "Sysdig",
        "tags": ["blog", "security"],
        "content_filter": True,
    },
    {
        "url": "https://blog.aquasec.com/rss.xml",
        "source": "Aqua Security",
        "tags": ["blog", "security"],
        "content_filter": True,
    },
    {
        "url": "https://lwkd.info/feed.xml",
        "source": "Last Week in Kubernetes Development",
        "tags": ["blog", "kubernetes"],
        "content_filter": True,
    },
]


def _struct_time_to_utc_aware(st: time.struct_time | None) -> datetime | None:
    if st is None:
        return None
    ts = calendar.timegm(st)
    return datetime.fromtimestamp(ts, tz=timezone.utc)


def _html_to_plain_text(html: str) -> str | None:
    text = BeautifulSoup(html, "html.parser").get_text(separator=" ", strip=True)
    return text if text else None


def _entry_content_text(entry) -> str:
    """Plain text of an entry's ``<content>`` blocks, or "" if it has none.

    Atom feeds may put only a stub in ``<summary>`` and the real article in
    ``<content>`` — lwkd.info ships a 14-character summary next to a 7 KB
    body. Only the relevance filter reads this; the stored summary keeps
    coming from ``<summary>``/``<description>``.

    HTML is stripped before matching on purpose: an ``href`` pointing at
    kubernetes.io would otherwise score a keyword hit the prose never
    earned.
    """
    parts: list[str] = []
    for block in getattr(entry, "content", None) or []:
        value = getattr(block, "value", None)
        if value:
            parts.append(_html_to_plain_text(str(value)) or "")
    return " ".join(parts)


def _log_feed_exception(
    message: str, url: str, private: bool, exc: Exception
) -> None:
    """Logs a feed failure. ``message`` has one ``%s``, for the feed.

    A custom feed's url can hold an access token, and an exception's text or
    traceback can quote the url, so a private failure logs only its type.
    """
    if private:
        _logger.error(message + " (%s)", "custom feed", type(exc).__name__)
    else:
        _logger.error(message, url, exc_info=exc)


def fetch_rss_articles(
    url: str,
    source: str,
    tags: list[str],
    content_filter: bool = False,
    private: bool = False,
) -> list[Article]:
    """Fetches and parses one feed.

    When ``content_filter`` is True, entries whose title, summary and
    ``<content>`` body match no keyword in
    :data:`~scraper.sources.relevance.RELEVANCE_KEYWORDS` are dropped — for
    broad feeds that would otherwise flood the firehose. Defaults to False,
    so narrow curated feeds and Pro users' custom feeds keep every entry.

    ``private`` (Pro users' custom feeds) keeps the feed url out of the logs.
    """
    articles: list[Article] = []
    # Fetch the bytes ourselves through the SSRF/DoS guard rather than
    # letting feedparser do unguarded network I/O (it would follow
    # redirects, ignore timeouts, and resolve file://). Returns [] on any
    # blocked/failed fetch — never raises — so curated fetch_all_rss and
    # per-user feeds keep their existing failure-isolation contract.
    try:
        content = fetch_feed_bytes(url)
    except FeedFetchError as e:
        if private:
            _logger.warning(
                "Blocked or failed feed fetch: custom feed (%s)",
                type(e).__name__,
            )
        else:
            _logger.warning("Blocked or failed feed fetch %s: %s", url, e)
        return articles
    except Exception as e:
        _log_feed_exception("Failed to fetch RSS feed: %s", url, private, e)
        return articles

    try:
        feed = feedparser.parse(content)
    except Exception as e:
        _log_feed_exception("Failed to parse RSS feed: %s", url, private, e)
        return articles

    for entry in feed.entries:
        try:
            title = getattr(entry, "title", None)
            link = getattr(entry, "link", None)
            if not title or not link:
                continue

            raw_summary = getattr(entry, "summary", None) or getattr(
                entry, "description", None
            )
            if raw_summary:
                summary = _html_to_plain_text(str(raw_summary))
            else:
                summary = None

            # Judge on every scrap of text the entry offers — title,
            # summary, and the <content> body. A summary alone is not
            # enough: feeds that stub it out would have their articles
            # dropped on boilerplate alone.
            if content_filter:
                haystack = (
                    f"{title} {summary or ''} {_entry_content_text(entry)}"
                )
                if not evaluate_relevance(haystack).passed:
                    _logger.debug(
                        "Dropped off-topic entry from %s: %s", url, title
                    )
                    continue

            published_parsed = getattr(entry, "published_parsed", None) or getattr(
                entry, "updated_parsed", None
            )
            published_at = _struct_time_to_utc_aware(published_parsed)

            articles.append(
                Article(
                    title=str(title).strip(),
                    url=str(link).strip(),
                    source=source,
                    tags=list(tags),
                    summary=summary,
                    published_at=published_at,
                )
            )
        except Exception as e:
            _log_feed_exception(
                "Failed to process RSS entry from %s", url, private, e
            )

    return articles


def fetch_all_rss() -> list[Article]:
    out: list[Article] = []
    for src in RSS_SOURCES:
        _logger.info("Fetching: %s", src["source"])
        out.extend(
            fetch_rss_articles(
                src["url"],
                src["source"],
                src["tags"],
                content_filter=src.get("content_filter", False),
            ),
        )
    return out


def fetch_single_feed(feed_config: dict) -> list[Article]:
    """Fetches and parses a single RSS/Atom feed described by ``feed_config``.

    ``feed_config`` must have keys ``url``, ``source`` and ``tags`` — the
    same shape as entries in :data:`RSS_SOURCES`, including the optional
    ``content_filter`` flag (default False), plus ``private`` (default
    False), which keeps the url out of the logs. Returns an empty list on any
    fetch/parse failure (the underlying :func:`fetch_rss_articles` already
    swallows and logs per-entry errors)."""
    try:
        return fetch_rss_articles(
            feed_config["url"],
            feed_config["source"],
            list(feed_config.get("tags", [])),
            content_filter=feed_config.get("content_filter", False),
            private=feed_config.get("private", False),
        )
    except Exception as e:
        _log_feed_exception(
            "Failed to fetch single feed: %s",
            feed_config.get("url"),
            feed_config.get("private", False),
            e,
        )
        return []
