import 'package:flutter/foundation.dart';

import 'ocp_lifecycle.dart';

// Channels still tracked: every major above kOcpActiveMajorMinimum, and
// within that major only minors >= kOcpActive4MinorMinimum (4.14+, 5.x, ...).
// Older channels are EOL and hidden from the UI.
// Mirrors `ACTIVE_MAJOR_MINIMUM` / `ACTIVE_4_MINOR_MINIMUM` in
// scraper/sources/ocp_versions.py — bump both together.
// scraper/tests/test_ocp_versions.py::TestDartContract parses these two
// lines; keep them as `const int name = value;`.
const int kOcpActiveMajorMinimum = 4;
const int kOcpActive4MinorMinimum = 14;

const String _kReleaseStatusBase =
    'https://openshift-release.apps.ci.l2s4.p1.openshiftapps.com/releasestream';

/// OpenShift Release Status dashboard URL for patch release [version]
/// (`5.0.1`) in the `[major]-stable` release stream. The one builder for
/// both the Versions screen and the article reader.
String ocpReleaseStatusUrl(String major, String version) =>
    '$_kReleaseStatusBase/$major-stable/release/$version';

final RegExp _kPatchVersion = RegExp(r'^(\d+)\.\d+\.\d+$');

final RegExp _kCalendarDate = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

/// Parses a Postgres `date` as PostgREST returns it (`"YYYY-MM-DD"`) into a
/// UTC calendar date: midnight UTC on that day.
///
/// Deliberately NOT `DateTime.parse(raw).toUtc()`: a date-only string parses
/// as *local* midnight, so `.toUtc()` shifts every phase boundary by the
/// device's UTC offset (a day early east of UTC). Returns null — never
/// throws — for anything that isn't exactly a real `YYYY-MM-DD` date
/// (rejects `2026-02-30`, which `DateTime.utc` would silently roll over).
DateTime? _parseCalendarDate(Object? raw) {
  if (raw is! String) return null;
  final m = _kCalendarDate.firstMatch(raw);
  if (m == null) return null;
  final y = int.parse(m.group(1)!);
  final mo = int.parse(m.group(2)!);
  final d = int.parse(m.group(3)!);
  final date = DateTime.utc(y, mo, d);
  if (date.year != y || date.month != mo || date.day != d) return null;
  return date;
}

/// Builds the lifecycle entry from the phase-7 `ocp_versions` columns.
/// Null when the row hasn't been lifecycle-synced yet or any required field
/// (`ga`, `is_eus`, `full_support_end`, `maintenance_end`) is missing or
/// malformed. `eus_end` is optional, but a present-and-malformed one also
/// yields null rather than a half-trusted entry. Never throws, so a bad
/// lifecycle can't make [OcpVersion.parseList] drop the whole row.
OcpLifecycleEntry? _parseLifecycle(Map<String, dynamic> json) {
  final ga = _parseCalendarDate(json['ga']);
  final isEus = json['is_eus'];
  final fullSupportEnd = _parseCalendarDate(json['full_support_end']);
  final maintenanceEnd = _parseCalendarDate(json['maintenance_end']);
  if (ga == null ||
      isEus is! bool ||
      fullSupportEnd == null ||
      maintenanceEnd == null) {
    return null;
  }
  final rawEusEnd = json['eus_end'];
  final eusEnd = _parseCalendarDate(rawEusEnd);
  if (rawEusEnd != null && eusEnd == null) return null;
  return OcpLifecycleEntry(
    ga: ga,
    isEus: isEus,
    fullSupportEnd: fullSupportEnd,
    maintenanceEnd: maintenanceEnd,
    eusEnd: eusEnd,
  );
}

class OcpVersion {
  final String id;
  final String minorVersion;
  final String latestStable;
  final DateTime updatedAt;

  /// Red Hat lifecycle dates from the `ocp_versions` lifecycle columns; null
  /// until the scraper has lifecycle-synced this row (badge reads UNKNOWN).
  final OcpLifecycleEntry? lifecycle;

  const OcpVersion({
    required this.id,
    required this.minorVersion,
    required this.latestStable,
    required this.updatedAt,
    this.lifecycle,
  });

  factory OcpVersion.fromJson(Map<String, dynamic> json) {
    return OcpVersion(
      id: json['id'] as String,
      minorVersion: json['minor_version'] as String,
      latestStable: json['latest_stable'] as String,
      updatedAt: DateTime.parse(json['updated_at'] as String).toLocal(),
      lifecycle: _parseLifecycle(json),
    );
  }

  /// Parses a list of raw rows, skipping (and logging) any malformed row so
  /// a single bad row — e.g. a freshly-seeded channel with a null
  /// `latest_stable` — can't throw and discard the entire list.
  static List<OcpVersion> parseList(List<dynamic> rows) {
    final result = <OcpVersion>[];
    for (final row in rows) {
      try {
        result.add(OcpVersion.fromJson(row as Map<String, dynamic>));
      } catch (e) {
        debugPrint('OcpVersion: skipping malformed row: $e');
      }
    }
    return result;
  }

  /// Numeric major (the `M` in `M.N`). Returns -1 for a malformed
  /// `minor_version` (not exactly two parts, or non-numeric major) so it's
  /// excluded by [isActive] instead of throwing.
  int get majorInt {
    final parts = minorVersion.split('.');
    if (parts.length != 2) return -1;
    return int.tryParse(parts[0]) ?? -1;
  }

  /// Numeric minor (the `N` in `M.N`). Returns -1 for a malformed
  /// `minor_version` (not exactly two parts, or non-numeric minor) so it's
  /// excluded by [isActive] instead of throwing.
  int get minorInt {
    final parts = minorVersion.split('.');
    if (parts.length != 2) return -1;
    return int.tryParse(parts[1]) ?? -1;
  }

  /// Whether this channel is still tracked: any major above
  /// [kOcpActiveMajorMinimum], or that major at [kOcpActive4MinorMinimum]+.
  /// Malformed versions are never active. Mirrors `is_active_channel` in
  /// scraper/sources/ocp_versions.py.
  bool get isActive {
    final major = majorInt;
    final minor = minorInt;
    if (major < 0 || minor < 0) return false;
    if (major > kOcpActiveMajorMinimum) return true;
    return major == kOcpActiveMajorMinimum && minor >= kOcpActive4MinorMinimum;
  }

  /// Orders channels by major, then minor (4.22 < 5.0 < 10.0). Sort
  /// descending with `b.compareChannelTo(a)`.
  int compareChannelTo(OcpVersion other) {
    final byMajor = majorInt.compareTo(other.majorInt);
    if (byMajor != 0) return byMajor;
    return minorInt.compareTo(other.minorInt);
  }

  /// Release Status dashboard URL for [latestStable], in the release stream
  /// of its own major (`5.0.1` -> `5-stable`). Null if [latestStable] isn't
  /// an `M.N.P` version.
  String? get releaseStatusUrl {
    final match = _kPatchVersion.firstMatch(latestStable.trim());
    if (match == null) return null;
    return ocpReleaseStatusUrl(match.group(1)!, match.group(0)!);
  }
}
