"""Tests for scraper/backfill_vex.py, fully offline.

The Prompt 1 VEX fixtures are packed into a tiny in-memory tar.zst and read
back through the same streaming path the real archive uses. Expected counts
were worked out by hand from the fixture cases (fixtures/vex/README.md and the
IN_SCOPE table in test_vex_parser.py), not produced by the code under test.
"""

import io
import tarfile
from datetime import datetime, timezone
from pathlib import Path

import pytest

zstandard = pytest.importorskip(
    "zstandard",
    reason='backfill extra not installed: pip install -e "scraper/[backfill]"',
)

from scraper.backfill_vex import (  # noqa: E402
    VexReport,
    format_report,
    iter_members,
    scan,
)

FIXTURES = Path(__file__).parent / "fixtures" / "vex"
NOW = datetime(2026, 12, 4, tzinfo=timezone.utc)

OCP = "OpenShift Container Platform"
ACM = "Advanced Cluster Management"
MESH = "OpenShift Service Mesh"


def _archive(extra: dict[str, bytes] | None = None) -> io.BytesIO:
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w") as tar:
        members = {
            f"{f.stem.split('-')[1]}/{f.name}": f.read_bytes()
            for f in sorted(FIXTURES.glob("*.json"))
        }
        members.update(extra or {})
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    return io.BytesIO(zstandard.ZstdCompressor().compress(raw.getvalue()))


@pytest.fixture(scope="module")
def report() -> dict:
    archive = _archive(
        {
            "bad/broken.json": b'{"vulnerabilities": [',
            "bad/no-vulns.json": b'{"document": {}}',
            "README.txt": b"not json, not read",
        }
    )
    return scan(archive).to_dict(NOW)


def test_overview(report):
    a = report["a_overview"]
    assert a["files_read"] == 10  # 8 fixtures + 2 broken; README skipped
    assert a["parse_failures"] == 2
    assert sorted(f["path"] for f in a["parse_failure_examples"]) == [
        "bad/broken.json",
        "bad/no-vulns.json",
    ]
    # 2026-139805 (known_not_affected only) and 2023-40188 (RHEL) are out
    assert a["in_scope_cves"] == 6


def test_families(report):
    b = report["b_families"]
    assert b["per_family"][OCP] == 5
    assert b["per_family"][ACM] == 2  # 2026-14456, 2025-58187
    assert b["per_family"][MESH] == 2  # 2026-116498, 2025-58187
    assert b["per_family_year"][OCP] == {
        "2022": 0, "2023": 1, "2024": 0, "2025": 1, "2026": 3,
    }


def test_severity(report):
    c = report["c_severity"]
    assert c["parsed"] == {"moderate": 5, "important": 1}
    assert c["unrecognised_or_missing"] == 0


def test_rollup_both_ways(report):
    d = report["d_rollup"]
    # full: 116498. partial: 14456, 40467. none: 27902, 58187, 91782.
    assert d["include_major_only_true"] == {"none": 3, "partial": 2, "full": 1}
    # Without major-only rows 14456 and 40467 become full. 91782 has no rows
    # left, 27902 keeps 3.11 will_not_fix, 58187 keeps unversioned ACM.
    assert d["include_major_only_false"] == {"full": 3, "none": 3}
    assert d["cves_with_only_major_only_rows"] == 1  # 91782
    assert d["stream_status"] == {
        "investigating": 12, "fixed": 7, "affected": 4, "will_not_fix": 1,
    }


def test_major_only(report):
    e = report["e_major_only"]
    assert e["cves_with_major_only_row"] == 5  # all in scope but 116498
    # 14456 and 40467, plus 91782, whose only rows are major-only
    assert e["major_only_rows_are_only_non_fixed_rows"] == 3
    assert e["flag_flips_full_to_partial"] == 2  # 14456, 40467


def test_sizes(report):
    f = report["f_sizes"]
    assert f["stream_rows"] == 24  # incl. 14456 cert_manager 1.20
    assert f["streams_per_cve_max"] == 10  # 58187
    assert f["distinct_rhsa_ids"] == 12  # 1 + 2 + 3, + 6 on cert_manager 1.20


def test_push_volume(report):
    g = report["g_push_volume"]
    assert list(g["all"]) == [f"2026-{m:02d}" for m in range(1, 13)]
    assert {m: n for m, n in g["all"].items() if n} == {
        "2026-07": 1, "2026-08": 1, "2026-09": 1, "2026-10": 1,
    }  # 58187 is 2025-10, outside the window
    assert {m: n for m, n in g["critical_important"].items() if n} == {
        "2026-08": 1,
    }


def test_kernel_rhcos(report):
    h = report["h_kernel_rhcos"]
    # rhcos on the fixed 4.22/5.0 rows of 14456 and 40467
    assert h["ocp_cves"] == 2
    assert h["examples"] == ["CVE-2026-14456", "CVE-2026-40467"]
    # 91782 only has openshift/ose-rhel-coreos-N, which lacks "rhcos"
    assert h["ocp_cves_also_matching_coreos"] == 3


def test_unmapped_cpe_tokens(report):
    tokens = report["i_unmapped_cpe_tokens"]
    assert tokens["enterprise_linux"] == 3  # 40188, 14456, 40467
    assert "ocp_tools" in tokens and "openshift_ai" in tokens
    for in_scope in ("openshift", "acm", "multicluster_engine", "service_mesh"):
        assert in_scope not in tokens
    counts = list(tokens.values())
    assert counts == sorted(counts, reverse=True)


def test_largest_files(report):
    j = report["j_largest_in_scope_files"]
    assert len(j) == 6
    assert j[0] == {"path": "2026/cve-2026-14456.json", "size": 195990}
    assert "2026/cve-2026-139805.json" not in {f["path"] for f in j}


def test_limit_caps_members():
    assert len(list(iter_members(_archive(), limit=3))) == 3


def test_format_report_prints_every_section(report):
    text = format_report(report)
    for heading in "abcdefghij":
        assert f"\n{heading}. " in text
    assert "enterprise_linux" in text


def test_empty_report_formats():
    assert "a. Overview" in format_report(VexReport().to_dict(NOW))


# ------------------------------------------------------ sections k to q


def test_node_os_only(report):
    k = report["k_node_os"]["node_os_only"]
    # 40467: rhcos + ose-rhel-coreos-8/9; 91782: ose-rhel-coreos-8/9/10.
    # 14456 keeps an ACM component, 27902 jenkins, 116498 kiali.
    assert k["total"] == 2
    assert k["total_critical_important"] == 0
    assert {m: n for m, n in k["per_month"].items() if n} == {
        "2026-07": 1, "2026-09": 1,
    }


def test_non_node_os_ocp_component(report):
    k = report["k_node_os"]["with_non_node_os_ocp_component"]
    # 27902 (jenkins) and 58187; 14456's only OCP component is rhcos
    assert k["total"] == 2


def test_node_os_only_other_components_are_rhel(report):
    others = report["k_node_os"]["node_os_only_top_other_components"]
    # 40467 is a gawk CVE; every count is 1 here, so which gawk subpackage
    # makes the top 15 is a tie-break
    assert any(n.startswith("gawk") and n.endswith(" [enterprise_linux]")
               for n in others)
    assert not any(name.startswith("rhcos ") for name in others)


def test_push_candidate_rule(report):
    # the only critical/important CVE is 14456 (2026-08), not node-OS-only
    l = report["l_push_candidate_rule"]
    assert {m: n for m, n in l.items() if n} == {"2026-08": 1}


def test_partial_breakdown(report):
    m = report["m_partial_breakdown"]
    assert m["only_openshift_4_and_5"] == {
        "count": 1, "examples": ["CVE-2026-40467"],
    }
    assert m["other"]["examples"] == ["CVE-2026-14456"]  # ACM 2 unfixed
    assert m["only_openshift_4"]["count"] == m["only_openshift_5"]["count"] == 0


def test_none_makeup(report):
    n = report["n_none_makeup"]
    # 27902: will_not_fix (3.11) + affected (4). 58187, 91782: investigating.
    assert n["mixed"] == {"moderate": 1, "total": 1}
    assert n["only_investigating"] == {"moderate": 2, "total": 2}
    assert n["only_will_not_fix"]["total"] == 0
    assert n["only_affected"]["total"] == 0


def test_size_buckets(report):
    assert report["o_size_buckets"] == {
        "over_10_mb": 0, "over_50_mb": 0, "over_100_mb": 0,
    }


def test_bandwidth_report():
    from scraper.backfill_vex import bandwidth_report, read_changes_csv

    rows = read_changes_csv(
        '"2026/a.json","2026-12-04T07:00:00+00:00"\n'   # after the snapshot
        '"2026/new.json","2026-12-03T10:00:00+00:00"\n'  # not in the archive
        '"2026/b.json","2026-11-29T01:00:00+00:00"\n'   # before the snapshot
        '"2026/old.json","2026-11-20T00:00:00+00:00"\n'  # outside 7 days
    )
    bw = bandwidth_report(
        rows,
        sizes={"2026/a.json": 100, "2026/b.json": 40, "2026/old.json": 7},
        in_scope_paths={"2026/b.json"},
        archive_time=datetime(2026, 11, 29, 12, tzinfo=timezone.utc),
        now=NOW,
    )
    days = bw["days"]
    assert list(days) == [f"2026-11-{d}" for d in range(28, 31)] + [
        f"2026-12-0{d}" for d in range(1, 5)
    ]
    assert (days["2026-12-04"]["unknown_files"],
            days["2026-12-04"]["known_bytes"],
            days["2026-12-04"]["estimated_bytes"]) == (1, 0, 100)
    assert days["2026-12-03"]["unknown_not_in_archive"] == 1
    assert (days["2026-11-29"]["known_bytes"],
            days["2026-11-29"]["in_scope_known_bytes"],
            days["2026-11-29"]["largest_path"]) == (40, 40, "2026/b.json")
    assert sum(d["changed_files"] for d in days.values()) == 3


# ------------------------------------------------------------ --commit path

ADVISORY_FIXTURES = Path(__file__).parent / "fixtures" / "advisories"
SNAPSHOT = datetime(2026, 11, 29, 10, 0, 52, tzinfo=timezone.utc)


def _tar_zst(members: dict[str, bytes], mtime: int = 0) -> io.BytesIO:
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w") as tar:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size, info.mtime = len(data), mtime
            tar.addfile(info, io.BytesIO(data))
    return io.BytesIO(zstandard.ZstdCompressor().compress(raw.getvalue()))


def _vex_report():
    members = {
        f"{f.stem.split('-')[1]}/{f.name}": f.read_bytes()
        for f in sorted(FIXTURES.glob("*.json"))
    }
    return scan(_tar_zst(members, int(SNAPSHOT.timestamp())))


def _advisories_archive():
    # Two of the twelve referenced ids are in the archive, plus one that is
    # not referenced and must not be parsed or stored.
    return _tar_zst({
        f"2026/{name}": (ADVISORY_FIXTURES / name).read_bytes()
        for name in ("rhsa-2026_107028.json", "rhsa-2026_89197.json",
                     "rhsa-2025_0048.json")
    })


class _Resp:
    def __init__(self, status, body=None):
        self.status_code, self._body = status, body

    def json(self):
        return self._body


def _http_get(url):
    return _Resp(404)


def test_commit_writes_then_is_idempotent():
    from scraper.backfill_vex import commit
    from scraper.tests.fake_supabase import FakeClient

    report = _vex_report()
    client = FakeClient()
    # a stored CVE whose VEX file is in the archive but out of scope
    client.tables["cve_records"] = {("CVE-2023-40188",): {
        "cve_id": "CVE-2023-40188", "content_hash": "x"}}
    # a stored CVE not in the archive at all: must survive
    client.tables["cve_records"][("CVE-2026-999999",)] = {
        "cve_id": "CVE-2026-999999", "content_hash": "y"}

    first = commit(client, report, _advisories_archive(), _http_get)
    a, v = first["advisories"], first["vex"]
    assert a["referenced"] == 12 and a["in_archive"] == 2
    assert a["missing_from_archive"] == 10
    assert len(a["fetch_errors"]) == 10  # all 404 here
    assert {r["advisory_id"] for r in client.rows("rh_advisories")} >= {
        "RHSA-2026:107028", "RHSA-2026:89197"}
    assert "RHSA-2025:0048" not in {
        r["advisory_id"] for r in client.rows("rh_advisories")}
    assert (v["written"], v["skipped"], v["failed"]) == (6, 0, 0)
    assert v["removed_out_of_scope"] == 1
    ids = {r["cve_id"] for r in client.rows("cve_records")}
    assert "CVE-2023-40188" not in ids and "CVE-2026-999999" in ids
    assert first["watermark"] == SNAPSHOT.isoformat()
    state = client.rows("vex_sync_state")[0]
    assert state["changes_watermark"] == SNAPSHOT.isoformat()
    assert state["last_error"] is None

    client.calls.clear()
    second = commit(client, report, _advisories_archive(), _http_get)
    assert (second["vex"]["written"], second["vex"]["skipped"]) == (0, 6)
    assert second["advisories"]["written"] == 0
    writes = [c for c in client.writes() if c[1] != "vex_sync_state"]
    assert writes == []


def test_commit_with_write_errors_leaves_watermark_unset():
    from scraper.backfill_vex import commit
    from scraper.tests.fake_supabase import FakeClient

    client = FakeClient()
    client.tables["vex_sync_state"] = {(1,): {
        "id": 1, "changes_watermark": "2026-01-01T00:00:00+00:00"}}
    client.fail = lambda q: (
        q.table == "cve_product_status" and q.op == "upsert"
    )
    summary = commit(client, _vex_report(), _advisories_archive(), _http_get)
    assert summary["vex"]["failed"] == 6
    assert summary["watermark"] is None
    assert summary["watermark_note"].startswith("NOT set")
    state = client.rows("vex_sync_state")[0]
    assert state["changes_watermark"] == "2026-01-01T00:00:00+00:00"
    assert "write error" in state["last_error"]


@pytest.fixture
def _restore_vex_log_level():
    # main() quiets the parser's logger; other tests rely on its warnings.
    import logging

    logger = logging.getLogger("scraper.sources.vex")
    level = logger.level
    yield
    logger.setLevel(level)


def test_dry_run_writes_nothing(capsys, tmp_path, _restore_vex_log_level):
    from scraper import backfill_vex

    path = tmp_path / "vex.tar.zst"
    path.write_bytes(_tar_zst({
        f"{f.stem.split('-')[1]}/{f.name}": f.read_bytes()
        for f in sorted(FIXTURES.glob("*.json"))
    }).getvalue())
    backfill_vex.main(["--archive", str(path), "--changes-csv",
                       str(tmp_path / "missing.csv")])
    out = capsys.readouterr().out
    assert "Would write: 6 cve_records" in out
    assert "Dry run: nothing written" in out
