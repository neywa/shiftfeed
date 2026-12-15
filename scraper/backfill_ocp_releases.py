"""
One-off backfill: one historical promotion article per OCP stable version.

Before PR #7 (2026-11-30) every promotion on a channel overwrote one
bare-URL row, so ``articles`` holds per-version rows
(``…/stable-4.20.yaml#4.20.49``) only since then. This script rebuilds the
history from git: in ``openshift/cincinnati-graph-data`` each stable
promotion is a commit adding ``- <version>`` to
``channels/stable-<major>.<minor>.yaml``.

Standalone entrypoint, deliberately NOT wired into ``main.py`` or
``scrape.yml``.

    python -m scraper.backfill_ocp_releases                       # dry run
    python -m scraper.backfill_ocp_releases --commit              # write
    python -m scraper.backfill_ocp_releases --since 2025-06-01
    python -m scraper.backfill_ocp_releases --repo-dir /path/to/clone

Rules:

- A version's promotion time is when its adding change landed on master,
  which Cincinnati serves: the committer date (UTC) of the first
  first-parent commit on master (a PR merge, or a direct commit) whose diff
  against its first parent adds a ``- X.Y.Z`` line for the channel's *own*
  minor. Not the PR-branch commit, which is 0.5-2.3 h earlier.
  Upgrade-source lines (``stable-4.20`` adding ``4.19.58``) and removals
  are ignored. A version no longer listed in the file at HEAD (pulled) is
  skipped.
- A version is skipped when its url already exists in ``articles``, or any
  ``OCP Versions`` row's title names the exact version (word boundary:
  ``4.20.4`` never matches ``4.20.49``). That covers the pre-#7 bare-URL
  rows and new-channel titles.
- Rows are ``Article.to_dict()`` (built by ``ocp_versions._promotion_article``,
  the live builder) plus ``created_at = published_at`` (keeps them out of
  today's digest, which selects by ``created_at``) and ``notified = true``
  (no push). Written with ``ON CONFLICT (url) DO NOTHING``, 100 per batch:
  an existing row is never updated.
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import time
from collections import Counter
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

from dotenv import load_dotenv

load_dotenv()

from scraper.sources.ocp_versions import (  # noqa: E402
    CHANNELS_PATH,
    CINCINNATI_REPO,
    STABLE_CHANNEL_RE,
    _promotion_article,
    _select_stable_channels,
    _version_key,
)

REPO_URL = f"https://github.com/{CINCINNATI_REPO}"
DEFAULT_REPO_DIR = Path("~/.cache/shiftfeed/cincinnati-graph-data").expanduser()
URL_PREFIX = f"https://github.com/{CINCINNATI_REPO}/"
COMMIT_MARKER = "@@COMMIT@@"
BATCH_SIZE = 100

# "- 4.20.48" as a YAML list item, after the diff's leading +/-/space.
_ITEM_RE = re.compile(r"^-\s*(\d+\.\d+\.\d+)\s*$")
_DIFF_HEADER_RE = re.compile(r"^diff --git a/(\S+) b/(\S+)$")


# --------------------------------------------------------------------------
# Pure parsing
# --------------------------------------------------------------------------


def parse_promotions(
    log_text: str, filename: str, major: int, minor: int
) -> dict[str, datetime]:
    """Map own-minor version → UTC committer date of the first-parent commit
    that first adds it.

    ``log_text`` is ``git log --first-parent --diff-merges=first-parent
    --reverse -p --format=@@COMMIT@@ %H %cI`` output (oldest first): only
    master's first-parent commits, a merge diffed against its first parent,
    so the commit that "adds" a line is the one that landed it on master. Only hunks of ``channels/<filename>``
    count, so a commit that promotes many channels is safe even if its diff
    is not path-limited.
    """
    target = f"{CHANNELS_PATH}/{filename}"
    found: dict[str, datetime] = {}
    when: datetime | None = None
    in_target = False
    for line in log_text.splitlines():
        if line.startswith(COMMIT_MARKER):
            parts = line.split()
            when = datetime.fromisoformat(parts[2]).astimezone(timezone.utc)
            in_target = False
            continue
        header = _DIFF_HEADER_RE.match(line)
        if header:
            in_target = header.group(2) == target
            continue
        if not in_target or when is None:
            continue
        if not line.startswith("+") or line.startswith("+++"):
            continue
        item = _ITEM_RE.match(line[1:])
        if not item:
            continue
        version = item.group(1)
        key = _version_key(version)
        if key is None or key[:2] != (major, minor):
            continue
        found.setdefault(version, when)
    return found


def channel_versions_at_head(text: str, major: int, minor: int) -> set[str]:
    """Own-minor versions listed in a channel file's current text."""
    out: set[str] = set()
    for line in text.splitlines():
        item = _ITEM_RE.match(line.strip())
        if not item:
            continue
        key = _version_key(item.group(1))
        if key is not None and key[:2] == (major, minor):
            out.add(item.group(1))
    return out


def title_matches(version: str, titles: list[str]) -> bool:
    """True if any title names exactly ``version`` (4.20.4 ≠ 4.20.49)."""
    pattern = re.compile(rf"(?<![\d.]){re.escape(version)}(?![\d])")
    return any(pattern.search(t or "") for t in titles)


@dataclass
class Channel:
    filename: str
    major: int
    minor: int
    promotions: dict[str, datetime]
    at_head: set[str]

    @property
    def minor_str(self) -> str:
        return f"{self.major}.{self.minor}"


@dataclass
class ChannelStats:
    promoted: int = 0
    to_write: int = 0
    skipped_existing: int = 0
    skipped_title: int = 0
    skipped_pulled: int = 0


@dataclass
class Plan:
    rows: list[dict] = field(default_factory=list)
    per_channel: dict[str, ChannelStats] = field(default_factory=dict)

    def total(self, attr: str) -> int:
        return sum(getattr(s, attr) for s in self.per_channel.values())


def build_row(channel: Channel, version: str, published_at: datetime) -> dict:
    article = _promotion_article(
        channel.filename, channel.minor_str, version, None, published_at
    )
    row = article.to_dict()
    row["created_at"] = row["published_at"]
    row["notified"] = True
    return row


def plan_rows(
    channels: list[Channel],
    since: datetime,
    existing_urls: set[str],
    ocp_titles: list[str],
) -> Plan:
    """Decide which rows to write. Never touches the network."""
    plan = Plan()
    for ch in channels:
        stats = ChannelStats()
        plan.per_channel[ch.minor_str] = stats
        last_ts: datetime | None = None
        for version in sorted(ch.promotions, key=_version_key):
            ts = ch.promotions[version]
            if ts < since:
                continue
            stats.promoted += 1
            if version not in ch.at_head:
                stats.skipped_pulled += 1
                continue
            row = build_row(ch, version, ts)
            if row["url"] in existing_urls:
                stats.skipped_existing += 1
                continue
            if title_matches(version, ocp_titles):
                stats.skipped_title += 1
                continue
            # Two versions promoted in one commit: the newer sorts first.
            if last_ts is not None and ts <= last_ts:
                ts = last_ts + timedelta(seconds=1)
                row = build_row(ch, version, ts)
            last_ts = ts
            stats.to_write += 1
            plan.rows.append(row)
    return plan


def write_rows(
    client, rows: list[dict], batch: int = BATCH_SIZE
) -> tuple[int, list[str]]:
    """Insert-only upsert in chunks. Returns (rows sent, one error per failed
    chunk). A failed chunk doesn't stop the rest."""
    sent = 0
    errors: list[str] = []
    for i in range(0, len(rows), batch):
        chunk = rows[i : i + batch]
        try:
            client.client.table("articles").upsert(
                chunk, on_conflict="url", ignore_duplicates=True
            ).execute()
            sent += len(chunk)
            print(f"  wrote batch {i // batch + 1}: {len(chunk)} rows")
        except Exception as e:  # noqa: BLE001 - report every failed chunk
            errors.append(f"batch {i // batch + 1} ({len(chunk)} rows): {e}")
    return sent, errors


# --------------------------------------------------------------------------
# I/O
# --------------------------------------------------------------------------


def _git(repo_dir: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(repo_dir), *args],
        check=True,
        capture_output=True,
        text=True,
    ).stdout


def ensure_repo(repo_dir: Path) -> None:
    if (repo_dir / ".git").is_dir():
        _git(repo_dir, "fetch", "--quiet", "origin")
        _git(repo_dir, "reset", "--quiet", "--hard", "origin/master")
    else:
        repo_dir.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            ["git", "clone", "--quiet", REPO_URL, str(repo_dir)], check=True
        )


def load_channels(repo_dir: Path) -> list[Channel]:
    names = os.listdir(repo_dir / CHANNELS_PATH)
    channels: list[Channel] = []
    for filename in _select_stable_channels(names):
        match = STABLE_CHANNEL_RE.match(filename)
        major, minor = int(match.group("major")), int(match.group("minor"))
        log = _git(
            repo_dir,
            "log",
            "--first-parent",
            "--diff-merges=first-parent",
            "--reverse",
            "-p",
            f"--format={COMMIT_MARKER} %H %cI",
            "--",
            f"{CHANNELS_PATH}/{filename}",
        )
        head = (repo_dir / CHANNELS_PATH / filename).read_text()
        channels.append(
            Channel(
                filename=filename,
                major=major,
                minor=minor,
                promotions=parse_promotions(log, filename, major, minor),
                at_head=channel_versions_at_head(head, major, minor),
            )
        )
    return channels


def _paged(query_fn) -> list[dict]:
    rows, start = [], 0
    while True:
        page = query_fn().range(start, start + 999).execute().data or []
        rows += page
        if len(page) < 1000:
            return rows
        start += 1000


def load_existing(client) -> tuple[set[str], list[str]]:
    """(urls under the cincinnati repo, titles of all OCP Versions rows)."""
    table = lambda: client.client.table("articles")  # noqa: E731
    urls = {
        r["url"]
        for r in _paged(
            lambda: table().select("url").like("url", f"{URL_PREFIX}%")
        )
    }
    titles = [
        r["title"]
        for r in _paged(
            lambda: table().select("title").eq("source", "OCP Versions")
        )
    ]
    return urls, titles


# --------------------------------------------------------------------------
# Entrypoint
# --------------------------------------------------------------------------


def _parse_since(value: str) -> datetime:
    d = date.fromisoformat(value)
    return datetime(d.year, d.month, d.day, tzinfo=timezone.utc)


def _print_plan(plan: Plan, since: datetime) -> None:
    print(f"\nPromotions since {since.date().isoformat()} (UTC), per channel:")
    print(
        f"  {'channel':8} {'promoted':>8} {'write':>6} {'exists':>7} "
        f"{'title':>6} {'pulled':>7}"
    )
    for minor, s in plan.per_channel.items():
        print(
            f"  {minor:8} {s.promoted:8} {s.to_write:6} {s.skipped_existing:7} "
            f"{s.skipped_title:6} {s.skipped_pulled:7}"
        )
    print(
        f"\nTOTAL to write={plan.total('to_write')} "
        f"skipped(existing)={plan.total('skipped_existing')} "
        f"skipped(title match)={plan.total('skipped_title')} "
        f"skipped(pulled)={plan.total('skipped_pulled')}"
    )
    rows = sorted(plan.rows, key=lambda r: r["published_at"])
    if not rows:
        return

    def show(label: str, sample: list[dict]) -> None:
        print(f"\n--- {label} ---")
        for r in sample:
            print(f"  {r['published_at']}  {r['title']}  {r['url']}")

    show("first 10 (oldest)", rows[:10])
    if len(rows) > 10:
        show("last 10 (newest)", rows[-10:])


def main(argv: list[str] | None = None, client=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--commit", action="store_true", help="actually write")
    parser.add_argument(
        "--since",
        type=_parse_since,
        default=None,
        help="YYYY-MM-DD, UTC (default: 365 days ago)",
    )
    parser.add_argument("--repo-dir", type=Path, default=DEFAULT_REPO_DIR)
    args = parser.parse_args(argv)
    since = args.since or (
        datetime.now(timezone.utc).replace(
            hour=0, minute=0, second=0, microsecond=0
        )
        - timedelta(days=365)
    )

    t0 = time.monotonic()
    ensure_repo(args.repo_dir)
    t1 = time.monotonic()
    channels = load_channels(args.repo_dir)
    t2 = time.monotonic()
    print(
        f"Repo {args.repo_dir}: clone/fetch {t1 - t0:.1f}s, "
        f"git log of {len(channels)} channels {t2 - t1:.1f}s"
    )

    if client is None:
        from scraper.supabase_client import SupabaseClient

        client = SupabaseClient()
    existing_urls, ocp_titles = load_existing(client)
    print(
        f"Existing: {len(existing_urls)} cincinnati urls, "
        f"{len(ocp_titles)} 'OCP Versions' titles"
    )

    plan = plan_rows(channels, since, existing_urls, ocp_titles)
    _print_plan(plan, since)

    if not args.commit:
        print("\nDRY RUN — nothing was written. Re-run with --commit to apply.")
        return 0

    print(f"\nCommitting {len(plan.rows)} rows (ON CONFLICT url DO NOTHING)...")
    sent, errors = write_rows(client, plan.rows)
    print(
        f"Done. sent={sent} (a url that appeared since the read is a "
        f"silent no-op) write_errors={len(errors)}"
    )
    for e in errors:
        print(f"  ERROR {e}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
