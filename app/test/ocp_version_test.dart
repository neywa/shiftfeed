// Unit tests for OcpVersion parsing resilience.
//
// These pin the behavior the Versions screen relies on to avoid the
// intermittent "No version data available" blank: a malformed `minor_version`
// must not throw (it's sentinel-excluded by `isActive`), and one bad row must
// not discard the whole list. Also pins the cross-major channel rule (4.14+,
// 5.x, 10.x) and ordering the Versions screen and desktop sidebar use.
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/ocp_version.dart';

Map<String, dynamic> _row({
  String id = '1',
  String minor = '4.18',
  String stable = '4.18.3',
  String updatedAt = '2026-06-01T00:00:00Z',
}) {
  return {
    'id': id,
    'minor_version': minor,
    'latest_stable': stable,
    'updated_at': updatedAt,
  };
}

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
}
