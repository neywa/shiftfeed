"""
Tests the personal digest push: the notification body built from the
briefing's Markdown, and what is sent and pruned per device token.
No network: the generator and FCM are fakes.
"""

import pytest

from scraper import digest_personal
from scraper.digest_personal import (
    _FALLBACK_BODY,
    _deliver_for_user,
    _notification_body,
)
from scraper.fcm import TokenSendResult
from scraper.sources.digest_prefs import UserDigestPref

BRIEFING = """🔴 ShiftFeed Daily Briefing — Wednesday, December 23 2026

**Top Stories**
- **Kubernetes v1.38 adds OCI registry-backed seccomp profiles (alpha):** Pods can now pull seccomp profiles from a registry.
- **Second story:** more text.

**Security Watch**
No critical advisories today.
"""
BRIEFING_BODY = (
    "Kubernetes v1.38 adds OCI registry-backed seccomp profiles (alpha): "
    "Pods can now pull seccomp profiles from a registry."
)


class TestNotificationBody:
    def test_briefing_gives_the_first_story(self):
        assert _notification_body(BRIEFING) == BRIEFING_BODY

    @pytest.mark.parametrize(
        "text, expected",
        [
            ("**Top Stories**\n• Round bullet", "Round bullet"),
            ("- \n- **\n- ---\n  - Real story", "Real story"),
            ("Intro line\n- The story", "The story"),
        ],
    )
    def test_first_bullet_with_text_wins(self, text, expected):
        assert _notification_body(text) == expected

    def test_no_bullets_gives_the_first_ordinary_line(self):
        text = (
            "🔴 ShiftFeed Daily Briefing\n\n---\n**Top Stories**\n"
            "**Argo CD** and **Tekton** shipped `v3`.\nNext line."
        )
        assert _notification_body(text) == "Argo CD and Tekton shipped v3."

    @pytest.mark.parametrize(
        "text",
        [
            "",
            " \n\n",
            "🔴 ShiftFeed Daily Briefing\n\n**Top Stories**\n---\n**Releases**",
        ],
    )
    def test_nothing_to_show_gives_the_fallback(self, text):
        assert _notification_body(text) == _FALLBACK_BODY

    @pytest.mark.parametrize(
        "line, expected",
        [
            ("**Unclosed bold", "**Unclosed bold"),
            ("**Closed** and **open", "Closed and **open"),
            ("An `unclosed tick", "An `unclosed tick"),
            ("`a` and `b", "a and `b"),
            ("snake_case, _this_ and *that*", "snake_case, _this_ and *that*"),
            ("**Set `replicas` now:** ok", "Set replicas now: ok"),
            ("Match `**/*.yaml` in **all** repos", "Match **/*.yaml in all repos"),
        ],
    )
    def test_only_paired_marks_are_removed(self, line, expected):
        assert _notification_body(f"- {line}") == expected


class TestLength:
    def test_exactly_120_is_unchanged(self):
        text = "a" * 60 + " " + "b" * 59
        assert _notification_body(f"- {text}") == text

    def test_marks_do_not_count(self):
        text = "a" * 60 + " " + "b" * 59
        assert _notification_body(f"- **{text}**") == text

    def test_one_over_is_cut_at_a_word(self):
        text = "a" * 60 + " " + "b" * 60
        assert _notification_body(f"- {text}") == "a" * 60 + "…"

    def test_a_word_that_just_fits_is_kept(self):
        body = _notification_body("- " + "a" * 60 + " " + "b" * 58 + " tail")
        assert body == "a" * 60 + " " + "b" * 58 + "…"
        assert len(body) == 120

    def test_one_very_long_word_is_cut_hard(self):
        body = _notification_body("- " + "x" * 200)
        assert body == "x" * 119 + "…"


class FakeFCM:
    """Records sends and prunes instead of calling Firebase."""

    def __init__(self, results: dict[str, TokenSendResult]):
        self.results = results
        self.sent: list[dict] = []
        self.pruned: list[str] = []

    def send_to_token(self, token, title, body):
        self.sent.append({"token": token, "title": title, "body": body})
        return self.results.get(token, TokenSendResult.SENT)

    def prune_stale_token(self, supabase, token):
        self.pruned.append(token)


class FakeSupabase:
    client = object()


def _deliver(monkeypatch, digest_text, results=None) -> FakeFCM:
    class FakeGenerator:
        def __init__(self, supabase):
            pass

        def generate_filtered(self, categories, target_date, owner_id):
            return digest_text

    monkeypatch.setattr(digest_personal, "DigestGenerator", FakeGenerator)
    fcm = FakeFCM(results or {})
    pref = UserDigestPref(
        user_id="fake-user",
        delivery_hour=8,
        timezone="UTC",
        categories=[],
        fcm_tokens=["fake-1", "fake-2"],
    )
    _deliver_for_user(FakeSupabase(), fcm, pref)
    return fcm


class TestDeliverForUser:
    def test_sends_the_cleaned_body_to_every_token(self, monkeypatch):
        fcm = _deliver(monkeypatch, BRIEFING)
        assert fcm.sent == [
            {"token": t, "title": "Your ShiftFeed Briefing", "body": BRIEFING_BODY}
            for t in ("fake-1", "fake-2")
        ]
        assert fcm.pruned == []

    @pytest.mark.parametrize(
        "result, pruned",
        [
            (TokenSendResult.TOKEN_GONE, ["fake-1"]),
            (TokenSendResult.FAILED, []),
        ],
    )
    def test_only_a_gone_token_is_pruned(self, monkeypatch, result, pruned):
        fcm = _deliver(monkeypatch, BRIEFING, results={"fake-1": result})
        assert len(fcm.sent) == 2
        assert fcm.pruned == pruned

    def test_no_digest_sends_nothing(self, monkeypatch):
        assert _deliver(monkeypatch, None).sent == []
