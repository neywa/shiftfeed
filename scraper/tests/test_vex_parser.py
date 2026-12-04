"""Tests for scraper/sources/vex/parser.py, fully offline.

The fixtures are real Red Hat VEX files (see fixtures/vex/README.md). Expected
values below were read from the JSON, not produced by the parser.
"""

import copy
import json
import logging
import re
import typing
from datetime import date, datetime, timezone
from pathlib import Path

import pytest

from scraper.sources.cve_severity import SEVERITY_TOPICS
from scraper.sources.vex.products import PRODUCT_LABELS
from scraper.sources.vex.parser import (
    PRODUCT_COMPONENT,
    Rollup,
    RED_HAT_SEVERITIES,
    StreamStatus,
    VexParseError,
    parse_vex,
    parse_vex_or_raise,
    rollup,
    stream_label,
)

FIXTURES = Path(__file__).parent / "fixtures" / "vex"

OCP = "OpenShift Container Platform"
ACM = "Advanced Cluster Management"
MESH = "OpenShift Service Mesh"
_CERT_MANAGER = (
    "cert-manager/cert-manager-istio-csr-rhel9",
    "cert-manager/cert-manager-operator-rhel9",
    "cert-manager/jetstack-cert-manager-acmesolver-rhel9",
    "cert-manager/jetstack-cert-manager-rhel9",
)
KIALI = "openshift-service-mesh/kiali-rhel9"


def _load(cve: str) -> dict:
    return json.loads((FIXTURES / f"{cve.lower()}.json").read_text("utf-8"))


# ------------------------------------------------------- real fixtures

# (family, product, stream, major_only, status, components, fixed, advisories,
#  fix_date)
IN_SCOPE = {
    # (a) fixed in a minor, still affected on the major-only streams
    "CVE-2026-40467": (
        "moderate",
        4.0,
        [
            (OCP, "openshift", "4", True, "affected",
             ("openshift/ose-rhel-coreos-8",), (), (), None),
            (OCP, "openshift", "4.22", False, "fixed",
             ("rhcos",), ("rhcos",), ("RHSA-2026:89197",), date(2026, 10, 27)),
            (OCP, "openshift", "5", True, "affected",
             ("openshift/ose-rhel-coreos-9",), (), (), None),
        ],
    ),
    # (b) two families; 5.0 is listed for both el9 and el10
    "CVE-2026-14456": (
        "important",
        7.5,
        [
            (ACM, "acm", "2", True, "affected",
             ("rhacm2/governance-policy-propagator-rhel9",), (), (), None),
            (OCP, "openshift", "4.22", False, "fixed",
             ("rhcos",), ("rhcos",), ("RHSA-2026:95346",), date(2026, 11, 6)),
            (OCP, "openshift", "5.0", False, "fixed",
             ("rhcos",), ("rhcos",), ("RHSA-2026:94537",), date(2026, 11, 9)),
            # cert-manager joined the scope in "Other Red Hat operators".
            ("Other Red Hat operators", "cert_manager", "1.20", False, "fixed",
             _CERT_MANAGER, _CERT_MANAGER,
             ("RHSA-2026:72394", "RHSA-2026:72395", "RHSA-2026:72399",
              "RHSA-2026:72470", "RHSA-2026:72475", "RHSA-2026:72476"),
             date(2026, 9, 28)),
        ],
    ),
    # (c) no_fix_planned ("Out of support scope") on 3.11
    "CVE-2023-27902": (
        "moderate",
        4.3,
        [
            (OCP, "openshift", "3.11", False, "will_not_fix", ("jenkins",), (), (), None),
            (OCP, "openshift", "4", True, "affected", ("jenkins",), (), (), None),
        ],
    ),
    # (d) under_investigation
    "CVE-2026-91782": (
        "moderate",
        5.5,
        [
            (OCP, "openshift", "4", True, "investigating",
             ("openshift/ose-rhel-coreos-8", "openshift/ose-rhel-coreos-9"),
             (), (), None),
            (OCP, "openshift", "5", True, "investigating",
             ("openshift/ose-rhel-coreos-10", "openshift/ose-rhel-coreos-9"),
             (), (), None),
        ],
    ),
    # (g) fully fixed; kiali-ossmc-rhel9 is known_not_affected and must not
    # show up as a component
    "CVE-2026-116498": (
        "moderate",
        4.3,
        [
            (MESH, "service_mesh", "3.2", False, "fixed",
             (KIALI,), (KIALI,), ("RHSA-2026:107028",), date(2026, 12, 2)),
            (MESH, "service_mesh", "3.3", False, "fixed",
             (KIALI,), (KIALI,), ("RHSA-2026:107029",), date(2026, 12, 2)),
            (MESH, "service_mesh", "3.4", False, "fixed",
             (KIALI,), (KIALI,), ("RHSA-2026:107030",), date(2026, 12, 2)),
        ],
    ),
}


@pytest.mark.parametrize("cve", IN_SCOPE)
def test_in_scope_fixture(cve):
    severity, score, streams = IN_SCOPE[cve]
    result = parse_vex(_load(cve))
    assert result.cve.cve_id == cve
    assert result.cve.severity == severity
    assert result.cve.cvss_score == score
    assert [
        (s.family, s.product, s.stream, s.major_only, s.status,
         s.components, s.fixed_components, s.advisories, s.fix_date)
        for s in result.streams
    ] == streams


@pytest.mark.parametrize(
    "cve",
    [
        "CVE-2026-139805",  # (e) in-scope products only known_not_affected
        "CVE-2023-40188",  # (f) RHEL only
    ],
)
def test_out_of_scope_fixture(cve):
    # parse_vex_or_raise, so a parse failure can't pass as "out of scope"
    assert parse_vex_or_raise(_load(cve)) is None


def test_cve_record_fields():
    cve = parse_vex(_load("CVE-2026-40467")).cve
    assert cve.title == (
        "gawk: gawk: Denial of Service due to Use After Free vulnerability "
        "in io.c"
    )
    assert cve.description.startswith("A flaw was found in gawk.")
    assert cve.cvss_vector == "CVSS:3.1/AV:L/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:L"
    assert cve.cwe == "CWE-825"
    assert cve.public_date == datetime(
        2026, 7, 13, 12, 7, 52, 6000, tzinfo=timezone.utc
    )
    assert cve.vex_modified == datetime(
        2026, 12, 2, 21, 14, 17, tzinfo=timezone.utc
    )


def test_el_variants_share_one_row_and_keep_both_cpes():
    result = parse_vex(_load("CVE-2026-14456"))
    row = next(s for s in result.streams if s.stream == "5.0")
    assert row.cpes == (
        "cpe:/a:redhat:openshift:5.0::el10",
        "cpe:/a:redhat:openshift:5.0::el9",
    )


def test_unversioned_multicluster_engine_is_kept():
    result = parse_vex(_load("CVE-2025-58187"))
    row = next(
        s for s in result.streams if s.product == "multicluster_engine"
    )
    assert (row.family, row.stream) == (ACM, "")
    assert row.cpes == ("cpe:/a:redhat:multicluster_engine",)
    assert row.components == ("multicluster-engine/discovery-rhel9",)
    assert row.status == "investigating"
    assert not row.major_only


# ------------------------------------- small documents for single rules

AFFECTED = "known_affected"
OCP_416 = "cpe:/a:redhat:openshift:4.16::el9"


def _doc(status: dict, remediations=(), cpes=None, components="abc") -> dict:
    """Products (id -> CPE, default one "P") that each have one RPM component
    per letter; status ids are "P:a" etc."""
    cpes = cpes or {"P": OCP_416}

    def product(pid, helper):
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
            "title": "t",
            "aggregate_severity": {"text": "Important"},
            "tracking": {
                "id": "CVE-2026-1",
                "current_release_date": "2026-12-01T00:00:00+00:00",
            },
        },
        "product_tree": {
            "branches": [product(p, {"cpe": c}) for p, c in cpes.items()]
            + [
                product(c, {"purl": f"pkg:rpm/redhat/{c}?arch=src"})
                for c in components
            ],
            "relationships": [
                {
                    "category": "default_component_of",
                    "full_product_name": {"name": c, "product_id": f"{p}:{c}"},
                    "product_reference": c,
                    "relates_to_product_reference": p,
                }
                for p in cpes
                for c in components
            ],
        },
        "vulnerabilities": [
            {
                "cve": "cve-2026-1",
                "title": "t",
                "product_status": status,
                "remediations": list(remediations),
                "threats": [{"category": "impact", "details": "Important"}],
            }
        ],
    }


def _no_fix(*ids):
    return {
        "category": "no_fix_planned",
        "details": "Will not fix",
        "product_ids": list(ids),
    }


def _vendor_fix(erratum, day, *ids):
    return {
        "category": "vendor_fix",
        "date": f"2026-11-{day:02d}T10:00:00+00:00",
        "url": f"https://access.redhat.com/errata/{erratum}",
        "product_ids": list(ids),
    }


@pytest.mark.parametrize(
    "status, remediations, expected",
    [
        ({"fixed": ["P:a", "P:b"]}, [], "fixed"),
        ({"fixed": ["P:a"], "known_not_affected": ["P:b"]}, [], "fixed"),
        ({"fixed": ["P:a"], AFFECTED: ["P:b"]}, [], "affected"),
        ({"fixed": ["P:a"], "under_investigation": ["P:b"]}, [],
         "investigating"),
        ({AFFECTED: ["P:a"], "under_investigation": ["P:b"]}, [],
         "investigating"),
        # will_not_fix wins over investigating and affected
        ({AFFECTED: ["P:a"], "under_investigation": ["P:b"]},
         [_no_fix("P:a")], "will_not_fix"),
        # no_fix_planned on a component that isn't unfixed doesn't count
        ({AFFECTED: ["P:a"], "known_not_affected": ["P:b"]},
         [_no_fix("P:b")], "affected"),
        # none_available is still affected, whatever its details say
        ({AFFECTED: ["P:a"]},
         [{"category": "none_available", "details": "Fix deferred",
           "product_ids": ["P:a"]}], "affected"),
    ],
)
def test_stream_status_rule(status, remediations, expected):
    (row,) = parse_vex(_doc(status, remediations)).streams
    assert row.status == expected


def test_fixed_components_exclude_unfixed_ones():
    (row,) = parse_vex(_doc({"fixed": ["P:a"], AFFECTED: ["P:b"]})).streams
    assert row.components == ("a", "b")
    assert row.fixed_components == ("a",)


def test_advisories_accept_rhba_and_rhea_and_fix_date_is_the_latest():
    doc = _doc(
        {"fixed": ["P:a", "P:b"], "known_not_affected": ["P:c"]},
        [
            _vendor_fix("RHSA-2026:20", 9, "P:a"),
            _vendor_fix("RHBA-2026:10", 12, "P:b"),
            _vendor_fix("RHEA-2026:5", 3, "P:b"),
            # Real files attach vendor_fix to known_not_affected ids too
            _vendor_fix("RHSA-2026:99", 30, "P:c"),
        ],
    )
    (row,) = parse_vex(doc).streams
    assert row.advisories == ("RHBA-2026:10", "RHEA-2026:5", "RHSA-2026:20")
    assert row.fix_date == date(2026, 11, 12)


@pytest.mark.parametrize(
    "fixed_cpe, affected_cpe",
    [
        ("acm:2.11::el9", "multicluster_engine:2.11::el9"),
        ("logging:6.2::el9", "cluster_observability_operator:6.2::el9"),
    ],
)
def test_products_sharing_a_version_stay_separate(fixed_cpe, affected_cpe):
    doc = _doc(
        {"fixed": ["F:a"], AFFECTED: ["A:a"]},
        cpes={
            "F": f"cpe:/a:redhat:{fixed_cpe}",
            "A": f"cpe:/a:redhat:{affected_cpe}",
        },
    )
    result = parse_vex(doc)
    assert len({(s.family, s.stream) for s in result.streams}) == 1
    assert {s.product: s.status for s in result.streams} == {
        fixed_cpe.split(":")[0]: "fixed",
        affected_cpe.split(":")[0]: "affected",
    }
    assert len(result.streams) == 2
    assert rollup(result.streams) == "partial"


@pytest.mark.parametrize(
    "category, status, fixed_components",
    [
        ("fixed", "fixed", ("(product)",)),
        (AFFECTED, "affected", ()),
        ("under_investigation", "investigating", ()),
    ],
)
def test_bare_product_id_counts_as_the_product(
    category, status, fixed_components
):
    (row,) = parse_vex(_doc({category: ["P"]})).streams
    assert row.status == status
    assert row.components == ("(product)",)
    assert row.fixed_components == fixed_components


def test_bare_product_id_keeps_its_remediations():
    doc = _doc({"fixed": ["P"]}, [_vendor_fix("RHSA-2026:7", 4, "P")])
    (row,) = parse_vex(doc).streams
    assert row.advisories == ("RHSA-2026:7",)
    assert row.fix_date == date(2026, 11, 4)


def test_status_id_without_a_cpe_is_logged(caplog):
    # "a" is a component on its own: there is no product to attach it to.
    with caplog.at_level(logging.WARNING):
        (row,) = parse_vex(_doc({"fixed": ["P:b"], AFFECTED: ["a"]})).streams
    assert row.components == ("b",)
    assert "no CPE for status id 'a'" in caplog.text


def test_cvss_is_the_max_with_its_own_vector():
    doc = _doc({AFFECTED: ["P:a"]})
    doc["vulnerabilities"][0]["scores"] = [
        {"cvss_v3": {"baseScore": 5, "vectorString": "low"}, "products": []},
        {"cvss_v3": {"baseScore": 8.1, "vectorString": "high"},
         "products": []},
        {"products": []},
    ]
    cve = parse_vex(doc).cve
    assert (cve.cvss_score, cve.cvss_vector) == (8.1, "high")


def test_missing_scores_give_none():
    cve = parse_vex(_doc({AFFECTED: ["P:a"]})).cve
    assert (cve.cvss_score, cve.cvss_vector) == (None, None)
    assert cve.cve_id == "CVE-2026-1"


# ------------------------------------------------------------- severity


def _severity(impacts, aggregate):
    doc = _doc({AFFECTED: ["P:a"]})
    doc["vulnerabilities"][0]["threats"] = [
        {"category": "impact", "details": i} for i in impacts
    ]
    doc["document"]["aggregate_severity"] = {"text": aggregate}
    return parse_vex(doc).cve.severity


@pytest.mark.parametrize(
    "impacts, aggregate, expected",
    [
        (["Important"], "Low", "important"),
        (["Low", "Critical", "Moderate"], "Low", "critical"),
        ([], "Moderate", "moderate"),
        (["Unspecified"], "Low", "low"),
    ],
)
def test_severity_source(impacts, aggregate, expected):
    assert _severity(impacts, aggregate) == expected


@pytest.mark.parametrize("word", ["", "High", "Medium", "Unspecified"])
def test_unrecognised_severity_is_logged_and_none(word, caplog):
    # NVD's "High"/"Medium" must not be accepted or mapped either.
    with caplog.at_level(logging.WARNING):
        assert _severity([word], word) is None
    assert "CVE-2026-1" in caplog.text


def test_every_severity_word_is_routable():
    # Contract tripwire: an unmapped word would silently stop CVE pushes.
    assert set(RED_HAT_SEVERITIES) <= set(SEVERITY_TOPICS)
    for word in RED_HAT_SEVERITIES:
        assert _severity([word.title()], "") == word


# ------------------------------------------------------------ malformed


def _broken(mutate) -> dict:
    doc = copy.deepcopy(_doc({AFFECTED: ["P:a"]}))
    mutate(doc)
    return doc


@pytest.mark.parametrize(
    "doc",
    [
        None,
        [],
        {},
        {"vulnerabilities": []},
        _broken(lambda d: d.pop("product_tree")),
        _broken(lambda d: d["vulnerabilities"][0].pop("product_status")),
        _broken(lambda d: d["vulnerabilities"][0].pop("cve")),
        _broken(lambda d: d["vulnerabilities"].append({})),
        # A status id that resolves to nothing
        _broken(
            lambda d: d["vulnerabilities"][0]["product_status"].update(
                fixed=["nope"]
            )
        ),
    ],
)
def test_malformed_documents(doc, caplog):
    with caplog.at_level(logging.WARNING):
        assert parse_vex(doc, source="2026/cve-2026-1.json") is None
    assert "2026/cve-2026-1.json" in caplog.text
    with pytest.raises(VexParseError):
        parse_vex_or_raise(doc)


# ------------------------------------------------ rollup and labels


def _stream(status="fixed", product="openshift", stream="4.16"):
    return StreamStatus(
        family="unused",
        product=product,
        stream=stream,
        major_only=stream != "" and "." not in stream,
        cpes=(),
        status=status,
        components=(),
        fixed_components=(),
        advisories=(),
        fix_date=None,
    )


@pytest.mark.parametrize(
    "statuses, expected",
    [
        ([], "none"),
        (["fixed"], "full"),
        (["fixed", "fixed"], "full"),
        (["fixed", "affected"], "partial"),
        (["fixed", "investigating"], "partial"),
        (["fixed", "will_not_fix"], "partial"),
        (["affected"], "none"),
        (["investigating"], "none"),
        (["will_not_fix", "will_not_fix"], "none"),
    ],
)
@pytest.mark.parametrize("last_stream", ["4.16", "4", ""])
def test_rollup(statuses, expected, last_stream):
    # The last stream is a minor, a major-only or an unversioned one: all
    # three count the same way.
    streams = [_stream(s) for s in statuses[:-1]]
    streams += [_stream(s, stream=last_stream) for s in statuses[-1:]]
    assert rollup(streams) == expected


@pytest.mark.parametrize(
    "cve, expected",
    [
        # (a) fixed in 4.22, but "4" and "5" are still affected
        ("CVE-2026-40467", "partial"),
        ("CVE-2026-14456", "partial"),
        ("CVE-2026-116498", "full"),
        ("CVE-2026-91782", "none"),
        ("CVE-2023-27902", "none"),
    ],
)
def test_rollup_on_fixtures(cve, expected):
    assert rollup(parse_vex(_load(cve)).streams) == expected


@pytest.mark.parametrize(
    "product, stream, expected",
    [
        ("openshift", "4.16", "4.16"),
        ("openshift", "3.11", "3.11"),
        ("openshift", "4", "4.x (other versions)"),
        ("openshift", "5", "5.x (other versions)"),
        ("multicluster_engine", "", "Multicluster Engine"),
    ],
)
def test_stream_label(product, stream, expected):
    assert stream_label(_stream(product=product, stream=stream)) == expected


def test_stream_label_on_parsed_fixtures():
    labels = [
        stream_label(s) for s in parse_vex(_load("CVE-2026-40467")).streams
    ]
    assert labels == ["4.x (other versions)", "4.22", "5.x (other versions)"]
    mce = next(
        s
        for s in parse_vex(_load("CVE-2025-58187")).streams
        if s.product == "multicluster_engine"
    )
    assert stream_label(mce) == "Multicluster Engine"


# ------------------------------------------------------- Dart contracts

_REPO_ROOT = Path(__file__).resolve().parents[2]
_DART_FIX_STATUS = _REPO_ROOT / "app" / "lib" / "models" / "cve_fix_status.dart"
_DART_CVE_RECORD = _REPO_ROOT / "app" / "lib" / "models" / "cve_record.dart"
_PHASE9_SQL = _REPO_ROOT / "app" / "lib" / "sql" / "phase9_cve_vex.sql"


class TestDartFixStatusContract:
    """Pins rollup()'s wire words against the app's CveFixStatus.

    rollup() writes cve_records.fix_status; CveFixStatus.fromWire reads it.
    app/ and scraper/ never import from each other, so this parses the Dart
    source text, the same technique as test_cve_severity.py::TestDartContract.
    If the parser breaks, fix it: deleting it retires the only check.
    """

    def _dart_source(self) -> str:
        return _DART_FIX_STATUS.read_text()

    def _dart_from_wire_words(self) -> set[str]:
        body = self._dart_source().split("static CveFixStatus? fromWire(")[1]
        body = body.split("String get wire")[0]
        return set(re.findall(r"^\s*case '([a-z_]+)':$", body, re.MULTILINE))

    def _dart_wire_getter_words(self) -> set[str]:
        body = self._dart_source().split("String get wire")[1]
        body = body.split("};")[0]
        return set(
            re.findall(r"CveFixStatus\.[a-z]+ => '([a-z_]+)',", body)
        )

    def _rollup_outputs(self) -> set[str]:
        return {
            rollup([]),
            rollup([_stream("fixed")]),
            rollup([_stream("fixed"), _stream("affected", stream="4.17")]),
        }

    def _sql_check_words(self) -> set[str]:
        match = re.search(
            r"fix_status\s+text not null check \(fix_status in \(([^)]*)\)\)",
            _PHASE9_SQL.read_text(),
        )
        assert match, f"fix_status check constraint not found in {_PHASE9_SQL}"
        return set(re.findall(r"'([a-z_]+)'", match.group(1)))

    def test_dart_source_is_parseable(self):
        assert len(self._dart_from_wire_words()) == 3, (
            "could not parse the three case lines of CveFixStatus.fromWire in "
            f"{_DART_FIX_STATUS}: fix the parser, don't delete the test"
        )
        assert len(self._dart_wire_getter_words()) == 3, (
            f"could not parse CveFixStatus.wire in {_DART_FIX_STATUS}"
        )

    def test_dart_parse_and_wire_agree(self):
        assert self._dart_from_wire_words() == self._dart_wire_getter_words()

    def test_rollup_type_matches_what_rollup_returns(self):
        assert set(typing.get_args(Rollup)) == self._rollup_outputs()

    def test_python_and_dart_agree(self):
        python = set(typing.get_args(Rollup))
        dart = self._dart_from_wire_words()
        assert python == dart, (
            "rollup() and CveFixStatus.fromWire have drifted. They are a "
            "paired contract: a word the app doesn't know renders as no fix "
            f"status at all. python={sorted(python)} dart={sorted(dart)}"
        )

    def test_sql_check_constraint_agrees(self):
        assert self._sql_check_words() == set(typing.get_args(Rollup))


class TestDartProductLabelsContract:
    """Pins kCveProductLabels (cve_record.dart) to PRODUCT_LABELS.

    cve_product_status.product holds the CPE token; the app maps it to a
    label with its own copy of this table. A missing token shows the raw
    token, and a differing label disagrees with cve_records.products, which
    the scraper fills from PRODUCT_LABELS.
    """

    def _parse_dart_labels(self) -> dict[str, str]:
        src = _DART_CVE_RECORD.read_text()
        body = src.split("const Map<String, String> kCveProductLabels = {")[1]
        body = body.split("\n};")[0]
        return dict(
            re.findall(r"^\s*'([a-z0-9_]+)': '([^']*)',$", body, re.MULTILINE)
        )

    def test_dart_source_is_parseable(self):
        parsed = self._parse_dart_labels()
        assert len(parsed) >= len(PRODUCT_LABELS) // 2, (
            f"could not parse kCveProductLabels from {_DART_CVE_RECORD}: "
            "fix the parser, don't delete the test"
        )

    def test_labels_match_product_labels(self):
        assert self._parse_dart_labels() == PRODUCT_LABELS, (
            "kCveProductLabels (app/lib/models/cve_record.dart) and "
            "PRODUCT_LABELS (scraper/sources/vex/products.py) have drifted; "
            "update both together."
        )


class TestDartWholeProductContract:
    """Pins kWholeProductComponent (cve_record.dart) to PRODUCT_COMPONENT.

    The parser writes PRODUCT_COMPONENT as the component of a whole-product
    status. The app hides it from row summaries and component search, and
    shows it as "Entire product" in the detail, by comparing against its own
    copy. If they drift, the raw marker leaks into the UI and nothing errors.
    Same source-text technique as the other Dart contract tests here.
    """

    _RE = re.compile(
        r"^const String kWholeProductComponent = '([^']*)';$", re.MULTILINE
    )

    def _dart_marker(self) -> str | None:
        found = self._RE.findall(_DART_CVE_RECORD.read_text())
        return found[0] if len(found) == 1 else None

    def test_dart_source_is_parseable(self):
        assert self._dart_marker() is not None, (
            f"could not parse exactly one kWholeProductComponent from "
            f"{_DART_CVE_RECORD}"
        )

    def test_marker_matches_parser(self):
        assert self._dart_marker() == PRODUCT_COMPONENT, (
            "kWholeProductComponent (app/lib/models/cve_record.dart) and "
            "PRODUCT_COMPONENT (scraper/sources/vex/parser.py) have drifted; "
            "update both together."
        )
