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
        "investigating": 12, "fixed": 6, "affected": 4, "will_not_fix": 1,
    }


def test_major_only(report):
    e = report["e_major_only"]
    assert e["cves_with_major_only_row"] == 5  # all in scope but 116498
    # 14456 and 40467, plus 91782, whose only rows are major-only
    assert e["major_only_rows_are_only_non_fixed_rows"] == 3
    assert e["flag_flips_full_to_partial"] == 2  # 14456, 40467


def test_sizes(report):
    f = report["f_sizes"]
    assert f["stream_rows"] == 23
    assert f["streams_per_cve_max"] == 10  # 58187
    assert f["distinct_rhsa_ids"] == 6  # 1 + 2 + 3 from the fixed rows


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
