import 'package:flutter/material.dart';

/// Red Hat OpenShift Container Platform support phase for a minor version.
///
/// Drives the status badge on the Versions screen. The enum owns its badge
/// label and colour (same "one enum is the source of truth" pattern as
/// [CveSeverity] in `cve_severity.dart`) so the two can't drift apart.
///
/// Order matters: phases run fullSupport -> maintenance -> (eus) -> endOfLife.
/// `unknown` is the honest fallback for a row that hasn't been
/// lifecycle-synced yet (null or malformed `ocp_versions` lifecycle columns,
/// e.g. a brand-new GA the scraper hasn't reached) — it renders a neutral
/// badge rather than silently landing in a misleading bucket.
enum OcpSupportPhase {
  fullSupport,
  maintenance,
  eus,
  endOfLife,
  unknown;

  /// Uppercase badge text. Kept short to fit the pill (fontSize 9); the
  /// longest, 'FULL SUPPORT', is about the max the pill holds.
  String get label => switch (this) {
        OcpSupportPhase.fullSupport => 'FULL SUPPORT',
        OcpSupportPhase.maintenance => 'MAINTENANCE',
        OcpSupportPhase.eus => 'EUS',
        OcpSupportPhase.endOfLife => 'END OF LIFE',
        OcpSupportPhase.unknown => 'UNKNOWN',
      };

  /// Badge accent + card stripe colour.
  ///
  /// EUS gets its **own** colour (blue), deliberately not folded into the
  /// amber Maintenance bucket: an even-numbered EUS release can legitimately
  /// outlive a newer standard release that's still in Maintenance, and the
  /// old sort-position badges rendered that backwards. A distinct colour is
  /// what makes "older but still supported" legible.
  Color get color => switch (this) {
        OcpSupportPhase.fullSupport => const Color(0xFF00AA44), // green
        OcpSupportPhase.maintenance => const Color(0xFFFFAA00), // amber
        OcpSupportPhase.eus => const Color(0xFF3B82F6), // blue
        OcpSupportPhase.endOfLife => const Color(0xFF555555), // grey
        OcpSupportPhase.unknown => const Color(0xFF777777), // neutral grey
      };
}

/// One version's published lifecycle boundaries, as stored in the
/// `ocp_versions` lifecycle columns (`ga`, `is_eus`, `full_support_end`,
/// `maintenance_end`, `eus_end`), which the scraper fills hourly from Red
/// Hat's Product Life Cycle API (`scraper/sources/ocp_lifecycles.py`).
///
/// Parsed by `OcpVersion.fromJson` into `OcpVersion.lifecycle`. Every date is
/// a UTC calendar date (midnight UTC). `ga` is informational; only the three
/// `*End` dates drive [ocpPhaseFor]. `eusEnd` is null for non-EUS releases.
class OcpLifecycleEntry {
  final DateTime ga;
  final bool isEus;
  final DateTime fullSupportEnd;
  final DateTime maintenanceEnd;
  final DateTime? eusEnd;

  const OcpLifecycleEntry({
    required this.ga,
    required this.isEus,
    required this.fullSupportEnd,
    required this.maintenanceEnd,
    this.eusEnd,
  });
}

/// Resolves a version's current support phase by comparing [now] against its
/// published phase-end dates.
///
/// [now] is injectable purely so tests can pin a fixed date; production call
/// sites pass nothing and get `DateTime.now()`. Comparisons use UTC so a
/// device timezone can't shift a boundary by a day.
///
/// A null [entry] means the row hasn't been lifecycle-synced yet (or its
/// lifecycle columns were malformed) and returns [OcpSupportPhase.unknown] —
/// never a guessed bucket.
OcpSupportPhase ocpPhaseFor(OcpLifecycleEntry? entry, {DateTime? now}) {
  if (entry == null) return OcpSupportPhase.unknown;

  final t = (now ?? DateTime.now()).toUtc();
  if (t.isBefore(entry.fullSupportEnd)) return OcpSupportPhase.fullSupport;
  if (t.isBefore(entry.maintenanceEnd)) return OcpSupportPhase.maintenance;
  if (entry.isEus &&
      entry.eusEnd != null &&
      t.isBefore(entry.eusEnd!)) {
    return OcpSupportPhase.eus;
  }
  return OcpSupportPhase.endOfLife;
}

/// The last published support date of a version: the EUS end for an
/// EUS-eligible release that has one, otherwise the maintenance end. Null
/// when [entry] is null (not yet lifecycle-synced): never a guessed date.
/// Drives the Versions table's SUPPORT ENDS column.
DateTime? ocpSupportEndsOf(OcpLifecycleEntry? entry) {
  if (entry == null) return null;
  final eusEnd = entry.eusEnd;
  if (entry.isEus && eusEnd != null) return eusEnd;
  return entry.maintenanceEnd;
}
