"""Pure parser for Red Hat CSAF advisories (one JSON file per RHSA).

VEX tells us which RHSA fixed a stream but not the z-stream version it
shipped. This module reads that version out of the advisory itself. No network
here: the caller fetches ``advisory_url(...)`` and hands over the parsed JSON.

Where the version lives (checked against ~5,100 sampled RHSAs, 2026-12-03),
searched in this order, first source with a hit wins:

  1. the title  "OpenShift Container Platform 4.22.20 bug fix and security
                 update", "RHACS 4.8.5 security and bug fix update"
  2. the notes  older ACS / Logging advisories ("release 4.3.6")
  3. purl tags  ``tag=v4.17.3-2`` -> 4.17.3 (old ACS, GitOps 2022)

A version only counts for a stream whose "X.Y" it matches exactly, so an
advisory covering two streams can never cross-assign, and nothing is guessed.
Two products can share a stream string (ACM 2.11 and multicluster engine 2.11,
or OCP 4.16 and Virtualization 4.16). Then one stated version may be shared,
but several are ambiguous and every product in that stream gets []. Titles are
never matched against product names.

Known gaps, where the result is an empty list on purpose:

  - OpenShift Virtualization from 2026 on: "OpenShift Virtualization v4.22
    Images", with timestamp tags and no z-version anywhere in the document.
  - Service Mesh 3.x: "Kiali 2.17.17 for Red Hat OpenShift Service Mesh 3.2"
    names the Kiali version, never an OSSM 3.2.z.
  - OCP extras ("4.22 CNF vRAN extras ...", "ztp-site-generate"), which are
    not z-stream releases at all.

Tags are never read for OpenShift itself (product ``openshift``). Its image
tags are build tags (``v4.12.0-202306211815.p0...``) or an extras operator's
own version (``v4.11.8-10`` on the 4.11 low-latency extras advisory), so they
would yield a z-stream that was never released.
"""

from __future__ import annotations

import logging
import re
from dataclasses import dataclass
from datetime import datetime
from typing import Any
from urllib.parse import parse_qs

from scraper.sources.vex.parser import _walk_products
from scraper.sources.vex.products import classify_cpe

_logger = logging.getLogger(__name__)

ADVISORY_BASE_URL = (
    "https://security.access.redhat.com/data/csaf/v2/advisories"
)

_ADVISORY_ID_RE = re.compile(r"^(RH[SBE]A)-(\d{4}):(\d+)$", re.IGNORECASE)

# X.Y.Z with an optional leading "v", not part of a longer number ("1.2.3.4",
# the "1.2.3" inside "41.2.3") and not glued to a word ("el9.4.0"). A trailing
# full stop is allowed: "... - 5.9.4."
_VERSION_RE = re.compile(r"(?<![\w.])v?(\d+\.\d+\.\d+)(?!\.?\d)")

# The version at the start of an image tag: "v4.17.3-2", "4.3.6-1", "1.2.3".
_TAG_VERSION_RE = re.compile(r"^v?(\d+\.\d+\.\d+)(?:-|$)")

# Notes that describe the release. The legal disclaimer is never read.
_RELEASE_NOTE_CATEGORIES = ("summary", "general")

# Products whose image tags are not their release version (see module doc).
_NO_TAG_PRODUCTS = frozenset({"openshift"})

StreamKey = tuple[str, str, str]  # (family, product, stream)


@dataclass(frozen=True)
class AdvisoryInfo:
    advisory_id: str  # "RHSA-2025:0048"
    title: str
    release_date: datetime  # tracking.initial_release_date
    # Sorted "X.Y.Z" per in-scope stream; [] when no version could be found.
    versions: dict[StreamKey, list[str]]


def advisory_url(advisory_id: str) -> str:
    """CSAF URL for an advisory id such as ``RHSA-2025:0048``.

    The file name is the lowercased id with ":" replaced by "_", and the
    number zero-padded to at least 4 digits. Longer numbers are used as they
    are. Observed in the 2026 directory listing on 2026-12-03: 2,098 names with
    4 digits (``rhsa-2026_0001``), 7,961 with 5 digits and 1,085 with 6
    (``rhsa-2026_107028``). ``rhsa-2025_0048.json`` exists and
    ``rhsa-2025_48.json`` is a 404.

    Raises ValueError on an id that isn't ``RH[SBE]A-YYYY:N``.
    """
    match = _ADVISORY_ID_RE.match(advisory_id.strip())
    if not match:
        raise ValueError(f"not an advisory id: {advisory_id!r}")
    kind, year, number = match.groups()
    return (
        f"{ADVISORY_BASE_URL}/{year}/"
        f"{kind.lower()}-{year}_{number.zfill(4)}.json"
    )


def parse_advisory(doc: Any, source: str | None = None) -> AdvisoryInfo | None:
    """Parse one advisory. Never raises: a malformed document is logged and
    gives None. An advisory with no in-scope product gives empty ``versions``,
    so None always means malformed. ``source`` is used only in log lines."""
    try:
        return _parse(doc)
    except Exception as exc:
        _logger.warning(
            "Advisory: could not parse %s (%s): %s: %s",
            _document_id(doc),
            source or "no path given",
            type(exc).__name__,
            exc,
        )
        return None


def _document_id(doc: Any) -> str:
    try:
        return str(doc["document"]["tracking"]["id"])
    except (KeyError, TypeError, IndexError):
        return "unknown advisory"


def _parse(doc: Any) -> AdvisoryInfo:
    if not isinstance(doc, dict):
        raise ValueError("document is not an object")
    document = doc["document"]
    tracking = document["tracking"]
    advisory_id = str(tracking["id"])
    title = str(document["title"])
    release_date = datetime.fromisoformat(tracking["initial_release_date"])

    products = list(_walk_products(doc["product_tree"]["branches"]))
    streams: set[StreamKey] = set()
    for product in products:
        cpe = product.get("product_identification_helper", {}).get("cpe")
        if not cpe:
            continue
        classified = classify_cpe(cpe)
        if classified is not None:
            streams.add(classified[:3])

    notes = " ".join(
        str(note.get("text", ""))
        for note in document.get("notes", [])
        if note.get("category") in _RELEASE_NOTE_CATEGORIES
    )
    title_versions = _VERSION_RE.findall(title)
    note_versions = _VERSION_RE.findall(notes)
    tag_versions = _tag_versions(products)

    found: dict[StreamKey, list[str]] = {}
    for key in sorted(streams):
        _family, product, stream = key
        sources = [title_versions, note_versions]
        if product not in _NO_TAG_PRODUCTS:
            sources.append(tag_versions)
        found[key] = []
        for candidates in sources:
            found[key] = _for_stream(candidates, stream)
            if found[key]:
                break

    ambiguous = _ambiguous_keys(advisory_id, found)
    versions: dict[StreamKey, list[str]] = {}
    for key, matched in found.items():
        family, product, stream = key
        if key in ambiguous:
            versions[key] = []
            continue
        if not matched:
            # A major-only ("4") or unversioned stream can never match X.Y.
            log = _logger.debug if "." not in stream else _logger.warning
            log(
                "Advisory: %s has no version for %s %s %r (title %r)",
                advisory_id,
                family,
                product,
                stream,
                title,
            )
        versions[key] = matched
    return AdvisoryInfo(advisory_id, title, release_date, versions)


def _ambiguous_keys(
    advisory_id: str, found: dict[StreamKey, list[str]]
) -> set[StreamKey]:
    """Keys whose stream is shared by several products while the text holds
    several versions for it. Nothing in the text says which version belongs
    to which product, and a wrong version is worse than none."""
    by_stream: dict[str, list[StreamKey]] = {}
    for key in found:
        if "." in key[2]:  # only minor streams can have candidates
            by_stream.setdefault(key[2], []).append(key)
    ambiguous: set[StreamKey] = set()
    for stream, keys in by_stream.items():
        if len(keys) < 2:
            continue
        candidates = _for_stream([v for k in keys for v in found[k]], stream)
        if len(candidates) > 1:
            ambiguous.update(keys)
            _logger.warning(
                "Advisory: %s: %d products share stream %r (%s) and the text "
                "has several versions %s; ambiguous, left empty",
                advisory_id,
                len(keys),
                stream,
                ", ".join(f"{family} {product}" for family, product, _ in keys),
                candidates,
            )
    return ambiguous


def _tag_versions(products: list[dict]) -> list[str]:
    versions = []
    for product in products:
        purl = product.get("product_identification_helper", {}).get("purl")
        if not purl or "?" not in purl:
            continue
        for tag in parse_qs(purl.split("?", 1)[1]).get("tag", []):
            match = _TAG_VERSION_RE.match(tag)
            if match:
                versions.append(match.group(1))
    return versions


def _for_stream(candidates: list[str], stream: str) -> list[str]:
    """The candidates whose "X.Y" is exactly ``stream``, sorted numerically."""
    matching = {v for v in candidates if v.rsplit(".", 1)[0] == stream}
    return sorted(matching, key=lambda v: tuple(int(p) for p in v.split(".")))
