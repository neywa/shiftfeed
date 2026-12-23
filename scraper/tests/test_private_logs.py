"""The Actions logs are public: no private title, url, feed url or user id.

Every fake error quotes the private value, as a real one can.
"""

from datetime import date
from types import SimpleNamespace

import httpx
import pytest

from scraper import digest_personal
from scraper import fcm as fcm_mod
from scraper.digest import DigestGenerator
from scraper.fcm import FCMSender
from scraper.models import Article
from scraper.notified_cache import NotifiedCache
from scraper.sources import rss, user_rss
from scraper.sources.digest_prefs import UserDigestPref
from scraper.sources.safe_fetch import FeedFetchError
from scraper.supabase_client import SupabaseClient

SECRET = "fake-secret"
URL = f"https://feed.example/a?token={SECRET}"


class _BrokenDb:
    """Any query raises an error that quotes the secret."""

    def table(self, _name):
        raise RuntimeError(f"failing row contains ({SECRET})")


@pytest.fixture
def output(capsys, caplog):
    """Everything logged so far: stdout, stderr and logging, tracebacks too."""

    def read() -> str:
        captured = capsys.readouterr()
        return captured.out + captured.err + caplog.text

    return read


def _article(submitted_by) -> Article:
    return Article(f"Title {SECRET}", URL, "s", [], None, None, submitted_by)


def test_log_properties():
    private, curated = _article("fake-user"), _article(None)
    assert (private.log_title, private.log_url) == ("<private>", "<private>")
    assert (curated.log_title, curated.log_url) == (curated.title, URL)
    assert private.to_dict()["url"] == URL, "the stored row is unchanged"


@pytest.mark.parametrize("owner, shown", [("fake-user", False), (None, True)])
@pytest.mark.parametrize("fails", [True, False])
def test_upsert(output, owner, shown, fails):
    ok = SimpleNamespace(
        table=lambda _n: SimpleNamespace(
            upsert=lambda *a, **k: SimpleNamespace(execute=lambda: None)
        )
    )
    client = SupabaseClient.__new__(SupabaseClient)
    client._client = _BrokenDb() if fails else ok
    assert client.upsert_article(_article(owner)) is not fails
    out = output()
    assert ("Failed to upsert" if fails else "Saved: ") in out
    assert (SECRET in out) is shown


@pytest.mark.parametrize("error", [FeedFetchError, RuntimeError])
def test_feed_fetch_failure(monkeypatch, output, error):
    def fail(url):
        raise error(f"cannot fetch {url}")

    monkeypatch.setattr(rss, "fetch_feed_bytes", fail)
    source = user_rss.UserSource("fake-source", "fake-user", URL, "Label")
    assert user_rss.fetch_articles_for_source(source) == []
    out = output()
    assert f"custom feed ({error.__name__})" in out
    assert SECRET not in out and "fake-user" not in out

    # A curated feed's failure still names the feed.
    assert rss.fetch_rss_articles(URL, "s", []) == []
    assert URL in output()


@pytest.mark.parametrize("broken", ["parse", "entry"])
def test_feed_parse_failure(monkeypatch, output, broken):
    def fail(*_):
        raise RuntimeError(URL)

    monkeypatch.setattr(rss, "fetch_feed_bytes", lambda url: b"")
    if broken == "parse":
        monkeypatch.setattr(rss.feedparser, "parse", fail)
    else:
        entry = SimpleNamespace(title="t", link=URL, summary="s")
        monkeypatch.setattr(
            rss.feedparser, "parse", lambda _c: SimpleNamespace(entries=[entry])
        )
        monkeypatch.setattr(rss, "_html_to_plain_text", fail)
    source = user_rss.UserSource("fake-source", "fake-user", URL, "Label")
    assert user_rss.fetch_articles_for_source(source) == []
    out = output()
    assert "custom feed (RuntimeError)" in out
    assert SECRET not in out


def test_user_feed_unexpected_error(monkeypatch, output):
    def fail(_config):
        raise RuntimeError(URL)

    monkeypatch.setattr(rss, "fetch_single_feed", fail)
    source = user_rss.UserSource("fake-source", "fake-user", URL, "Label")
    assert user_rss.fetch_articles_for_source(source) == []
    out = output()
    assert "[UserRSS] Failed to fetch a custom feed: RuntimeError" in out
    assert SECRET not in out and "fake-user" not in out


@pytest.mark.parametrize("fails", [True, False])
def test_personal_digest(monkeypatch, output, fails):
    class FakeGenerator:
        def __init__(self, _supabase):
            pass

        def generate_filtered(self, **_):
            if fails:
                raise RuntimeError("fake-user")
            return None

    pref = UserDigestPref("fake-user", 8, "UTC", [], ["fake-device"])
    monkeypatch.setattr(digest_personal, "DigestGenerator", FakeGenerator)
    monkeypatch.setattr(digest_personal, "fetch_due_prefs", lambda _c: [pref])
    digest_personal.run_personal_digests(SimpleNamespace(client=None), None)
    out = output()
    assert ("Failed for a user" if fails else "No content for a user") in out
    assert "fake-user" not in out


def test_personal_digest_query_error(output):
    generator = DigestGenerator.__new__(DigestGenerator)
    generator.supabase = SimpleNamespace(client=_BrokenDb())
    assert generator._fetch_articles_for(date.today(), None, "fake-user") == []
    out = output()
    assert "digest: RuntimeError" in out
    assert SECRET not in out


def test_token_send_and_prune(monkeypatch, output):
    sender = FCMSender.__new__(FCMSender)
    sender.credentials = object()
    monkeypatch.setattr(sender, "_get_access_token", lambda: "fake-access")
    monkeypatch.setattr(
        fcm_mod.httpx, "post", lambda *a, **k: httpx.Response(200)
    )
    sender.send_to_token("fake-device", f"[Rule] {SECRET}", "body")
    sender.prune_stale_token(_BrokenDb(), "fake-device")
    out = output()
    assert "FCM sent to token" in out
    assert "Failed to prune stale token: RuntimeError" in out
    assert SECRET not in out


def test_notified_cache_failures(monkeypatch, output):
    monkeypatch.setattr("scraper.notified_cache.time.sleep", lambda _s: None)
    cache = NotifiedCache(SimpleNamespace(client=_BrokenDb()))
    assert cache.load([URL]) is False
    cache.mark_notified([URL])
    out = output()
    assert "Failed to load notified flags: RuntimeError" in out
    assert "Failed to mark 1 article(s) notified: RuntimeError" in out
    assert SECRET not in out
