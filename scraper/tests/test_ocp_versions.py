"""
Tests for OCP stable-channel discovery across majors (4.14+ and 5.x+).

The failure mode these exist for is SILENT: a `stable-4\\.` regex skips
`stable-5.0.yaml` without erroring, so the Versions screen simply never shows
5.0. And the active-channel rule is mirrored in Dart
(app/lib/models/ocp_version.dart) — app/ and scraper/ never import from each
other, so TestDartContract parses the Dart source to keep the two in step.
"""

import re
from pathlib import Path
from types import SimpleNamespace

import pytest

from scraper.sources import ocp_versions
from scraper.sources.ocp_versions import (
    ACTIVE_4_MINOR_MINIMUM,
    ACTIVE_MAJOR_MINIMUM,
    OCP_RELEASE_RE,
    _select_stable_channels,
    fetch_ocp_version_updates,
    is_active_channel,
)

# The Dart half of the paired contract.
_DART_OCP_VERSION = (
    Path(__file__).resolve().parents[2]
    / "app"
    / "lib"
    / "models"
    / "ocp_version.dart"
)


# ---------------------------------------------------------------------------
# Dart contract
# ---------------------------------------------------------------------------


class TestDartContract:
    """Pins ACTIVE_MAJOR_MINIMUM / ACTIVE_4_MINOR_MINIMUM against the Dart
    kOcpActiveMajorMinimum / kOcpActive4MinorMinimum constants.

    Same trick as test_cve_severity.py::TestDartContract: if one side is
    bumped alone, Versions screen and scraper disagree on which channels exist.
    """

    def _parse_dart_constants(self) -> dict[str, int]:
        src = _DART_OCP_VERSION.read_text()
        return {
            name: int(value)
            for name, value in re.findall(
                r"^const int (kOcp\w+) = (\d+);$", src, flags=re.MULTILINE
            )
        }

    def test_dart_source_is_parseable(self):
        # If this fails the parser is stale, not the rule — fix the parser
        # rather than deleting the test, or the contract stops being checked.
        parsed = self._parse_dart_constants()
        assert "kOcpActiveMajorMinimum" in parsed, parsed
        assert "kOcpActive4MinorMinimum" in parsed, parsed

    def test_retired_single_minimum_is_gone(self):
        # kOcpActiveMinorMinimum assumed major 4; a leftover would let a call
        # site keep filtering 5.0 out (minor 0 < 14).
        assert "kOcpActiveMinorMinimum" not in _DART_OCP_VERSION.read_text()

    def test_python_and_dart_agree(self):
        parsed = self._parse_dart_constants()
        assert parsed["kOcpActiveMajorMinimum"] == ACTIVE_MAJOR_MINIMUM
        assert parsed["kOcpActive4MinorMinimum"] == ACTIVE_4_MINOR_MINIMUM


# ---------------------------------------------------------------------------
# Channel filter + sort
# ---------------------------------------------------------------------------


class TestIsActiveChannel:
    @pytest.mark.parametrize(
        "major, minor, active",
        [
            (4, 13, False),
            (4, 14, True),
            (4, 22, True),
            (5, 0, True),
            (10, 1, True),
            (3, 11, False),
        ],
    )
    def test_rule(self, major, minor, active):
        assert is_active_channel(major, minor) is active


class TestSelectStableChannels:
    @pytest.mark.parametrize(
        "name, kept",
        [
            ("stable-4.13.yaml", False),
            ("stable-4.14.yaml", True),
            ("stable-5.0.yaml", True),
            ("stable-10.1.yaml", True),
            ("stable-3.11.yaml", False),
            ("fast-4.20.yaml", False),
            ("candidate-5.0.yaml", False),
            ("eus-4.20.yaml", False),
            ("stable-4.x.yaml", False),
            ("stable-5.0.yml", False),
        ],
    )
    def test_filter(self, name, kept):
        assert (_select_stable_channels([name]) == [name]) is kept

    def test_sorted_by_major_then_minor(self):
        # Shuffled on purpose: lexical order would put 10.0 before 4.20, and a
        # minor-only key would put 5.0 before 4.20.
        names = [
            "stable-5.1.yaml",
            "stable-10.0.yaml",
            "stable-4.22.yaml",
            "stable-5.0.yaml",
            "stable-4.20.yaml",
        ]
        assert _select_stable_channels(names) == [
            "stable-4.20.yaml",
            "stable-4.22.yaml",
            "stable-5.0.yaml",
            "stable-5.1.yaml",
            "stable-10.0.yaml",
        ]


class TestReleaseRegex:
    @pytest.mark.parametrize("version", ["4.20.5", "5.0.1", "10.0.0"])
    def test_accepts(self, version):
        assert OCP_RELEASE_RE.match(version)

    @pytest.mark.parametrize("version", ["4.20", "5.0.1-rc.1", "v5.0.1", ""])
    def test_rejects(self, version):
        assert not OCP_RELEASE_RE.match(version)


# ---------------------------------------------------------------------------
# fetch_ocp_version_updates end to end (no network)
# ---------------------------------------------------------------------------


class _FakeQuery:
    def __init__(self, rows: list[dict], upserts: list[dict]) -> None:
        self._rows = rows
        self._upserts = upserts
        self._action: str | None = None

    def select(self, *_args, **_kwargs) -> "_FakeQuery":
        self._action = "select"
        return self

    def upsert(self, row: dict, on_conflict: str | None = None) -> "_FakeQuery":
        assert on_conflict == "minor_version"
        self._action = "upsert"
        self._upserts.append(row)
        return self

    def execute(self) -> SimpleNamespace:
        if self._action == "select":
            return SimpleNamespace(data=list(self._rows))
        return SimpleNamespace(data=[])


class _FakeInner:
    def __init__(self, rows: list[dict], upserts: list[dict]) -> None:
        self._rows = rows
        self.upserts = upserts

    def table(self, name: str) -> _FakeQuery:
        assert name == "ocp_versions"
        return _FakeQuery(self._rows, self.upserts)


class FakeSupabase:
    """Stands in for SupabaseClient, recording every upsert."""

    def __init__(self, known: dict[str, str] | None = None) -> None:
        rows = [
            {"minor_version": k, "latest_stable": v}
            for k, v in (known or {}).items()
        ]
        self.upserts: list[dict] = []
        self.client = _FakeInner(rows, self.upserts)

    @property
    def written(self) -> dict[str, str]:
        return {r["minor_version"]: r["latest_stable"] for r in self.upserts}


@pytest.fixture
def stub_channels(monkeypatch):
    """Pins the channel listing and per-file versions; returns the list of
    filenames whose contents were fetched."""
    fetched: list[str] = []

    def _install(channels: dict[str, list[str]]):
        monkeypatch.setattr(
            ocp_versions,
            "_list_stable_channels",
            lambda: _select_stable_channels(list(channels)),
        )

        def _fetch(filename: str) -> list[str]:
            fetched.append(filename)
            return channels[filename]

        monkeypatch.setattr(ocp_versions, "_fetch_channel_versions", _fetch)
        monkeypatch.setattr(ocp_versions.time, "sleep", lambda _s: None)
        return fetched

    return _install


def test_new_5_0_channel_emits_new_channel_article(stub_channels):
    fetched = stub_channels(
        {
            "stable-4.13.yaml": ["4.13.50"],
            "stable-4.22.yaml": ["4.21.9", "4.22.3"],
            "stable-5.0.yaml": ["4.22.3", "5.0.1"],
        }
    )
    client = FakeSupabase({"4.22": "4.22.3"})

    articles = fetch_ocp_version_updates(client)

    assert "stable-4.13.yaml" not in fetched
    assert len(articles) == 1
    article = articles[0]
    assert article.title == (
        "OpenShift 5.0 stable channel now available — latest: 5.0.1"
    )
    assert article.url == (
        "https://github.com/openshift/cincinnati-graph-data/blob/master/"
        "channels/stable-5.0.yaml"
    )
    assert article.source == "OCP Versions"
    assert article.tags == ["release", "openshift", "ocp-5.0", "stable-channel"]
    assert client.written == {"5.0": "5.0.1"}


def test_5_0_promotion_emits_update_article(stub_channels):
    stub_channels({"stable-5.0.yaml": ["5.0.1", "5.0.2"]})
    client = FakeSupabase({"5.0": "5.0.1"})

    articles = fetch_ocp_version_updates(client)

    assert len(articles) == 1
    assert articles[0].title == "OpenShift 5.0.2 is now stable"
    assert articles[0].url == (
        "https://github.com/openshift/cincinnati-graph-data/blob/master/"
        "channels/stable-5.0.yaml#5.0.2"
    )
    assert articles[0].tags == [
        "release",
        "openshift",
        "ocp-5.0",
        "stable-channel",
        "update",
    ]
    assert client.written == {"5.0": "5.0.2"}


def test_seed_only_writes_state_but_emits_nothing(stub_channels):
    stub_channels(
        {
            "stable-4.22.yaml": ["4.22.3"],
            "stable-5.0.yaml": ["5.0.1"],
        }
    )
    client = FakeSupabase()

    assert fetch_ocp_version_updates(client, seed_only=True) == []
    assert client.written == {"4.22": "4.22.3", "5.0": "5.0.1"}


# ---------------------------------------------------------------------------
# Promotion URLs
#
# articles.url is the global unique key, and Article.to_dict() doesn't send
# `notified`. If a promotion reuses the bare channel-file URL, it upserts onto
# the previous promotion's row, which keeps notified=true, and main.py's
# `releases` filter (`"release" in a.tags and not cache.is_notified(a.url)`)
# never fires again for that channel. That is how production behaved until
# 2026-11-30. These tests are the tripwire: they fail if promotions stop
# getting a per-version URL, or if the new-channel URL drifts off the bare
# form the existing rows use.
# ---------------------------------------------------------------------------

_CHANNEL_420 = (
    "https://github.com/openshift/cincinnati-graph-data/blob/master/"
    "channels/stable-4.20.yaml"
)


def _promote(stub_channels, known: str, versions: list[str]):
    stub_channels({"stable-4.20.yaml": versions})
    articles = fetch_ocp_version_updates(FakeSupabase({"4.20": known}))
    assert len(articles) == 1
    return articles[0]


def test_successive_promotions_get_distinct_urls(stub_channels):
    first = _promote(stub_channels, "4.20.46", ["4.20.46", "4.20.47"])
    second = _promote(
        stub_channels, "4.20.47", ["4.20.46", "4.20.47", "4.20.48"]
    )

    assert first.url != second.url
    assert first.url == f"{_CHANNEL_420}#4.20.47"
    assert second.url == f"{_CHANNEL_420}#4.20.48"


def test_new_channel_url_has_no_fragment(stub_channels):
    # Backward compatibility: existing new-channel rows use the bare URL.
    # Adding a fragment here would duplicate every one of them.
    stub_channels({"stable-5.0.yaml": ["5.0.1"]})
    articles = fetch_ocp_version_updates(FakeSupabase({}))

    assert len(articles) == 1
    assert "#" not in articles[0].url
    assert articles[0].url == (
        "https://github.com/openshift/cincinnati-graph-data/blob/master/"
        "channels/stable-5.0.yaml"
    )


def test_promotion_is_still_push_eligible(stub_channels):
    article = _promote(stub_channels, "4.20.46", ["4.20.47"])
    assert "release" in article.tags


def test_promotion_url_still_opens_the_channel_file(stub_channels):
    # The article reader opens the URL; GitHub ignores the fragment.
    article = _promote(stub_channels, "4.20.46", ["4.20.47"])
    assert article.url.startswith(
        "https://github.com/openshift/cincinnati-graph-data/blob/master/"
        "channels/stable-"
    )
    assert article.url.split("#", 1)[0] == _CHANNEL_420
