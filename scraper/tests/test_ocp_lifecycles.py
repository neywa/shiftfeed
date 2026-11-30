"""Tests for scraper/sources/ocp_lifecycles.py — fully offline.

The fixture is pruned from the real Product Life Cycle API response
(2026-11-30). It deliberately keeps the junk "3" and "4.6 EUS" versions and
the "N/A" phase dates — don't "clean it up".
"""

import copy
import json
from datetime import date
from pathlib import Path

import pytest

import scraper.main as main_module
from scraper.models import Article
from scraper.sources import ocp_lifecycles
from scraper.sources.ocp_lifecycles import (
    fetch_ocp_lifecycles,
    parse_ocp_lifecycles,
)
from scraper.sources.safe_fetch import FeedFetchError

FIXTURE = Path(__file__).parent / "fixtures" / "ocp_product_lifecycle.json"
LIFECYCLE_KEYS = {
    "ga",
    "is_eus",
    "full_support_end",
    "maintenance_end",
    "eus_end",
    "lifecycle_synced_at",
}


def _payload() -> dict:
    return json.loads(FIXTURE.read_text())


def _by_minor(payload=None) -> dict:
    return {
        lc.minor_version: lc
        for lc in parse_ocp_lifecycles(payload if payload is not None else _payload())
    }


def _ocp_versions(payload: dict) -> list:
    return payload["data"][0]["versions"]


# ---------------------------------------------------------------- fakes


class _Result:
    def __init__(self, data):
        self.data = data


class _Query:
    def __init__(self, table: "FakeTable"):
        self._table = table
        self._payload = None
        self._eq = None

    def select(self, columns):
        self._table.selected_columns = columns
        return self

    def update(self, payload):
        self._payload = payload
        return self

    def eq(self, column, value):
        self._eq = (column, value)
        return self

    def execute(self):
        if self._payload is None:
            return _Result(copy.deepcopy(self._table.rows))
        column, value = self._eq
        if value in self._table.fail_for:
            raise RuntimeError(f"boom on {value}")
        self._table.updates.append((column, value, self._payload))
        return _Result([])

    # Any of these being reached is a test failure: the module must only
    # ever update existing rows.
    def insert(self, *a, **k):
        raise AssertionError("ocp_lifecycles must never insert")

    def upsert(self, *a, **k):
        raise AssertionError("ocp_lifecycles must never upsert")


class FakeTable:
    def __init__(self, rows, fail_for=()):
        self.rows = rows
        self.fail_for = set(fail_for)
        self.updates: list = []
        self.selected_columns = None


class _RawClient:
    def __init__(self, table: FakeTable):
        self._table = table
        self.tables_touched: list[str] = []

    def table(self, name):
        self.tables_touched.append(name)
        return _Query(self._table)


class FakeSupabase:
    """Mimics SupabaseClient: the raw client lives at ``.client``."""

    def __init__(self, rows, fail_for=()):
        self.table = FakeTable(rows, fail_for)
        self.client = _RawClient(self.table)


def _serve(monkeypatch, body):
    """Make the guarded fetch return ``body`` (bytes, or a payload dict)."""
    if not isinstance(body, bytes):
        body = json.dumps(body).encode()
    monkeypatch.setattr(ocp_lifecycles, "fetch_feed_bytes", lambda url: body)


def _row(minor, **cols):
    return {
        "minor_version": minor,
        "ga": None,
        "is_eus": None,
        "full_support_end": None,
        "maintenance_end": None,
        "eus_end": None,
        **cols,
    }


# ---------------------------------------------------------------- parsing


class TestParse:
    def test_eus_end_is_max_of_terms(self):
        lcs = _by_minor()
        assert lcs["4.14"].eus_end == date(2027, 10, 31), "Term 3"
        assert lcs["4.16"].eus_end == date(2027, 6, 27), "Term 2"
        assert lcs["4.22"].eus_end == date(2029, 6, 30), "Term 2"

    def test_odd_minors_have_no_eus(self):
        lcs = _by_minor()
        for minor in ("4.21", "5.0"):
            assert lcs[minor].eus_end is None
            assert lcs[minor].is_eus is False
        assert lcs["4.14"].is_eus is True

    def test_core_dates(self):
        lc = _by_minor()["4.22"]
        assert lc.ga == date(2026, 6, 9)
        assert lc.full_support_end == date(2026, 12, 31)
        assert lc.maintenance_end == date(2027, 12, 31)

    def test_junk_versions_skipped(self):
        assert set(_by_minor()) == {"5.0", "4.22", "4.21", "4.18", "4.16", "4.14"}

    def test_version_missing_core_date_is_skipped(self):
        payload = _payload()
        for v in _ocp_versions(payload):
            if v["name"] == "4.21":
                for ph in v["phases"]:
                    if ph["name"] == "Maintenance support":
                        ph["end_date"] = "N/A"
        assert "4.21" not in _by_minor(payload)
        assert "4.22" in _by_minor(payload)


# ---------------------------------------------------------------- robustness


class TestRobustness:
    def test_product_missing_raises_value_error(self):
        with pytest.raises(ValueError):
            parse_ocp_lifecycles({"data": [{"name": "Something else"}]})

    @pytest.mark.parametrize("payload", [None, [], "x", {}, {"data": None}, {"data": "x"}])
    def test_bad_top_level_raises_value_error_only(self, payload):
        with pytest.raises(ValueError):
            parse_ocp_lifecycles(payload)

    @pytest.mark.parametrize("versions", [None, "x", 7, {}])
    def test_versions_not_a_list(self, versions):
        payload = _payload()
        payload["data"][0]["versions"] = versions
        assert parse_ocp_lifecycles(payload) == []

    def test_phases_null_skips_that_version(self):
        payload = _payload()
        _ocp_versions(payload)[0]["phases"] = None  # 5.0
        lcs = _by_minor(payload)
        assert "5.0" not in lcs
        assert "4.22" in lcs

    def test_non_dict_entries_at_every_level(self):
        payload = _payload()
        payload["data"].insert(0, "not a product")
        payload["data"].insert(0, None)
        versions = _ocp_versions_after_junk(payload)
        versions.insert(0, 42)
        versions.insert(0, {"name": None, "phases": []})
        versions.insert(0, {"name": ["4.30"], "phases": []})
        for v in versions:
            if isinstance(v, dict) and v.get("name") == "4.22":
                v["phases"].insert(0, "junk")
                v["phases"].insert(0, {"name": 5, "end_date": "2030-01-01"})
                v["phases"].append(
                    {"name": "Extended update support Term 3", "end_date": 12345}
                )
        lcs = _by_minor(payload)
        assert set(lcs) == {"5.0", "4.22", "4.21", "4.18", "4.16", "4.14"}
        assert lcs["4.22"].eus_end == date(2029, 6, 30)

    def test_fetch_error_returns_zero(self, monkeypatch):
        def boom(url):
            raise FeedFetchError("blocked")

        monkeypatch.setattr(ocp_lifecycles, "fetch_feed_bytes", boom)
        fake = FakeSupabase([_row("4.22")])
        assert fetch_ocp_lifecycles(fake) == 0
        assert fake.table.updates == []

    def test_invalid_json_returns_zero(self, monkeypatch):
        _serve(monkeypatch, b"<html>not json")
        fake = FakeSupabase([_row("4.22")])
        assert fetch_ocp_lifecycles(fake) == 0
        assert fake.table.updates == []

    def test_product_missing_returns_zero(self, monkeypatch):
        _serve(monkeypatch, {"data": [], "metadata": {}})
        fake = FakeSupabase([_row("4.22")])
        assert fetch_ocp_lifecycles(fake) == 0
        assert fake.table.updates == []

    def test_data_null_returns_zero(self, monkeypatch):
        _serve(monkeypatch, {"data": None})
        assert fetch_ocp_lifecycles(FakeSupabase([_row("4.22")])) == 0

    def test_supabase_read_failure_returns_zero(self, monkeypatch):
        _serve(monkeypatch, _payload())

        class Broken:
            @property
            def client(self):
                raise RuntimeError("supabase down")

        assert fetch_ocp_lifecycles(Broken()) == 0


def _ocp_versions_after_junk(payload: dict) -> list:
    for product in payload["data"]:
        if isinstance(product, dict):
            return product["versions"]
    raise AssertionError("no product")


# ---------------------------------------------------------------- persistence


class TestPersistence:
    def test_only_existing_rows_updated(self, monkeypatch):
        _serve(monkeypatch, _payload())
        fake = FakeSupabase([_row("4.22"), _row("4.14"), _row("4.99")])
        assert fetch_ocp_lifecycles(fake) == 2
        assert sorted(v for _, v, _ in fake.table.updates) == ["4.14", "4.22"]
        assert all(col == "minor_version" for col, _, _ in fake.table.updates)

    def test_payload_keys(self, monkeypatch):
        _serve(monkeypatch, _payload())
        fake = FakeSupabase([_row("4.22"), _row("5.0")])
        fetch_ocp_lifecycles(fake)
        for _, minor, payload in fake.table.updates:
            assert set(payload) == LIFECYCLE_KEYS, minor
            assert "updated_at" not in payload
            assert "latest_stable" not in payload
        by_minor = {m: p for _, m, p in fake.table.updates}
        assert by_minor["4.22"]["eus_end"] == "2029-06-30"
        assert by_minor["4.22"]["is_eus"] is True
        assert by_minor["5.0"]["eus_end"] is None
        assert by_minor["5.0"]["is_eus"] is False

    def test_unchanged_values_write_nothing(self, monkeypatch):
        _serve(monkeypatch, _payload())
        fake = FakeSupabase([_row("4.22"), _row("4.14")])
        fetch_ocp_lifecycles(fake)
        # Feed the written values back as the stored state, the way
        # Supabase would return them on the next hourly run.
        stored = []
        for _, minor, payload in fake.table.updates:
            cols = {k: v for k, v in payload.items() if k != "lifecycle_synced_at"}
            stored.append(_row(minor, **cols))
        rerun = FakeSupabase(stored)
        assert fetch_ocp_lifecycles(rerun) == 0
        assert rerun.table.updates == []

    def test_timestamp_shaped_stored_dates_still_compare_equal(self, monkeypatch):
        _serve(monkeypatch, _payload())
        stored = _row(
            "4.21",
            ga="2026-02-03T00:00:00+00:00",
            is_eus=False,
            full_support_end="2026-09-09",
            maintenance_end="2027-08-03",
            eus_end=None,
        )
        fake = FakeSupabase([stored])
        assert fetch_ocp_lifecycles(fake) == 0

    def test_changed_value_is_written(self, monkeypatch):
        _serve(monkeypatch, _payload())
        stored = _row(
            "4.21",
            ga="2026-02-03",
            is_eus=False,
            full_support_end="2026-09-09",
            maintenance_end="2027-01-01",  # Red Hat moved it
            eus_end=None,
        )
        fake = FakeSupabase([stored])
        assert fetch_ocp_lifecycles(fake) == 1
        assert fake.table.updates[0][2]["maintenance_end"] == "2027-08-03"

    def test_one_failing_update_does_not_stop_others(self, monkeypatch):
        _serve(monkeypatch, _payload())
        fake = FakeSupabase(
            [_row("4.22"), _row("4.21"), _row("4.14")], fail_for={"4.21"}
        )
        assert fetch_ocp_lifecycles(fake) == 2
        assert sorted(v for _, v, _ in fake.table.updates) == ["4.14", "4.22"]

    def test_only_ocp_versions_table_touched(self, monkeypatch):
        _serve(monkeypatch, _payload())
        fake = FakeSupabase([_row("4.22")])
        fetch_ocp_lifecycles(fake)
        assert set(fake.client.tables_touched) == {"ocp_versions"}


# ---------------------------------------------------------------- main guard


class _ReachedUpsert(Exception):
    pass


class _ProbeQuery:
    def select(self, *a, **k):
        return self

    def limit(self, *a, **k):
        return self

    def execute(self):
        return _Result([{"id": "x"}])  # not a first run


class _ProbeRaw:
    def table(self, name):
        return _ProbeQuery()


class FakeMainClient:
    def __init__(self):
        self.client = _ProbeRaw()

    def upsert_article(self, article):
        raise _ReachedUpsert(article.url)


class TestMainGuard:
    def test_lifecycle_failure_does_not_block_upsert(self, monkeypatch):
        article = Article(
            title="t",
            url="https://example.com/a",
            source="s",
            summary="",
            published_at=None,
            tags=[],
        )

        calls = []

        def lifecycle_boom(client):
            calls.append(client)
            raise RuntimeError("lifecycle exploded")

        monkeypatch.setattr(main_module, "SupabaseClient", FakeMainClient)
        monkeypatch.setattr(main_module, "fetch_all_rss", lambda: [article])
        monkeypatch.setattr(main_module, "fetch_github_releases", lambda: [])
        monkeypatch.setattr(main_module, "fetch_security_advisories", lambda: [])
        monkeypatch.setattr(
            main_module, "fetch_ocp_version_updates", lambda c, seed_only: []
        )
        monkeypatch.setattr(
            main_module, "fetch_operator_lifecycles", lambda c, seed_only: []
        )
        monkeypatch.setattr(main_module, "fetch_ocp_lifecycles", lifecycle_boom)
        monkeypatch.setattr(main_module, "fetch_user_sources", lambda c: [])
        monkeypatch.setattr(
            main_module, "enrich_articles", lambda arts, client: (arts, [])
        )

        with pytest.raises(_ReachedUpsert):
            main_module.main()
        assert len(calls) == 1, "the lifecycle stage must actually run"
