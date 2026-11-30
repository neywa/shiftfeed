"""OCP lifecycle dates from Red Hat's Product Life Cycle API.

Enriches existing ``ocp_versions`` rows with the support phases Red Hat
publishes for each OpenShift minor. Rows are never created here — which
minors exist (and their ``latest_stable``) is owned by ``ocp_versions.py``.

Supabase columns (added by app/lib/sql/phase7_ocp_lifecycle.sql; the table
and its ``"public read ocp_versions"`` select policy already existed):

  ga                  date         -- "General availability" phase date
  is_eus              boolean      -- eus_end is not null
  full_support_end    date         -- "Full support" end
  maintenance_end     date         -- "Maintenance support" end
  eus_end             date         -- max of "Extended update support",
                                   -- "... Term 2" and "... Term 3" ends
  lifecycle_synced_at timestamptz  -- when the lifecycle values last CHANGED

Rows are written with ``.update().eq("minor_version", m)``, never upsert,
and the payload never includes ``updated_at`` or ``latest_stable``:
``updated_at`` drives "Updated X ago" on the app's version cards and means
"new stable release", not "Red Hat edited a date".

A row whose stored lifecycle values already equal the API's is skipped, so a
steady-state hourly run writes nothing. ``lifecycle_synced_at`` is therefore
the time of the last lifecycle *change*, not the last time we checked.

``fetch_ocp_lifecycles`` never raises: fetch, parse and read failures are
logged and return 0; per-row write failures are logged and the loop moves on.
"""

from __future__ import annotations

import json
import logging
import re
from dataclasses import dataclass
from datetime import date, datetime, timezone
from typing import Any

from scraper.sources.safe_fetch import fetch_feed_bytes

_logger = logging.getLogger(__name__)

LIFECYCLE_API_URL = (
    "https://access.redhat.com/product-life-cycles/api/v1/products"
    "?name=Red%20Hat%20OpenShift%20Container%20Platform"
)
PRODUCT_NAME = "Red Hat OpenShift Container Platform"

GA_PHASE = "General availability"
FULL_PHASE = "Full support"
MAINT_PHASE = "Maintenance support"
# eus_end is the max across all three terms. To show only the base EUS
# term instead, reduce this to ("Extended update support",).
EUS_PHASES = (
    "Extended update support",
    "Extended update support Term 2",
    "Extended update support Term 3",
)

# Real minors only — the API also lists "3" and "4.6 EUS".
_MINOR_RE = re.compile(r"^\d+\.\d+$")

_DATE_COLUMNS = ("ga", "full_support_end", "maintenance_end", "eus_end")
_SELECT_COLUMNS = "minor_version," + ",".join(("is_eus",) + _DATE_COLUMNS)


@dataclass(frozen=True)
class OcpLifecycle:
    minor_version: str
    ga: date
    full_support_end: date
    maintenance_end: date
    eus_end: date | None

    @property
    def is_eus(self) -> bool:
        return self.eus_end is not None


def _parse_date(value: Any) -> date | None:
    """ISO timestamp string → date; ``"N/A"`` / non-string / junk → None."""
    if not isinstance(value, str) or value == "N/A":
        return None
    try:
        return date.fromisoformat(value[:10])
    except ValueError:
        return None


def _find_product(payload: Any) -> dict:
    data = payload.get("data") if isinstance(payload, dict) else None
    if isinstance(data, list):
        for product in data:
            if isinstance(product, dict) and product.get("name") == PRODUCT_NAME:
                return product
    raise ValueError(f"product {PRODUCT_NAME!r} not found in lifecycle payload")


def _phase_dates(phases: Any) -> dict[str, date]:
    dates: dict[str, date] = {}
    if not isinstance(phases, list):
        return dates
    for phase in phases:
        if not isinstance(phase, dict):
            continue
        name = phase.get("name")
        if not isinstance(name, str):
            continue
        parsed = _parse_date(phase.get("end_date"))
        if parsed is not None:
            dates[name] = parsed
    return dates


def parse_ocp_lifecycles(payload: Any) -> list[OcpLifecycle]:
    """Pure parse of the API response. Raises ValueError only when the OCP
    product is missing; every malformed entry below it is skipped."""
    product = _find_product(payload)
    versions = product.get("versions")
    if not isinstance(versions, list):
        _logger.warning("OCP lifecycle: 'versions' is not a list")
        return []

    result: list[OcpLifecycle] = []
    for version in versions:
        if not isinstance(version, dict):
            continue
        name = version.get("name")
        if not isinstance(name, str) or not _MINOR_RE.match(name):
            continue
        dates = _phase_dates(version.get("phases"))
        ga = dates.get(GA_PHASE)
        full = dates.get(FULL_PHASE)
        maint = dates.get(MAINT_PHASE)
        if ga is None or full is None or maint is None:
            _logger.warning(
                "OCP lifecycle: %s missing GA/full/maintenance dates, skipped",
                name,
            )
            continue
        eus_dates = [dates[p] for p in EUS_PHASES if p in dates]
        result.append(
            OcpLifecycle(
                minor_version=name,
                ga=ga,
                full_support_end=full,
                maintenance_end=maint,
                eus_end=max(eus_dates) if eus_dates else None,
            )
        )
    return result


def _to_row(lc: OcpLifecycle) -> dict[str, Any]:
    return {
        "ga": lc.ga.isoformat(),
        "is_eus": lc.is_eus,
        "full_support_end": lc.full_support_end.isoformat(),
        "maintenance_end": lc.maintenance_end.isoformat(),
        "eus_end": lc.eus_end.isoformat() if lc.eus_end else None,
    }


def _stored_row(row: dict) -> dict[str, Any]:
    """Stored values normalised to ``_to_row``'s shape for comparison."""
    normalised: dict[str, Any] = {"is_eus": row.get("is_eus")}
    for col in _DATE_COLUMNS:
        value = row.get(col)
        normalised[col] = str(value)[:10] if value is not None else None
    return normalised


def fetch_ocp_lifecycles(supabase_client) -> int:
    """Sync lifecycle dates onto existing ``ocp_versions`` rows.

    Returns the number of rows written. Never raises."""
    try:
        raw = fetch_feed_bytes(LIFECYCLE_API_URL)
        lifecycles = parse_ocp_lifecycles(json.loads(raw))

        result = (
            supabase_client.client.table("ocp_versions")
            .select(_SELECT_COLUMNS)
            .execute()
        )
        stored = {
            row["minor_version"]: row
            for row in (result.data or [])
            if isinstance(row, dict) and isinstance(row.get("minor_version"), str)
        }

        written = 0
        for lc in lifecycles:
            existing = stored.get(lc.minor_version)
            if existing is None:
                continue  # never create rows — ocp_versions.py owns them
            row = _to_row(lc)
            if _stored_row(existing) == row:
                continue
            payload = {
                **row,
                "lifecycle_synced_at": datetime.now(timezone.utc).isoformat(),
            }
            try:
                (
                    supabase_client.client.table("ocp_versions")
                    .update(payload)
                    .eq("minor_version", lc.minor_version)
                    .execute()
                )
                written += 1
            except Exception:
                _logger.exception(
                    "OCP lifecycle: failed to update %s", lc.minor_version
                )
        return written
    except Exception:
        _logger.exception("OCP lifecycle sync failed")
        return 0
