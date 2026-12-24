"""The app's Sources list names exactly the curated sources.

The phone's Settings screen lists them from `kCuratedSources` in
app/lib/utils/curated_sources.dart. app/ and scraper/ never import from each
other, so this parses the Dart source, the same technique as
test_source_icons.py. If the parser breaks, fix it; don't delete it.
"""

from __future__ import annotations

import re
from collections import Counter
from pathlib import Path

from scraper.tests.test_source_icons import _curated_sources

_SOURCES_DART = (
    Path(__file__).resolve().parents[2]
    / "app" / "lib" / "utils" / "curated_sources.dart"
)


def _dart_names() -> list[str]:
    src = _SOURCES_DART.read_text()
    block = re.search(
        r"const kCuratedSources = <CuratedSource>\[(.*?)\n\];", src, re.DOTALL
    )
    assert block is not None, (
        f"`const kCuratedSources = <CuratedSource>[ ... ];` not found in "
        f"{_SOURCES_DART}; fix this parser, don't delete it"
    )
    # Every line must be one entry, so none can be skipped unnoticed.
    names = []
    for line in block.group(1).strip().splitlines():
        entry = re.fullmatch(r"\s*CuratedSource\('([^']+)'(?:, .+)?\),", line)
        assert entry is not None, (
            f"can't read this line of kCuratedSources: {line.strip()!r}. "
            "Keep one CuratedSource('name', ...) per line."
        )
        names.append(entry.group(1))
    return names


def test_the_list_is_exactly_the_curated_sources():
    names = set(_dart_names())
    curated = _curated_sources()
    missing = sorted(curated - names)
    extra = sorted(names - curated)
    assert not missing and not extra, (
        f"kCuratedSources in {_SOURCES_DART.name} differs from the scraper's "
        f"sources. Missing there: {missing}. Extra there: {extra}."
    )


def test_no_source_is_listed_twice():
    twice = sorted(n for n, c in Counter(_dart_names()).items() if c > 1)
    assert not twice, f"listed twice in kCuratedSources: {twice}"
