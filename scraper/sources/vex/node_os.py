"""The node-OS rule: which CVEs touch OpenShift only through RHCOS.

A CVE whose every in-scope component is the node operating system (the RHCOS
build itself, or the ``openshift/ose-rhel-coreos[-N]`` images) is a RHEL
package CVE that reaches OpenShift through the node image. It is stored, with
``cve_records.node_os_only = true``, so the app can filter it rather than
having it dropped.

Shared by the VEX store and the backfill report (section k), so the stored
flag and the measured count can never disagree.
"""

from __future__ import annotations

import re

from scraper.sources.vex.parser import VexResult

# rhcos | openshift/ose-rhel-coreos | openshift/ose-rhel-coreos-<N> | rhcos-*
NODE_OS_RE = re.compile(r"^(rhcos|openshift/ose-rhel-coreos(-\d+)?|rhcos-.*)$")


def is_node_os(component: str) -> bool:
    """RHCOS itself or an ose-rhel-coreos(-N) image."""
    return bool(NODE_OS_RE.match(component))


def node_os_only(result: VexResult) -> bool:
    """True when every in-scope component across all stream rows is node OS.

    No components at all gives False: nothing says the CVE is node-OS-only.
    A whole-product status ("(product)") is not node OS.
    """
    components = {c for s in result.streams for c in s.components}
    return bool(components) and all(is_node_os(c) for c in components)
