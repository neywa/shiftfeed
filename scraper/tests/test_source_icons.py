"""Every curated source has an icon entry in the app.

The app maps a source name to its icon in app/lib/utils/favicons.dart
(`_faviconMap`). A source with no entry gets a neutral RSS icon, so a new
curated feed added here without an entry there would quietly show the
generic icon. app/ and scraper/ never import from each other, so this
parses the Dart source, the same technique as TestDartContract in
test_cve_severity.py. If the parser breaks, fix it; don't delete it.
"""

from __future__ import annotations

import re
from pathlib import Path

from scraper.sources import ocp_versions, operator_lifecycles
from scraper.sources.github_releases import GITHUB_REPOS
from scraper.sources.rss import RSS_SOURCES
from scraper.sources.vex import announce

_FAVICONS_DART = (
    Path(__file__).resolve().parents[2] / "app" / "lib" / "utils" / "favicons.dart"
)


def _dart_entries() -> dict[str, str]:
    src = _FAVICONS_DART.read_text()
    block = re.search(r"const _faviconMap = \{(.*?)\n\};", src, re.DOTALL)
    assert block is not None, (
        f"`const _faviconMap = {{ ... }};` not found in {_FAVICONS_DART}; "
        "fix this parser, don't delete it"
    )
    entries = dict(re.findall(r"'([^']+)'\s*:\s*'([^']+)'", block.group(1)))
    assert entries, (
        f"no entries parsed from _faviconMap in {_FAVICONS_DART}; "
        "fix this parser, don't delete it"
    )
    return entries


def _ocp_versions_sources() -> set[str]:
    # ocp_versions.py writes its source as a literal in each Article(...).
    src = Path(ocp_versions.__file__).read_text()
    names = set(re.findall(r'\bsource="([^"]+)"', src))
    assert names, "no source=\"...\" literal found in ocp_versions.py"
    return names


def _curated_sources() -> set[str]:
    return (
        {s["source"] for s in RSS_SOURCES}
        | {r["source"] for r in GITHUB_REPOS}
        | _ocp_versions_sources()
        | {operator_lifecycles._SOURCE, announce.SOURCE}
    )


def test_parser_finds_the_map():
    entries = _dart_entries()
    assert "Red Hat Blog" in entries
    assert all(v.startswith("assets/favicons/") for v in entries.values())


def test_includes_the_non_feed_sources():
    names = _curated_sources()
    assert {"OCP Versions", "Red Hat Operator Life Cycles"} <= names


def test_every_curated_source_has_an_icon_entry():
    missing = sorted(_curated_sources() - set(_dart_entries()))
    assert not missing, (
        f"sources with no entry in {_FAVICONS_DART.name}: {missing}. "
        "Add an icon file under app/assets/favicons/ and a _faviconMap entry."
    )


def test_every_mapped_file_exists():
    app = _FAVICONS_DART.parents[2]
    for source, path in _dart_entries().items():
        assert (app / path).is_file(), f"{source}: {path} not on disk"
