"""Tests for scraper/sources/vex/node_os.py."""

from datetime import datetime, timezone

import pytest

from scraper.sources.vex.node_os import is_node_os, node_os_only
from scraper.sources.vex.parser import CveRecord, StreamStatus, VexResult


@pytest.mark.parametrize(
    "name",
    ["rhcos", "openshift/ose-rhel-coreos", "openshift/ose-rhel-coreos-10",
     "rhcos-aarch64"],
)
def test_node_os_names(name):
    assert is_node_os(name)


@pytest.mark.parametrize(
    "name",
    ["openshift/ose-rhel-coreos-extensions", "jenkins", "(product)",
     "openshift/rhcos", "openshift/ose-rhel-coreos-9x", "xrhcos"],
)
def test_not_node_os_names(name):
    assert not is_node_os(name)


def _stream(product, stream, *components):
    return StreamStatus(
        family="OpenShift Container Platform", product=product, stream=stream,
        major_only="." not in stream, cpes=(), status="affected",
        components=tuple(components), fixed_components=(), advisories=(),
        fix_date=None,
    )


def _result(*streams):
    cve = CveRecord(
        cve_id="CVE-2026-1", title="t", description=None, severity="low",
        cvss_score=None, cvss_vector=None, cwe=None, public_date=None,
        vex_modified=datetime(2026, 1, 1, tzinfo=timezone.utc),
    )
    return VexResult(cve=cve, streams=tuple(streams))


def test_only_rhcos_is_node_os_only():
    assert node_os_only(_result(_stream("openshift", "4.16", "rhcos")))


def test_node_os_across_several_streams():
    assert node_os_only(_result(
        _stream("openshift", "4.16", "rhcos"),
        _stream("openshift", "4", "openshift/ose-rhel-coreos-9"),
        _stream("openshift", "5", "rhcos-x86_64", "openshift/ose-rhel-coreos"),
    ))


def test_one_other_component_anywhere_breaks_it():
    assert not node_os_only(_result(
        _stream("openshift", "4.16", "rhcos"),
        _stream("openshift", "4.17", "openshift/jenkins"),
    ))


def test_whole_product_status_is_not_node_os():
    assert not node_os_only(_result(_stream("openshift", "4", "(product)")))


def test_no_components_is_not_node_os_only():
    assert not node_os_only(_result(_stream("openshift", "4")))
    assert not node_os_only(_result())
