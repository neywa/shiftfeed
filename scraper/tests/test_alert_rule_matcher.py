"""Who an alert rule may see: curated articles, and its owner's own."""

import pytest

from scraper.models import Article
from scraper.sources.alert_rule_matcher import (
    article_matches_rule,
    article_visible_to_rule,
)
from scraper.sources.alert_rules import AlertRule

RULE = AlertRule(
    rule_id="fake-rule",
    user_id="fake-owner",
    name="Everything",
    categories=[],
    cvss_minimum=None,
    keywords=[],
    fcm_tokens=[],
)


@pytest.mark.parametrize(
    "submitted_by, visible",
    [
        (None, True),
        ("fake-owner", True),
        ("fake-other", False),
        # Not None, so not curated: nobody's rather than everybody's.
        ("", False),
    ],
)
def test_visibility(submitted_by, visible):
    article = Article("t", "u", "s", [], None, None, submitted_by)
    assert article_visible_to_rule(article, RULE) is visible
    # RULE has no conditions, so visibility alone decides the match.
    assert article_matches_rule(article, RULE) is visible


def test_own_private_article_still_has_to_meet_the_conditions():
    rule = AlertRule(**{**vars(RULE), "keywords": ["etcd"]})
    miss = Article("kubelet", "u", "s", [], None, None, "fake-owner")
    hit = Article("etcd", "u", "s", [], None, None, "fake-owner")
    assert not article_matches_rule(miss, rule)
    assert article_matches_rule(hit, rule)
