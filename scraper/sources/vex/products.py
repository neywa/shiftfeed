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
    ),
}

# Display name per product token, used where a stream has no version to show.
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
