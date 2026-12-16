// Unit tests for the OpenShift lifecycle phase computation that drives the
// Versions screen status badges.
//
// The phase now comes from the `ocp_versions` lifecycle columns (filled hourly
// by scraper/sources/ocp_lifecycles.py), parsed into an OcpLifecycleEntry. The
// fixtures below are built from Red Hat Product Life Cycle API dates.
//
// The badge used to be computed from sort position, which produced a confirmed
// inversion: 4.18 (EUS, supported longer) rendered "below" 4.19 (standard,
// EOLs sooner). These tests pin the date-driven phase and, specifically, guard
// that exact inversion so it can't regress.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/ocp_lifecycle.dart';

OcpLifecycleEntry _entry(
  DateTime ga,
  DateTime fullSupportEnd,
  DateTime maintenanceEnd, [
  DateTime? eusEnd,
]) =>
    OcpLifecycleEntry(
      ga: ga,
      isEus: eusEnd != null,
      fullSupportEnd: fullSupportEnd,
      maintenanceEnd: maintenanceEnd,
      eusEnd: eusEnd,
    );

DateTime _d(int y, int m, int d) => DateTime.utc(y, m, d);

final fixtures = <String, OcpLifecycleEntry>{
  '4.14': _entry(_d(2023, 10, 31), _d(2024, 5, 27), _d(2025, 5, 1),
      _d(2027, 10, 31)),
  '4.16': _entry(_d(2024, 6, 27), _d(2025, 1, 1), _d(2025, 12, 27),
      _d(2027, 6, 27)),
  '4.18': _entry(_d(2025, 2, 25), _d(2025, 9, 17), _d(2026, 8, 25),
      _d(2028, 2, 25)),
  '4.19': _entry(_d(2025, 6, 17), _d(2026, 1, 21), _d(2026, 12, 17)),
  '4.21': _entry(_d(2026, 2, 3), _d(2026, 9, 9), _d(2027, 8, 3)),
  '4.22': _entry(_d(2026, 6, 9), _d(2026, 12, 31), _d(2027, 12, 31),
      _d(2029, 6, 30)),
  '5.0': _entry(_d(2026, 11, 3), _d(2027, 11, 30), _d(2028, 11, 30)),
};

OcpSupportPhase _phase(String minor, DateTime now) =>
    ocpPhaseFor(fixtures[minor]!, now: now);

void main() {
  group('ocpPhaseFor — snapshot as of 2026-11-30', () {
    final today = _d(2026, 11, 30);
    final expected = <String, OcpSupportPhase>{
      '4.14': OcpSupportPhase.eus,
      '4.16': OcpSupportPhase.eus,
      // Maintenance ended 2026-08-25, so 4.18 is in its EUS term by now.
      '4.18': OcpSupportPhase.eus,
      '4.19': OcpSupportPhase.maintenance,
      '4.21': OcpSupportPhase.maintenance,
      '4.22': OcpSupportPhase.fullSupport,
      '5.0': OcpSupportPhase.fullSupport,
    };

    expected.forEach((minor, phase) {
      test('$minor -> ${phase.name}', () {
        expect(_phase(minor, today), phase);
      });
    });
  });

  group('4.18 / 4.19 inversion is fixed and pinned', () {
    test('2027-01-15: older EUS 4.18 still supported while newer 4.19 is EOL',
        () {
      // The precise window the old positional logic got backwards: 4.19
      // (standard) has reached End of Life, but 4.18 (EUS) is still supported.
      final t = _d(2027, 1, 15);
      expect(_phase('4.18', t), OcpSupportPhase.eus);
      expect(_phase('4.19', t), OcpSupportPhase.endOfLife);
    });
  });

  group('phase boundaries flip exactly on the published date', () {
    test('5.0 Full support -> Maintenance on 2027-11-30', () {
      expect(_phase('5.0', _d(2027, 11, 29)), OcpSupportPhase.fullSupport);
      expect(_phase('5.0', _d(2027, 11, 30)), OcpSupportPhase.maintenance);
    });

    test('4.18 Maintenance -> EUS on 2026-08-25', () {
      expect(_phase('4.18', _d(2026, 8, 24)), OcpSupportPhase.maintenance);
      expect(_phase('4.18', _d(2026, 8, 25)), OcpSupportPhase.eus);
    });

    test('4.16 EUS -> End of Life on 2027-06-27', () {
      expect(_phase('4.16', _d(2027, 6, 26)), OcpSupportPhase.eus);
      expect(_phase('4.16', _d(2027, 6, 27)), OcpSupportPhase.endOfLife);
    });

    test('4.19 (standard) Maintenance -> End of Life on 2026-12-17', () {
      expect(_phase('4.19', _d(2026, 12, 16)), OcpSupportPhase.maintenance);
      expect(_phase('4.19', _d(2026, 12, 17)), OcpSupportPhase.endOfLife);
    });

    test('the last instant before the boundary is still the earlier phase',
        () {
      final justBefore = _d(2026, 12, 17).subtract(
        const Duration(microseconds: 1),
      );
      expect(_phase('4.19', justBefore), OcpSupportPhase.maintenance);
    });
  });

  group('unknown fallback — never a guessed bucket', () {
    test('a null entry (not yet lifecycle-synced) resolves to unknown', () {
      expect(ocpPhaseFor(null, now: _d(2026, 11, 30)), OcpSupportPhase.unknown);
      expect(ocpPhaseFor(null), OcpSupportPhase.unknown);
    });
  });

  group('isEus — static EUS eligibility', () {
    test('even 4.x releases are EUS', () {
      for (final m in ['4.14', '4.16', '4.18', '4.22']) {
        expect(fixtures[m]!.isEus, isTrue, reason: m);
      }
    });

    test('odd releases and 5.0 are not EUS', () {
      for (final m in ['4.19', '4.21', '5.0']) {
        expect(fixtures[m]!.isEus, isFalse, reason: m);
      }
    });
  });

  group('vocabulary + colour are pinned (no silent drift)', () {
    test('labels match the agreed Red Hat phase names', () {
      expect(OcpSupportPhase.fullSupport.label, 'FULL SUPPORT');
      expect(OcpSupportPhase.maintenance.label, 'MAINTENANCE');
      expect(OcpSupportPhase.eus.label, 'EUS');
      expect(OcpSupportPhase.endOfLife.label, 'END OF LIFE');
      expect(OcpSupportPhase.unknown.label, 'UNKNOWN');
    });

    test('colours match the agreed palette', () {
      expect(OcpSupportPhase.fullSupport.color, const Color(0xFF00AA44));
      expect(OcpSupportPhase.maintenance.color, const Color(0xFFFFAA00));
      expect(OcpSupportPhase.eus.color, const Color(0xFF3B82F6));
      expect(OcpSupportPhase.endOfLife.color, const Color(0xFF555555));
      expect(OcpSupportPhase.unknown.color, const Color(0xFF777777));
    });

    test('EUS is a distinct colour from Maintenance', () {
      // An EUS release must not read as the same amber bucket as Maintenance.
      expect(
        OcpSupportPhase.eus.color == OcpSupportPhase.maintenance.color,
        isFalse,
      );
    });
  });

  group('ocpSupportEndsOf', () {
    final full = _d(2026, 1, 1);
    final maint = _d(2027, 2, 25);
    final eus = _d(2028, 6, 30);
    OcpLifecycleEntry entry({required bool isEus, DateTime? eusEnd}) =>
        OcpLifecycleEntry(
          ga: _d(2025, 1, 1),
          isEus: isEus,
          fullSupportEnd: full,
          maintenanceEnd: maint,
          eusEnd: eusEnd,
        );

    test('non-EUS gives the maintenance end', () {
      expect(ocpSupportEndsOf(entry(isEus: false)), maint);
      // An eusEnd on a non-EUS release is not trusted.
      expect(ocpSupportEndsOf(entry(isEus: false, eusEnd: eus)), maint);
    });

    test('EUS with an EUS end gives the EUS end', () {
      expect(ocpSupportEndsOf(entry(isEus: true, eusEnd: eus)), eus);
    });

    test('EUS without an EUS end gives the maintenance end', () {
      expect(ocpSupportEndsOf(entry(isEus: true)), maint);
    });

    test('no lifecycle gives null', () {
      expect(ocpSupportEndsOf(null), isNull);
    });
  });
}
