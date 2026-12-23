"""
Generates and delivers personalised AI briefings for Pro users who have
scheduled digest delivery configured.

Runs as a sub-stage of the main scraper after the standard digest stage.
Each user gets a digest filtered to their chosen categories, generated
via Claude Haiku, and delivered to their device tokens via FCM.

Personal digests are NOT stored in the shared ``digests`` table — they
are ephemeral push-only. The on-demand DigestScreen in the app still
reads from ``digests`` (the shared daily digest).
"""

import re
from datetime import date

from scraper.digest import DigestGenerator
from scraper.fcm import FCMSender, TokenSendResult
from scraper.sources.digest_prefs import UserDigestPref, fetch_due_prefs
from scraper.supabase_client import SupabaseClient

_BODY_LIMIT = 120
_FALLBACK_BODY = "Your briefing is ready. Tap to read."

_BULLETS = ("- ", "• ")
_TITLE_MARK = "🔴"
_CODE_RE = re.compile(r"`([^`]+)`")
_BOLD_RE = re.compile(r"\*\*((?:(?!\*\*).)+)\*\*")
_RULE_RE = re.compile(r"-{3,}")


def _unwrap_code(line: str) -> str:
    """Drops paired backticks. Asterisks inside the code become NULs, so
    they can't pair up as bold marks; `_strip_marks` puts them back."""
    return _CODE_RE.sub(lambda m: m.group(1).replace("*", "\0"), line)


def _strip_marks(line: str) -> str:
    """Removes paired ``**`` and backticks. Unclosed marks, underscores and
    single asterisks stay as written."""
    return _BOLD_RE.sub(r"\1", _unwrap_code(line)).replace("\0", "*").strip()


def _is_heading(line: str) -> bool:
    """A whole line in one bold part, so "**A** and **B**" is not one."""
    return _BOLD_RE.fullmatch(_unwrap_code(line)) is not None


def _has_text(text: str) -> bool:
    return any(c.isalnum() for c in text)


def _truncate(text: str, limit: int = _BODY_LIMIT) -> str:
    """Cuts at a word and ends with "…", all within ``limit``. A single
    word longer than that is cut hard."""
    if len(text) <= limit:
        return text
    # One character past the room for text: a space right there means the
    # last word fits whole.
    cut = text.rfind(" ", 0, limit)
    return text[: cut if cut > 0 else limit - 1].rstrip() + "…"


def _notification_body(digest_text: str) -> str:
    """The start of the briefing's first story as plain text: the first
    bullet, else the first line that is ordinary text."""
    lines = [line.strip() for line in digest_text.splitlines()]

    for line in lines:
        if line.startswith(_BULLETS):
            text = _strip_marks(line[2:])
            if _has_text(text):
                return _truncate(text)

    for line in lines:
        if (
            line.startswith(_TITLE_MARK)
            or _is_heading(line)
            or _RULE_RE.fullmatch(line)
        ):
            continue
        text = _strip_marks(line)
        if _has_text(text):
            return _truncate(text)

    return _FALLBACK_BODY


def run_personal_digests(supabase: SupabaseClient, fcm: FCMSender) -> None:
    """Entry point — call once from main.py after the standard digest stage.

    Failures per user are caught and logged so a single misconfigured
    timezone or stale token can't crash the rest of the run (CLAUDE.md
    invariant)."""
    try:
        due = fetch_due_prefs(supabase.client)
    except Exception as e:
        print(f"[PersonalDigest] failed to fetch prefs: {type(e).__name__}")
        return

    if not due:
        return

    print(f"[PersonalDigest] {len(due)} user(s) due for delivery")
    for pref in due:
        try:
            _deliver_for_user(supabase, fcm, pref)
        except Exception as e:
            # No user id, and no error text that could quote one: the logs
            # are public.
            print(f"[PersonalDigest] Failed for a user: {type(e).__name__}")


def _deliver_for_user(
    supabase: SupabaseClient,
    fcm: FCMSender,
    pref: UserDigestPref,
) -> None:
    """Generates and sends a personalised digest for one user."""
    generator = DigestGenerator(supabase)
    digest_text = generator.generate_filtered(
        categories=pref.categories or None,  # None ⇒ all
        target_date=date.today(),
        # Scope custom-feed visibility to this recipient: their own feeds
        # are eligible, no one else's leaks into their briefing.
        owner_id=pref.user_id,
    )

    if not digest_text:
        print("[PersonalDigest] No content for a user, skipping")
        return

    title = "Your ShiftFeed Briefing"
    body = _notification_body(digest_text)

    for token in pref.fcm_tokens:
        result = fcm.send_to_token(token=token, title=title, body=body)
        if result is TokenSendResult.TOKEN_GONE:
            fcm.prune_stale_token(supabase.client, token)
