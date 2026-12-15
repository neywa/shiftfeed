import base64
import os
import re
import time
from datetime import datetime, timedelta, timezone

import httpx
import yaml

from scraper.models import Article

# Supabase table setup (run once in the Supabase SQL editor):
#
#   create table if not exists ocp_versions (
#     id uuid primary key default gen_random_uuid(),
#     minor_version text not null unique,
#     latest_stable text not null,
#     updated_at timestamptz default now()
#   );
#
#   alter table ocp_versions enable row level security;
#   create policy "public read ocp_versions" on ocp_versions
#     for select using (true);
#
# Lifecycle columns — added by app/lib/sql/phase7_ocp_lifecycle.sql, filled
# by scraper/sources/ocp_lifecycles.py (never written here):
#
#   ga                  date         -- General availability date
#   is_eus              boolean      -- true when any EUS term is dated
#   full_support_end    date
#   maintenance_end     date
#   eus_end             date         -- max of EUS terms 1-3, else null
#   lifecycle_synced_at timestamptz  -- last lifecycle *change*; updated_at
#                                    -- stays owned by this module

CINCINNATI_REPO = "openshift/cincinnati-graph-data"
CHANNELS_PATH = "channels"
GITHUB_API = "https://api.github.com"

# Channel filenames (`stable-4.22.yaml`, `stable-5.0.yaml`, `stable-10.1.yaml`)
# and release versions (`4.22.3`, `5.0.1`). `\d+` for the major so 10+ works.
STABLE_CHANNEL_RE = re.compile(r"^stable-(?P<major>\d+)\.(?P<minor>\d+)\.yaml$")
OCP_RELEASE_RE = re.compile(
    r"^(?P<major>\d+)\.(?P<minor>\d+)\.(?P<patch>\d+)$"
)

# A channel file lists its own minor's versions *and* older minors' versions
# (upgrade sources: stable-4.20.yaml carries 4.18.x and 4.19.x), and Red Hat
# can skip versions (4.20.47 was never promoted). So "latest" is the max of the
# channel's own-minor versions by (major, minor, patch) tuple, never file order
# and never a string comparison (4.20.9 < 4.20.10).
#
# A run emits one promotion article per own-minor version newer than the
# stored latest_stable, ascending, so a scraper outage that spans two
# promotions still announces both. Over this cap (or when the stored value
# doesn't parse) only the newest is announced and the rest are logged as
# skipped, so a long outage can't flood the feed or the `releases` push.
MAX_PROMOTIONS_PER_RUN = 5

# Only track versions still receiving updates. Every major above
# ACTIVE_MAJOR_MINIMUM is tracked; within that major, only minors >=
# ACTIVE_4_MINOR_MINIMUM (4.14 is the oldest with active EUS support).
# Update when Red Hat EOLs a version.
# Mirrored by kOcpActiveMajorMinimum / kOcpActive4MinorMinimum in
# app/lib/models/ocp_version.dart — bump both together;
# scraper/tests/test_ocp_versions.py::TestDartContract pins the pair.
ACTIVE_MAJOR_MINIMUM = 4
ACTIVE_4_MINOR_MINIMUM = 14


def is_active_channel(major: int, minor: int) -> bool:
    """Whether OCP ``major.minor`` is still tracked (5.x+, or 4.14+)."""
    if major > ACTIVE_MAJOR_MINIMUM:
        return True
    return major == ACTIVE_MAJOR_MINIMUM and minor >= ACTIVE_4_MINOR_MINIMUM


def _version_key(version: str) -> tuple[int, int, int] | None:
    """``"4.20.9"`` → ``(4, 20, 9)``; ``None`` if it isn't ``X.Y.Z``."""
    match = OCP_RELEASE_RE.match(version.strip())
    if not match:
        return None
    return (
        int(match.group("major")),
        int(match.group("minor")),
        int(match.group("patch")),
    )


def _github_headers() -> dict:
    headers = {
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    }
    token = os.getenv("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


def _select_stable_channels(names: list[str]) -> list[str]:
    """Keep active ``stable-<major>.<minor>.yaml`` names, sorted by
    ``(major, minor)`` ascending (so 4.22 < 5.0 < 10.0)."""
    selected: list[tuple[tuple[int, int], str]] = []
    for name in names:
        match = STABLE_CHANNEL_RE.match(name)
        if not match:
            continue
        key = (int(match.group("major")), int(match.group("minor")))
        if is_active_channel(*key):
            selected.append((key, name))
    selected.sort()
    return [name for _, name in selected]


def _list_stable_channels() -> list[str]:
    """Return active stable channel filenames sorted by (major, minor)."""
    url = f"{GITHUB_API}/repos/{CINCINNATI_REPO}/contents/{CHANNELS_PATH}"
    try:
        response = httpx.get(url, headers=_github_headers(), timeout=10)
        response.raise_for_status()
        files = response.json()
        return _select_stable_channels([f["name"] for f in files])
    except Exception as e:
        print(f"Failed to list stable channels: {e}")
        return []


def _fetch_channel_versions(filename: str) -> list[str]:
    """Fetch a stable-<major>.<minor>.yaml file and return its list of version strings."""
    url = (
        f"{GITHUB_API}/repos/{CINCINNATI_REPO}/contents/"
        f"{CHANNELS_PATH}/{filename}"
    )
    try:
        response = httpx.get(url, headers=_github_headers(), timeout=10)
        if response.status_code == 403:
            print("  Rate limited, waiting 10s and retrying...")
            time.sleep(10)
            response = httpx.get(url, headers=_github_headers(), timeout=10)
        response.raise_for_status()
        data = response.json()
        content = base64.b64decode(data["content"]).decode("utf-8")
        parsed = yaml.safe_load(content)
        if isinstance(parsed, list):
            versions = [str(v) for v in parsed if v]
        elif isinstance(parsed, dict):
            versions = [str(v) for v in parsed.get("versions", []) if v]
        else:
            versions = []
        versions = [v for v in versions if OCP_RELEASE_RE.match(v.strip())]
        return versions
    except Exception as e:
        print(f"Failed to fetch channel {filename}: {e}")
        return []


def _load_known_versions(supabase_client) -> dict[str, str]:
    """Return {minor_version: latest_stable} from the ocp_versions table."""
    try:
        result = (
            supabase_client.client.table("ocp_versions")
            .select("minor_version, latest_stable")
            .execute()
        )
        return {
            row["minor_version"]: row["latest_stable"]
            for row in (result.data or [])
        }
    except Exception as e:
        print(f"Failed to load known versions: {e}")
        return {}


def _save_version(supabase_client, minor: str, latest: str) -> None:
    try:
        supabase_client.client.table("ocp_versions").upsert(
            {
                "minor_version": minor,
                "latest_stable": latest,
                "updated_at": datetime.now(timezone.utc).isoformat(),
            },
            on_conflict="minor_version",
        ).execute()
    except Exception as e:
        print(f"Failed to save version {minor}: {e}")


def _channel_file_url(filename: str, version: str | None = None) -> str:
    """GitHub URL of a channel file, with ``#<version>`` for promotions.

    ``articles.url`` is the global unique key and ``Article.to_dict()`` does
    not send ``notified``. With a bare channel-file URL, every promotion on a
    channel upserts onto the previous promotion's row, which still has
    ``notified=true``, so the ``releases`` push never fires again for that
    channel. The fragment gives each promotion its own row. New-channel
    articles pass no version: the bare URL is already unique per channel, and
    changing it would duplicate the existing rows. GitHub ignores the
    fragment, so the link still opens the channel file.
    """
    url = (
        f"https://github.com/{CINCINNATI_REPO}/blob/master/"
        f"{CHANNELS_PATH}/{filename}"
    )
    return f"{url}#{version}" if version else url


def _promotion_article(
    filename: str,
    minor: str,
    version: str,
    known: str | None,
    published_at: datetime,
) -> Article:
    """One promotion article. ``known`` names the previous stored version in
    the summary; pass ``None`` for the second and later articles of a run."""
    change = f"from {known} to {version}" if known else f"to {version}"
    return Article(
        title=f"OpenShift {version} is now stable",
        url=_channel_file_url(filename, version),
        source="OCP Versions",
        tags=[
            "release",
            "openshift",
            f"ocp-{minor}",
            "stable-channel",
            "update",
        ],
        summary=(
            f"OpenShift {minor} stable channel updated {change}. "
            f"This release has been promoted to the stable channel "
            f"and is recommended for production clusters."
        ),
        published_at=published_at,
    )


def fetch_ocp_version_updates(
    supabase_client, seed_only: bool = False
) -> list[Article]:
    """Return Article objects for newly promoted stable OpenShift versions.

    Per active channel, only the channel's own-minor versions count (the file
    also lists older minors as upgrade sources); latest is their max by
    ``(major, minor, patch)``. A channel with no own-minor version is logged
    and skipped, with no save and no article.

    - New channel (no stored row): one bare-URL article naming latest.
    - Known channel, latest changed: one promotion article per own-minor
      version newer than the stored ``latest_stable``, ascending. Over
      ``MAX_PROMOTIONS_PER_RUN``, or when the stored value doesn't parse, only
      the newest is announced and the skip is logged. If the stored value is
      newer than everything listed (a version pulled from the channel), the
      row is saved and nothing is announced.
    - ``latest_stable`` is saved once per changed channel, as latest.

    All articles of a run share one base timestamp; the i-th article of a
    channel gets base + i seconds, so a newer version always sorts first.

    When ``seed_only`` is True, the ocp_versions table is populated with the
    current latest stable per channel but no articles are returned — used on
    first run to avoid flooding the feed with one article per historical
    channel.
    """
    if seed_only:
        print("Seeding ocp_versions table...")
    else:
        print("Fetching OCP stable channel versions...")

    stable_files = _list_stable_channels()
    if not stable_files:
        print("No stable channel files found.")
        return []

    print(
        f"Found {len(stable_files)} stable channels: "
        f"{[f.replace('.yaml', '') for f in stable_files]}"
    )

    known_versions = (
        {} if seed_only else _load_known_versions(supabase_client)
    )
    new_articles: list[Article] = []
    base_time = datetime.now(timezone.utc)

    for filename in stable_files:
        match = STABLE_CHANNEL_RE.match(filename)
        if not match:
            continue
        major_int = int(match.group("major"))
        minor_int = int(match.group("minor"))
        if not is_active_channel(major_int, minor_int):
            continue
        minor = f"{major_int}.{minor_int}"

        versions = _fetch_channel_versions(filename)
        time.sleep(0.5)
        if not versions:
            print(f"  {minor}: no versions found")
            continue

        own_keys: dict[tuple[int, int, int], str] = {}
        for v in versions:
            key = _version_key(v)
            if key and key[:2] == (major_int, minor_int):
                own_keys[key] = v.strip()
        own = [own_keys[k] for k in sorted(own_keys)]
        if not own:
            print(f"  {minor}: no {minor}.x versions in channel file")
            continue

        latest = own[-1]
        known = known_versions.get(minor)

        print(f"  {minor}: latest={latest}, known={known or 'new channel'}")

        if seed_only:
            _save_version(supabase_client, minor, latest)
            continue

        if known is None:
            _save_version(supabase_client, minor, latest)
            article = Article(
                title=(
                    f"OpenShift {minor} stable channel now available — "
                    f"latest: {latest}"
                ),
                url=_channel_file_url(filename),
                source="OCP Versions",
                tags=["release", "openshift", f"ocp-{minor}", "stable-channel"],
                summary=(
                    f"OpenShift {minor} has appeared in the stable channel. "
                    f"The latest stable release is {latest}. "
                    f"This version is now considered production-ready by "
                    f"Red Hat."
                ),
                published_at=base_time,
            )
            new_articles.append(article)
            print(f"  → NEW CHANNEL: {minor} ({latest})")

        elif latest != known:
            _save_version(supabase_client, minor, latest)
            known_key = _version_key(known)
            if known_key is None:
                to_announce = [latest]
                print(
                    f"  → {minor}: known {known!r} unparseable, "
                    f"announcing newest only"
                )
            else:
                new = [v for v in own if _version_key(v) > known_key]
                if not new:
                    print(
                        f"  → {minor}: stored {known} is newer than every "
                        f"listed version; saved {latest}, no article"
                    )
                    continue
                if len(new) > MAX_PROMOTIONS_PER_RUN:
                    print(
                        f"  → {minor}: {len(new)} new versions, capped at "
                        f"newest; skipped {len(new) - 1}"
                    )
                    to_announce = [new[-1]]
                else:
                    to_announce = new
            for i, version in enumerate(to_announce):
                new_articles.append(
                    _promotion_article(
                        filename,
                        minor,
                        version,
                        known if i == 0 else None,
                        base_time + timedelta(seconds=i),
                    )
                )
                print(f"  → NEW VERSION: {minor}: {known} → {version}")
        else:
            print("  → no change")

    print(f"OCP version updates: {len(new_articles)} new articles")
    return new_articles
