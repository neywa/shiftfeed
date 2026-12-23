"""main() wiring for VEX announcements.

These tests run the real main() with every fetcher, Firebase and the
digest stubbed out, over the fake Supabase client. They pin:

* announced_at is set only for VEX CVEs whose article upsert succeeded;
* a dry run upserts no VEX article and sets no announced_at;
* when another source builds the same url, the VEX article is kept;
* nothing reads or writes the retired cve_alerts table;
* VEX CVEs reach the ordinary severity routing (no new push code);
* the custom alert rules loop prunes only tokens Firebase says are gone.
"""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

import pytest

import scraper.main as main_mod
from scraper.fcm import TokenSendResult
from scraper.main import merge_vex_articles
from scraper.models import Article
from scraper.sources.alert_rules import AlertRule
from scraper.tests.fake_supabase import FakeClient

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
    def __init__(self, records: list[dict], fail_urls: set[str] = frozenset()):
        self.client = FakeClient()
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
        self.token_results = token_results or {}
        self.token_sends: list[str] = []
        self.pruned: list[str] = []

    def send_cve_alert(self, topic, cve_id, title, severity, url):
        self.cve.append((topic, cve_id))

    def send_to_topic(self, topic, title, body, data=None):
        self.topics.append(topic)

    def send_release_alert(self, title, url):
        pass

    def send_to_token(self, token, title, body, data=None):
        self.token_sends.append(token)
        return self.token_results.get(token, TokenSendResult.SENT)

    def prune_stale_token(self, supabase, token):
        self.pruned.append(token)


class FakeCache:
    def __init__(self, _client=None):
        self.marked: list[str] = []

    def is_notified(self, url):
        return False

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
    rules=[], token_results={})."""

    def run(
        records,
        rss=(),
        fail_urls=frozenset(),
        dry_run=False,
        rules=(),
        token_results=None,
    ):
        db = FakeSupabase(records, fail_urls)
        fcm = FakeFCM(token_results)
        m = main_mod
        monkeypatch.setattr(m, "SupabaseClient", lambda: db)
        monkeypatch.setattr(m, "FCMSender", lambda: fcm)
        monkeypatch.setattr(m, "NotifiedCache", FakeCache)
        monkeypatch.setattr(m, "DigestGenerator", FakeDigest)
        monkeypatch.setattr(m, "run_personal_digests", lambda *a: None)
        monkeypatch.setattr(m, "fetch_active_rules", lambda *a: list(rules))
        monkeypatch.setattr(m, "fetch_all_rss", lambda: list(rss))
        monkeypatch.setattr(m, "fetch_github_releases", lambda: [])
        monkeypatch.setattr(m, "fetch_ocp_version_updates", lambda *a, **k: [])
        monkeypatch.setattr(m, "fetch_ocp_lifecycles", lambda *a: 0)
        monkeypatch.setattr(m, "fetch_operator_lifecycles", lambda *a, **k: [])
        monkeypatch.setattr(m, "fetch_user_sources", lambda *a: [])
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
