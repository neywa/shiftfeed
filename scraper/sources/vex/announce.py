"""Turns newly eligible VEX CVEs into Articles (phase11 ``announced_at``).

The VEX sync keeps ``cve_records`` current but emits nothing. This module
picks the records that have not been announced yet and builds one
:class:`~scraper.models.Article` per CVE. ``main()`` then sends those
articles through the same upsert, notified ledger, severity routing, alert
rules and digest as every other article. Nothing here sends a push.

The rules:

* **Selection** — ``announced_at IS NULL``, ``node_os_only = false``,
  ``public_date >= now - 14 days``. Oldest ``public_date`` first, so a backlog
  drains before it ages out of the window. At most :data:`ANNOUNCE_CAP` per
  run, and the cap is logged. A null ``public_date`` is never announced (and
  counted in the log): there is no date to judge "new" by.
* **RHCOS-only CVEs are never announced.** The selection excludes them, and
  :func:`article_from_record` refuses one even if called directly.
* **Article shape** — the url is Red Hat's CVE page, the same url
  ``security.py`` (Hydra) produces, so ``articles.url`` dedupes the two.
  The severity word stays raw in Red Hat's vocabulary
  (``low/moderate/important/critical``). It is never mapped to NVD's words:
  see CLAUDE.md "Tag conventions", which is about the 93% trap. There is
  exactly one ``cvss:`` tag when there is a score, and none otherwise.
* **The ledger** — :func:`mark_announced` is called by ``main()`` only for
  CVEs whose article upsert succeeded, and never in a dry run. If marking
  fails, the next run re-selects the CVE and re-upserts the same url. That is
  harmless: ``articles.notified`` already stops a second push.

Nothing here raises to the caller. Errors are logged, and the function
returns ``[]`` or does nothing.
"""

from __future__ import annotations

import logging
from datetime import datetime, timedelta

from scraper.models import Article
from scraper.sources.cve_severity import SEVERITY_TOPICS
from scraper.sources.cve_tagger import enrich_with_cve_tags

_logger = logging.getLogger(__name__)

ANNOUNCE_CAP = 100
WINDOW_DAYS = 14
CVE_URL = "https://access.redhat.com/security/cve/{}"
SOURCE = "Red Hat Security"
BASE_TAGS = ("security", "advisory", "cve", "vex")

# Red Hat's vocabulary only — what cve_records.severity's check constraint
# allows. Anything else is dropped and logged, never mapped.
RED_HAT_SEVERITIES = ("low", "moderate", "important", "critical")

_COLUMNS = (
    "cve_id,title,description,severity,cvss_score,public_date,node_os_only"
)
_MARK_CHUNK = 100


def select_announcements(
    client,
    now: datetime,
    window_days: int = WINDOW_DAYS,
    stats: dict | None = None,
) -> list[dict]:
    """The ``cve_records`` rows due for announcement, oldest first.

    ``client`` is the raw supabase client. If ``stats`` is given, it is
    filled with ``capped`` (bool) and ``no_public_date`` (int).
    """
    if stats is not None:
        stats.update(capped=False, no_public_date=0)
    try:
        since = (now - timedelta(days=window_days)).isoformat()
        rows = (
            client.table("cve_records")
            .select(_COLUMNS)
            .is_("announced_at", "null")
            .eq("node_os_only", False)
            .gte("public_date", since)
            .order("public_date")
            .limit(ANNOUNCE_CAP + 1)
            .execute()
            .data
            or []
        )
        # Defensive: the query already excludes these.
        rows = [
            r for r in rows
            if not r.get("node_os_only") and r.get("public_date")
        ]
        capped = len(rows) > ANNOUNCE_CAP
        rows = rows[:ANNOUNCE_CAP]
        if capped:
            print(
                f"VEX announce: capped at {ANNOUNCE_CAP} this run; "
                "the rest are announced next run"
            )
        if stats is not None:
            stats["capped"] = capped
    except Exception as e:
        _logger.exception("VEX announce: selection failed")
        print(f"VEX announce: selection failed: {e}")
        return []

    no_date = _count_no_public_date(client)
    if no_date:
        print(
            f"VEX announce: {no_date} unannounced record(s) with no "
            "public_date are never announced"
        )
    if stats is not None:
        stats["no_public_date"] = no_date
    return rows


def _count_no_public_date(client) -> int:
    try:
        result = (
            client.table("cve_records")
            .select("cve_id", count="exact")
            .is_("announced_at", "null")
            .eq("node_os_only", False)
            .is_("public_date", "null")
            .limit(1)
            .execute()
        )
        return int(result.count or 0)
    except Exception as e:
        print(f"VEX announce: could not count null public_date rows: {e}")
        return 0


def _parse_ts(raw) -> datetime:
    if isinstance(raw, datetime):
        return raw
    return datetime.fromisoformat(str(raw).replace("Z", "+00:00"))


def article_from_record(row: dict) -> Article:
    """One Article for one ``cve_records`` row.

    Raises ``ValueError`` for a row that must never be announced (RHCOS-only,
    no CVE id, no public_date) or that breaks the tag invariants. Use
    :func:`articles_from_records` to build a batch without raising.
    """
    if row.get("node_os_only"):
        raise ValueError(
            f"{row.get('cve_id')}: node_os_only CVEs are never announced"
        )
    cve_id = str(row.get("cve_id") or "").upper()
    if not cve_id:
        raise ValueError("record has no cve_id")
    if not row.get("public_date"):
        raise ValueError(f"{cve_id}: no public_date, never announced")

    tags = list(BASE_TAGS)
    severity = row.get("severity")
    if severity:
        word = str(severity).lower().strip()
        if word in RED_HAT_SEVERITIES:
            tags.append(word)
        else:
            print(f"VEX announce: {cve_id} has unknown severity {severity!r}")
    tags.append(cve_id)
    score = row.get("cvss_score")
    if score is not None:
        tags.append(f"cvss:{float(score):.1f}")

    title = (row.get("title") or "").strip()
    article = Article(
        title=f"{cve_id}: {title}" if title else cve_id,
        url=CVE_URL.format(cve_id),
        source=SOURCE,
        tags=tags,
        summary=row.get("description") or None,
        published_at=_parse_ts(row["public_date"]),
    )
    article = enrich_with_cve_tags(article)

    # Explicit checks, not assert: asserts vanish under -O.
    cvss_tags = [t for t in article.tags if t.startswith("cvss:")]
    if len(cvss_tags) != (1 if score is not None else 0):
        raise ValueError(f"{cve_id}: cvss tags {cvss_tags}")
    severities = [t for t in article.tags if t in SEVERITY_TOPICS]
    if len(severities) > 1:
        raise ValueError(f"{cve_id}: several severity words {severities}")
    return article


def articles_from_records(rows: list[dict]) -> list[Article]:
    """:func:`article_from_record` per row. A bad row is logged and skipped,
    so one poison row can't block every other announcement."""
    out: list[Article] = []
    for row in rows:
        try:
            out.append(article_from_record(row))
        except Exception as e:
            print(f"VEX announce: skipped {row.get('cve_id')}: {e}")
    return out


def mark_announced(client, cve_ids: list[str], now: datetime) -> None:
    """Stamps ``announced_at = now`` on exactly these CVEs. Never raises.

    ``main()`` calls this only for CVEs whose article upsert succeeded, and
    never in a dry run.
    """
    ids = sorted(set(cve_ids))
    for i in range(0, len(ids), _MARK_CHUNK):
        chunk = ids[i:i + _MARK_CHUNK]
        try:
            (
                client.table("cve_records")
                .update({"announced_at": now.isoformat()})
                .in_("cve_id", chunk)
                .execute()
            )
        except Exception as e:
            print(
                f"VEX announce: failed to mark {len(chunk)} announced "
                f"(retried next run): {e}"
            )
