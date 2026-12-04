"""Writes parsed VEX results to the phase9 tables. The ONLY module that
touches Supabase for VEX data (see app/lib/sql/phase9_cve_vex.sql).

Tables written: ``cve_records``, ``cve_product_status``, ``rh_advisories``,
``vex_sync_state``. Everything goes through the service-role client, which
bypasses RLS; anon has select-only on the catalogue tables.

Change detection: each CVE's ``content_hash`` is a sha256 over a canonical
JSON of its record row and stream rows, with ``updated_at`` left out. An equal
stored hash means nothing is written at all, so re-running a backfill is
cheap and ``updated_at`` only moves on a real change.

Write protocol per CVE, single or batched:

  1. upsert the record with ``content_hash = "pending"``
  2. upsert its stream rows
  3. delete its stream rows whose key is gone
  4. upsert the record again with the real hash

Step 1 must come first (the stream rows reference the record). The pending
hash makes a failure or crash in steps 2-3 self-healing: it can never equal a
real hash, so the next run rewrites the CVE instead of skipping it forever.

Severity is written exactly as Red Hat gave it (low/moderate/important/
critical, or null). It is NEVER mapped to NVD's words: see "Tag conventions"
in CLAUDE.md for why that mapping silently drops most of the traffic.
"""

from __future__ import annotations

import hashlib
import json
import logging
import re
from collections.abc import Callable, Iterable, Mapping, Sequence
from dataclasses import dataclass, field
from datetime import date, datetime, timezone
from typing import Any

from scraper.sources.vex.advisories import AdvisoryInfo
from scraper.sources.vex.node_os import node_os_only
from scraper.sources.vex.parser import RED_HAT_SEVERITIES, VexResult, rollup
from scraper.sources.vex.products import FAMILY_CPE_PREFIXES, PRODUCT_LABELS

_logger = logging.getLogger(__name__)

RECORDS = "cve_records"
STREAMS = "cve_product_status"
ADVISORIES = "rh_advisories"
SYNC_STATE = "vex_sync_state"
FAILURES = "vex_sync_failures"

STREAM_KEY = ("cve_id", "family", "product", "stream")
_STREAM_CONFLICT = ",".join(STREAM_KEY)

CHUNK_SIZE = 500  # rows per upsert request
PAGE_SIZE = 1000  # PostgREST's default max rows per select
_IN_CHUNK = 50  # ids per in_() filter (each CVE can have ~50 stream rows)

PENDING_HASH = "pending"

# CPE token -> family, e.g. "multicluster_engine" -> "Advanced Cluster
# Management". Stored advisory versions are keyed by product only.
PRODUCT_FAMILIES: dict[str, str] = {
    prefix.split(":")[-2]: family
    for family, prefixes in FAMILY_CPE_PREFIXES.items()
    for prefix in prefixes
}

_CVE_ID_RE = re.compile(r"^CVE-[0-9]{4}-[0-9]+$")

Row = dict[str, Any]


@dataclass
class WriteCounts:
    written: int = 0
    skipped: int = 0
    failed: int = 0  # a write was attempted and did not land
    # to_rows refused the data (bad id, unknown severity, no vex_modified):
    # nothing was sent, and re-running cannot help, so it is not a write error
    rejected: int = 0
    stream_rows_written: int = 0
    stale_deleted: int = 0
    failed_ids: list[str] = field(default_factory=list)
    rejected_ids: list[str] = field(default_factory=list)

    def as_dict(self) -> dict[str, int]:
        return {
            "written": self.written,
            "skipped": self.skipped,
            "failed": self.failed,
            "rejected": self.rejected,
            "stream_rows_written": self.stream_rows_written,
            "stale_deleted": self.stale_deleted,
        }


# ------------------------------------------------------------------ rows


def _version_key(version: str) -> tuple[int, ...]:
    return tuple(int(p) for p in version.split("."))


def _iso(value: date | datetime | None) -> str | None:
    return value.isoformat() if value is not None else None


def _stream_key(row: Row) -> tuple[str, str, str, str]:
    return tuple(row[k] for k in STREAM_KEY)  # type: ignore[return-value]


def content_hash(record: Row, streams: Sequence[Row]) -> str:
    """sha256 of the canonical JSON of both row sets, without updated_at."""
    body = {
        "record": {
            k: v for k, v in record.items()
            if k not in ("updated_at", "content_hash")
        },
        "streams": sorted(
            ({k: v for k, v in s.items() if k != "updated_at"} for s in streams),
            key=_stream_key,
        ),
    }
    canonical = json.dumps(
        body, sort_keys=True, separators=(",", ":"), ensure_ascii=False
    )
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def to_rows(
    result: VexResult, advisories_by_id: Mapping[str, AdvisoryInfo]
) -> tuple[Row, list[Row]]:
    """(cve_records row, cve_product_status rows) for one parsed VEX file.

    Raises ValueError for anything the table constraints would reject, so a
    single bad CVE can never fail a whole batch (write_results counts it as
    rejected).
    """
    cve = result.cve
    if not _CVE_ID_RE.match(cve.cve_id):
        raise ValueError(f"cve_id {cve.cve_id!r} fails the table check")
    if cve.severity is not None and cve.severity not in RED_HAT_SEVERITIES:
        # Never mapped: an unknown word is an error, not a guess.
        raise ValueError(
            f"{cve.cve_id}: severity {cve.severity!r} is not a Red Hat word"
        )
    if cve.vex_modified is None:
        raise ValueError(f"{cve.cve_id}: no current_release_date")

    stream_rows: list[Row] = []
    for s in result.streams:
        key = (s.family, s.product, s.stream)
        fixed_in: set[str] = set()
        for advisory_id in s.advisories:
            info = advisories_by_id.get(advisory_id)
            if info is not None:
                fixed_in.update(info.versions.get(key, ()))
        stream_rows.append({
            "cve_id": cve.cve_id,
            "family": s.family,
            "product": s.product,
            "stream": s.stream,
            "major_only": s.major_only,
            "status": s.status,
            "components": list(s.components),
            "fixed_components": list(s.fixed_components),
            "advisories": list(s.advisories),
            "fixed_in": sorted(fixed_in, key=_version_key),
            "fix_date": _iso(s.fix_date),
        })

    fix_dates = [s.fix_date for s in result.streams if s.fix_date is not None]
    record: Row = {
        "cve_id": cve.cve_id,
        "title": cve.title,
        "description": cve.description,
        "severity": cve.severity,
        "cvss_score": cve.cvss_score,
        "cvss_vector": cve.cvss_vector,
        "cwe": cve.cwe,
        "public_date": _iso(cve.public_date),
        "vex_modified": _iso(cve.vex_modified),
        "fix_status": rollup(result.streams),
        "first_fix_date": _iso(min(fix_dates, default=None)),
        "last_fix_date": _iso(max(fix_dates, default=None)),
        "families": sorted({s.family for s in result.streams}),
        "products": sorted({PRODUCT_LABELS[s.product] for s in result.streams}),
        "components": sorted({c for s in result.streams for c in s.components}),
        "node_os_only": node_os_only(result),
    }
    record["content_hash"] = content_hash(record, stream_rows)
    return record, stream_rows


# --------------------------------------------------------------- helpers


def _chunks(items: Sequence[Any], size: int) -> Iterable[Sequence[Any]]:
    for start in range(0, len(items), size):
        yield items[start:start + size]


def _upsert(client, table: str, rows: Sequence[Row], on_conflict: str) -> None:
    client.table(table).upsert(
        list(rows), on_conflict=on_conflict, returning="minimal"
    ).execute()


def upsert_chunked(
    client,
    table: str,
    rows: Sequence[Row],
    on_conflict: str,
    key: Callable[[Row], Any],
) -> set[Any]:
    """Upsert in chunks of CHUNK_SIZE. A failed chunk is retried row by row,
    so one bad row costs one row. Returns ``key(row)`` of every failed row."""
    failed: set[Any] = set()
    for chunk in _chunks(rows, CHUNK_SIZE):
        try:
            _upsert(client, table, chunk, on_conflict)
            continue
        except Exception as exc:
            _logger.warning(
                "VEX store: %s chunk of %d failed (%s), retrying row by row",
                table, len(chunk), exc,
            )
        for row in chunk:
            try:
                _upsert(client, table, [row], on_conflict)
            except Exception as exc:
                failed.add(key(row))
                _logger.error("VEX store: %s %s failed: %s", table, key(row), exc)
    return failed


def _select_all(client, table: str, columns: str, apply=None) -> list[Row]:
    rows: list[Row] = []
    start = 0
    while True:
        query = client.table(table).select(columns)
        if apply is not None:
            query = apply(query)
        page = query.range(start, start + PAGE_SIZE - 1).execute().data or []
        rows += page
        if len(page) < PAGE_SIZE:
            return rows
        start += PAGE_SIZE


def fetch_hashes(client) -> dict[str, str]:
    """{cve_id: content_hash} for every stored record."""
    return {
        r["cve_id"]: r["content_hash"]
        for r in _select_all(client, RECORDS, "cve_id,content_hash")
    }


def _existing_stream_keys(
    client, cve_ids: Sequence[str]
) -> set[tuple[str, str, str, str]]:
    keys: set[tuple[str, str, str, str]] = set()
    for chunk in _chunks(list(cve_ids), _IN_CHUNK):
        rows = _select_all(
            client, STREAMS, ",".join(STREAM_KEY),
            lambda q, ids=list(chunk): q.in_("cve_id", ids),
        )
        keys.update(_stream_key(r) for r in rows)
    return keys


def _delete_stream(client, key: tuple[str, str, str, str]) -> None:
    query = client.table(STREAMS).delete(returning="minimal")
    for column, value in zip(STREAM_KEY, key):
        query = query.eq(column, value)
    query.execute()


# ------------------------------------------------------------ CVE writes


def write_results(
    client,
    results: Iterable[VexResult],
    advisories_by_id: Mapping[str, AdvisoryInfo],
    stored_hashes: Mapping[str, str] | None = None,
    now: datetime | None = None,
) -> WriteCounts:
    """Write many CVEs with the pending-hash protocol (see module doc).

    ``stored_hashes`` defaults to reading every stored hash once.
    """
    counts = WriteCounts()
    hashes = fetch_hashes(client) if stored_hashes is None else stored_hashes
    stamp = (now or datetime.now(timezone.utc)).isoformat()

    changed: list[tuple[Row, list[Row]]] = []
    for result in results:
        try:
            record, streams = to_rows(result, advisories_by_id)
        except Exception as exc:
            _logger.error("VEX store: %s rejected: %s", result.cve.cve_id, exc)
            counts.rejected += 1
            counts.rejected_ids.append(result.cve.cve_id)
            continue
        if hashes.get(record["cve_id"]) == record["content_hash"]:
            counts.skipped += 1
            continue
        record["updated_at"] = stamp
        changed.append((record, streams))
    _write_changed(client, changed, counts)
    return counts


def _write_changed(
    client, changed: list[tuple[Row, list[Row]]], counts: WriteCounts
) -> None:
    """Steps 1-4 of the write protocol (module doc) for rows whose hash
    differs from the stored one. Each record already carries its real
    ``content_hash`` and ``updated_at``. Adds to ``counts`` in place."""
    if not changed:
        return

    def fail(cve_id: str) -> None:
        counts.failed += 1
        counts.failed_ids.append(cve_id)

    by_id = lambda row: row["cve_id"]  # noqa: E731
    bad: set[str] = set()

    # 1. records, with a hash that can never match
    bad |= upsert_chunked(
        client, RECORDS,
        [r | {"content_hash": PENDING_HASH} for r, _ in changed],
        "cve_id", by_id,
    )
    # 2. stream rows of the records that landed
    stream_rows = [s for r, ss in changed if r["cve_id"] not in bad for s in ss]
    bad |= upsert_chunked(client, STREAMS, stream_rows, _STREAM_CONFLICT, by_id)
    counts.stream_rows_written += sum(
        1 for s in stream_rows if s["cve_id"] not in bad
    )
    # 3. stale stream rows
    wanted = {_stream_key(s) for s in stream_rows}
    live_ids = [r["cve_id"] for r, _ in changed if r["cve_id"] not in bad]
    try:
        existing = _existing_stream_keys(client, live_ids)
    except Exception as exc:
        _logger.error("VEX store: reading stream keys failed: %s", exc)
        bad.update(live_ids)
        existing = set()
    for key in sorted(existing - wanted):
        try:
            _delete_stream(client, key)
            counts.stale_deleted += 1
        except Exception as exc:
            _logger.error("VEX store: deleting stale %s failed: %s", key, exc)
            bad.add(key[0])
    # 4. the real hash, only where every step succeeded
    final = [r for r, _ in changed if r["cve_id"] not in bad]
    bad |= upsert_chunked(client, RECORDS, final, "cve_id", by_id)

    for record, _ in changed:
        if record["cve_id"] in bad:
            fail(record["cve_id"])
        else:
            counts.written += 1


def write_result(
    client,
    result: VexResult,
    advisories_by_id: Mapping[str, AdvisoryInfo],
) -> str:
    """Write one CVE. Returns "written", "skipped" (hash equal), "rejected"
    (to_rows refused it) or "failed"."""
    rows = (
        client.table(RECORDS)
        .select("cve_id,content_hash")
        .eq("cve_id", result.cve.cve_id)
        .execute()
        .data
        or []
    )
    stored = {r["cve_id"]: r["content_hash"] for r in rows}
    counts = write_results(client, [result], advisories_by_id, stored)
    if counts.skipped:
        return "skipped"
    if counts.rejected:
        return "rejected"
    return "written" if counts.written else "failed"


def remove_cve(client, cve_id: str) -> None:
    """Delete a CVE; its stream rows go with it (on delete cascade). For a
    VEX file that dropped out of scope or is listed in deletions.csv."""
    client.table(RECORDS).delete(returning="minimal").eq(
        "cve_id", cve_id
    ).execute()


def remove_cves(client, cve_ids: Iterable[str]) -> tuple[int, list[str]]:
    """remove_cve for many. Returns (removed, failed ids)."""
    removed, failed = 0, []
    for cve_id in sorted(cve_ids):
        try:
            remove_cve(client, cve_id)
            removed += 1
        except Exception as exc:
            _logger.error("VEX store: removing %s failed: %s", cve_id, exc)
            failed.append(cve_id)
    return removed, failed


# -------------------------------------------------------------- advisories


def advisory_versions_json(info: AdvisoryInfo) -> dict[str, dict[str, list[str]]]:
    """``versions`` as stored: {product: {stream: [versions]}}. The product
    token already decides the family, so the family is not repeated."""
    out: dict[str, dict[str, list[str]]] = {}
    for (_family, product, stream), versions in sorted(info.versions.items()):
        out.setdefault(product, {})[stream] = list(versions)
    return out


def advisory_row(info: AdvisoryInfo) -> Row:
    return {
        "advisory_id": info.advisory_id,
        "title": info.title,
        "release_date": info.release_date.isoformat(),
        "versions": advisory_versions_json(info),
        "fetch_error": None,
    }


def advisory_error_row(advisory_id: str, error: str) -> Row:
    return {
        "advisory_id": advisory_id,
        "title": None,
        "release_date": None,
        "versions": {},
        "fetch_error": error[:500],
    }


def _same_instant(a: str | None, b: str | None) -> bool:
    if a is None or b is None:
        return a == b
    try:
        return datetime.fromisoformat(a) == datetime.fromisoformat(b)
    except ValueError:
        return a == b


def _advisory_unchanged(new: Row, old: Row) -> bool:
    return (
        new["title"] == old.get("title")
        and _same_instant(new["release_date"], old.get("release_date"))
        and new["versions"] == (old.get("versions") or {})
        and new["fetch_error"] == old.get("fetch_error")
    )


def upsert_advisories(
    client, rows: Sequence[Row], now: datetime | None = None
) -> WriteCounts:
    """Upsert rh_advisories rows, skipping unchanged ones (otherwise
    ``fetched_at`` alone would rewrite every row on every run). An error row
    never overwrites a stored good row."""
    counts = WriteCounts()
    stored = {
        r["advisory_id"]: r
        for r in _select_all(
            client, ADVISORIES,
            "advisory_id,title,release_date,versions,fetch_error",
        )
    }
    stamp = (now or datetime.now(timezone.utc)).isoformat()
    todo: list[Row] = []
    for row in rows:
        old = stored.get(row["advisory_id"])
        if old is not None and (
            _advisory_unchanged(row, old)
            or (row["fetch_error"] and not old.get("fetch_error"))
        ):
            counts.skipped += 1
            continue
        todo.append(row | {"fetched_at": stamp})
    failed = upsert_chunked(
        client, ADVISORIES, todo, "advisory_id", lambda r: r["advisory_id"]
    )
    counts.failed = len(failed)
    counts.failed_ids = sorted(failed)
    counts.written = len(todo) - len(failed)
    return counts


# -------------------------------------------------------------- sync state


def set_sync_state(
    client,
    *,
    watermark: datetime | None,
    stats: Mapping[str, Any],
    error: str | None,
    now: datetime | None = None,
) -> None:
    """Record the run in vex_sync_state (id = 1). ``changes_watermark`` is
    only sent when given, so a failed run leaves the stored one untouched."""
    row: Row = {
        "id": 1,
        "last_run_at": (now or datetime.now(timezone.utc)).isoformat(),
        "last_run_stats": dict(stats),
        "last_error": error,
    }
    if watermark is not None:
        row["changes_watermark"] = watermark.isoformat()
    _upsert(client, SYNC_STATE, [row], "id")


def get_sync_state(client) -> Row | None:
    rows = (
        client.table(SYNC_STATE)
        .select("id,changes_watermark,deletions_checked_at")
        .eq("id", 1)
        .execute()
        .data
        or []
    )
    return rows[0] if rows else None


def update_sync_state(client, **fields: Any) -> None:
    """Set only the given vex_sync_state columns; the others are kept."""
    _upsert(client, SYNC_STATE, [{"id": 1, **fields}], "id")


# ------------------------------------------------------------ sync helpers


def load_failures(client) -> dict[str, Row]:
    """{path: row} of the per-file retry ledger."""
    return {
        r["path"]: r
        for r in _select_all(client, FAILURES, "path,attempts,last_error")
    }


def record_failure(
    client, path: str, error: str, attempts: int, now: datetime | None = None
) -> None:
    """Write one failed attempt. ``first_failed_at`` is never sent, so the
    column default set on insert survives every later attempt."""
    _upsert(client, FAILURES, [{
        "path": path,
        "attempts": attempts,
        "last_failed_at": (now or datetime.now(timezone.utc)).isoformat(),
        "last_error": error[:500],
    }], "path")


def clear_failure(client, path: str) -> None:
    client.table(FAILURES).delete(returning="minimal").eq(
        "path", path
    ).execute()


def stored_cve(client, cve_id: str) -> Row | None:
    """(cve_id, vex_modified) of a stored CVE, or None."""
    rows = (
        client.table(RECORDS)
        .select("cve_id,vex_modified")
        .eq("cve_id", cve_id)
        .execute()
        .data
        or []
    )
    return rows[0] if rows else None


def stored_vex_modified(client) -> dict[str, str]:
    """{cve_id: vex_modified} for every stored record."""
    return {
        r["cve_id"]: r["vex_modified"]
        for r in _select_all(client, RECORDS, "cve_id,vex_modified")
    }


def stream_advisory_refs(client) -> dict[str, set[str]]:
    """{cve_id: advisory ids} over every stream row that names one."""
    refs: dict[str, set[str]] = {}
    rows = _select_all(
        client, STREAMS, "cve_id,family,product,stream,advisories",
        lambda q: q.neq("advisories", "{}"),
    )
    for row in rows:
        if row.get("advisories"):
            refs.setdefault(row["cve_id"], set()).update(row["advisories"])
    return refs


def load_advisory_infos(
    client,
) -> tuple[dict[str, AdvisoryInfo], dict[str, str | None]]:
    """Stored advisories as ({id: AdvisoryInfo} for good rows,
    {id: fetched_at} for error rows)."""
    infos: dict[str, AdvisoryInfo] = {}
    errors: dict[str, str | None] = {}
    rows = _select_all(
        client, ADVISORIES,
        "advisory_id,title,release_date,versions,fetch_error,fetched_at",
    )
    for row in rows:
        if row.get("fetch_error") or not row.get("release_date"):
            errors[row["advisory_id"]] = row.get("fetched_at")
            continue
        versions: dict[tuple[str, str, str], list[str]] = {}
        for product, streams in (row.get("versions") or {}).items():
            family = PRODUCT_FAMILIES.get(product)
            if family is None:
                continue
            for stream, found in streams.items():
                versions[(family, product, stream)] = list(found)
        infos[row["advisory_id"]] = AdvisoryInfo(
            row["advisory_id"],
            row.get("title") or "",
            datetime.fromisoformat(row["release_date"]),
            versions,
        )
    return infos, errors


def write_advisory_errors(
    client, errors: Mapping[str, str], now: datetime | None = None
) -> WriteCounts:
    """Error rows with a fresh ``fetched_at``, which is what the 7-day retry
    backoff reads. Unlike ``upsert_advisories`` an unchanged error row is
    rewritten (to move the stamp), but a stored good row is never touched."""
    counts = WriteCounts()
    if not errors:
        return counts
    good = {
        r["advisory_id"]
        for chunk in _chunks(sorted(errors), _IN_CHUNK)
        for r in _select_all(
            client, ADVISORIES, "advisory_id,fetch_error",
            lambda q, ids=list(chunk): q.in_("advisory_id", ids),
        )
        if not r.get("fetch_error")
    }
    stamp = (now or datetime.now(timezone.utc)).isoformat()
    todo = [
        advisory_error_row(i, e) | {"fetched_at": stamp}
        for i, e in sorted(errors.items())
        if i not in good
    ]
    counts.skipped = len(errors) - len(todo)
    failed = upsert_chunked(
        client, ADVISORIES, todo, "advisory_id", lambda r: r["advisory_id"]
    )
    counts.failed = len(failed)
    counts.failed_ids = sorted(failed)
    counts.written = len(todo) - len(failed)
    return counts


_RECORD_COLUMNS = (
    "cve_id", "title", "description", "severity", "cvss_score",
    "cvss_vector", "cwe", "public_date", "vex_modified", "fix_status",
    "first_fix_date", "last_fix_date", "families", "products", "components",
    "node_os_only", "content_hash",
)
_STREAM_COLUMNS = (
    "cve_id", "family", "product", "stream", "major_only", "status",
    "components", "fixed_components", "advisories", "fixed_in", "fix_date",
)


def _as_written(record: Row) -> Row:
    """A record read back from PostgREST, with its timestamps spelled the way
    ``to_rows`` spells them (``.137+00:00`` comes back for ``.137000+00:00``),
    so the recomputed hash matches what a fresh parse of the file gives."""
    for column in ("public_date", "vex_modified"):
        if record.get(column):
            record[column] = datetime.fromisoformat(record[column]).isoformat()
    return record


def refresh_fixed_in(
    client,
    cve_ids: Iterable[str],
    advisories_by_id: Mapping[str, AdvisoryInfo],
    now: datetime | None = None,
) -> WriteCounts:
    """Recompute ``fixed_in`` of stored CVEs from their stream rows'
    advisories (after new advisories landed), through the same pending-hash
    protocol as ``write_results``. A CVE whose ``fixed_in`` comes out the
    same is skipped, so this never rewrites a row for representation-only
    differences between what PostgREST returns and what ``to_rows`` built."""
    counts = WriteCounts()
    ids = sorted(set(cve_ids))
    if not ids:
        return counts
    stamp = (now or datetime.now(timezone.utc)).isoformat()
    changed: list[tuple[Row, list[Row]]] = []
    for chunk in _chunks(ids, _IN_CHUNK):
        records = _select_all(
            client, RECORDS, ",".join(_RECORD_COLUMNS),
            lambda q, c=list(chunk): q.in_("cve_id", c),
        )
        streams = _select_all(
            client, STREAMS, ",".join(_STREAM_COLUMNS),
            lambda q, c=list(chunk): q.in_("cve_id", c),
        )
        by_cve: dict[str, list[Row]] = {}
        for row in streams:
            by_cve.setdefault(row["cve_id"], []).append(row)
        for record in records:
            rows = by_cve.get(record["cve_id"], [])
            moved = False
            new_rows: list[Row] = []
            for row in rows:
                key = (row["family"], row["product"], row["stream"])
                fixed_in: set[str] = set()
                for advisory_id in row.get("advisories") or ():
                    info = advisories_by_id.get(advisory_id)
                    if info is not None:
                        fixed_in.update(info.versions.get(key, ()))
                new = sorted(fixed_in, key=_version_key)
                if new != list(row.get("fixed_in") or []):
                    moved = True
                new_rows.append(row | {"fixed_in": new})
            if not moved:
                counts.skipped += 1
                continue
            new_record = _as_written({k: record.get(k) for k in _RECORD_COLUMNS})
            new_record["content_hash"] = content_hash(new_record, new_rows)
            new_record["updated_at"] = stamp
            changed.append((new_record, new_rows))
    _write_changed(client, changed, counts)
    return counts
