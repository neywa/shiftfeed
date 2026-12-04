"""Tests for scraper/sources/vex/store.py, against an in-memory fake client."""

from dataclasses import replace
from datetime import date, datetime, timezone

import pytest

from scraper.sources.vex import store
from scraper.sources.vex.advisories import AdvisoryInfo
from scraper.sources.vex.parser import CveRecord, StreamStatus, VexResult
from scraper.tests.fake_supabase import FakeClient

OCP = "OpenShift Container Platform"
ACM = "Advanced Cluster Management"
T0 = datetime(2026, 11, 29, 10, 0, 52, tzinfo=timezone.utc)


def _stream(family=OCP, product="openshift", stream="4.16", status="fixed",
            components=("openshift/ose-cli",), advisories=(), fix_date=None):
    return StreamStatus(
        family=family, product=product, stream=stream,
        major_only=stream != "" and "." not in stream,
        cpes=(f"cpe:/a:redhat:{product}:{stream}",), status=status,
        components=tuple(components),
        fixed_components=tuple(components) if status == "fixed" else (),
        advisories=tuple(advisories), fix_date=fix_date,
    )


def _result(cve_id="CVE-2026-1001", severity="important", streams=None):
    cve = CveRecord(
        cve_id=cve_id, title=f"{cve_id} title", description="d",
        severity=severity, cvss_score=7.5, cvss_vector="CVSS:3.1/AV:N",
        cwe="CWE-20", public_date=datetime(2026, 8, 1, tzinfo=timezone.utc),
        vex_modified=T0,
    )
    if streams is None:
        streams = (
            _stream(advisories=("RHSA-2026:1",), fix_date=date(2026, 9, 1)),
            _stream(stream="4", status="affected"),
        )
    return VexResult(cve=cve, streams=tuple(streams))


def _advisory(advisory_id, versions):
    return AdvisoryInfo(advisory_id, f"{advisory_id} title", T0, versions)


# ------------------------------------------------------------------ to_rows


def test_record_row_columns():
    record, streams = store.to_rows(_result(), {})
    assert set(record) == {
        "cve_id", "title", "description", "severity", "cvss_score",
        "cvss_vector", "cwe", "public_date", "vex_modified", "fix_status",
        "first_fix_date", "last_fix_date", "families", "products",
        "components", "node_os_only", "content_hash",
    }  # never cve_year / cve_seq (generated) or updated_at
    assert record["fix_status"] == "partial"
    assert record["families"] == [OCP]
    assert record["products"] == ["OpenShift Container Platform"]
    assert record["first_fix_date"] == record["last_fix_date"] == "2026-09-01"
    assert record["vex_modified"] == T0.isoformat()
    assert record["node_os_only"] is False
    assert [s["stream"] for s in streams] == ["4.16", "4"]
    assert streams[1]["major_only"] is True
    assert streams[1]["fix_date"] is None


def test_products_are_display_names_distinct_and_sorted():
    result = _result(streams=(
        _stream("Other Red Hat operators", "serverless", "1.35"),
        _stream("Other Red Hat operators", "openshift_serverless", "1.35"),
        _stream(ACM, "multicluster_engine", "2.11"),
        _stream(ACM, "acm", "2.11"),
    ))
    record, _ = store.to_rows(result, {})
    assert record["products"] == [
        "Advanced Cluster Management", "Multicluster Engine",
        "OpenShift Serverless",
    ]
    assert record["families"] == [ACM, "Other Red Hat operators"]


def test_first_and_last_fix_date():
    result = _result(streams=(
        _stream(stream="4.15", fix_date=date(2026, 10, 2)),
        _stream(stream="4.16", fix_date=date(2026, 9, 1)),
        _stream(stream="4", status="affected"),
    ))
    record, _ = store.to_rows(result, {})
    assert (record["first_fix_date"], record["last_fix_date"]) == (
        "2026-09-01", "2026-10-02",
    )


def test_node_os_only_flag():
    result = _result(streams=(_stream(components=("rhcos",)),))
    assert store.to_rows(result, {})[0]["node_os_only"] is True


@pytest.mark.parametrize(
    "severity", ["important", "moderate", "low", "critical", None]
)
def test_severity_passes_through_raw(severity):
    record, _ = store.to_rows(_result(severity=severity), {})
    assert record["severity"] == severity


@pytest.mark.parametrize("severity", ["high", "medium", "Important"])
def test_nvd_or_unknown_severity_is_refused_never_mapped(severity):
    with pytest.raises(ValueError):
        store.to_rows(_result(severity=severity), {})


def test_bad_cve_id_and_missing_vex_modified_are_refused():
    with pytest.raises(ValueError):
        store.to_rows(_result(cve_id="CVE-26-1"), {})
    bad = _result()
    bad = replace(bad, cve=replace(bad.cve, vex_modified=None))
    with pytest.raises(ValueError):
        store.to_rows(bad, {})


def test_fixed_in_joins_advisories_per_stream():
    result = _result(streams=(
        _stream(stream="4.16", advisories=("RHSA-2026:1", "RHSA-2026:2",
                                           "RHSA-2026:404")),
        _stream(ACM, "acm", "2.11", advisories=("RHSA-2026:3",)),
        _stream(ACM, "multicluster_engine", "2.11", advisories=("RHSA-2026:3",)),
    ))
    advisories = {
        "RHSA-2026:1": _advisory("RHSA-2026:1", {
            (OCP, "openshift", "4.16"): ["4.16.10"],
            (OCP, "openshift", "4.17"): ["4.17.2"],  # other stream: ignored
        }),
        "RHSA-2026:2": _advisory("RHSA-2026:2", {
            (OCP, "openshift", "4.16"): ["4.16.9", "4.16.10"],
        }),
        # RHSA-2026:404 is missing: contributes nothing
        "RHSA-2026:3": _advisory("RHSA-2026:3", {
            (ACM, "acm", "2.11"): ["2.11.4"],
            (ACM, "multicluster_engine", "2.11"): [],
        }),
    }
    _, streams = store.to_rows(result, advisories)
    fixed_in = {s["product"]: s["fixed_in"] for s in streams}
    # union, sorted by version tuple: 4.16.9 before 4.16.10
    assert fixed_in["openshift"] == ["4.16.9", "4.16.10"]
    # same stream string, different product: never crosses over
    assert fixed_in["acm"] == ["2.11.4"]
    assert fixed_in["multicluster_engine"] == []


def test_hash_ignores_updated_at_and_follows_content():
    record, streams = store.to_rows(_result(), {})
    same = store.content_hash(record | {"updated_at": "x"}, streams)
    assert same == record["content_hash"]
    advisories = {"RHSA-2026:1": _advisory(
        "RHSA-2026:1", {(OCP, "openshift", "4.16"): ["4.16.3"]})}
    assert store.to_rows(_result(), advisories)[0]["content_hash"] != (
        record["content_hash"]
    )
    # stream order does not matter
    assert store.content_hash(record, streams[::-1]) == record["content_hash"]


# ------------------------------------------------------------- write path


def test_write_then_hash_equal_skip():
    client = FakeClient()
    assert store.write_result(client, _result(), {}) == "written"
    records = client.rows("cve_records")
    assert len(records) == 1 and records[0]["content_hash"] != "pending"
    assert records[0]["updated_at"]
    assert len(client.rows("cve_product_status")) == 2

    client.calls.clear()
    assert store.write_result(client, _result(), {}) == "skipped"
    assert client.writes() == []


def test_updated_at_moves_only_on_change():
    client = FakeClient()
    store.write_results(client, [_result()], {}, now=T0)
    store.write_results(client, [_result()], {},
                        now=datetime(2026, 12, 1, tzinfo=timezone.utc))
    assert client.rows("cve_records")[0]["updated_at"] == T0.isoformat()


def test_stale_stream_rows_are_deleted():
    client = FakeClient()
    store.write_result(client, _result(), {})
    fewer = _result(streams=(_stream(stream="4.16"),))
    counts = store.write_results(client, [fewer], {})
    assert counts.written == 1 and counts.stale_deleted == 1
    assert [r["stream"] for r in client.rows("cve_product_status")] == ["4.16"]


def test_stale_delete_does_not_touch_other_cves():
    client = FakeClient()
    store.write_results(client, [_result("CVE-2026-1"), _result("CVE-2026-2")], {})
    store.write_results(
        client, [_result("CVE-2026-1", streams=(_stream(stream="4.16"),))], {}
    )
    rows = client.rows("cve_product_status")
    assert sorted((r["cve_id"], r["stream"]) for r in rows) == [
        ("CVE-2026-1", "4.16"), ("CVE-2026-2", "4"), ("CVE-2026-2", "4.16"),
    ]


def test_remove_cve_cascades():
    client = FakeClient()
    store.write_results(client, [_result("CVE-2026-1"), _result("CVE-2026-2")], {})
    store.remove_cve(client, "CVE-2026-1")
    assert [r["cve_id"] for r in client.rows("cve_records")] == ["CVE-2026-2"]
    assert {r["cve_id"] for r in client.rows("cve_product_status")} == {
        "CVE-2026-2"
    }
    assert store.remove_cves(client, ["CVE-2026-2"]) == (1, [])
    assert client.rows("cve_product_status") == []


def test_failure_after_record_write_leaves_pending_and_retries():
    client = FakeClient()
    client.fail = lambda q: q.table == "cve_product_status" and q.op == "upsert"
    counts = store.write_results(client, [_result()], {})
    assert counts.failed == 1 and counts.failed_ids == ["CVE-2026-1001"]
    assert client.rows("cve_records")[0]["content_hash"] == "pending"

    client.fail = None
    counts = store.write_results(client, [_result()], {})
    assert counts.written == 1  # not skipped: pending never matches
    assert client.rows("cve_records")[0]["content_hash"] != "pending"
    assert len(client.rows("cve_product_status")) == 2


def test_batches_in_chunks_of_500():
    client = FakeClient()
    results = [_result(f"CVE-2026-{n}") for n in range(1, 1202)]
    counts = store.write_results(client, results, {})
    assert counts.written == 1201
    record_upserts = [c for c in client.calls
                      if c[:2] == ("upsert", "cve_records")]
    # pending pass + final pass, each 500 + 500 + 201
    assert [c[2] for c in record_upserts] == [500, 500, 201] * 2
    stream_upserts = [c[2] for c in client.calls
                      if c[:2] == ("upsert", "cve_product_status")]
    assert max(stream_upserts) == 500 and sum(stream_upserts) == 2402

    client.calls.clear()
    counts = store.write_results(client, results, {})
    assert (counts.written, counts.skipped) == (0, 1201)
    assert client.writes() == []


def test_one_bad_row_costs_one_cve_not_a_chunk():
    client = FakeClient()
    poisoned = "CVE-2026-7"
    client.fail = lambda q: q.op == "upsert" and any(
        r.get("cve_id") == poisoned for r in q.rows
    )
    results = [_result(f"CVE-2026-{n}") for n in range(1, 11)]
    counts = store.write_results(client, results, {})
    assert (counts.written, counts.failed) == (9, 1)
    assert counts.failed_ids == [poisoned]
    assert poisoned not in {r["cve_id"] for r in client.rows("cve_records")}


def test_refused_row_counts_as_rejected_not_failed():
    client = FakeClient()
    counts = store.write_results(
        client, [_result(severity="high"), _result("CVE-2026-2")], {}
    )
    assert (counts.written, counts.failed, counts.rejected) == (1, 0, 1)
    assert counts.rejected_ids == ["CVE-2026-1001"]
    assert store.write_result(client, _result(severity="medium"), {}) == (
        "rejected"
    )


# -------------------------------------------------------------- advisories


def test_advisory_rows_skip_when_unchanged():
    client = FakeClient()
    info = _advisory("RHSA-2026:1", {
        (OCP, "openshift", "4.16"): ["4.16.3"], (OCP, "openshift", "4"): [],
    })
    rows = [store.advisory_row(info)]
    assert rows[0]["versions"] == {"openshift": {"4": [], "4.16": ["4.16.3"]}}
    assert store.upsert_advisories(client, rows).written == 1
    client.calls.clear()
    counts = store.upsert_advisories(client, rows)
    assert (counts.written, counts.skipped) == (0, 1)
    assert client.writes() == []


def test_error_row_never_overwrites_a_good_row():
    client = FakeClient()
    info = _advisory("RHSA-2026:1", {})
    store.upsert_advisories(client, [store.advisory_row(info)])
    counts = store.upsert_advisories(
        client, [store.advisory_error_row("RHSA-2026:1", "404")]
    )
    assert counts.skipped == 1
    assert client.rows("rh_advisories")[0]["title"] == "RHSA-2026:1 title"


def test_sync_state_watermark_only_when_given():
    client = FakeClient()
    store.set_sync_state(client, watermark=T0, stats={"a": 1}, error=None)
    store.set_sync_state(client, watermark=None, stats={}, error="boom")
    row = client.rows("vex_sync_state")[0]
    assert row["changes_watermark"] == T0.isoformat()
    assert row["last_error"] == "boom"
