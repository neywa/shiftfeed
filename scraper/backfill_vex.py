"""
Measure Red Hat's full CSAF VEX set: stream the weekly archive through the VEX
parser and print a report.

Local-only and read-only. It writes NOTHING to Supabase and imports no
Supabase client. There is deliberately no ``--commit`` flag in this phase:
the report exists to decide the schema, the rollup rule, the operator list and
the push volume from real data, before anything is stored.

    python -m scraper.backfill_vex                         # latest archive
    python -m scraper.backfill_vex --limit 2000            # quick smoke run
    python -m scraper.backfill_vex --json-out vex_report.json
    python -m scraper.backfill_vex --archive PATH          # a local .tar.zst

Without ``--archive`` it reads ``archive_latest.txt``, downloads the named
archive (~430 MB) into ``~/.cache/shiftfeed/``, checks it against the
published ``.sha256``, and reuses the cached copy on later runs once it
verifies.

The archive is read as a stream (zstandard + ``tarfile`` mode ``"r|"``), one
member at a time, and never extracted to disk. Needs the ``backfill`` extra:
``pip install -e "scraper/[backfill]"``.
"""

from __future__ import annotations

import argparse
import hashlib
import heapq
import json
import logging
import os
import resource
import statistics
import sys
import tarfile
import time
from collections import Counter, defaultdict
from collections.abc import Iterator
from datetime import datetime, timezone
from pathlib import Path
from typing import IO, Any

from scraper.sources.vex.parser import (
    StreamStatus,
    VexParseError,
    _walk_products,
    parse_vex_or_raise,
    rollup,
)
from scraper.sources.vex.products import FAMILY_CPE_PREFIXES

VEX_BASE_URL = "https://security.access.redhat.com/data/csaf/v2/vex/"
OCP_FAMILY = "OpenShift Container Platform"
_REDHAT_CPE = "cpe:/a:redhat:"
# Product tokens (the CPE part after cpe:/a:redhat:) the products table covers.
_KNOWN_TOKENS = frozenset(
    prefix[len(_REDHAT_CPE):].rstrip(":")
    for prefixes in FAMILY_CPE_PREFIXES.values()
    for prefix in prefixes
)
_HIGHLIGHT_WORDS = (
    "openshift", "operator", "ocp", "rhacm", "odf", "serverless",
    "devspaces", "ai",
)
_PRINT_TOP_TOKENS = 80
_MAX_FAILURES_LISTED = 20
_PROGRESS_EVERY = 10_000

_logger = logging.getLogger("scraper.backfill_vex")


# ------------------------------------------------------------ the archive


def _require_zstandard():
    try:
        import zstandard
    except ImportError:
        sys.exit(
            "backfill_vex needs zstandard, which is an optional extra.\n"
            '    pip install -e "scraper/[backfill]"'
        )
    return zstandard


def default_cache_dir() -> Path:
    base = os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache"
    return Path(base) / "shiftfeed"


def _sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        while chunk := fh.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def ensure_archive(cache_dir: Path) -> Path:
    """The latest archive in the cache, downloaded and verified if needed."""
    import httpx

    with httpx.Client(timeout=60, follow_redirects=True) as client:
        name = client.get(VEX_BASE_URL + "archive_latest.txt").raise_for_status()
        name = name.text.strip()
        if "/" in name or not name.endswith(".tar.zst"):
            raise RuntimeError(f"unexpected archive name {name!r}")
        expected = (
            client.get(VEX_BASE_URL + name + ".sha256")
            .raise_for_status()
            .text.split()[0]
            .lower()
        )

        cache_dir.mkdir(parents=True, exist_ok=True)
        target = cache_dir / name
        if target.exists():
            if _sha256_of(target) == expected:
                print(f"Using cached {target} (sha256 verified)", file=sys.stderr)
                return target
            print(f"Cached {target} fails sha256, downloading again",
                  file=sys.stderr)
            target.unlink()

        partial = cache_dir / (name + ".part")
        digest = hashlib.sha256()
        print(f"Downloading {VEX_BASE_URL + name} -> {target}", file=sys.stderr)
        try:
            with client.stream("GET", VEX_BASE_URL + name, timeout=300) as resp:
                resp.raise_for_status()
                with partial.open("wb") as out:
                    for chunk in resp.iter_bytes(1 << 20):
                        digest.update(chunk)
                        out.write(chunk)
            if digest.hexdigest() != expected:
                raise RuntimeError(
                    f"sha256 mismatch for {name}: got {digest.hexdigest()}, "
                    f"expected {expected}"
                )
        except BaseException:
            partial.unlink(missing_ok=True)
            raise
        partial.rename(target)
        return target


def iter_members(
    fileobj: IO[bytes], limit: int | None = None
) -> Iterator[tuple[str, int, bytes]]:
    """(path, size, bytes) for each .json member of a tar.zst stream.

    One member is in memory at a time. ``limit`` caps the .json members read.
    """
    zstandard = _require_zstandard()
    reader = zstandard.ZstdDecompressor().stream_reader(fileobj)
    seen = 0
    with tarfile.open(fileobj=reader, mode="r|") as tar:
        for member in tar:
            # Stream mode still appends every TarInfo to tar.members; over
            # ~300k members that list is the only unbounded allocation.
            tar.members = []
            if not member.isfile() or not member.name.endswith(".json"):
                continue
            if limit is not None and seen >= limit:
                break
            seen += 1
            handle = tar.extractfile(member)
            if handle is None:
                continue
            yield member.name, member.size, handle.read()


# ------------------------------------------------------------- the report


def _month(dt: datetime) -> str:
    return f"{dt.year:04d}-{dt.month:02d}"


def _last_months(now: datetime, count: int) -> list[str]:
    """``count`` months ending with ``now``'s month, oldest first."""
    year, month = now.year, now.month
    out = []
    for _ in range(count):
        out.append(f"{year:04d}-{month:02d}")
        month -= 1
        if month == 0:
            year, month = year - 1, 12
    return out[::-1]


def _redhat_cpe_tokens(doc: Any) -> set[str]:
    tokens = set()
    try:
        branches = doc["product_tree"]["branches"]
    except (KeyError, TypeError):
        return tokens
    for product in _walk_products(branches):
        cpe = product.get("product_identification_helper", {}).get("cpe") or ""
        if cpe.startswith(_REDHAT_CPE):
            tokens.add(cpe[len(_REDHAT_CPE):].split(":", 1)[0])
    return tokens


def _non_major_rollup(streams: tuple[StreamStatus, ...]) -> str:
    return rollup(s for s in streams if not s.major_only)


class VexReport:
    """Aggregates parsed VEX documents. Pure: no I/O, no clock."""

    def __init__(self) -> None:
        self.files_read = 0
        self.failures: list[tuple[str, str]] = []
        self.failure_count = 0
        self.in_scope = 0
        self.families: Counter[str] = Counter()
        self.family_years: dict[str, Counter[int]] = defaultdict(Counter)
        self.severity: Counter[str] = Counter()
        self.raw_aggregate: Counter[str] = Counter()
        self.rollup_with_major: Counter[str] = Counter()
        self.rollup_without_major: Counter[str] = Counter()
        self.only_major_rows = 0
        self.stream_status: Counter[str] = Counter()
        self.with_major_row = 0
        self.major_only_sole_unfixed = 0
        self.flip_full_to_partial = 0
        self.stream_rows = 0
        self.components: set[str] = set()
        self.streams_per_cve: list[int] = []
        self.components_per_stream: list[int] = []
        self.rhsa: set[str] = set()
        # (cve id, public month or None, severity)
        self.dated: list[tuple[str, str | None, str | None]] = []
        self.kernel: list[tuple[str, str | None]] = []
        self.kernel_or_coreos: list[tuple[str, str | None]] = []
        self.unmapped: Counter[str] = Counter()
        self._largest: list[tuple[int, str]] = []

    def add(self, path: str, size: int, raw: bytes) -> None:
        self.files_read += 1
        try:
            doc = json.loads(raw)
        except ValueError as exc:
            self._fail(path, f"JSON: {exc}")
            return
        for token in _redhat_cpe_tokens(doc):
            if token not in _KNOWN_TOKENS:
                self.unmapped[token] += 1
        try:
            result = parse_vex_or_raise(doc)
        except VexParseError as exc:
            self._fail(path, str(exc))
            return
        if result is None:
            return

        cve, streams = result.cve, result.streams
        self.in_scope += 1
        year = cve.public_date.year if cve.public_date else None
        for family in {s.family for s in streams}:
            self.families[family] += 1
            if year is not None:
                self.family_years[family][year] += 1

        self.severity[cve.severity or "(none)"] += 1
        aggregate = (doc.get("document", {}).get("aggregate_severity") or {})
        self.raw_aggregate[
            str(aggregate.get("text") or "(missing)").strip().lower()
        ] += 1

        with_major, without_major = rollup(streams), _non_major_rollup(streams)
        self.rollup_with_major[with_major] += 1
        self.rollup_without_major[without_major] += 1
        if all(s.major_only for s in streams):
            self.only_major_rows += 1
        if any(s.major_only for s in streams):
            self.with_major_row += 1
            unfixed = [s for s in streams if s.status != "fixed"]
            if unfixed and all(s.major_only for s in unfixed):
                self.major_only_sole_unfixed += 1
        # Identical to "some non-major row exists, every non-major row is
        # fixed, and a major-only row is not": the CVEs the flag changes.
        if without_major == "full" and with_major == "partial":
            self.flip_full_to_partial += 1

        self.streams_per_cve.append(len(streams))
        for s in streams:
            self.stream_rows += 1
            self.stream_status[s.status] += 1
            self.components.update(s.components)
            self.components_per_stream.append(len(s.components))
            self.rhsa.update(a for a in s.advisories if a.startswith("RHSA-"))

        month = _month(cve.public_date) if cve.public_date else None
        self.dated.append((cve.cve_id, month, cve.severity))
        ocp_components = [
            c for s in streams if s.family == OCP_FAMILY for c in s.components
        ]
        if any("kernel" in c or "rhcos" in c for c in ocp_components):
            self.kernel.append((cve.cve_id, month))
        # RHCOS images are also named "ose-rhel-coreos-9", without "rhcos",
        # and those are what sits on the unfixed major-only streams.
        if any(
            "kernel" in c or "rhcos" in c or "coreos" in c
            for c in ocp_components
        ):
            self.kernel_or_coreos.append((cve.cve_id, month))

        entry = (size, path)
        if len(self._largest) < 10:
            heapq.heappush(self._largest, entry)
        else:
            heapq.heappushpop(self._largest, entry)

    def _fail(self, path: str, error: str) -> None:
        self.failure_count += 1
        if len(self.failures) < _MAX_FAILURES_LISTED:
            self.failures.append((path, error))

    def to_dict(self, now: datetime) -> dict[str, Any]:
        years = list(range(now.year - 4, now.year + 1))
        months = _last_months(now, 12)
        month_set = set(months)

        def per_month(rows) -> dict[str, int]:
            counts = Counter(m for m in rows if m in month_set)
            return {m: counts[m] for m in months}

        def median(values: list[int]) -> float | None:
            return statistics.median(values) if values else None

        kernel_ids = sorted(cve for cve, _ in self.kernel)
        return {
            "a_overview": {
                "files_read": self.files_read,
                "parse_failures": self.failure_count,
                "parse_failure_examples": [
                    {"path": p, "error": e} for p, e in self.failures
                ],
                "in_scope_cves": self.in_scope,
            },
            "b_families": {
                "per_family": dict(self.families.most_common()),
                "per_family_year": {
                    family: {str(y): self.family_years[family][y] for y in years}
                    for family, _ in self.families.most_common()
                },
            },
            "c_severity": {
                "parsed": dict(self.severity.most_common()),
                "unrecognised_or_missing": self.severity["(none)"],
                "raw_aggregate_severity": dict(self.raw_aggregate.most_common()),
            },
            "d_rollup": {
                "include_major_only_true": dict(
                    self.rollup_with_major.most_common()
                ),
                "include_major_only_false": dict(
                    self.rollup_without_major.most_common()
                ),
                "cves_with_only_major_only_rows": self.only_major_rows,
                "stream_status": dict(self.stream_status.most_common()),
            },
            "e_major_only": {
                "cves_with_major_only_row": self.with_major_row,
                # Includes CVEs with no fixed row at all, which are "none"
                # either way; the next count excludes them.
                "major_only_rows_are_only_non_fixed_rows":
                    self.major_only_sole_unfixed,
                "flag_flips_full_to_partial": self.flip_full_to_partial,
            },
            "f_sizes": {
                "stream_rows": self.stream_rows,
                "distinct_components": len(self.components),
                "streams_per_cve_max": max(self.streams_per_cve, default=None),
                "streams_per_cve_median": median(self.streams_per_cve),
                "components_per_stream_max": max(
                    self.components_per_stream, default=None
                ),
                "components_per_stream_median": median(
                    self.components_per_stream
                ),
                "distinct_rhsa_ids": len(self.rhsa),
            },
            "g_push_volume": {
                "all": per_month(m for _, m, _ in self.dated),
                "critical_important": per_month(
                    m for _, m, sev in self.dated
                    if sev in ("critical", "important")
                ),
            },
            "h_kernel_rhcos": {
                "ocp_cves": len(self.kernel),
                "per_month": per_month(m for _, m in self.kernel),
                "examples": kernel_ids[:5],
                "ocp_cves_also_matching_coreos": len(self.kernel_or_coreos),
                "per_month_also_matching_coreos": per_month(
                    m for _, m in self.kernel_or_coreos
                ),
            },
            "i_unmapped_cpe_tokens": dict(
                sorted(self.unmapped.items(), key=lambda kv: (-kv[1], kv[0]))
            ),
            "j_largest_in_scope_files": [
                {"path": p, "size": s}
                for s, p in sorted(self._largest, reverse=True)
            ],
        }


# ------------------------------------------------------------ the printout


def _table(rows: dict[str, Any], indent: str = "  ") -> list[str]:
    if not rows:
        return [f"{indent}(none)"]
    width = max(len(str(k)) for k in rows)
    return [f"{indent}{str(k):<{width}}  {v}" for k, v in rows.items()]


def format_report(report: dict[str, Any]) -> str:
    out: list[str] = []
    meta, a = report.get("meta", {}), report["a_overview"]
    out.append("=" * 72)
    out.append("VEX archive report")
    out.append("=" * 72)
    out += _table(meta)
    out.append("")
    out.append("a. Overview")
    out += _table({k: v for k, v in a.items() if k != "parse_failure_examples"})
    for f in a["parse_failure_examples"]:
        out.append(f"    FAIL {f['path']}: {f['error']}")

    b = report["b_families"]
    out += ["", "b. In-scope CVEs per family"]
    out += _table(b["per_family"])
    out.append("   per family x public year")
    years = next(iter(b["per_family_year"].values()), {}).keys()
    if years:
        width = max(len(f) for f in b["per_family_year"])
        out.append("  " + " " * width + "".join(f"{y:>7}" for y in years))
        for family, counts in b["per_family_year"].items():
            out.append(
                f"  {family:<{width}}"
                + "".join(f"{counts[y]:>7}" for y in years)
            )

    c = report["c_severity"]
    out += ["", "c. Severity (parsed, Red Hat words)"]
    out += _table(c["parsed"])
    out.append(f"  unrecognised or missing: {c['unrecognised_or_missing']}")
    out.append("   raw aggregate_severity text")
    out += _table(c["raw_aggregate_severity"], "    ")

    d = report["d_rollup"]
    out += ["", "d. Fix rollup"]
    out.append("   include_major_only=True (current rule)")
    out += _table(d["include_major_only_true"], "    ")
    out.append("   include_major_only=False")
    out += _table(d["include_major_only_false"], "    ")
    out.append(
        "  CVEs whose rows are all major-only (no rows once dropped): "
        f"{d['cves_with_only_major_only_rows']}"
    )
    out.append("   stream status (all rows)")
    out += _table(d["stream_status"], "    ")

    out += ["", "e. Major-only analysis"]
    out += _table(report["e_major_only"])

    out += ["", "f. Sizes"]
    out += _table(report["f_sizes"])

    g = report["g_push_volume"]
    out += ["", "g. Push volume: in-scope CVEs per month (public_date)"]
    out.append(f"  {'month':<8}  {'all':>6}  {'crit+imp':>8}")
    for month, count in g["all"].items():
        out.append(
            f"  {month:<8}  {count:>6}  {g['critical_important'][month]:>8}"
        )

    h = report["h_kernel_rhcos"]
    out += ["", "h. OCP CVEs with a kernel/rhcos component"]
    out.append(f"  total: {h['ocp_cves']}")
    out += _table(h["per_month"])
    out.append(f"  examples: {', '.join(h['examples']) or '(none)'}")
    out.append(
        "  also matching 'coreos' (ose-rhel-coreos-N images): "
        f"{h['ocp_cves_also_matching_coreos']}"
    )
    out += _table(h["per_month_also_matching_coreos"])

    tokens = report["i_unmapped_cpe_tokens"]
    shown = dict(list(tokens.items())[:_PRINT_TOP_TOKENS])
    extra = {
        t: n for t, n in tokens.items()
        if t not in shown and any(w in t for w in _HIGHLIGHT_WORDS)
    }
    out += ["", f"i. Unmapped cpe:/a:redhat:<token> ({len(tokens)} tokens, "
            f"CVE counts; top {_PRINT_TOP_TOKENS})"]
    out += _table(shown)
    out.append(f"   beyond top {_PRINT_TOP_TOKENS}, matching "
               f"{'/'.join(_HIGHLIGHT_WORDS)}")
    out += _table(extra, "    ")

    out += ["", "j. Largest in-scope VEX files"]
    for f in report["j_largest_in_scope_files"]:
        out.append(f"  {f['size']:>10,}  {f['path']}")
    return "\n".join(out)


# ------------------------------------------------------------------ main


def _peak_rss_mb() -> float:
    # ru_maxrss is KiB on Linux.
    return round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024, 1)


def scan(fileobj: IO[bytes], limit: int | None = None) -> VexReport:
    report = VexReport()
    for path, size, raw in iter_members(fileobj, limit):
        report.add(path, size, raw)
        if report.files_read % _PROGRESS_EVERY == 0:
            print(
                f"  {report.files_read:,} files, {report.in_scope:,} in scope",
                file=sys.stderr,
            )
    return report


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--archive", type=Path,
                        help="local .tar.zst; default: download the latest")
    parser.add_argument("--limit", type=int,
                        help="read at most N .json members (smoke run)")
    parser.add_argument("--json-out", type=Path,
                        help="also write the report as JSON here")
    parser.add_argument("--cache-dir", type=Path, default=default_cache_dir(),
                        help="download cache (default: %(default)s)")
    parser.add_argument("--verbose", action="store_true",
                        help="show the parser's per-document warnings")
    args = parser.parse_args(argv)

    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    if not args.verbose:
        # Thousands of "no recognised severity" warnings otherwise; they are
        # counted in section c instead.
        logging.getLogger("scraper.sources.vex").setLevel(logging.ERROR)

    _require_zstandard()
    archive = args.archive or ensure_archive(args.cache_dir)

    started = time.monotonic()
    with archive.open("rb") as fh:
        report = scan(fh, args.limit)
    runtime = time.monotonic() - started

    data = report.to_dict(datetime.now(timezone.utc))
    data = {
        "meta": {
            "archive": archive.name,
            "limit": args.limit,
            "runtime_seconds": round(runtime, 1),
            "peak_rss_mb": _peak_rss_mb(),
            "generated_at": datetime.now(timezone.utc).isoformat(
                timespec="seconds"
            ),
        },
        **data,
    }
    print(format_report(data))
    if args.json_out:
        args.json_out.write_text(json.dumps(data, indent=2) + "\n", "utf-8")
        print(f"\nJSON written to {args.json_out}", file=sys.stderr)


if __name__ == "__main__":
    main()
