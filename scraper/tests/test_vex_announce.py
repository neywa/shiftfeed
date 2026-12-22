"""VEX announcements: which cve_records rows become Articles, and their shape.

No network: the fake Supabase client stands in for PostgREST.
"""

from __future__ import annotations

import re
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

from scraper.sources.cve_severity import SEVERITY_TOPICS, topic_for_article
from scraper.sources.vex import announce
from scraper.sources.vex.announce import (
    ANNOUNCE_CAP,
    article_from_record,
    articles_from_records,
    mark_announced,
    select_announcements,
)
from scraper.tests.fake_supabase import FakeClient

NOW = datetime(2026, 12, 4, 12, 0, tzinfo=timezone.utc)

_DART_ARTICLE_REPOSITORY = (
    Path(__file__).resolve().parents[2]
    / "app"
    / "lib"
    / "repositories"
    / "article_repository.dart"
)

_SQL_ARTICLE_SOURCES = (
    Path(__file__).resolve().parents[2]
    / "app"
    / "lib"
    / "sql"
    / "phase12_article_sources.sql"
)


def _row(n: int, **overrides) -> dict:
    row = {
        "cve_id": f"CVE-2026-{1000 + n}",
        "title": f"component: flaw {n}",
        "description": f"A flaw was found in component {n}.",
        "severity": "important",
        "cvss_score": 7.5,
        "public_date": (NOW - timedelta(days=1)).isoformat(),
        "node_os_only": False,
        "announced_at": None,
    }
    row.update(overrides)
    return row


def _client(*rows: dict) -> FakeClient:
    client = FakeClient()
    table = client.tables.setdefault("cve_records", {})
    for row in rows:
        table[(row["cve_id"],)] = dict(row)
    return client


def _ids(rows):
    return [r["cve_id"] for r in rows]


# ---------------------------------------------------------------- selection


class TestSelection:
    def test_only_unannounced_rows(self):
        client = _client(
            _row(1),
            _row(2, announced_at=(NOW - timedelta(hours=1)).isoformat()),
        )
        assert _ids(select_announcements(client, NOW)) == ["CVE-2026-1001"]

    def test_node_os_only_excluded(self):
        client = _client(_row(1), _row(2, node_os_only=True))
        assert _ids(select_announcements(client, NOW)) == ["CVE-2026-1001"]

    def test_fourteen_day_window(self):
        edge = NOW - timedelta(days=14)
        client = _client(
            _row(1, public_date=edge.isoformat()),
            _row(2, public_date=(edge - timedelta(seconds=1)).isoformat()),
            _row(3, public_date=(NOW - timedelta(days=40)).isoformat()),
        )
        assert _ids(select_announcements(client, NOW)) == ["CVE-2026-1001"]

    def test_window_days_is_honoured(self):
        client = _client(
            _row(1, public_date=(NOW - timedelta(days=3)).isoformat())
        )
        assert select_announcements(client, NOW, window_days=2) == []
        assert len(select_announcements(client, NOW, window_days=3)) == 1

    def test_null_public_date_never_selected_and_counted(self, capsys):
        client = _client(_row(1), _row(2, public_date=None))
        stats: dict = {}
        rows = select_announcements(client, NOW, stats=stats)
        assert _ids(rows) == ["CVE-2026-1001"]
        assert stats["no_public_date"] == 1
        assert "1 unannounced record(s) with no public_date" in (
            capsys.readouterr().out
        )

    def test_cap_of_100(self, capsys):
        rows = [
            _row(i, public_date=(NOW - timedelta(minutes=i)).isoformat())
            for i in range(ANNOUNCE_CAP + 1)
        ]
        stats: dict = {}
        got = select_announcements(_client(*rows), NOW, stats=stats)
        assert len(got) == ANNOUNCE_CAP
        assert stats["capped"] is True
        assert "capped at 100" in capsys.readouterr().out
        # The oldest go first, so the newest one waits for the next run.
        assert "CVE-2026-1000" not in _ids(got)

    def test_exactly_100_is_not_capped(self):
        rows = [_row(i) for i in range(ANNOUNCE_CAP)]
        stats: dict = {}
        got = select_announcements(_client(*rows), NOW, stats=stats)
        assert len(got) == ANNOUNCE_CAP
        assert stats["capped"] is False

    def test_ordered_oldest_public_date_first(self):
        client = _client(
            _row(1, public_date=(NOW - timedelta(days=1)).isoformat()),
            _row(2, public_date=(NOW - timedelta(days=5)).isoformat()),
            _row(3, public_date=(NOW - timedelta(days=3)).isoformat()),
        )
        assert _ids(select_announcements(client, NOW)) == [
            "CVE-2026-1002", "CVE-2026-1003", "CVE-2026-1001",
        ]

    def test_failure_returns_empty_never_raises(self):
        client = _client(_row(1))
        client.fail = lambda q: True
        assert select_announcements(client, NOW) == []


# ------------------------------------------------------------ article shape


class TestArticleShape:
    def test_url_title_summary_source_date(self):
        article = article_from_record(_row(1))
        assert article.url == (
            "https://access.redhat.com/security/cve/CVE-2026-1001"
        )
        assert article.title == "CVE-2026-1001: component: flaw 1"
        assert article.summary == "A flaw was found in component 1."
        assert article.source == "Red Hat Security"
        assert article.published_at == NOW - timedelta(days=1)
        assert article.submitted_by is None, "global, not a custom feed"

    def test_tags(self):
        article = article_from_record(_row(1))
        assert article.tags == [
            "security", "advisory", "cve", "vex", "important",
            "CVE-2026-1001", "cvss:7.5",
        ]

    def test_exactly_one_cvss_tag_even_with_cves_in_description(self):
        article = article_from_record(
            _row(1, description="Like CVE-2025-1 and CVE-2025-2.",
                 cvss_score="9.80")
        )
        cvss = [t for t in article.tags if t.startswith("cvss:")]
        assert cvss == ["cvss:9.8"]
        # enrich_with_cve_tags ran: the mentions are tagged too.
        assert "CVE-2025-1" in article.tags

    def test_no_score_no_cvss_tag(self):
        article = article_from_record(_row(1, cvss_score=None))
        assert not [t for t in article.tags if t.startswith("cvss:")]

    @pytest.mark.parametrize(
        "word,topic",
        [
            ("critical", "cve_critical"),
            ("important", "cve_high"),
            ("moderate", "cve_medium"),
            ("low", "cve_low"),
        ],
    )
    def test_raw_red_hat_word_and_its_topic(self, word, topic):
        article = article_from_record(_row(1, severity=word))
        severities = [t for t in article.tags if t in SEVERITY_TOPICS]
        # Raw, never mapped to NVD's high/medium.
        assert severities == [word]
        assert topic_for_article(article) == topic

    def test_no_severity_is_unroutable_not_guessed(self):
        article = article_from_record(_row(1, severity=None))
        assert topic_for_article(article) is None

    def test_unknown_severity_is_dropped_not_mapped(self):
        article = article_from_record(_row(1, severity="high"))
        assert "high" not in article.tags
        assert topic_for_article(article) is None


# --------------------------------------------------------------- tripwire


class TestNodeOsTripwire:
    """An RHCOS-only CVE never becomes an article. Pinned at BOTH layers:
    the selection excludes it, and article_from_record refuses it."""

    def test_article_from_record_refuses_node_os_only(self):
        with pytest.raises(ValueError, match="node_os_only"):
            article_from_record(_row(1, node_os_only=True))

    def test_batch_builder_skips_it_without_raising(self):
        got = articles_from_records(
            [_row(1, node_os_only=True), _row(2)]
        )
        assert [a.url.rsplit("/", 1)[1] for a in got] == ["CVE-2026-1002"]

    def test_selection_never_returns_it(self):
        client = _client(_row(1, node_os_only=True))
        assert select_announcements(client, NOW) == []

    def test_missing_public_date_refused(self):
        with pytest.raises(ValueError):
            article_from_record(_row(1, public_date=None))


# ----------------------------------------------------------- mark_announced


class TestMarkAnnounced:
    def test_stamps_only_given_ids(self):
        client = _client(_row(1), _row(2), _row(3))
        mark_announced(client, ["CVE-2026-1001", "CVE-2026-1003"], NOW)
        stamped = {
            r["cve_id"]: r["announced_at"] for r in client.rows("cve_records")
        }
        assert stamped == {
            "CVE-2026-1001": NOW.isoformat(),
            "CVE-2026-1002": None,
            "CVE-2026-1003": NOW.isoformat(),
        }
        # ...and they are no longer selected.
        assert _ids(select_announcements(client, NOW)) == ["CVE-2026-1002"]

    def test_failure_is_swallowed(self):
        client = _client(_row(1))
        client.fail = lambda q: True
        mark_announced(client, ["CVE-2026-1001"], NOW)  # no raise

    def test_chunks_large_batches(self, monkeypatch):
        monkeypatch.setattr(announce, "_MARK_CHUNK", 2)
        client = _client(*[_row(i) for i in range(5)])
        mark_announced(client, [_row(i)["cve_id"] for i in range(5)], NOW)
        assert [c for c in client.calls if c[0] == "update"] == [
            ("update", "cve_records", None)
        ] * 3
        assert all(r["announced_at"] for r in client.rows("cve_records"))


class TestDartFeedExclusionContract:
    """Pins the app's feed exclusion prefix against CVE_URL.

    The app hides these announcement articles from its feed by url prefix,
    in two places: `kRedHatCvePageUrlPrefix` in article_repository.dart (the
    feed reads) and the `article_sources` view in
    app/lib/sql/phase12_article_sources.sql (the sources list). app/ and
    scraper/ never import from each other, so this parses the Dart and SQL
    source: if CVE_URL changes alone, every new CVE article would reappear in
    the feed or its source in the sources list. Same technique as
    TestDartContract in test_cve_severity.py.
    """

    def _dart_prefix(self) -> str:
        src = _DART_ARTICLE_REPOSITORY.read_text()
        m = re.search(
            r"const String kRedHatCvePageUrlPrefix\s*=\s*'([^']+)';", src
        )
        assert m is not None, (
            "kRedHatCvePageUrlPrefix literal not found in "
            f"{_DART_ARTICLE_REPOSITORY}; fix this parser, don't delete it"
        )
        return m.group(1)

    def test_prefix_matches_cve_url(self):
        assert self._dart_prefix() == announce.CVE_URL.format("")

    def test_announced_articles_fall_under_the_prefix(self):
        article = article_from_record(_row(1))
        assert article.url.startswith(self._dart_prefix())

    @staticmethod
    def _sql_without_comments() -> str:
        # The header comment quotes both the prefix and the flag, so every
        # check reads the statements only, never the prose.
        return "\n".join(
            line
            for line in _SQL_ARTICLE_SOURCES.read_text().splitlines()
            if not line.lstrip().startswith("--")
        )

    def _sql_prefix(self) -> str:
        src = self._sql_without_comments()
        m = re.search(r"\burl\s+not\s+like\s+'([^'%]+)%'", src)
        assert m is not None, (
            "`url not like '<prefix>%'` not found in "
            f"{_SQL_ARTICLE_SOURCES}; fix this parser, don't delete it"
        )
        return m.group(1)

    def test_sql_view_prefix_matches_cve_url(self):
        assert self._sql_prefix() == announce.CVE_URL.format("")

    def test_sql_view_is_security_invoker(self):
        # Without it the view runs as its owner, bypasses the articles RLS
        # policies and shows every user's custom feed names to everyone.
        # Checked on the create statement itself (up to its `as`), not
        # anywhere in the file.
        src = self._sql_without_comments()
        m = re.search(
            r"create\s+or\s+replace\s+view\s+public\.article_sources\b"
            r"(.*?)\bas\b",
            src,
            re.IGNORECASE | re.DOTALL,
        )
        assert m is not None, (
            "`create or replace view public.article_sources ... as` not "
            f"found in {_SQL_ARTICLE_SOURCES}; fix this parser, don't delete it"
        )
        assert re.search(
            r"with\s*\(\s*security_invoker\s*=\s*true\s*\)",
            m.group(1),
            re.IGNORECASE,
        ), f"article_sources is not security_invoker: {m.group(0)!r}"
