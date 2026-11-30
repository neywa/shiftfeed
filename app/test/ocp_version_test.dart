// Unit tests for OcpVersion parsing resilience.
//
// These pin the behavior the Versions screen relies on to avoid the
// intermittent "No version data available" blank: a malformed `minor_version`
// must not throw (it's sentinel-excluded by `isActive`), and one bad row must
// not discard the whole list. Also pins the cross-major channel rule (4.14+,
// 5.x, 10.x) and ordering the Versions screen and desktop sidebar use.
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/ocp_lifecycle.dart';
import 'package:shiftfeed/models/ocp_version.dart';

Map<String, dynamic> _row({
  String id = '1',
  String minor = '4.18',
  String stable = '4.18.3',
  String updatedAt = '2026-06-01T00:00:00Z',
  Map<String, dynamic>? lifecycle,
}) {
  return {
    'id': id,
    'minor_version': minor,
    'latest_stable': stable,
    'updated_at': updatedAt,
    ...?lifecycle,
  };
}

/// The 4.18 lifecycle columns exactly as PostgREST returns Postgres `date`s.
Map<String, dynamic> _lifecycle418() => {
      'ga': '2025-02-25',
      'is_eus': true,
      'full_support_end': '2025-09-17',
      'maintenance_end': '2026-08-25',
      'eus_end': '2028-02-25',
      'lifecycle_synced_at': '2026-11-30T10:00:00+00:00',
    };

void main() {
  group('OcpVersion.fromJson', () {
    test('parses a well-formed row', () {
      final v = OcpVersion.fromJson(_row());
      expect(v.id, '1');
      expect(v.minorVersion, '4.18');
      expect(v.latestStable, '4.18.3');
      expect(v.updatedAt.toUtc(), DateTime.utc(2026, 6, 1));
    });

    test('throws on a malformed row (null required field)', () {
      final bad = _row()..['latest_stable'] = null;
      expect(() => OcpVersion.fromJson(bad), throwsA(anything));
    });
  });

  group('OcpVersion.minorInt', () {
    test('extracts the numeric minor from a normal version', () {
      expect(OcpVersion.fromJson(_row(minor: '4.18')).minorInt, 18);
      expect(OcpVersion.fromJson(_row(minor: '4.9')).minorInt, 9);
      expect(OcpVersion.fromJson(_row(minor: '4.21')).minorInt, 21);
    });

    test('returns -1 for a version without a dot', () {
      expect(OcpVersion.fromJson(_row(minor: '4')).minorInt, -1);
    });

    test('returns -1 for a non-numeric minor', () {
      expect(OcpVersion.fromJson(_row(minor: '4.x')).minorInt, -1);
    });

    test('handles 5.x and two-digit majors', () {
      expect(OcpVersion.fromJson(_row(minor: '5.0')).minorInt, 0);
      expect(OcpVersion.fromJson(_row(minor: '10.0')).minorInt, 0);
    });

    test('returns -1 for three parts (a patch version is not a channel)', () {
      expect(OcpVersion.fromJson(_row(minor: '4.18.1')).minorInt, -1);
    });
  });

  group('OcpVersion.majorInt', () {
    test('extracts the numeric major', () {
      expect(OcpVersion.fromJson(_row(minor: '4.18')).majorInt, 4);
      expect(OcpVersion.fromJson(_row(minor: '5.0')).majorInt, 5);
      expect(OcpVersion.fromJson(_row(minor: '10.0')).majorInt, 10);
    });

    test('returns -1 for a malformed version', () {
      for (final bad in ['4', '4.18.1', 'x.1', '']) {
        expect(OcpVersion.fromJson(_row(minor: bad)).majorInt, -1, reason: bad);
      }
    });
  });

  group('OcpVersion.isActive', () {
    test('4.14+ and every later major are active', () {
      for (final m in ['4.14', '4.22', '5.0', '5.1', '10.0']) {
        expect(OcpVersion.fromJson(_row(minor: m)).isActive, isTrue, reason: m);
      }
    });

    test('EOL and malformed channels are not active', () {
      for (final m in ['4.13', '4.9', '3.11', '4', '4.x', '5.x', '4.18.1']) {
        expect(
          OcpVersion.fromJson(_row(minor: m)).isActive,
          isFalse,
          reason: m,
        );
      }
    });
  });

  group('OcpVersion.compareChannelTo', () {
    List<String> sorted(List<String> minors, {bool descending = false}) {
      final versions = [
        for (final m in minors) OcpVersion.fromJson(_row(minor: m)),
      ];
      versions.sort(
        (a, b) => descending ? b.compareChannelTo(a) : a.compareChannelTo(b),
      );
      return [for (final v in versions) v.minorVersion];
    }

    test('orders by major, then minor', () {
      // Lexical order would put 10.0 first; a minor-only key would put 5.0
      // before 4.20.
      expect(sorted(['5.1', '10.0', '4.22', '5.0', '4.20']), [
        '4.20',
        '4.22',
        '5.0',
        '5.1',
        '10.0',
      ]);
    });

    test('descending (as the screens sort) puts the newest major first', () {
      expect(sorted(['4.22', '5.0', '4.9'], descending: true), [
        '5.0',
        '4.22',
        '4.9',
      ]);
    });
  });

  group('OcpVersion.releaseStatusUrl', () {
    const base =
        'https://openshift-release.apps.ci.l2s4.p1.openshiftapps.com'
        '/releasestream';

    test('uses the release stream of the version\'s own major', () {
      expect(
        OcpVersion.fromJson(
          _row(minor: '4.20', stable: '4.20.5'),
        ).releaseStatusUrl,
        '$base/4-stable/release/4.20.5',
      );
      expect(
        OcpVersion.fromJson(
          _row(minor: '5.0', stable: '5.0.1'),
        ).releaseStatusUrl,
        '$base/5-stable/release/5.0.1',
      );
    });

    test('is null for a malformed latest_stable', () {
      expect(
        OcpVersion.fromJson(_row(stable: 'garbage')).releaseStatusUrl,
        isNull,
      );
    });
  });

  group('OcpVersion.parseList', () {
    test('parses every row when all are well-formed', () {
      final list = OcpVersion.parseList([
        _row(id: '1', minor: '4.18'),
        _row(id: '2', minor: '4.17'),
      ]);
      expect(list, hasLength(2));
      expect(list.map((v) => v.minorVersion), ['4.18', '4.17']);
    });

    test('skips a malformed row but keeps the valid ones', () {
      final list = OcpVersion.parseList([
        _row(id: '1', minor: '4.18'),
        _row(id: '2')..['latest_stable'] = null, // bad row
        _row(id: '3', minor: '4.16'),
      ]);
      expect(list, hasLength(2));
      expect(list.map((v) => v.id), ['1', '3']);
    });

    test('returns an empty list for an empty input', () {
      expect(OcpVersion.parseList(const []), isEmpty);
    });
  });

  group('OcpVersion.lifecycle', () {
    OcpLifecycleEntry? parse(Map<String, dynamic> lifecycle) =>
        OcpVersion.fromJson(_row(lifecycle: lifecycle)).lifecycle;

    test('parses "YYYY-MM-DD" columns to exact UTC calendar dates', () {
      final lc = parse(_lifecycle418())!;
      expect(lc.ga, DateTime.utc(2025, 2, 25));
      expect(lc.isEus, isTrue);
      expect(lc.fullSupportEnd, DateTime.utc(2025, 9, 17));
      expect(lc.maintenanceEnd, DateTime.utc(2026, 8, 25));
      expect(lc.eusEnd, DateTime.utc(2028, 2, 25));
    });

    test('timezone regression: dates never depend on the local zone', () {
      // Run under TZ=Europe/Zurich and TZ=America/Los_Angeles too: a
      // DateTime.parse(...).toUtc() implementation shifts these by the offset.
      final lc = parse(_lifecycle418())!;
      final cases = <DateTime, List<int>>{
        lc.ga: [2025, 2, 25],
        lc.fullSupportEnd: [2025, 9, 17],
        lc.maintenanceEnd: [2026, 8, 25],
        lc.eusEnd!: [2028, 2, 25],
      };
      cases.forEach((date, ymd) {
        expect(date.isUtc, isTrue, reason: '$date');
        expect([date.year, date.month, date.day], ymd, reason: '$date');
        expect(date.hour, 0, reason: '$date');
        expect(date.minute, 0, reason: '$date');
      });
    });

    test('a missing or null eus_end is fine (non-EUS release)', () {
      final noKey = _lifecycle418()
        ..remove('eus_end')
        ..['is_eus'] = false;
      final nullValue = _lifecycle418()
        ..['eus_end'] = null
        ..['is_eus'] = false;
      for (final lc in [parse(noKey), parse(nullValue)]) {
        expect(lc, isNotNull);
        expect(lc!.isEus, isFalse);
        expect(lc.eusEnd, isNull);
      }
    });

    test('a row with null lifecycle columns parses with lifecycle == null',
        () {
      final v = OcpVersion.fromJson(_row(lifecycle: {
        'ga': null,
        'is_eus': null,
        'full_support_end': null,
        'maintenance_end': null,
        'eus_end': null,
        'lifecycle_synced_at': null,
      }));
      expect(v.minorVersion, '4.18');
      expect(v.lifecycle, isNull);
      expect(OcpVersion.fromJson(_row()).lifecycle, isNull);
    });

    test('is_eus missing -> null lifecycle', () {
      expect(parse(_lifecycle418()..remove('is_eus')), isNull);
      expect(parse(_lifecycle418()..['is_eus'] = 'true'), isNull);
    });

    test('any missing required date -> null lifecycle', () {
      for (final key in ['ga', 'full_support_end', 'maintenance_end']) {
        expect(parse(_lifecycle418()..remove(key)), isNull, reason: key);
      }
    });

    test('malformed dates -> null lifecycle, never a throw', () {
      for (final bad in <Object>[
        '2026-13-01',
        '2026-02-30',
        '2026-11-03T00:00:00Z',
        '2026-8-25',
        '',
        20260825,
      ]) {
        expect(
          parse(_lifecycle418()..['maintenance_end'] = bad),
          isNull,
          reason: '$bad',
        );
      }
    });

    test('a present but malformed eus_end -> null lifecycle', () {
      expect(parse(_lifecycle418()..['eus_end'] = 'N/A'), isNull);
    });

    test('parseList keeps a row whose lifecycle is garbage', () {
      final list = OcpVersion.parseList([
        _row(id: '1', lifecycle: _lifecycle418()),
        _row(id: '2', lifecycle: {'ga': 'garbage', 'is_eus': 7}),
      ]);
      expect(list.map((v) => v.id), ['1', '2']);
      expect(list[0].lifecycle, isNotNull);
      expect(list[1].lifecycle, isNull);
    });
  });
}
