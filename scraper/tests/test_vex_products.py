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
OTHER = "Other Red Hat operators"

_OTHER_TOKENS = (
    "openshift_data_foundation", "openshift_container_storage", "serverless",
    "openshift_serverless", "openshift_api_data_protection",
    "openshift_builds", "openshift_sandboxed_containers", "cert_manager",
    "external_secrets_operator", "openshift_compliance_operator",
    "openshift_file_integrity_operator",
    "openshift_security_profiles_operator",
    "openshift_custom_metrics_autoscaler", "kube_descheduler_operator",
    "openshift_update_service", "multiarch_tuning_operator",
    "openshift_secondary_scheduler", "kueue_operator",
    "run_once_duration_override_operator", "workload_availability_nhc",
    "workload_availability_far", "workload_availability_nmo",
    "workload_availability_mdr", "workload_availability_snr",
    "workload_availability_sbr", "workload_availability_node_healthcheck",
    "connectivity_link", "quay",
)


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
        ("openshift_distributed_tracing", LOGGING),
        ("network_observ_optr", LOGGING),
        ("openshift_power_monitoring", LOGGING),
        ("multicluster_globalhub", ACM),
        *((token, OTHER) for token in _OTHER_TOKENS),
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
        ("cpe:/a:redhat:openshift_builds:1.1::el9", OTHER),
        ("cpe:/a:redhat:openshift_data_foundation:4.16::el9", OTHER),
        ("cpe:/a:redhat:openshift_container_storage:4", OTHER),
        ("cpe:/a:redhat:openshift_serverless:1.35::el8", OTHER),
        ("cpe:/a:redhat:openshift_distributed_tracing:3.5", LOGGING),
        ("cpe:/a:redhat:openshift_power_monitoring:0.4", LOGGING),
        ("cpe:/a:redhat:openshift_update_service:5", OTHER),
        ("cpe:/a:redhat:openshift_devspaces:3::el9", None),
        ("cpe:/a:redhat:openshift_lightspeed:1::el9", None),
        ("cpe:/a:redhat:openshift_service_on_aws", None),
        ("cpe:/a:redhat:openshift_ironic:4.16", None),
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
        # Out of scope on purpose (see the comment in products.py).
        "cpe:/a:redhat:openshift_ai:3.4::el9",
        "cpe:/a:redhat:openshift_devspaces:3::el9",
        "cpe:/a:redhat:openshift_lightspeed:1::el9",
        "cpe:/a:redhat:lightspeed_core:0.3::el9",
        "cpe:/a:redhat:openshift_service_on_aws",
        "cpe:/a:redhat:hummingbird:1",
        # Prefix collisions: a token that merely starts like an in-scope one.
        "cpe:/a:redhat:quay_enterprise:3",
        "cpe:/a:redhat:serverless_functions:1",
        "cpe:/a:redhat:workload_availability_new:1",
        "cpe:/a:redhat:ocp_tools:4.13::el8",
        "cpe:/a:redhat:acme:2",
        "cpe:/a:redhat:",
    ],
)
def test_out_of_scope(cpe):
    assert classify_cpe(cpe) is None


def test_quay_is_in_scope():
    assert classify_cpe("cpe:/a:redhat:quay:3") == (OTHER, "quay", "3", True)


def test_serverless_tokens_share_a_label():
    assert PRODUCT_LABELS["serverless"] == PRODUCT_LABELS["openshift_serverless"]


def test_container_storage_label_names_odf():
    assert "OpenShift Data Foundation" in PRODUCT_LABELS[
        "openshift_container_storage"
    ]
