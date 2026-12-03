"""Tests for scraper/sources/vex/products.py."""

import pytest

from scraper.sources.vex.products import (
    FAMILY_CPE_PREFIXES,
    PRODUCT_LABELS,
    classify_cpe,
)

OCP = "OpenShift Container Platform"
ACM = "Advanced Cluster Management"
LOGGING = "Logging and Observability"


@pytest.mark.parametrize(
    "version_suffix, stream, major_only",
    [
        (":4.16::el9", "4.16", False),
        (":3.11", "3.11", False),  # has a minor, so not major-only
        (":4", "4", True),
        ("", "", False),  # unversioned is a real product, not an aggregate
    ],
)
@pytest.mark.parametrize(
    "product, family",
    [
        ("openshift", OCP),
        ("acm", ACM),
        ("multicluster_engine", ACM),
        ("advanced_cluster_security", "Advanced Cluster Security"),
        ("openshift_gitops", "OpenShift GitOps"),
        ("openshift_pipelines", "OpenShift Pipelines"),
        ("service_mesh", "OpenShift Service Mesh"),
        ("container_native_virtualization", "OpenShift Virtualization"),
        ("logging", LOGGING),
        ("cluster_observability_operator", LOGGING),
    ],
)
def test_in_scope(product, family, version_suffix, stream, major_only):
    cpe = f"cpe:/a:redhat:{product}{version_suffix}"
    assert classify_cpe(cpe) == (family, product, stream, major_only)


def test_el_variants_collapse_into_one_stream():
    results = {
        classify_cpe(f"cpe:/a:redhat:openshift:4.21::{el}")
        for el in ("el8", "el9", "el10")
    }
    assert results == {(OCP, "openshift", "4.21", False)}


@pytest.mark.parametrize(
    "cpe, family",
    [
        ("cpe:/a:redhat:openshift_gitops:1", "OpenShift GitOps"),
        ("cpe:/a:redhat:openshift_pipelines:1", "OpenShift Pipelines"),
        ("cpe:/a:redhat:openshift_ai:3.4::el9", None),
        ("cpe:/a:redhat:openshift_ai", None),
        ("cpe:/a:redhat:openshift_builds:1.1::el9", None),
    ],
)
def test_openshift_prefix_does_not_swallow_its_neighbours(cpe, family):
    # THE TRAP: a prefix of "cpe:/a:redhat:openshift" without the colon would
    # file all of these under OpenShift Container Platform.
    result = classify_cpe(cpe)
    assert (result.family if result else None) == family


def test_every_prefix_ends_with_a_colon():
    for prefixes in FAMILY_CPE_PREFIXES.values():
        assert all(prefix.endswith(":") for prefix in prefixes)


def test_every_product_has_a_label():
    # stream_label needs one for any product that turns up unversioned.
    tokens = {
        prefix.removeprefix("cpe:/a:redhat:").rstrip(":")
        for prefixes in FAMILY_CPE_PREFIXES.values()
        for prefix in prefixes
    }
    assert set(PRODUCT_LABELS) == tokens


@pytest.mark.parametrize(
    "cpe",
    [
        "",
        "junk",
        "cpe:/o:redhat:enterprise_linux:9",
        "cpe:/a:redhat:enterprise_linux:9::appstream",
        "cpe:/a:redhat:quay:3",
        "cpe:/a:redhat:ocp_tools:4.13::el8",
        "cpe:/a:redhat:acme:2",
        "cpe:/a:redhat:",
    ],
)
def test_out_of_scope(cpe):
    assert classify_cpe(cpe) is None
