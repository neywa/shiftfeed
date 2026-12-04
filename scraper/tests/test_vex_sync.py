"""Tests for scraper/sources/vex/sync.py: httpx.MockTransport plus the
in-memory FakeClient. No network."""

import json
import os
from datetime import datetime, timedelta, timezone

import httpx
import pytest

from scraper.sources.vex import store, sync
from scraper.sources.vex.advisories import advisory_url
from scraper.tests.fake_supabase import FakeClient
from scraper.tests.test_vex_store import _result, _stream

OCP = "OpenShift Container Platform"
OCP_416 = "cpe:/a:redhat:openshift:4.16::el9"
RHEL = "cpe:/a:redhat:enterprise_linux:9"
NOW = datetime(2026, 12, 4, 12, 0, tzinfo=timezone.utc)
WM = datetime(2026, 12, 4, 8, 0, 0, tzinfo=timezone.utc)


def ts(minutes: int) -> datetime:
    return WM + timedelta(minutes=minutes)


def vex_doc(cve_id="CVE-2026-1", cpe=OCP_416, advisory=None,
            modified="2026-12-01T00:00:00+00:00"):
    remediations = []
    if advisory:
        remediations.append({
            "category": "vendor_fix",
            "date": "2026-11-20T10:00:00+00:00",
            "url": f"https://access.redhat.com/errata/{advisory}",
            "product_ids": ["P:abc"],
        })
    return {
        "document": {
            "title": "t",
            "aggregate_severity": {"text": "Important"},
            "tracking": {"id": cve_id, "current_release_date": modified},
        },
        "product_tree": {
            "branches": [
                {"product": {"name": "P", "product_id": "P",
                             "product_identification_helper": {"cpe": cpe}}},
                {"product": {"name": "abc", "product_id": "abc",
                             "product_identification_helper": {
                                 "purl": "pkg:rpm/redhat/abc?arch=src"}}},
            ],
            "relationships": [{
                "category": "default_component_of",
                "full_product_name": {"name": "abc", "product_id": "P:abc"},
                "product_reference": "abc",
                "relates_to_product_reference": "P",
            }],
        },
        "vulnerabilities": [{
            "cve": cve_id.lower(),
            "title": "t",
            "product_status": {"fixed": ["P:abc"]},
            "remediations": remediations,
            "threats": [{"category": "impact", "details": "Important"}],
        }],
    }


def advisory_doc(advisory_id, version="4.16.5"):
    return {
        "document": {
            "title": f"OpenShift Container Platform {version} bug fix update",
            "tracking": {
                "id": advisory_id,
                "initial_release_date": "2026-11-20T10:00:00+00:00",
            },
            "notes": [],
        },
        "product_tree": {"branches": [{"product": {
            "name": "P", "product_id": "P",
            "product_identification_helper": {"cpe": OCP_416},
        }}]},
    }


def path_of(cve_id: str) -> str:
    return f"2026/{cve_id.lower()}.json"


def csv_body(rows) -> bytes:
    """rows: [(path, datetime)] newest first, as Red Hat serves it."""
    return "".join(f'"{p}","{t.isoformat()}"\n' for p, t in rows).encode()


class Server:
    """URL -> response, with a log of every requested URL."""

    def __init__(self, changes=(), deletions=(), files=None, advisories=None):
        self.routes = {
            sync.CHANGES_URL: csv_body(changes),
            sync.DELETIONS_URL: csv_body(deletions),
        }
        for path, doc in (files or {}).items():
            self.routes[sync.VEX_BASE_URL + path] = doc
        for advisory_id, doc in (advisories or {}).items():
            self.routes[advisory_url(advisory_id)] = doc
        self.requests: list[str] = []
        self.on_request = None

    def handler(self, request: httpx.Request) -> httpx.Response:
        url = str(request.url)
        self.requests.append(url)
        if self.on_request:
            self.on_request(url)
        route = self.routes.get(url)
        if route is None:
            return httpx.Response(404)
        if callable(route):
            return route(request)
        if isinstance(route, httpx.Response):
            return route
        if isinstance(route, bytes):
            return httpx.Response(200, content=route)
        return httpx.Response(200, content=json.dumps(route).encode())

    def client(self):
        return httpx.Client(transport=httpx.MockTransport(self.handler))

    def file_requests(self):
        return [
            u.removeprefix(sync.VEX_BASE_URL) for u in self.requests
            if u.startswith(sync.VEX_BASE_URL) and not u.endswith(".csv")
        ]


def make_client(watermark=WM, checked=NOW, failures=()):
    client = FakeClient()
    store.update_sync_state(
        client,
        changes_watermark=watermark.isoformat(),
        deletions_checked_at=checked.isoformat() if checked else None,
    )
    for path, attempts in failures:
        store.record_failure(client, path, "boom", attempts, NOW)
    return client


def run(client, server, **kw):
    kw.setdefault("now", NOW)
    with server.client() as http:
        return sync.sync_vex(client, http=http, **kw)


def state(client):
    return client.rows("vex_sync_state")[0]


def failures(client):
    return {r["path"]: r for r in client.rows("vex_sync_failures")}


# ------------------------------------------------------------- watermark


def test_changes_since_uses_ge_and_stops_reading_at_first_older_row():
    consumed = []

    def lines():
        for line in csv_body([
            ("2026/cve-2026-3.json", ts(5)),
            ("2026/cve-2026-2.json", ts(0)),  # tie with the watermark
            ("2026/cve-2026-1.json", ts(0)),  # tie
            ("2026/cve-2026-0.json", ts(-1)),  # older: reading stops here
            ("2026/cve-2026-9.json", ts(-2)),
        ]).decode().splitlines():
            consumed.append(line)
            yield line

    rows = sync.changes_since(lines(), WM)
    assert [p for p, _ in rows] == [
        "2026/cve-2026-1.json", "2026/cve-2026-2.json", "2026/cve-2026-3.json",
    ]
    assert len(consumed) == 4  # the row after the first older one is unread


def test_tied_rows_are_processed_and_older_rows_are_not():
    docs = {path_of(f"CVE-2026-{i}"): vex_doc(f"CVE-2026-{i}") for i in (1, 2, 3)}
    server = Server(
        changes=[(path_of("CVE-2026-2"), ts(0)), (path_of("CVE-2026-1"), ts(0)),
                 (path_of("CVE-2026-3"), ts(-1))],
        files=docs,
    )
    client = make_client()
    stats = run(client, server)
    assert set(server.file_requests()) == {path_of("CVE-2026-1"),
                                           path_of("CVE-2026-2")}
    assert stats["written"] == 2
    assert state(client)["changes_watermark"] == ts(0).isoformat()


def test_rows_are_processed_oldest_first_and_watermark_follows():
    ids = ["CVE-2026-1", "CVE-2026-2", "CVE-2026-3"]
    server = Server(
        changes=[(path_of(ids[2]), ts(3)), (path_of(ids[1]), ts(2)),
                 (path_of(ids[0]), ts(1))],
        files={path_of(i): vex_doc(i) for i in ids},
    )
    marks = []
    client = make_client()
    original = store.update_sync_state

    def spy(c, **fields):
        if "changes_watermark" in fields:
            marks.append(fields["changes_watermark"])
        original(c, **fields)

    store.update_sync_state = spy
    try:
        stats = run(client, server)
    finally:
        store.update_sync_state = original
    assert server.file_requests() == [path_of(i) for i in ids]
    assert marks == [ts(1).isoformat(), ts(2).isoformat(), ts(3).isoformat()]
    assert stats["processed"] == 3 and stats["backlog_remaining"] == 0
    assert stats["stopped"] == "done"
    assert {r["cve_id"] for r in client.rows("cve_records")} == set(ids)


def test_second_run_is_all_hash_skips():
    server = Server(changes=[(path_of("CVE-2026-1"), ts(1))],
                    files={path_of("CVE-2026-1"): vex_doc()})
    client = make_client()
    assert run(client, server)["written"] == 1
    again = run(client, server)
    assert again["written"] == 0 and again["unchanged"] == 1


# ---------------------------------------------------------------- budget


def _four_rows():
    ids = [f"CVE-2026-{i}" for i in (1, 2, 3, 4)]
    changes = [(path_of(i), ts(n)) for n, i in reversed(list(enumerate(ids, 1)))]
    return ids, Server(changes=changes, files={path_of(i): vex_doc(i) for i in ids})


def test_byte_budget_stops_cleanly_at_last_handled_row():
    ids, server = _four_rows()
    size = len(json.dumps(vex_doc(ids[0])))
    client = make_client()
    stats = run(client, server, max_bytes=int(size * 2.5))
    # rows 1-3 fit before the check sees >= 2.5 files' worth of bytes
    assert stats["stopped"] == "budget_bytes"
    assert stats["processed"] == 3 and stats["backlog_remaining"] == 1
    assert state(client)["changes_watermark"] == ts(3).isoformat()
    assert path_of(ids[3]) not in server.file_requests()


def test_time_budget_mid_download_does_not_advance_past_that_row():
    ids, server = _four_rows()
    clock = {"t": 0.0}

    def tick(url):
        if url.endswith(".json"):
            clock["t"] += 100

    server.on_request = tick
    client = make_client()
    # files deadline = 310 - 60 = 250: rows 1 and 2 finish at t=100, 200;
    # row 3's download ends at t=300, past the deadline.
    stats = run(client, server, clock=lambda: clock["t"], max_seconds=310)
    assert stats["stopped"] == "budget_time"
    assert stats["processed"] == 2 and stats["backlog_remaining"] == 2
    assert state(client)["changes_watermark"] == ts(2).isoformat()
    assert failures(client) == {}  # a budget stop is not a failure


# ------------------------------------------------------------- file size


@pytest.mark.parametrize("announced", [True, False])
def test_oversized_file_is_aborted_recorded_and_passed(
    announced, tmp_path, monkeypatch
):
    monkeypatch.setattr("tempfile.tempdir", str(tmp_path))
    big = path_of("CVE-2026-1")

    def respond(_request):
        if announced:
            return httpx.Response(200, headers={"content-length": "5000"},
                                  content=b"x" * 5000)
        return httpx.Response(200, content=iter([b"x" * 3000, b"x" * 3000]))

    server = Server(
        changes=[(path_of("CVE-2026-2"), ts(2)), (big, ts(1))],
        files={big: respond, path_of("CVE-2026-2"): vex_doc("CVE-2026-2")},
    )
    client = make_client()
    stats = run(client, server, max_file_bytes=4000)  # the real doc fits
    assert failures(client)[big]["last_error"].startswith("too large")
    assert failures(client)[big]["attempts"] == 1
    assert state(client)["changes_watermark"] == ts(2).isoformat()
    assert stats["failed"] == 1 and stats["written"] == 1
    assert os.listdir(tmp_path) == []  # temp files deleted in all cases


def test_default_file_cap_is_256_mib():
    assert sync.MAX_FILE_BYTES == 256 * 1024 * 1024


# ---------------------------------------------------------------- poison


def test_poison_file_is_skipped_without_download_and_passed():
    bad = path_of("CVE-2026-1")
    server = Server(changes=[(path_of("CVE-2026-2"), ts(2)), (bad, ts(1))],
                    files={bad: vex_doc(),
                           path_of("CVE-2026-2"): vex_doc("CVE-2026-2")})
    client = make_client(failures=[(bad, 3)])
    stats = run(client, server)
    assert bad not in server.file_requests()
    assert stats["poison_skipped"] == 1 and stats["written"] == 1
    assert state(client)["changes_watermark"] == ts(2).isoformat()


def test_two_attempts_is_not_poison_and_success_clears_the_ledger():
    path = path_of("CVE-2026-1")
    server = Server(changes=[(path, ts(1))], files={path: vex_doc()})
    client = make_client(failures=[(path, 2)])
    stats = run(client, server)
    assert stats["written"] == 1
    assert failures(client) == {}


def test_malformed_json_is_recorded_and_passed():
    path = path_of("CVE-2026-1")
    server = Server(changes=[(path, ts(1))], files={path: b"{not json"})
    client = make_client()
    run(client, server)
    assert failures(client)[path]["last_error"].startswith("malformed")
    assert state(client)["changes_watermark"] == ts(1).isoformat()


# ------------------------------------------------------------ out of scope


def test_out_of_scope_file_removes_the_stored_cve():
    client = make_client()
    store.write_results(client, [_result("CVE-2026-1")], {})
    assert client.rows("cve_product_status")
    path = path_of("CVE-2026-1")
    server = Server(changes=[(path, ts(1))],
                    files={path: vex_doc(cpe=RHEL)})
    stats = run(client, server)
    assert stats["removed"] == 1
    assert client.rows("cve_records") == []
    assert client.rows("cve_product_status") == []


def test_out_of_scope_file_we_never_held_is_a_noop():
    path = path_of("CVE-2026-1")
    server = Server(changes=[(path, ts(1))], files={path: vex_doc(cpe=RHEL)})
    client = make_client()
    stats = run(client, server)
    assert stats["removed"] == 0 and stats["out_of_scope"] == 1
    assert state(client)["changes_watermark"] == ts(1).isoformat()


# --------------------------------------------------------- stop on errors


def test_db_error_stops_the_run_without_advancing():
    ids = ["CVE-2026-1", "CVE-2026-2", "CVE-2026-3"]
    server = Server(
        changes=[(path_of(i), ts(n)) for n, i in reversed(list(enumerate(ids, 1)))],
        files={path_of(i): vex_doc(i) for i in ids},
    )
    client = make_client()
    client.fail = lambda q: (
        q.op == "upsert" and q.table == "cve_records"
        and any(r["cve_id"] == "CVE-2026-2" for r in q.rows)
    )
    stats = run(client, server)
    assert stats["stopped"] == "error"
    assert stats["processed"] == 1 and stats["backlog_remaining"] == 2
    assert state(client)["changes_watermark"] == ts(1).isoformat()
    assert "CVE-2026-2" in state(client)["last_error"]
    assert path_of("CVE-2026-3") not in server.file_requests()


@pytest.mark.parametrize("kind", ["5xx", "connect"])
def test_transient_error_records_an_attempt_and_does_not_advance(kind):
    path = path_of("CVE-2026-1")

    def respond(request):
        if kind == "5xx":
            return httpx.Response(503)
        raise httpx.ConnectError("down", request=request)

    server = Server(changes=[(path_of("CVE-2026-2"), ts(2)), (path, ts(1))],
                    files={path: respond,
                           path_of("CVE-2026-2"): vex_doc("CVE-2026-2")})
    client = make_client()
    stats = run(client, server)
    assert stats["stopped"] == "transient"
    assert failures(client)[path]["attempts"] == 1
    assert state(client)["changes_watermark"] == WM.isoformat()
    assert path_of("CVE-2026-2") not in server.file_requests()
    # third consecutive failure makes it poison; the run after moves past it
    run(client, server)
    run(client, server)
    assert failures(client)[path]["attempts"] == 3
    stats = run(client, server)
    assert stats["poison_skipped"] == 1 and stats["written"] == 1
    assert state(client)["changes_watermark"] == ts(2).isoformat()


def test_http_404_is_a_file_failure_and_passed():
    path = path_of("CVE-2026-1")
    server = Server(changes=[(path, ts(1))])
    client = make_client()
    run(client, server)
    assert failures(client)[path]["last_error"] == "HTTP 404"
    assert state(client)["changes_watermark"] == ts(1).isoformat()


# -------------------------------------------------------------- deletions


def _two_stored(client):
    old = _result("CVE-2026-1")  # vex_modified = 2026-11-29T10:00:52Z
    new = _result("CVE-2026-2")
    new = type(new)(cve=type(new.cve)(**{
        **new.cve.__dict__,
        "vex_modified": datetime(2026, 12, 3, 20, tzinfo=timezone.utc),
    }), streams=new.streams)
    store.write_results(client, [old, new], {})


def test_deletions_run_once_per_utc_day_and_respect_republish():
    deleted_at = datetime(2026, 12, 3, 19, tzinfo=timezone.utc)
    server = Server(deletions=[
        (path_of("CVE-2026-2"), deleted_at),  # re-published after: kept
        (path_of("CVE-2026-1"), deleted_at),
        (path_of("CVE-2026-77"), deleted_at),  # never held
    ])
    client = make_client(checked=None)
    _two_stored(client)

    stats = run(client, server)
    assert stats["deletions_removed"] == 1
    assert [r["cve_id"] for r in client.rows("cve_records")] == ["CVE-2026-2"]
    assert state(client)["deletions_checked_at"] == NOW.isoformat()

    server.requests.clear()
    stats = run(client, server, now=NOW + timedelta(hours=5))
    assert sync.DELETIONS_URL not in server.requests
    assert stats["deletions_removed"] is None

    server.requests.clear()
    run(client, server, now=NOW + timedelta(days=1))
    assert sync.DELETIONS_URL in server.requests


def test_failed_deletions_download_does_not_set_the_gate():
    server = Server()
    server.routes[sync.DELETIONS_URL] = httpx.Response(500)
    client = make_client(checked=None)
    run(client, server)
    assert state(client)["deletions_checked_at"] is None
    assert "deletions" in state(client)["last_error"]


# ------------------------------------------------------------- advisories


def _seed_advisory_refs(client, n):
    results = [
        _result(f"CVE-2026-{i}", streams=(
            _stream(advisories=(f"RHSA-2026:{i}",)),
        ))
        for i in range(1, n + 1)
    ]
    store.write_results(client, results, {})


def test_advisory_fetch_is_capped_at_50_and_refreshes_fixed_in():
    client = make_client()
    _seed_advisory_refs(client, 60)
    ids = [f"RHSA-2026:{i}" for i in range(1, 61)]
    server = Server(advisories={i: advisory_doc(i) for i in ids})
    before = {r["cve_id"]: r["content_hash"] for r in client.rows("cve_records")}

    stats = run(client, server)
    adv = stats["advisories"]
    assert adv["missing"] == 60 and adv["tried"] == 50 and adv["stored"] == 50
    assert adv["left"] == 10 and adv["fixed_in_refreshed"] == 50
    assert len(client.rows("rh_advisories")) == 50
    refreshed = [s for s in client.rows("cve_product_status") if s["fixed_in"]]
    assert len(refreshed) == 50 and refreshed[0]["fixed_in"] == ["4.16.5"]
    after = {r["cve_id"]: r["content_hash"] for r in client.rows("cve_records")}
    assert sum(before[c] != after[c] for c in before) == 50

    stats = run(client, server)
    assert stats["advisories"]["stored"] == 10
    assert len(client.rows("rh_advisories")) == 60


def test_this_runs_written_advisories_come_first():
    client = make_client()
    _seed_advisory_refs(client, 3)  # RHSA-2026:1..3 already referenced
    path = path_of("CVE-2026-50")
    server = Server(
        changes=[(path, ts(1))],
        files={path: vex_doc("CVE-2026-50", advisory="RHSA-2026:99")},
        advisories={"RHSA-2026:99": advisory_doc("RHSA-2026:99")},
    )
    stats = run(client, server, advisory_cap=1)
    assert stats["advisories"]["stored"] == 1
    assert [r["advisory_id"] for r in client.rows("rh_advisories")] == [
        "RHSA-2026:99"
    ]
    stream = [s for s in client.rows("cve_product_status")
              if s["cve_id"] == "CVE-2026-50"][0]
    assert stream["fixed_in"] == ["4.16.5"]


def test_advisory_404_is_backed_off_for_7_days():
    client = make_client()
    _seed_advisory_refs(client, 1)
    server = Server()  # advisory URL -> 404
    run(client, server)
    row = client.rows("rh_advisories")[0]
    assert row["fetch_error"].startswith("HTTP 404")
    url = advisory_url("RHSA-2026:1")

    server.requests.clear()
    run(client, server, now=NOW + timedelta(days=6))
    assert url not in server.requests

    server.requests.clear()
    later = NOW + timedelta(days=7, minutes=1)
    run(client, server, now=later)
    assert url in server.requests
    assert client.rows("rh_advisories")[0]["fetched_at"] == later.isoformat()


def test_advisory_5xx_is_retried_next_run_without_an_error_row():
    client = make_client()
    _seed_advisory_refs(client, 1)
    server = Server()
    server.routes[advisory_url("RHSA-2026:1")] = httpx.Response(502)
    stats = run(client, server)
    assert stats["advisories"]["transient"] == 1
    assert client.rows("rh_advisories") == []


# ------------------------------------------------------- refresh_fixed_in


def test_refresh_fixed_in_round_trips_the_to_rows_hash():
    from scraper.tests.test_vex_store import _advisory

    client = FakeClient()
    result = _result()  # 4.16 fixed by RHSA-2026:1, plus "4" affected
    key = (OCP, "openshift", "4.16")
    store.write_results(client, [result], {})

    # nothing new: no write at all
    client.calls.clear()
    counts = store.refresh_fixed_in(client, ["CVE-2026-1001"], {})
    assert counts.skipped == 1 and client.writes() == []

    infos = {"RHSA-2026:1": _advisory("RHSA-2026:1", {key: ["4.16.9"]})}
    counts = store.refresh_fixed_in(client, ["CVE-2026-1001"], infos)
    assert counts.written == 1
    expected, _ = store.to_rows(result, infos)
    assert client.rows("cve_records")[0]["content_hash"] == expected["content_hash"]
    # so write_result with the same data is a hash skip
    assert store.write_result(client, result, infos) == "skipped"


def test_refresh_spells_timestamps_like_to_rows():
    # PostgREST trims trailing zeros from fractional seconds; to_rows doesn't.
    record = {"public_date": "2025-07-15T20:52:40.137+00:00",
              "vex_modified": "2026-11-07T04:44:32+00:00"}
    assert store._as_written(record) == {
        "public_date": "2025-07-15T20:52:40.137000+00:00",
        "vex_modified": "2026-11-07T04:44:32+00:00",
    }
