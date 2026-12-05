/// Health of the hourly scrape, as shown by the desktop sidebar's
/// System Status card.
///
/// Health is **derived at render time** from the last successful run and
/// `now`. It is never stored. The card once stored a bucket at fetch
/// time and recomputed the age on every rebuild, so a tab left open
/// overnight showed `ALL SYSTEMS OPERATIONAL` next to `Last scraped 14h ago`.
/// Deriving both from the same `(lastRun, now)` pair means they can't
/// disagree.
library;

import 'dart:async';

enum ScraperHealth { ok, delayed, issue, unknown }

/// pg_cron dispatches the scrape at :05 hourly, so a healthy gap between
/// successful run completions is ~60–80 min. 2h tolerates one missed run.
const Duration kScraperOkMaxAge = Duration(hours: 2);

/// Under this age (and at or over [kScraperOkMaxAge]) the card says DELAYED;
/// at or over it, ISSUE.
const Duration kScraperDelayedMaxAge = Duration(hours: 4);

/// Minimum gap between two GitHub API fetch attempts. Pagination calls
/// `_loadScraperStatus` once per page; this keeps that to one call a minute.
const Duration kScraperStatusMinFetchGap = Duration(seconds: 60);

/// How old the last fetch attempt must be before the periodic tick refetches.
const Duration kScraperStatusRefetchEvery = Duration(minutes: 10);

/// Backstop on a single fetch. The repository has its own 15 s timeout;
/// this guards any fetch function, so a hung one can never hold the
/// in-flight guard for the rest of the session.
const Duration kScraperStatusFetchTimeout = Duration(seconds: 20);

/// How often the card re-renders so the age and bucket advance on their own.
const Duration kScraperStatusTick = Duration(minutes: 1);

/// Age of [lastRun] at [now], clamped to zero for a future timestamp
/// (clock skew between the device and GitHub).
Duration scraperAge(DateTime lastRun, DateTime now) {
  final age = now.difference(lastRun);
  return age.isNegative ? Duration.zero : age;
}

ScraperHealth scraperHealthFor(DateTime? lastRun, DateTime now) {
  if (lastRun == null) return ScraperHealth.unknown;
  final age = scraperAge(lastRun, now);
  if (age < kScraperOkMaxAge) return ScraperHealth.ok;
  if (age < kScraperDelayedMaxAge) return ScraperHealth.delayed;
  return ScraperHealth.issue;
}

String scraperHealthLabel(ScraperHealth health) {
  switch (health) {
    case ScraperHealth.ok:
      return 'ALL SYSTEMS OPERATIONAL';
    case ScraperHealth.delayed:
      return 'SCRAPER DELAYED';
    case ScraperHealth.issue:
      return 'SCRAPER ISSUE';
    case ScraperHealth.unknown:
      return 'STATUS UNKNOWN';
  }
}

String scraperStatusDetail(DateTime? lastRun, DateTime now) {
  if (lastRun == null) {
    return 'Unable to determine last scrape time';
  }
  final age = scraperAge(lastRun, now);
  if (age.inMinutes < 60) {
    return 'Last scraped ${age.inMinutes}m ago · runs every 60 min';
  }
  return 'Last scraped ${age.inHours}h ago · runs every 60 min';
}

/// Merges a fresh fetch result into the held value.
///
/// A failed fetch (`null`) keeps the last-known value: health is derived
/// from age, so a long outage still degrades the card to DELAYED and then
/// ISSUE on its own. An older timestamp than the held one (GitHub caching)
/// is ignored too.
DateTime? mergeLastRun(DateTime? held, DateTime? fetched) {
  if (fetched == null) return held;
  if (held != null && fetched.isBefore(held)) return held;
  return fetched;
}

/// Fetch throttling and last-known-value bookkeeping for the System Status
/// card. Plain Dart with an injected fetch and clock, so it is testable
/// without Supabase, the network or the widget tree.
class ScraperStatusPoller {
  ScraperStatusPoller({
    required Future<DateTime?> Function() fetch,
    DateTime Function()? clock,
    Duration fetchTimeout = kScraperStatusFetchTimeout,
  })  : _fetch = fetch,
        _clock = clock ?? DateTime.now,
        _fetchTimeout = fetchTimeout;

  final Future<DateTime?> Function() _fetch;
  final DateTime Function() _clock;
  final Duration _fetchTimeout;

  /// Last successful scrape run we know of. Never reset to null once set.
  DateTime? lastRun;

  DateTime? _lastAttempt;
  bool _inFlight = false;

  /// Fetches unless a fetch is in flight or the last attempt was under
  /// [minGap] ago. Returns whether a fetch ran.
  ///
  /// The attempt is stamped before awaiting, so concurrent callers
  /// (pagination) are throttled too, and a failed attempt still counts.
  /// A fetch that throws or outlives the fetch timeout counts as failed
  /// (keeps [lastRun]), and the in-flight guard is always released.
  Future<bool> refresh({Duration minGap = kScraperStatusMinFetchGap}) async {
    if (_inFlight) return false;
    final now = _clock();
    final last = _lastAttempt;
    if (last != null && now.difference(last) < minGap) return false;
    _lastAttempt = now;
    _inFlight = true;
    try {
      DateTime? result;
      try {
        result = await _fetch().timeout(_fetchTimeout);
      } catch (_) {
        result = null;
      }
      lastRun = mergeLastRun(lastRun, result);
    } finally {
      _inFlight = false;
    }
    return true;
  }

  /// True when the periodic tick should refetch: never attempted, or the
  /// last attempt is at least [kScraperStatusRefetchEvery] old.
  bool get refetchDue {
    final last = _lastAttempt;
    if (last == null) return true;
    return _clock().difference(last) >= kScraperStatusRefetchEvery;
  }
}
