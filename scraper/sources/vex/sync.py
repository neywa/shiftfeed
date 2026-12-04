"""Hourly incremental sync of the VEX CVE catalogue (phase9 tables).

``sync_vex(client)`` runs once per scrape, after the backfill
(``python -m scraper.backfill_vex --commit``) has set
``vex_sync_state.changes_watermark``. It creates no articles and sends no
pushes. It only keeps ``cve_records`` / ``cve_product_status`` /
``rh_advisories`` current. All writes go through ``store``.

Per run:

  1. Deletions, at most once per UTC day (``deletions_checked_at``):
     ``vex/deletions.csv`` is streamed, and each CVE we hold is removed, but
     only if its stored ``vex_modified`` is not newer than the deletion. A
     CVE that was deleted and later re-published is kept.
  2. Changes: ``vex/changes.csv`` (no header, ``"path","ISO-ts"``, newest
     first, one row per path at its latest change) is streamed until the
     first row older than the watermark. The comparison is ``>=``, because
     rows tie on timestamps and a run can stop between two rows of the same
     second. Re-processing a row is cheap: the content hash skips the write.
     The collected rows are handled oldest first.
  3. Per file: poison-skip it at ``POISON_ATTEMPTS`` failures. Otherwise
     download it to a temp file (aborting above ``MAX_FILE_BYTES``), parse
     it, then write it (in scope) or remove the stored CVE (out of scope:
     every in-scope product dropped out). RHCOS-only CVEs are in scope and
     stored with ``node_os_only = true``. After each handled file the
     watermark moves to that row's timestamp.
  4. Advisories: ids referenced by stream rows but missing from
     ``rh_advisories`` are fetched, ``ADVISORY_CAP`` per run, this run's
     writes first. A 404 or an unparseable document is stored as an error
     row and retried after ``ADVISORY_RETRY``. Affected CVEs then get their
     ``fixed_in`` recomputed through ``store.refresh_fixed_in``.
  5. Stats go to ``vex_sync_state.last_run_stats``, plus one summary line.

What stops a run, and what that does to the watermark:

  - Budget (``MAX_SECONDS`` / ``MAX_BYTES``): a clean stop at the last
    handled row. The backlog drains over the next runs.
  - A transport error or a 5xx on a file: one failed attempt is recorded,
    and the run stops WITHOUT advancing, so the file is retried next hour.
    After ``POISON_ATTEMPTS`` of those, the poison skip moves past it, so
    one stuck file can't stall the sync forever, and an outage costs one
    attempt per run rather than poisoning hundreds of files.
  - Anything unexpected (a DB error, including a CVE write that did not
    land): the run stops WITHOUT advancing and ``last_error`` is set.

A file-level failure (4xx, too large, malformed JSON, a document the parser
or ``to_rows`` refuses) is recorded in ``vex_sync_failures`` and the
watermark advances past it. It is retried only when the file changes again.
"""

from __future__ import annotations

import csv
import json
import logging
import re
import tempfile
import time
from collections.abc import Callable, Iterable, Iterator
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

import httpx

from scraper.sources.vex import store
from scraper.sources.vex.advisories import advisory_url, parse_advisory
from scraper.sources.vex.parser import parse_vex_or_raise

_logger = logging.getLogger(__name__)

VEX_BASE_URL = "https://security.access.redhat.com/data/csaf/v2/vex/"
CHANGES_URL = VEX_BASE_URL + "changes.csv"
DELETIONS_URL = VEX_BASE_URL + "deletions.csv"

MAX_SECONDS = 12 * 60
MAX_BYTES = 1_500_000_000
MAX_FILE_BYTES = 256 * 1024 * 1024
# Held back from the file loop so the advisory step still fits in MAX_SECONDS.
ADVISORY_RESERVE_SECONDS = 60
ADVISORY_CAP = 50
ADVISORY_RETRY = timedelta(days=7)
POISON_ATTEMPTS = 3

_PATH_RE = re.compile(r"^\d{4}/(cve-\d{4}-\d+)\.json$")
_CHUNK = 1024 * 1024


class _FileFailure(Exception):
    """This file can't be used (4xx, too large, malformed): record and move
    on."""


class _Transient(Exception):
    """Transport error or 5xx: record an attempt and stop without advancing."""


class _BudgetStop(Exception):
    """The time budget ran out mid-download: stop without advancing."""


@dataclass
class _Budget:
    clock: Callable[[], float]
    max_seconds: float
    max_bytes: int
    started: float = 0.0
    bytes: int = 0

    def __post_init__(self) -> None:
        self.started = self.clock()

    def elapsed(self) -> float:
        return self.clock() - self.started

    def files_time_up(self) -> bool:
        return self.elapsed() >= self.max_seconds - ADVISORY_RESERVE_SECONDS

    def time_up(self) -> bool:
        return self.elapsed() >= self.max_seconds

    def exhausted(self) -> str | None:
        if self.files_time_up():
            return "budget_time"
        if self.bytes >= self.max_bytes:
            return "budget_bytes"
        return None


@dataclass
class _Stats:
    rows_seen: int = 0
    processed: int = 0
    written: int = 0
    unchanged: int = 0
    removed: int = 0
    out_of_scope: int = 0
    failed: int = 0
    rejected: int = 0
    poison_skipped: int = 0
    ignored: int = 0
    backlog_remaining: int = 0
    deletions_removed: int | None = None
    advisories: dict[str, int] = field(default_factory=dict)
    stopped: str = "done"
    watermark: str | None = None

    def as_dict(self, bytes_: int, seconds: float) -> dict[str, Any]:
        return {
            "rows_seen": self.rows_seen,
            "processed": self.processed,
            "written": self.written,
            "unchanged": self.unchanged,
            "removed": self.removed,
            "out_of_scope": self.out_of_scope,
            "failed": self.failed,
            "rejected": self.rejected,
            "poison_skipped": self.poison_skipped,
            "ignored": self.ignored,
            "bytes": bytes_,
            "seconds": round(seconds, 1),
            "backlog_remaining": self.backlog_remaining,
            "deletions_removed": self.deletions_removed,
            "advisories": dict(self.advisories),
            "stopped": self.stopped,
            "watermark": self.watermark,
        }


# ------------------------------------------------------------------ CSV


def parse_csv_line(line: str) -> tuple[str, datetime] | None:
    """``"path","ISO-ts"`` -> (path, aware datetime); None for junk."""
    if not line.strip():
        return None
    try:
        record = next(csv.reader([line]))
        changed = datetime.fromisoformat(record[1])
    except (StopIteration, IndexError, ValueError):
        return None
    if changed.tzinfo is None:
        changed = changed.replace(tzinfo=timezone.utc)
    return record[0], changed


def changes_since(
    lines: Iterable[str], watermark: datetime
) -> list[tuple[str, datetime]]:
    """Rows with ts >= watermark, oldest first. Stops reading at the first
    older row (the file is newest first)."""
    rows: list[tuple[str, datetime]] = []
    for line in lines:
        parsed = parse_csv_line(line)
        if parsed is None:
            continue
        if parsed[1] < watermark:
            break
        rows.append(parsed)
    rows.reverse()
    return rows


def cve_id_for_path(path: str) -> str | None:
    match = _PATH_RE.match(path)
    return match.group(1).upper() if match else None


def _stream_lines(
    http: httpx.Client, url: str, budget: _Budget
) -> Iterator[str]:
    with http.stream("GET", url) as resp:
        if resp.status_code != 200:
            raise RuntimeError(f"HTTP {resp.status_code} for {url}")
        try:
            yield from resp.iter_lines()
        finally:
            budget.bytes += resp.num_bytes_downloaded


# ---------------------------------------------------------------- the run


class _Run:
    def __init__(self, client, http, now, budget, max_file_bytes, cap):
        self.client = client
        self.http = http
        self.now = now
        self.budget = budget
        self.max_file_bytes = max_file_bytes
        self.cap = cap
        self.stats = _Stats()
        self.errors: list[str] = []
        self.failures: dict[str, dict] = {}
        self.known: dict[str, str] = {}  # cve_id -> stored vex_modified
        self.infos: dict = {}
        self.error_stamps: dict[str, str | None] = {}
        self.written_advisories: set[str] = set()

    # ---------------------------------------------------------- deletions

    def deletions(self, checked_at: str | None) -> None:
        if checked_at:
            checked = datetime.fromisoformat(checked_at).astimezone(
                timezone.utc
            )
            if checked.date() >= self.now.date():
                return
        latest: dict[str, datetime] = {}
        for line in _stream_lines(self.http, DELETIONS_URL, self.budget):
            parsed = parse_csv_line(line)
            if parsed is None:
                continue
            cve_id = cve_id_for_path(parsed[0])
            if cve_id in self.known and parsed[1] > latest.get(
                cve_id, datetime.min.replace(tzinfo=timezone.utc)
            ):
                latest[cve_id] = parsed[1]
        doomed = []
        for cve_id, deleted_at in latest.items():
            stored = self.known.get(cve_id)
            modified = datetime.fromisoformat(stored) if stored else None
            if modified is None or modified <= deleted_at:
                doomed.append(cve_id)
            else:
                _logger.info(
                    "VEX sync: %s is in deletions.csv (%s) but was "
                    "re-published (%s); kept", cve_id, deleted_at, stored,
                )
        removed, failed = store.remove_cves(self.client, doomed)
        for cve_id in set(doomed) - set(failed):
            self.known.pop(cve_id, None)
        self.stats.deletions_removed = removed
        if failed:
            raise RuntimeError(
                f"deletions: {len(failed)} removal(s) failed: {failed[:5]}"
            )
        store.update_sync_state(
            self.client, deletions_checked_at=self.now.isoformat()
        )

    # ------------------------------------------------------------- files

    def _fail(self, path: str, error: str) -> None:
        attempts = int(self.failures.get(path, {}).get("attempts", 0)) + 1
        store.record_failure(self.client, path, error, attempts, self.now)
        self.failures[path] = {"attempts": attempts, "last_error": error}
        self.stats.failed += 1
        _logger.warning(
            "VEX sync: %s failed (attempt %d): %s", path, attempts, error
        )

    def _download(self, path: str, dest: Path) -> None:
        url = VEX_BASE_URL + path
        try:
            with self.http.stream("GET", url) as resp:
                if resp.status_code >= 500:
                    raise _Transient(f"HTTP {resp.status_code}")
                if resp.status_code != 200:
                    raise _FileFailure(f"HTTP {resp.status_code}")
                announced = resp.headers.get("content-length")
                if announced and int(announced) > self.max_file_bytes:
                    raise _FileFailure(
                        f"too large: {int(announced):,} bytes announced"
                    )
                size = 0
                with dest.open("wb") as fh:
                    for chunk in resp.iter_bytes(_CHUNK):
                        size += len(chunk)
                        self.budget.bytes += len(chunk)
                        if size > self.max_file_bytes:
                            raise _FileFailure(
                                f"too large: over {self.max_file_bytes:,} "
                                "bytes"
                            )
                        fh.write(chunk)
                        if self.budget.files_time_up():
                            raise _BudgetStop()
        except httpx.HTTPError as exc:
            raise _Transient(f"{type(exc).__name__}: {exc}") from exc

    def handle(self, path: str) -> None:
        """Handle one changes.csv row. Returns normally when the watermark
        may advance past it; raises otherwise."""
        failure = self.failures.get(path)
        if failure and int(failure.get("attempts", 0)) >= POISON_ATTEMPTS:
            self.stats.poison_skipped += 1
            return
        cve_id = cve_id_for_path(path)
        if cve_id is None:
            _logger.warning("VEX sync: unexpected path %r, ignored", path)
            self.stats.ignored += 1
            return

        with tempfile.TemporaryDirectory(prefix="vex-sync-") as tmp:
            dest = Path(tmp) / "doc.json"
            try:
                self._download(path, dest)
                with dest.open("rb") as fh:
                    doc = json.load(fh)
                result = parse_vex_or_raise(doc)
                del doc
            except _FileFailure as exc:
                self._fail(path, str(exc))
                return
            except _Transient as exc:
                self._fail(path, f"transient: {exc}")
                raise
            except ValueError as exc:  # JSONDecodeError, VexParseError
                self._fail(path, f"malformed: {exc}")
                return

        if result is None:
            if cve_id in self.known:
                store.remove_cve(self.client, cve_id)
                self.known.pop(cve_id, None)
                self.stats.removed += 1
            else:
                self.stats.out_of_scope += 1
        else:
            if result.cve.cve_id != cve_id:
                _logger.warning(
                    "VEX sync: %s holds %s", path, result.cve.cve_id
                )
            outcome = store.write_result(self.client, result, self.infos)
            if outcome == "failed":
                raise RuntimeError(
                    f"{result.cve.cve_id}: write did not land"
                )
            if outcome == "rejected":
                self.stats.rejected += 1
                self._fail(path, "rejected by store.to_rows")
                return
            self.known[result.cve.cve_id] = (
                result.cve.vex_modified.isoformat()
                if result.cve.vex_modified else ""
            )
            if outcome == "written":
                self.stats.written += 1
                self.written_advisories.update(
                    a for s in result.streams for a in s.advisories
                )
            else:
                self.stats.unchanged += 1
        if failure:
            store.clear_failure(self.client, path)
            self.failures.pop(path, None)

    def files(self, rows: list[tuple[str, datetime]]) -> None:
        handled = 0
        try:
            for path, changed in rows:
                reason = self.budget.exhausted()
                if reason:
                    self.stats.stopped = reason
                    break
                try:
                    self.handle(path)
                except _BudgetStop:
                    self.stats.stopped = "budget_time"
                    break
                except _Transient as exc:
                    self.stats.stopped = "transient"
                    self.errors.append(f"{path}: {exc}")
                    break
                store.update_sync_state(
                    self.client, changes_watermark=changed.isoformat()
                )
                self.stats.watermark = changed.isoformat()
                handled += 1
        except Exception as exc:
            self.stats.stopped = "error"
            self.errors.append(
                f"{rows[handled][0]}: {type(exc).__name__}: {exc}"
            )
        self.stats.processed = handled
        self.stats.backlog_remaining = len(rows) - handled
        if self.stats.poison_skipped:
            _logger.warning(
                "VEX sync: skipped %d poison file(s) (>= %d failed attempts)",
                self.stats.poison_skipped, POISON_ATTEMPTS,
            )

    # -------------------------------------------------------- advisories

    def _retry_due(self, advisory_id: str) -> bool:
        if advisory_id not in self.error_stamps:
            return True
        stamp = self.error_stamps[advisory_id]
        if not stamp:
            return True
        return datetime.fromisoformat(stamp) <= self.now - ADVISORY_RETRY

    def advisories(self) -> None:
        refs = store.stream_advisory_refs(self.client)
        referenced = set().union(*refs.values()) if refs else set()
        missing = {
            i for i in referenced
            if i not in self.infos and self._retry_due(i)
        }
        first = sorted(missing & self.written_advisories)
        ordered = first + sorted(missing - self.written_advisories)
        fetched: dict = {}
        errors: dict[str, str] = {}
        transient = 0
        tried = 0
        for advisory_id in ordered[:self.cap]:
            if self.budget.time_up():
                break
            tried += 1
            url = advisory_url(advisory_id)
            try:
                resp = self.http.get(url)
            except httpx.HTTPError:
                transient += 1
                continue
            if resp.status_code == 404:
                errors[advisory_id] = f"HTTP 404 for {url}"
                continue
            if resp.status_code != 200:
                transient += 1
                continue
            self.budget.bytes += len(resp.content)
            try:
                info = parse_advisory(resp.json(), source=url)
            except ValueError:
                info = None
            if info is None:
                errors[advisory_id] = f"unparseable: {url}"
            else:
                fetched[advisory_id] = info
        stored = 0
        if fetched:
            counts = store.upsert_advisories(
                self.client,
                [store.advisory_row(i) for _, i in sorted(fetched.items())],
                self.now,
            )
            for advisory_id in counts.failed_ids:
                fetched.pop(advisory_id, None)
            if counts.failed:
                self.errors.append(
                    f"advisories: {counts.failed} upsert(s) failed"
                )
            stored = len(fetched)
            self.infos.update(fetched)
        if errors:
            store.write_advisory_errors(self.client, errors, self.now)
        affected = [c for c, ids in refs.items() if ids & fetched.keys()]
        refreshed = store.refresh_fixed_in(self.client, affected, self.infos)
        if refreshed.failed:
            self.errors.append(
                f"fixed_in: {refreshed.failed} CVE rewrite(s) failed"
            )
        self.stats.advisories = {
            "missing": len(missing),
            "tried": tried,
            "stored": stored,
            "errors": len(errors),
            "transient": transient,
            "left": len(missing) - stored - len(errors),
            "fixed_in_refreshed": refreshed.written,
        }


def summary_line(stats: dict[str, Any]) -> str:
    adv = stats.get("advisories") or {}
    deletions = stats.get("deletions_removed")
    return (
        f"VEX sync: seen={stats['rows_seen']} processed={stats['processed']} "
        f"written={stats['written']} unchanged={stats['unchanged']} "
        f"removed={stats['removed']} out_of_scope={stats['out_of_scope']} "
        f"failed={stats['failed']} poison={stats['poison_skipped']} "
        f"bytes={stats['bytes'] / 1e6:.1f}MB secs={stats['seconds']} "
        f"backlog={stats['backlog_remaining']} "
        f"adv={adv.get('stored', 0)}/{adv.get('missing', 0)} "
        f"fixed_in={adv.get('fixed_in_refreshed', 0)} "
        f"del={'-' if deletions is None else deletions} "
        f"stopped={stats['stopped']}"
    )


def sync_vex(
    client,
    *,
    http: httpx.Client | None = None,
    now: datetime | None = None,
    clock: Callable[[], float] = time.monotonic,
    max_seconds: float = MAX_SECONDS,
    max_bytes: int = MAX_BYTES,
    max_file_bytes: int = MAX_FILE_BYTES,
    advisory_cap: int = ADVISORY_CAP,
) -> dict[str, Any]:
    """One incremental sync (see the module doc). Returns the stats written
    to ``vex_sync_state.last_run_stats``. Raises only if the sync state
    can't be read or written at all."""
    now = now or datetime.now(timezone.utc)
    budget = _Budget(clock, max_seconds, max_bytes)
    state = store.get_sync_state(client)
    if not state or not state.get("changes_watermark"):
        print("VEX sync: no watermark; run backfill_vex --commit first")
        return {}
    watermark = datetime.fromisoformat(state["changes_watermark"])

    own_http = http is None
    if own_http:
        http = httpx.Client(
            timeout=httpx.Timeout(30.0, read=120.0),
            follow_redirects=True,
            headers={"User-Agent": "shiftfeed-scraper"},
        )
    run = _Run(client, http, now, budget, max_file_bytes, advisory_cap)
    try:
        run.known = store.stored_vex_modified(client)
        run.failures = store.load_failures(client)
        run.infos, run.error_stamps = store.load_advisory_infos(client)

        try:
            run.deletions(state.get("deletions_checked_at"))
        except Exception as exc:
            run.errors.append(f"deletions: {type(exc).__name__}: {exc}")

        try:
            rows = changes_since(
                _stream_lines(http, CHANGES_URL, budget), watermark
            )
        except Exception as exc:
            rows = []
            run.stats.stopped = "error"
            run.errors.append(f"changes.csv: {type(exc).__name__}: {exc}")
        run.stats.rows_seen = len(rows)
        run.files(rows)

        if run.stats.stopped != "error":
            try:
                run.advisories()
            except Exception as exc:
                run.errors.append(f"advisories: {type(exc).__name__}: {exc}")
    finally:
        if own_http:
            http.close()

    stats = run.stats.as_dict(budget.bytes, budget.elapsed())
    error = "; ".join(run.errors)[:2000] or None
    store.set_sync_state(
        client, watermark=None, stats=stats, error=error, now=now
    )
    print(summary_line(stats))
    if error:
        print(f"VEX sync error: {error}")
    return stats
