"""Tests for scraper/sources/vex/advisories.py, fully offline.

The fixtures are real Red Hat CSAF advisories (see fixtures/advisories/
README.md). Expected values below were read from the JSON, not produced by the
parser.
"""

import json
import logging
from datetime import datetime, timezone
from pathlib import Path

import pytest

from scraper.sources.vex.advisories import (
    AdvisoryInfo,
    advisory_url,
    parse_advisory,
)

FIXTURES = Path(__file__).parent / "fixtures" / "advisories"
BASE = "https://security.access.redhat.com/data/csaf/v2/advisories"

OCP = "OpenShift Container Platform"
CNV = "OpenShift Virtualization"
PIPELINES = "OpenShift Pipelines"
ACS = "Advanced Cluster Security"
MESH = "OpenShift Service Mesh"


def _load(name: str) -> dict:
    return json.loads((FIXTURES / f"{name}.json").read_text("utf-8"))


def _utc(*args) -> datetime:
    return datetime(*args, tzinfo=timezone.utc)


# ------------------------------------------------------- real fixtures

FIXTURE_CASES = {
    # OCP z-stream; RHSA-2026:89197 is the fix in VEX fixture cve-2026-40467
    "rhsa-2026_89197": (
        "RHSA-2026:89197",
        "Red Hat Security Advisory: OpenShift Container Platform 4.22.20 bug "
        "fix and security update",
        _utc(2026, 10, 27, 22, 3, 20),
        {(OCP, "openshift", "4.22"): ["4.22.20"]},
    ),
    "rhsa-2025_0048": (
        "RHSA-2025:0048",
        "Red Hat Security Advisory: OpenShift Virtualization 4.17.3 Images",
        _utc(2025, 1, 7, 21, 44, 39),
        {(CNV, "container_native_virtualization", "4.17"): ["4.17.3"]},
    ),
    "rhsa-2025_9294": (
        "RHSA-2025:9294",
        "Red Hat Security Advisory: Red Hat OpenShift Pipelines Release 1.17.2",
        _utc(2025, 6, 19, 13, 39, 23),
        {(PIPELINES, "openshift_pipelines", "1.17"): ["1.17.2"]},
    ),
    "rhsa-2025_19375": (
        "RHSA-2025:19375",
        "Red Hat Security Advisory: RHACS 4.8.5 security and bug fix update",
        _utc(2025, 10, 30, 17, 45, 58),
        {(ACS, "advanced_cluster_security", "4.8"): ["4.8.5"]},
    ),
    # Known gap: names Kiali 2.17.17, never an OSSM 3.2.z
    "rhsa-2026_107028": (
        "RHSA-2026:107028",
        "Red Hat Security Advisory: Kiali 2.17.17 for Red Hat OpenShift "
        "Service Mesh 3.2",
        _utc(2026, 12, 2, 19, 55, 14),
        {(MESH, "service_mesh", "3.2"): []},
    ),
    # Known gap: 2026 CNV advisories carry no z-version, tags are timestamps
    "rhsa-2026_73165": (
        "RHSA-2026:73165",
        "Red Hat Security Advisory: OpenShift Virtualization v4.22 Images",
        _utc(2026, 9, 29, 11, 40, 15),
        {(CNV, "container_native_virtualization", "4.22"): []},
    ),
    # Its tags are v4.11.8-N: the extras operator's version, not OCP 4.11.8
    "rhsa-2023_7342": (
        "RHSA-2023:7342",
        "Red Hat Security Advisory: OpenShift Container Platform 4.11 "
        "low-latency extras update",
        _utc(2023, 11, 16, 20, 48, 36),
        {(OCP, "openshift", "4.11"): []},
    ),
}


@pytest.mark.parametrize("name", FIXTURE_CASES)
def test_fixture(name):
    advisory_id, title, released, versions = FIXTURE_CASES[name]
    assert parse_advisory(_load(name)) == AdvisoryInfo(
        advisory_id, title, released, versions
    )


def test_fixture_file_name_matches_url():
    for name, (advisory_id, *_rest) in FIXTURE_CASES.items():
        assert advisory_url(advisory_id).endswith(f"/{name}.json")


def test_ocp_tags_are_never_read():
    """The same document with a non-OCP CPE does read the tag, so the empty
    result above comes from the OCP rule and not from a broken tag parser."""
    doc = _load("rhsa-2023_7342")
    text = json.dumps(doc).replace(
        "cpe:/a:redhat:openshift:4.11::el8",
        "cpe:/a:redhat:openshift_gitops:4.11::el8",
    )
    info = parse_advisory(json.loads(text))
    assert info.versions == {
        ("OpenShift GitOps", "openshift_gitops", "4.11"): ["4.11.8"]
    }


# ------------------------------------------------------------ the URL


@pytest.mark.parametrize(
    "advisory_id, path",
    [
        ("RHSA-2025:0048", "2025/rhsa-2025_0048.json"),
        ("RHSA-2025:48", "2025/rhsa-2025_0048.json"),
        ("RHSA-2026:7", "2026/rhsa-2026_0007.json"),
        ("RHSA-2025:19375", "2025/rhsa-2025_19375.json"),
        ("RHSA-2026:107028", "2026/rhsa-2026_107028.json"),
        ("rhsa-2024:2208", "2024/rhsa-2024_2208.json"),
        ("RHBA-2026:1234", "2026/rhba-2026_1234.json"),
        (" RHSA-2025:0048 ", "2025/rhsa-2025_0048.json"),
    ],
)
def test_advisory_url(advisory_id, path):
    assert advisory_url(advisory_id) == f"{BASE}/{path}"


@pytest.mark.parametrize(
    "advisory_id",
    ["", "RHSA-2025", "RHSA-25:0048", "RHSA-2025_0048", "CVE-2025:0048"],
)
def test_advisory_url_rejects_malformed_id(advisory_id):
    with pytest.raises(ValueError):
        advisory_url(advisory_id)


# ------------------------------------- small documents for single rules

OCP_416 = "cpe:/a:redhat:openshift:4.16::el9"
OCP_417 = "cpe:/a:redhat:openshift:4.17::el9"
GITOPS_112 = "cpe:/a:redhat:openshift_gitops:1.12::el8"


def _doc(title, cpes, notes="", tags=()) -> dict:
    """One product per CPE, plus one OCI component per tag."""

    def branch(pid, helper):
        return {
            "category": "product_version",
            "name": pid,
            "product": {
                "name": pid,
                "product_id": pid,
                "product_identification_helper": helper,
            },
        }

    return {
        "document": {
            "title": title,
            "notes": [
                {"category": "summary", "text": notes},
                {
                    "category": "legal_disclaimer",
                    # Never read: a version here must not count.
                    "text": "Licensed under 4.16.99 and 1.12.99.",
                },
            ],
            "tracking": {
                "id": "RHSA-2026:1",
                "initial_release_date": "2026-11-01T10:00:00+00:00",
            },
        },
        "product_tree": {
            "branches": [
                {
                    "category": "vendor",
                    "name": "Red Hat",
                    "branches": [
                        branch(f"P{i}", {"cpe": cpe})
                        for i, cpe in enumerate(cpes)
                    ]
                    + [
                        branch(
                            f"C{i}",
                            {
                                "purl": "pkg:oci/x@sha256%3Aab?arch=amd64"
                                f"&repository_url=registry.redhat.io/x&tag={t}"
                            },
                        )
                        for i, t in enumerate(tags)
                    ],
                }
            ]
        },
    }


def _versions(*args, **kwargs):
    return parse_advisory(_doc(*args, **kwargs)).versions


def test_title_wins_over_notes_and_tags():
    assert _versions(
        "GitOps v1.12.5 security update",
        [GITOPS_112],
        notes="release 1.12.4",
        tags=["v1.12.3-1"],
    ) == {("OpenShift GitOps", "openshift_gitops", "1.12"): ["1.12.5"]}


def test_notes_used_when_title_has_none():
    assert _versions(
        "GitOps security update",
        [GITOPS_112],
        notes="This is release 1.12.4.",
        tags=["v1.12.3-1"],
    ) == {("OpenShift GitOps", "openshift_gitops", "1.12"): ["1.12.4"]}


def test_tag_used_when_title_and_notes_have_none():
    assert _versions(
        "GitOps security update",
        [GITOPS_112],
        tags=["v1.12.3-1", "v1.12.3-7", "1795611250", "v1.11.9-2"],
    ) == {("OpenShift GitOps", "openshift_gitops", "1.12"): ["1.12.3"]}


def test_ocp_ignores_tags():
    assert _versions(
        "OpenShift Container Platform 4.16 extras update",
        [OCP_416],
        tags=["v4.16.0-202306211815.p0.g1b110de.assembly.stream"],
    ) == {(OCP, "openshift", "4.16"): []}


def test_legal_disclaimer_is_never_read():
    assert _versions("OCP update", [OCP_416]) == {
        (OCP, "openshift", "4.16"): []
    }


def test_two_streams_never_cross_assign():
    assert _versions(
        "OpenShift Container Platform 4.16.5 and 4.17.2 security update",
        [OCP_416, OCP_417],
    ) == {
        (OCP, "openshift", "4.16"): ["4.16.5"],
        (OCP, "openshift", "4.17"): ["4.17.2"],
    }


def test_stream_without_its_own_version_stays_empty(caplog):
    with caplog.at_level(logging.WARNING):
        versions = _versions(
            "OpenShift Container Platform 4.16.5 security update",
            [OCP_416, OCP_417],
        )
    assert versions == {
        (OCP, "openshift", "4.16"): ["4.16.5"],
        (OCP, "openshift", "4.17"): [],
    }
    assert "RHSA-2026:1" in caplog.text and "'4.17'" in caplog.text


def test_no_match_logs_a_warning(caplog):
    with caplog.at_level(logging.WARNING):
        parse_advisory(_load("rhsa-2026_73165"))
    assert "RHSA-2026:73165" in caplog.text


def test_minor_prefix_does_not_match_a_longer_minor():
    # stream "4.1" must not take 4.17.3
    assert _versions(
        "OpenShift Container Platform 4.17.3 security update",
        ["cpe:/a:redhat:openshift:4.1::el8"],
    ) == {(OCP, "openshift", "4.1"): []}


def test_several_versions_are_sorted_numerically():
    assert _versions(
        "OpenShift Container Platform 4.16.10, 4.16.9 and 4.16.10 update",
        [OCP_416],
    ) == {(OCP, "openshift", "4.16"): ["4.16.9", "4.16.10"]}


def test_el8_and_el9_cpes_share_one_stream():
    assert _versions(
        "OpenShift Container Platform 4.16.5 update",
        [OCP_416, "cpe:/a:redhat:openshift:4.16::el8"],
    ) == {(OCP, "openshift", "4.16"): ["4.16.5"]}


ACM = "Advanced Cluster Management"
ACM_211 = "cpe:/a:redhat:acm:2.11::el9"
MCE_211 = "cpe:/a:redhat:multicluster_engine:2.11::el9"


def test_shared_stream_with_several_versions_is_ambiguous(caplog):
    # The title can't say which 2.11.z is whose, and names are never matched.
    with caplog.at_level(logging.WARNING):
        versions = _versions(
            "ACM 2.11.3 and multicluster engine 2.11.4 update",
            [ACM_211, MCE_211],
        )
    assert versions == {
        (ACM, "acm", "2.11"): [],
        (ACM, "multicluster_engine", "2.11"): [],
    }
    assert "RHSA-2026:1" in caplog.text
    assert "2.11.3" in caplog.text and "2.11.4" in caplog.text
    assert "ambiguous" in caplog.text


def test_shared_stream_with_one_version_is_shared(caplog):
    # One version stated once: it holds for both products.
    with caplog.at_level(logging.WARNING):
        versions = _versions(
            "ACM and multicluster engine 2.11.3 update", [ACM_211, MCE_211]
        )
    assert versions == {
        (ACM, "acm", "2.11"): ["2.11.3"],
        (ACM, "multicluster_engine", "2.11"): ["2.11.3"],
    }
    assert caplog.text == ""


def test_collision_only_affects_its_own_stream():
    assert _versions(
        "ACM 2.11.3, 2.11.4 and 2.12.1 update",
        [ACM_211, MCE_211, "cpe:/a:redhat:acm:2.12::el9"],
    ) == {
        (ACM, "acm", "2.11"): [],
        (ACM, "acm", "2.12"): ["2.12.1"],
        (ACM, "multicluster_engine", "2.11"): [],
    }


def test_major_only_and_unversioned_streams_are_empty(caplog):
    with caplog.at_level(logging.WARNING):
        versions = _versions(
            "OpenShift 4.16.5 update",
            [
                "cpe:/a:redhat:openshift:4",
                "cpe:/a:redhat:multicluster_engine",
            ],
        )
    assert versions == {
        ("Advanced Cluster Management", "multicluster_engine", ""): [],
        (OCP, "openshift", "4"): [],
    }
    assert caplog.text == ""  # expected to be empty, so not a warning


def test_out_of_scope_advisory_has_no_versions():
    info = parse_advisory(
        _doc("freerdp security update", ["cpe:/a:redhat:enterprise_linux:9"])
    )
    assert info is not None
    assert info.versions == {}


# ------------------------------------------------- malformed documents


def _without_tracking():
    doc = _doc("t", [OCP_416])
    del doc["document"]["tracking"]
    return doc


def _bad_date():
    doc = _doc("t", [OCP_416])
    doc["document"]["tracking"]["initial_release_date"] = "yesterday"
    return doc


def _no_product_tree():
    doc = _doc("t", [OCP_416])
    del doc["product_tree"]
    return doc


@pytest.mark.parametrize(
    "doc",
    [None, [], "x", {}, _without_tracking(), _bad_date(), _no_product_tree()],
    ids=["none", "list", "str", "empty", "no-tracking", "bad-date", "no-tree"],
)
def test_malformed_document_gives_none_and_logs(doc, caplog):
    with caplog.at_level(logging.WARNING):
        assert parse_advisory(doc, source="x.json") is None
    assert "could not parse" in caplog.text
