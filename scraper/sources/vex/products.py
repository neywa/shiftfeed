"""Which Red Hat products are in scope for the CVE list, keyed by CPE.

VEX documents cover Red Hat's whole portfolio, so scope is decided per
product CPE. This table is the only place the family labels live: the label
itself is what gets stored, so the app never needs a copy of the table.

Every prefix ends with a colon on purpose. ``cpe:/a:redhat:openshift`` without
it would also match ``openshift_gitops``, ``openshift_pipelines``,
``openshift_ai`` and so on.

Red Hat writes a product's version in three ways, all seen in real files:

  cpe:/a:redhat:openshift:4.16::el9     a minor stream -> "4.16"
  cpe:/a:redhat:openshift:4             major only     -> "4"
  cpe:/a:redhat:multicluster_engine     no version     -> ""

Fixes are normally recorded on minor streams. Unfixed products are normally
recorded on the major-only or unversioned CPE, so those entries matter.

A family can hold several products whose version numbers overlap (ACM 2.11 and
multicluster engine 2.11), so a stream is only unique together with its
product: the CPE token after ``cpe:/a:redhat:``.
"""

from __future__ import annotations

from typing import NamedTuple

FAMILY_CPE_PREFIXES: dict[str, tuple[str, ...]] = {
    "OpenShift Container Platform": ("cpe:/a:redhat:openshift:",),
    "Advanced Cluster Management": (
        "cpe:/a:redhat:acm:",
        "cpe:/a:redhat:multicluster_engine:",
        "cpe:/a:redhat:multicluster_globalhub:",
    ),
    "Advanced Cluster Security": ("cpe:/a:redhat:advanced_cluster_security:",),
    "OpenShift GitOps": ("cpe:/a:redhat:openshift_gitops:",),
    "OpenShift Pipelines": ("cpe:/a:redhat:openshift_pipelines:",),
    "OpenShift Service Mesh": ("cpe:/a:redhat:service_mesh:",),
    "OpenShift Virtualization": (
        "cpe:/a:redhat:container_native_virtualization:",
    ),
    "Logging and Observability": (
        "cpe:/a:redhat:logging:",
        "cpe:/a:redhat:cluster_observability_operator:",
        "cpe:/a:redhat:openshift_distributed_tracing:",
        "cpe:/a:redhat:network_observ_optr:",
        "cpe:/a:redhat:openshift_power_monitoring:",
    ),
    "Other Red Hat operators": tuple(
        f"cpe:/a:redhat:{token}:"
        for token in (
            "openshift_data_foundation",
            "openshift_container_storage",
            "serverless",
            "openshift_serverless",
            "openshift_api_data_protection",
            "openshift_builds",
            "openshift_sandboxed_containers",
            "cert_manager",
            "external_secrets_operator",
            "openshift_compliance_operator",
            "openshift_file_integrity_operator",
            "openshift_security_profiles_operator",
            "openshift_custom_metrics_autoscaler",
            "kube_descheduler_operator",
            "openshift_update_service",
            "multiarch_tuning_operator",
            "openshift_secondary_scheduler",
            "kueue_operator",
            "run_once_duration_override_operator",
            # Every workload_availability_* token seen in the 2026-11-29
            # archive (report section q). A new one stays out until added.
            "workload_availability_nhc",
            "workload_availability_far",
            "workload_availability_nmo",
            "workload_availability_mdr",
            "workload_availability_snr",
            "workload_availability_sbr",
            "workload_availability_node_healthcheck",
            "connectivity_link",
            "quay",
        )
    ),
}

# Deliberately NOT in scope (no prefix, so classify_cpe gives None):
#   openshift_ai, openshift_devspaces   separate products with their own
#                                       release trains and huge CVE volume
#                                       (openshift_ai alone: 3,263 CVEs)
#   openshift_lightspeed, lightspeed_*  AI assistants, not cluster software
#   openshift_service_on_aws            ROSA: a managed service Red Hat
#                                       patches, nothing a user acts on
#   hummingbird                         "Red Hat Hardened Images": base images,
#                                       not an OpenShift product
# The trailing colon on every prefix is what keeps these out:
# "cpe:/a:redhat:openshift:" can never match "openshift_ai".

# Display name per product token: stored in cve_records.products and used
# where a stream has no version to show. Two tokens may share a name
# (serverless / openshift_serverless); the stored array is distinct.
PRODUCT_LABELS: dict[str, str] = {
    "openshift": "OpenShift Container Platform",
    "acm": "Advanced Cluster Management",
    "multicluster_engine": "Multicluster Engine",
    "advanced_cluster_security": "Advanced Cluster Security",
    "openshift_gitops": "OpenShift GitOps",
    "openshift_pipelines": "OpenShift Pipelines",
    "service_mesh": "OpenShift Service Mesh",
    "container_native_virtualization": "OpenShift Virtualization",
    "logging": "OpenShift Logging",
    "cluster_observability_operator": "Cluster Observability Operator",
    "openshift_distributed_tracing": "OpenShift distributed tracing",
    "network_observ_optr": "Network Observability Operator",
    "openshift_power_monitoring": "Power monitoring for OpenShift",
    "multicluster_globalhub": "Multicluster Global Hub",
    "openshift_data_foundation": "OpenShift Data Foundation",
    "openshift_container_storage": (
        "OpenShift Container Storage (legacy name of OpenShift Data "
        "Foundation)"
    ),
    "serverless": "OpenShift Serverless",
    "openshift_serverless": "OpenShift Serverless",
    "openshift_api_data_protection": "OpenShift API for Data Protection",
    "openshift_builds": "Builds for OpenShift",
    "openshift_sandboxed_containers": "OpenShift sandboxed containers",
    "cert_manager": "cert-manager Operator",
    "external_secrets_operator": "External Secrets Operator",
    "openshift_compliance_operator": "Compliance Operator",
    "openshift_file_integrity_operator": "File Integrity Operator",
    "openshift_security_profiles_operator": "Security Profiles Operator",
    "openshift_custom_metrics_autoscaler": "Custom Metrics Autoscaler",
    "kube_descheduler_operator": "Kube Descheduler Operator",
    "openshift_update_service": "OpenShift Update Service",
    "multiarch_tuning_operator": "Multiarch Tuning Operator",
    "openshift_secondary_scheduler": "Secondary Scheduler Operator",
    "kueue_operator": "Red Hat build of Kueue",
    "run_once_duration_override_operator": (
        "Run Once Duration Override Operator"
    ),
    "workload_availability_nhc": "Node Health Check Operator",
    "workload_availability_far": "Fence Agents Remediation Operator",
    "workload_availability_nmo": "Node Maintenance Operator",
    "workload_availability_mdr": "Machine Deletion Remediation Operator",
    "workload_availability_snr": "Self Node Remediation Operator",
    "workload_availability_sbr": "Storage Based Remediation Operator",
    "workload_availability_node_healthcheck": "Node Health Check Operator",
    "connectivity_link": "Red Hat Connectivity Link",
    "quay": "Red Hat Quay",
}


class ProductStream(NamedTuple):
    family: str
    product: str  # CPE token: "openshift", "acm", "multicluster_engine"
    stream: str  # "4.16", "4", or "" when the CPE has no version
    major_only: bool  # True for "4", the aggregate of a major's other versions


def classify_cpe(cpe: str) -> ProductStream | None:
    """Map a product CPE to its product and stream; None if out of scope.

    The ``::el8`` / ``::el9`` suffix is ignored, so both collapse into one
    stream.
    """
    # The appended colon lets an unversioned CPE match its prefix, while the
    # prefix's own colon still forces a match on the full product token.
    candidate = cpe + ":"
    for family, prefixes in FAMILY_CPE_PREFIXES.items():
        for prefix in prefixes:
            if candidate.startswith(prefix):
                product = prefix.split(":")[-2]
                stream = candidate[len(prefix):].split(":", 1)[0]
                # An unversioned CPE is a real product, not an aggregate.
                major_only = stream != "" and "." not in stream
                return ProductStream(family, product, stream, major_only)
    return None
