"""Tests for the shared relevance filter (used by rss.py)."""

from __future__ import annotations

import pytest

from scraper.sources.relevance import (
    RELEVANCE_KEYWORDS,
    evaluate_relevance,
)

# The keyword set rss.py's content filter matches on. Pinned as a literal so
# narrowing it (which silently drops articles from broad feeds) fails here.
_PINNED_KEYWORDS = (
    "openshift",
    "ocp",
    "kubernetes",
    "container",
    "podman",
    "quay",
    "istio",
    "servicemesh",
    "envoy",
    "kiali",
)


def test_keyword_set_pinned() -> None:
    assert set(RELEVANCE_KEYWORDS) == set(_PINNED_KEYWORDS)


# ---------------------------------------------------------------------------
# The shared core itself.
# ---------------------------------------------------------------------------


def test_evaluate_relevance_passes_and_reports_matches() -> None:
    result = evaluate_relevance("OpenShift 4.16 ships a new Istio version")
    assert result.passed
    assert result.matched == ["openshift", "istio"]


def test_evaluate_relevance_drops_offtopic() -> None:
    result = evaluate_relevance("Hello world: my first blog post")
    assert not result.passed
    assert result.matched == []


def test_evaluate_relevance_is_case_insensitive() -> None:
    assert evaluate_relevance("KUBERNETES v1.31").passed


def test_evaluate_relevance_handles_empty_text() -> None:
    for text in ("", None):
        result = evaluate_relevance(text)  # type: ignore[arg-type]
        assert not result.passed
        assert result.matched == []


def test_matched_order_follows_keyword_set() -> None:
    """Callers promoting matches to tags get a stable, deterministic order."""
    result = evaluate_relevance("kiali envoy istio openshift")
    assert result.matched == ["openshift", "istio", "envoy", "kiali"]
