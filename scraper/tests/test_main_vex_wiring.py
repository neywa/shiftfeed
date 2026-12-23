"""main() wiring for VEX announcements.

These tests run the real main() with every fetcher, Firebase and the
digest stubbed out, over the fake Supabase client. They pin:

* announced_at is set only for VEX CVEs whose article upsert succeeded;
* a dry run upserts no VEX article and sets no announced_at;
* when another source builds the same url, the VEX article is kept;
* nothing reads or writes the retired cve_alerts table;
* VEX CVEs reach the ordinary severity routing (no new push code);
* the custom alert rules loop prunes only tokens Firebase says are gone;
* a custom feed article is pushed only to its owner, and never logged.
"""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

import pytest

import scraper.main as main_mod
from scraper.fcm import TokenSendResult
from scraper.main import merge_vex_articles
from scraper.models import Article
from scraper.sources.alert_rules import AlertRule
from scraper.sources.user_rss import UserSource
from scraper.tests.fake_supabase import FakeClient

OWNER = "fake-owner"
OTHER = "fake-other"
CVE_URL = "https://access.redhat.com/security/cve/{}"


def _record(cve_id: str, severity: str = "important", **overrides) -> dict:
    row = {
        "cve_id": cve_id,
        "title": f"thing: flaw {cve_id}",
        "description": "A flaw.",
        "severity": severity,
        "cvss_score": 7.0,
        "public_date": (
            datetime.now(timezone.utc) - timedelta(days=2)
        ).isoformat(),
        "node_os_only": False,
        "announced_at": None,
    }
    row.update(overrides)
    return row


def _rss(cve_id: str) -> Article:
    """An RSS entry linking a Red Hat CVE page (the url a VEX article uses)."""
    return Article(
        title=f"{cve_id}: rss title",
        url=CVE_URL.format(cve_id),
        source="Some Feed",
        tags=["security", "cve", "moderate", cve_id, "cvss:5.0"],
        summary="rss",
        published_at=None,
    )


class FakeSupabase:
    def __init__(
        self,
        records: list[dict],
        fail_urls: set[str] = frozenset(),
        stored: dict[str, str | None] | None = None,
    ):
        self.client = FakeClient()
        self.client.tables["articles"] = {
            (url,): {"url": url, "submitted_by": owner}
            for url, owner in (stored or {}).items()
        }
        table = self.client.tables.setdefault("cve_records", {})
        for r in records:
            table[(r["cve_id"],)] = dict(r)
        self.fail_urls = set(fail_urls)
        self.upserted: dict[str, Article] = {}

    def upsert_article(self, article: Article) -> bool:
        if article.url in self.fail_urls:
            return False
        self.upserted[article.url] = article
        return True

    def announced(self) -> set[str]:
        return {
            r["cve_id"]
            for r in self.client.rows("cve_records")
            if r.get("announced_at")
        }


class FakeFCM:
    def __init__(self, token_results=None):
        self.cve: list[tuple[str, str]] = []
        self.topics: list[str] = []
        self.batches: list[tuple[str, str, str]] = []
        self.releases: list[str] = []
        self.token_pushes: list[tuple[str, str]] = []
        self.token_results = token_results or {}
        self.token_sends: list[str] = []
        self.pruned: list[str] = []

    def send_cve_alert(self, topic, cve_id, title, severity, url):
        self.cve.append((topic, cve_id))

    def send_to_topic(self, topic, title, body, data=None):
        self.topics.append(topic)
        self.batches.append((topic, title, body))

    def send_release_alert(self, title, url):
        self.releases.append(title)

    def send_to_token(self, token, title, body, data=None):
        self.token_sends.append(token)
        self.token_pushes.append((token, title))
        return self.token_results.get(token, TokenSendResult.SENT)

    def prune_stale_token(self, supabase, token):
        self.pruned.append(token)


class FakeCache:
    def __init__(self, notified=()):
        self.notified = set(notified)
        self.marked: list[str] = []

    def is_notified(self, url):
        return url in self.notified

    def mark_notified(self, url):
        self.marked.append(url)


class FakeDigest:
    def __init__(self, _client):
        pass

    def generate(self):
        return None


@pytest.fixture
def run_main(monkeypatch):
    """Returns run(records, rss=[], fail_urls=set(), dry_run=False,
    rules=[], token_results={}, private=[], notified=set(), stored={}).

    ``private`` are custom feed articles, ``notified`` the urls the ledger
    already has, ``stored`` the articles rows as {url: submitted_by}. The
    ledger is on the returned db as ``db.cache``."""

    def run(
        records,
        rss=(),
        fail_urls=frozenset(),
        dry_run=False,
        rules=(),
        token_results=None,
        private=(),
        notified=(),
        stored=None,
    ):
        db = FakeSupabase(records, fail_urls, stored)
        db.cache = FakeCache(notified)
        fcm = FakeFCM(token_results)
        m = main_mod
        monkeypatch.setattr(m, "SupabaseClient", lambda: db)
        monkeypatch.setattr(m, "FCMSender", lambda: fcm)
        monkeypatch.setattr(m, "NotifiedCache", lambda _c: db.cache)
        monkeypatch.setattr(m, "DigestGenerator", FakeDigest)
        monkeypatch.setattr(m, "run_personal_digests", lambda *a: None)
        monkeypatch.setattr(m, "fetch_active_rules", lambda *a: list(rules))
        monkeypatch.setattr(m, "fetch_all_rss", lambda: list(rss))
        monkeypatch.setattr(m, "fetch_github_releases", lambda: [])
        monkeypatch.setattr(m, "fetch_ocp_version_updates", lambda *a, **k: [])
        monkeypatch.setattr(m, "fetch_ocp_lifecycles", lambda *a: 0)
        monkeypatch.setattr(m, "fetch_operator_lifecycles", lambda *a, **k: [])
        monkeypatch.setattr(
            m,
            "fetch_user_sources",
            lambda *a: [UserSource("fake-source", OWNER, "u", "l")]
            if private
            else [],
        )
        monkeypatch.setattr(
            m, "fetch_articles_for_source", lambda _s: list(private)
        )
        monkeypatch.setattr(m, "update_source_error", lambda *a: None)
        monkeypatch.setattr(m.time, "sleep", lambda _s: None)
        monkeypatch.setattr(m, "sync_vex", lambda *a, **k: None)
        monkeypatch.setattr(
            m, "enrich_articles", lambda arts, _c: (list(arts), [])
        )
        m.main(dry_run_push=dry_run)
        assert not [c for c in db.client.calls if c[1] == "cve_alerts"], (
            "cve_alerts is retired: nothing may read or write it"
        )
        return db, fcm

    return run


class TestAnnouncedAt:
    def test_set_only_for_upserted_urls(self, run_main):
        db, _ = run_main(
            [_record("CVE-2026-1"), _record("CVE-2026-2")],
            fail_urls={CVE_URL.format("CVE-2026-2")},
        )
        assert CVE_URL.format("CVE-2026-1") in db.upserted
        assert db.announced() == {"CVE-2026-1"}

    def test_announced_cves_are_not_selected_again(self, run_main):
        db, _ = run_main(
            [_record("CVE-2026-1"),
             _record("CVE-2026-2", announced_at="2026-01-01T00:00:00+00:00")]
        )
        assert set(db.upserted) == {CVE_URL.format("CVE-2026-1")}

    def test_node_os_only_never_becomes_an_article(self, run_main):
        db, _ = run_main([_record("CVE-2026-1", node_os_only=True)])
        assert db.upserted == {}
        assert db.announced() == set()


class TestDryRun:
    def test_writes_nothing_new(self, run_main, capsys):
        db, fcm = run_main(
            [_record("CVE-2026-1"), _record("CVE-2026-2", severity="critical")],
            dry_run=True,
        )
        assert db.announced() == set(), "dry run must not set announced_at"
        assert db.upserted == {}, "dry run must not upsert VEX articles"
        assert fcm.cve == [] and fcm.topics == []
        assert not [c for c in db.client.calls if c[0] == "update"]

        out = capsys.readouterr().out
        assert "VEX announcements: 2 (capped: no)" in out
        assert "CVE-2026-1" in out and "cve_high" in out
        assert "CVE-2026-2" in out and "cve_critical" in out

    def test_other_articles_still_upsert_in_dry_run(self, run_main):
        db, _ = run_main([], rss=[_rss("CVE-2026-9")], dry_run=True)
        assert CVE_URL.format("CVE-2026-9") in db.upserted


class TestUrlOverlap:
    def test_vex_article_wins_the_url(self, run_main, capsys):
        db, _ = run_main(
            [_record("CVE-2026-1")],
            rss=[_rss("CVE-2026-1"), _rss("CVE-2026-9")],
        )
        kept = db.upserted[CVE_URL.format("CVE-2026-1")]
        assert "vex" in kept.tags
        assert "important" in kept.tags and "moderate" not in kept.tags
        assert CVE_URL.format("CVE-2026-9") in db.upserted
        assert "VEX url overlap: 1 article(s) replaced by the VEX version" in (
            capsys.readouterr().out
        )

    def test_merge_helper(self):
        vex = Article("v", CVE_URL.format("CVE-1"), "s", ["vex"], None, None)
        same = _rss("CVE-1")
        other = _rss("CVE-2")
        merged, displaced = merge_vex_articles([same, other], [vex])
        assert merged == [other, vex]
        assert displaced == [same]


class TestPushRouting:
    def test_vex_cve_routes_through_the_ordinary_push(self, run_main):
        _, fcm = run_main([_record("CVE-2026-1", severity="important")])
        assert fcm.cve == [("cve_high", "CVE-2026-1")]


class TestCustomRulePruning:
    def test_only_a_gone_token_is_pruned_and_only_sent_counts(
        self, run_main, capsys
    ):
        rule = AlertRule(
            rule_id="fake-rule",
            user_id="fake-user",
            name="Everything",
            categories=[],
            cvss_minimum=None,
            keywords=[],
            fcm_tokens=["fake-failed", "fake-gone", "fake-sent"],
        )
        _, fcm = run_main(
            [],
            rss=[_rss("CVE-2026-9")],
            rules=[rule],
            token_results={
                "fake-failed": TokenSendResult.FAILED,
                "fake-gone": TokenSendResult.TOKEN_GONE,
            },
        )
        assert fcm.token_sends == rule.fcm_tokens
        assert fcm.pruned == ["fake-gone"]
        assert "Custom rule pushes: 1 " in capsys.readouterr().out


def _article(name: str, tags: list[str], owner: str | None = None) -> Article:
    return Article(
        title=f"{name} title",
        url=f"https://feed.example/{name}?token=fake-secret",
        source="Some Feed",
        tags=tags,
        summary=f"{name} summary",
        published_at=None,
        submitted_by=owner,
    )


def _cve(name: str, number: int, owner: str | None = None) -> Article:
    return _article(name, ["cve", "important", f"CVE-2026-{number}"], owner)


def _rule(user_id: str) -> AlertRule:
    return AlertRule(
        rule_id=f"rule-{user_id}",
        user_id=user_id,
        name="Everything",
        categories=[],
        cvss_minimum=None,
        keywords=[],
        fcm_tokens=[f"token-{user_id}"],
    )


class TestPrivateArticles:
    """A custom feed article is only ever pushed to its owner."""

    def test_cve_goes_to_no_topic_but_is_marked(self, run_main):
        private = _cve("private", 1, OWNER)
        db, fcm = run_main([], private=[private])
        assert private.url in db.upserted
        assert fcm.cve == [] and fcm.topics == []
        assert db.cache.marked == [private.url]

    def test_release_goes_to_no_topic_but_is_marked(self, run_main):
        private = _article("private", ["release"], OWNER)
        db, fcm = run_main([], private=[private])
        assert fcm.releases == [] and fcm.topics == []
        assert db.cache.marked == [private.url]

    def test_cve_batch_counts_only_curated(self, run_main):
        _, fcm = run_main(
            [],
            rss=[_cve("public-a", 1), _cve("public-b", 2)],
            private=[_cve("private", 3, OWNER)],
        )
        assert fcm.cve == []
        assert fcm.batches == [
            ("cve_high", "🔴 2 New High CVEs",
             "public-a title and 1 more...")
        ]

    def test_one_curated_cve_beside_a_private_one_is_a_single(self, run_main):
        _, fcm = run_main(
            [], rss=[_cve("public", 1)], private=[_cve("private", 2, OWNER)]
        )
        assert fcm.cve == [("cve_high", "CVE-2026-1")]
        assert fcm.batches == []

    def test_release_batch_counts_only_curated(self, run_main, capsys):
        # The private one comes first in the list, so a "first" title taken
        # before the filter would be the private one.
        _, fcm = run_main(
            [],
            rss=[
                _article("private", ["release"], OWNER),
                _article("public-a", ["release"]),
                _article("public-b", ["release"]),
            ],
        )
        assert fcm.releases == []
        assert fcm.batches == [
            ("releases", "🚀 2 New Releases", "public-a title")
        ]
        assert "Notified: 0 CVEs, 2 releases" in capsys.readouterr().out

    def test_one_curated_release_beside_a_private_one_is_a_single(
        self, run_main
    ):
        _, fcm = run_main(
            [],
            rss=[
                _article("private", ["release"], OWNER),
                _article("public", ["release"]),
            ],
        )
        assert fcm.releases == ["public title"]
        assert fcm.batches == []

    def test_only_the_owners_rule_fires(self, run_main):
        _, fcm = run_main(
            [],
            rss=[_article("public", ["blog"])],
            private=[_article("private", ["custom_feed"], OWNER)],
            rules=[_rule(OWNER), _rule(OTHER)],
        )
        assert sorted(fcm.token_pushes) == [
            (f"token-{OTHER}", "[Everything] public title"),
            (f"token-{OWNER}", "[Everything] private title"),
            (f"token-{OWNER}", "[Everything] public title"),
        ]

    @pytest.mark.parametrize("dry_run", [True, False])
    def test_nothing_private_is_printed(self, run_main, capsys, dry_run):
        unroutable = _article("private-b", ["cve", "CVE-2026-7"], OWNER)
        run_main(
            [],
            rss=[_cve("public", 1)],
            private=[_cve("private-a", 2, OWNER), unroutable],
            rules=[_rule(OWNER), _rule(OTHER)],
            dry_run=dry_run,
        )
        out = capsys.readouterr().out
        for word in ("private-a", "private-b", "fake-secret", OWNER):
            assert word not in out

    def test_dry_run_selects_what_a_real_run_sends(self, run_main, capsys):
        db, fcm = run_main(
            [],
            rss=[_cve("public", 1)],
            private=[_cve("private", 2, OWNER)],
            dry_run=True,
        )
        out = capsys.readouterr().out
        assert "routing across ALL 1 cve-tagged" in out
        assert "(1 from custom feeds left out: private)" in out
        assert "real would-send set — 1 un-notified" in out
        assert "WOULD SEND -> cve_high: CVE-2026-1 " in out
        assert "CVE-2026-2" not in out
        assert fcm.cve == [] and fcm.topics == []
        assert db.cache.marked == []


class TestVexOverPrivateRow:
    """A custom feed entry marks its url notified without a topic push. The
    public announcement of the same CVE page must still go out."""

    URL = CVE_URL.format("CVE-2026-1")

    def test_pushed_although_the_private_row_was_notified(self, run_main):
        db, fcm = run_main(
            [_record("CVE-2026-1")],
            notified={self.URL},
            stored={self.URL: OWNER},
            rules=[_rule(OTHER)],
        )
        assert fcm.cve == [("cve_high", "CVE-2026-1")]
        assert fcm.token_sends == [f"token-{OTHER}"]
        assert db.cache.marked == [self.URL]

    def test_not_pushed_again_over_a_curated_row(self, run_main):
        _, fcm = run_main(
            [_record("CVE-2026-1")],
            notified={self.URL},
            stored={self.URL: None},
        )
        assert fcm.cve == []

    def test_waits_for_a_failed_upsert(self, run_main):
        db, fcm = run_main(
            [_record("CVE-2026-1")],
            notified={self.URL},
            stored={self.URL: OWNER},
            fail_urls={self.URL},
        )
        assert fcm.cve == []
        assert db.announced() == set(), "retried next run"

    def test_dry_run_reports_it(self, run_main, capsys):
        run_main(
            [_record("CVE-2026-1")],
            notified={self.URL},
            stored={self.URL: OWNER},
            dry_run=True,
        )
        out = capsys.readouterr().out
        assert "WOULD SEND -> cve_high: CVE-2026-1 " in out
        assert "already notified (no push): 0" in out
