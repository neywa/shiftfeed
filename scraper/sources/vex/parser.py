"""Pure parser for Red Hat CSAF VEX documents (one JSON file per CVE).

Turns one document into a CVE record plus one status row per in-scope product
stream. No network and no Supabase here.

How the documents are put together (checked against real files, 2026-12-03):

  - ``product_tree.branches`` holds products (with a CPE) and components (with
    a purl). ``product_tree.relationships`` joins them into composed ids like
    ``9Base-RHOSE-4.22:rhcos-aarch64-4.22...``. Component ids contain colons
    themselves, so ids are resolved through the relationships, never split.
  - A status id can also be a bare product id with no relationship. It counts
    as a status of that product, with the component recorded as "(product)".
  - ``remediations``, ``scores`` and ``threats`` can be absent altogether.
  - ``none_available`` ("Affected", "Fix deferred") means still affected. Only
    ``no_fix_planned`` ("Will not fix", "Out of support scope") is final.
  - A ``vendor_fix`` can point at an RHBA or RHEA erratum as well as an RHSA,
    and can list ``known_not_affected`` ids. Advisories are therefore read
    only for ids in ``product_status.fixed``.
  - Fixes sit on minor streams ("4.22") while unfixed OpenShift sits on the
    major-only streams ("4", "5"). Major-only streams therefore always count
    in ``rollup``: fixed in 4.22 with "4" still affected is "partial".

Severity keeps Red Hat's own words (low/moderate/important/critical). They are
never mapped to NVD's; see "Tag conventions" in CLAUDE.md.
"""

from __future__ import annotations

import logging
import re
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, field
from datetime import date, datetime
from typing import Any, Literal
from urllib.parse import parse_qs, unquote

from scraper.sources.vex.products import (
    PRODUCT_LABELS,
    ProductStream,
    classify_cpe,
)

_logger = logging.getLogger(__name__)

StreamState = Literal["fixed", "affected", "investigating", "will_not_fix"]
Rollup = Literal["full", "partial", "none"]

# Red Hat's words only, mildest first (the order is used to pick the worst).
RED_HAT_SEVERITIES: tuple[str, ...] = (
    "low",
    "moderate",
    "important",
    "critical",
)

_ADVISORY_RE = re.compile(r"RH[SBE]A-\d{4}:\d+")
_UNFIXED_CATEGORIES = ("known_affected", "under_investigation")

# Component recorded when a status names a whole product, not a component.
PRODUCT_COMPONENT = "(product)"


class VexParseError(ValueError):
    """The document is malformed (as opposed to out of scope)."""


@dataclass(frozen=True)
class CveRecord:
    cve_id: str
    title: str
    description: str | None
    severity: str | None
    cvss_score: float | None
    cvss_vector: str | None
    cwe: str | None
    public_date: datetime | None
    vex_modified: datetime | None


@dataclass(frozen=True)
class StreamStatus:
    family: str
    product: str
    stream: str
    major_only: bool
    cpes: tuple[str, ...]
    status: StreamState
    components: tuple[str, ...]
    fixed_components: tuple[str, ...]
    advisories: tuple[str, ...]
    fix_date: date | None


@dataclass(frozen=True)
class VexResult:
    cve: CveRecord
    streams: tuple[StreamStatus, ...]


@dataclass
class _StreamAccumulator:
    """Everything seen for one stream before its status is decided."""

    major_only: bool
    cpes: set[str] = field(default_factory=set)
    fixed: set[str] = field(default_factory=set)
    unfixed: set[str] = field(default_factory=set)
    has_no_fix_planned: bool = False
    has_investigation: bool = False
    advisories: set[str] = field(default_factory=set)
    fix_dates: list[date] = field(default_factory=list)


def parse_vex(doc: Any, source: str | None = None) -> VexResult | None:
    """Parse one VEX document. Never raises.

    None means out of scope, or malformed (which is logged). A caller that has
    to count failures should use ``parse_vex_or_raise`` instead. ``source`` is
    a path or URL used only in the log line.
    """
    try:
        return parse_vex_or_raise(doc)
    except VexParseError as exc:
        _logger.warning(
            "VEX: could not parse %s (%s): %s",
            _document_cve_id(doc),
            source or "no path given",
            exc,
        )
        return None


def parse_vex_or_raise(doc: Any) -> VexResult | None:
    """Like ``parse_vex``, but a malformed document raises VexParseError, so
    None always means out of scope."""
    try:
        return _parse(doc)
    except VexParseError:
        raise
    except Exception as exc:
        raise VexParseError(f"{type(exc).__name__}: {exc}") from exc


def rollup(streams: Iterable[StreamStatus]) -> Rollup:
    """Overall fix state. Anything other than "fixed" counts as not fixed.

    Every stream counts, including major-only and unversioned ones. No streams
    gives "none": nothing is known to be fixed.
    """
    fixed = [s.status == "fixed" for s in streams]
    if not any(fixed):
        return "none"
    return "full" if all(fixed) else "partial"


def stream_label(status: StreamStatus) -> str:
    """Display text for a stream: "4.16", "4.x (other versions)", or the
    product name when the CPE has no version."""
    if status.major_only:
        return f"{status.stream}.x (other versions)"
    return status.stream or PRODUCT_LABELS[status.product]


def _parse(doc: Any) -> VexResult | None:
    if not isinstance(doc, dict):
        raise VexParseError("document is not an object")
    vulnerabilities = doc["vulnerabilities"]
    if len(vulnerabilities) != 1:
        raise VexParseError(
            f"expected 1 vulnerability, found {len(vulnerabilities)}"
        )
    vuln = vulnerabilities[0]
    streams = _stream_statuses(doc["product_tree"], vuln)
    if not streams:
        return None
    return VexResult(cve=_cve_record(doc["document"], vuln), streams=streams)


def _document_cve_id(doc: Any) -> str:
    try:
        return str(doc["document"]["tracking"]["id"])
    except (KeyError, TypeError, IndexError):
        return "unknown CVE"


# ------------------------------------------------------------ CVE record


def _cve_record(document: dict, vuln: dict) -> CveRecord:
    cve_id = vuln["cve"].upper()
    score, vector = _max_cvss(vuln)
    notes = {n.get("category"): n.get("text") for n in vuln.get("notes", [])}
    return CveRecord(
        cve_id=cve_id,
        title=vuln.get("title") or document["title"],
        description=notes.get("description") or notes.get("summary"),
        severity=_severity(cve_id, document, vuln),
        cvss_score=score,
        cvss_vector=vector,
        cwe=(vuln.get("cwe") or {}).get("id"),
        public_date=_parse_datetime(vuln.get("release_date")),
        vex_modified=_parse_datetime(
            document["tracking"].get("current_release_date")
        ),
    )


def _severity(cve_id: str, document: dict, vuln: dict) -> str | None:
    """Worst recognised impact threat, else aggregate_severity, else None."""
    impacts = [
        str(t.get("details", "")).strip().lower()
        for t in vuln.get("threats", [])
        if t.get("category") == "impact"
    ]
    aggregate = (document.get("aggregate_severity") or {}).get("text") or ""
    for words in (impacts, [aggregate.strip().lower()]):
        known = [w for w in words if w in RED_HAT_SEVERITIES]
        if known:
            return max(known, key=RED_HAT_SEVERITIES.index)
    _logger.warning(
        "VEX: %s has no recognised severity (impact=%s, aggregate=%r)",
        cve_id,
        impacts,
        aggregate,
    )
    return None


def _max_cvss(vuln: dict) -> tuple[float | None, str | None]:
    """Highest cvss_v3 base score, with the vector belonging to that score."""
    candidates = [
        (float(cvss["baseScore"]), cvss.get("vectorString"))
        for cvss in (s.get("cvss_v3") for s in vuln.get("scores", []))
        if cvss and cvss.get("baseScore") is not None
    ]
    if not candidates:
        return None, None
    score, vector = max(candidates, key=lambda c: c[0])
    return round(score, 1), vector


def _parse_datetime(value: str | None) -> datetime | None:
    return datetime.fromisoformat(value) if value else None


# -------------------------------------------------------- stream statuses


def _walk_products(branches: list[dict]) -> Iterator[dict]:
    for branch in branches:
        if "product" in branch:
            yield branch["product"]
        yield from _walk_products(branch.get("branches", []))


def _component_name(product: dict) -> str:
    """OCI repository path without registry/tag/digest, or the package name."""
    purl = product.get("product_identification_helper", {}).get("purl") or ""
    if not purl:
        return product["name"]
    path, _, query = purl.partition("?")
    if path.startswith("pkg:oci/"):
        repository = parse_qs(query).get("repository_url", [""])[0]
        _, _, repo_path = repository.partition("/")
        if repo_path:
            return repo_path.split("@", 1)[0].split(":", 1)[0]
    # pkg:rpm/redhat/helm, pkg:generic/redhat/rhcos@4.22..., bare pkg:oci/x
    return unquote(path.split("@", 1)[0].rsplit("/", 1)[-1])


def _stream_statuses(
    product_tree: dict, vuln: dict
) -> tuple[StreamStatus, ...]:
    products = {
        p["product_id"]: p for p in _walk_products(product_tree["branches"])
    }
    # composed id -> (product id, component id)
    relationships = {
        r["full_product_name"]["product_id"]: (
            r["relates_to_product_reference"],
            r["product_reference"],
        )
        for r in product_tree.get("relationships", [])
    }

    # cpe -> classification, so each CPE is classified once
    classified: dict[str, ProductStream | None] = {}

    def resolve(status_id: str) -> tuple[str, ProductStream, str] | None:
        """(cpe, stream, component name) for an in-scope id, else None."""
        product_id, component_id = relationships.get(
            status_id, (status_id, None)
        )
        product = products[product_id]
        cpe = product.get("product_identification_helper", {}).get("cpe")
        if not cpe:
            _logger.warning(
                "VEX: %s: no CPE for status id %r, skipped",
                vuln.get("cve"),
                status_id,
            )
            return None
        if cpe not in classified:
            classified[cpe] = classify_cpe(cpe)
        product_stream = classified[cpe]
        if product_stream is None:
            return None
        component = (
            PRODUCT_COMPONENT
            if component_id is None
            else _component_name(products[component_id])
        )
        return cpe, product_stream, component

    no_fix_planned: set[str] = set()
    vendor_fixes: dict[str, list[dict]] = {}
    for remediation in vuln.get("remediations", []):
        for status_id in remediation.get("product_ids", []):
            if remediation["category"] == "no_fix_planned":
                no_fix_planned.add(status_id)
            elif remediation["category"] == "vendor_fix":
                vendor_fixes.setdefault(status_id, []).append(remediation)

    product_status = vuln["product_status"]
    # (family, product, stream) -> accumulator
    accumulators: dict[tuple[str, str, str], _StreamAccumulator] = {}
    # known_not_affected is deliberately not read: it never produces a row.
    for category in ("fixed", *_UNFIXED_CATEGORIES):
        for status_id in product_status.get(category, []):
            resolved = resolve(status_id)
            if resolved is None:
                continue
            cpe, (family, product, stream, major_only), component = resolved
            acc = accumulators.setdefault(
                (family, product, stream), _StreamAccumulator(major_only)
            )
            acc.cpes.add(cpe)
            if category != "fixed":
                acc.unfixed.add(component)
                acc.has_no_fix_planned |= status_id in no_fix_planned
                acc.has_investigation |= category == "under_investigation"
                continue
            acc.fixed.add(component)
            for fix in vendor_fixes.get(status_id, []):
                acc.advisories.update(_ADVISORY_RE.findall(fix.get("url", "")))
                fixed_at = _parse_datetime(fix.get("date"))
                if fixed_at:
                    acc.fix_dates.append(fixed_at.date())

    return tuple(
        _to_stream_status(family, product, stream, acc)
        for (family, product, stream), acc in sorted(
            accumulators.items(), key=lambda item: item[0]
        )
    )


def _to_stream_status(
    family: str, product: str, stream: str, acc: _StreamAccumulator
) -> StreamStatus:
    status: StreamState
    if not acc.unfixed:
        status = "fixed"
    elif acc.has_no_fix_planned:
        status = "will_not_fix"
    elif acc.has_investigation:
        status = "investigating"
    else:
        status = "affected"
    return StreamStatus(
        family=family,
        product=product,
        stream=stream,
        major_only=acc.major_only,
        cpes=tuple(sorted(acc.cpes)),
        status=status,
        components=tuple(sorted(acc.fixed | acc.unfixed)),
        # A component with one unfixed build in this stream is not fixed.
        fixed_components=tuple(sorted(acc.fixed - acc.unfixed)),
        advisories=tuple(sorted(acc.advisories)),
        fix_date=max(acc.fix_dates, default=None),
    )
