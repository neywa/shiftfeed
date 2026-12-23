// Tests for the phase9 VEX catalogue models: CveRecord, CveStreamStatus,
// streamLabel and RhAdvisory.
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/models/cve_severity.dart';

Map<String, dynamic> _recordRow([Map<String, dynamic> overrides = const {}]) =>
    {
      'cve_id': 'CVE-2026-1234',
      'cve_year': 2026,
      'cve_seq': 1234,
      'title': 'kube-apiserver: something bad',
      'description': 'A flaw was found.',
      'severity': 'important',
      'cvss_score': 7.5,
      'cvss_vector': 'CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:N/A:N',
      'cwe': 'CWE-400',
      'public_date': '2026-03-01T00:00:00+00:00',
      'vex_modified': '2026-03-05T12:34:56.789+00:00',
      'fix_status': 'partial',
      'first_fix_date': '2026-03-02',
      'last_fix_date': '2026-03-10',
      'families': ['OpenShift Container Platform'],
      'products': ['OpenShift Container Platform'],
      'components': ['openshift4/ose-hyperkube-rhel9'],
      'node_os_only': false,
      ...overrides,
    };

CveStreamStatus _stream(
  String stream, {
  String product = 'openshift',
  bool majorOnly = false,
}) =>
    CveStreamStatus(
      cveId: 'CVE-2026-1',
      family: 'OpenShift Container Platform',
      product: product,
      stream: stream,
      majorOnly: majorOnly,
      status: CveStreamState.affected,
    );

void main() {
  group('CveRecord.fromJson', () {
    test('parses a full row', () {
      final r = CveRecord.fromJson(_recordRow());
      expect(r.cveId, 'CVE-2026-1234');
      expect(r.cveYear, 2026);
      expect(r.cveSeq, 1234);
      expect(r.title, 'kube-apiserver: something bad');
      expect(r.description, 'A flaw was found.');
      expect(r.cvssScore, 7.5);
      expect(r.cvssVector, startsWith('CVSS:3.1/'));
      expect(r.cwe, 'CWE-400');
      expect(r.fixStatus, CveFixStatus.partial);
      expect(r.families, ['OpenShift Container Platform']);
      expect(r.components, ['openshift4/ose-hyperkube-rhel9']);
      expect(r.nodeOsOnly, isFalse);
    });

    test('keeps the raw Red Hat word and collapses it for display', () {
      final r = CveRecord.fromJson(_recordRow());
      expect(r.severityWord, 'important');
      expect(r.severity, CveSeverity.high);
      final m = CveRecord.fromJson(_recordRow({'severity': 'moderate'}));
      expect(m.severityWord, 'moderate');
      expect(m.severity, CveSeverity.medium);
    });

    test('date columns are UTC calendar dates, not local midnight', () {
      final r = CveRecord.fromJson(_recordRow());
      expect(r.firstFixDate, DateTime.utc(2026, 3, 2));
      expect(r.lastFixDate, DateTime.utc(2026, 3, 10));
      expect(r.lastFixDate!.isUtc, isTrue);
    });

    test('an impossible calendar date is null, not rolled over', () {
      final r = CveRecord.fromJson(_recordRow({'last_fix_date': '2026-02-30'}));
      expect(r.lastFixDate, isNull);
    });

    test('timestamptz columns parse as instants', () {
      final r = CveRecord.fromJson(_recordRow());
      expect(r.publicDate, DateTime.utc(2026, 3, 1));
      expect(r.vexModified, DateTime.utc(2026, 3, 5, 12, 34, 56, 789));
    });

    test('nullable columns tolerate null', () {
      final r = CveRecord.fromJson(_recordRow({
        'description': null,
        'severity': null,
        'cvss_score': null,
        'cvss_vector': null,
        'cwe': null,
        'public_date': null,
        'first_fix_date': null,
        'last_fix_date': null,
      }));
      expect(r.severity, isNull);
      expect(r.severityWord, isNull);
      expect(r.cvssScore, isNull);
      expect(r.publicDate, isNull);
      expect(r.lastFixDate, isNull);
    });

    test('a numeric-string cvss_score is accepted', () {
      final r = CveRecord.fromJson(_recordRow({'cvss_score': '9.8'}));
      expect(r.cvssScore, 9.8);
    });

    test('an unknown fix_status is null, and the row is still parsed', () {
      final r = CveRecord.fromJson(_recordRow({'fix_status': 'mostly'}));
      expect(r.fixStatus, isNull);
      expect(r.cveId, 'CVE-2026-1234');
    });

    test('node_os_only true', () {
      final r = CveRecord.fromJson(_recordRow({'node_os_only': true}));
      expect(r.nodeOsOnly, isTrue);
    });
  });

  group('CveRecord.parseList', () {
    test('skips malformed rows instead of throwing', () {
      final rows = [
        _recordRow(),
        _recordRow({'title': null}),
        _recordRow({'vex_modified': 'yesterday'}),
        'not a map',
        _recordRow({'cve_id': 'CVE-2026-2'}),
      ];
      final parsed = CveRecord.parseList(rows);
      expect(parsed.map((r) => r.cveId), ['CVE-2026-1234', 'CVE-2026-2']);
    });
  });

  group('CveStreamStatus', () {
    Map<String, dynamic> row(String status) => {
          'cve_id': 'CVE-2026-1',
          'family': 'OpenShift Container Platform',
          'product': 'openshift',
          'stream': '4.16',
          'major_only': false,
          'status': status,
          'components': ['a', 'b'],
          'fixed_components': ['a'],
          'advisories': ['RHSA-2026:1234'],
          'fixed_in': ['4.16.30'],
          'fix_date': '2026-03-02',
        };

    test('parses every status, will_not_fix included', () {
      expect(CveStreamStatus.fromJson(row('fixed')).status,
          CveStreamState.fixed);
      expect(CveStreamStatus.fromJson(row('affected')).status,
          CveStreamState.affected);
      expect(CveStreamStatus.fromJson(row('investigating')).status,
          CveStreamState.investigating);
      expect(CveStreamStatus.fromJson(row('will_not_fix')).status,
          CveStreamState.willNotFix);
    });

    test('parses the arrays and the UTC fix date', () {
      final s = CveStreamStatus.fromJson(row('fixed'));
      expect(s.components, ['a', 'b']);
      expect(s.fixedComponents, ['a']);
      expect(s.advisories, ['RHSA-2026:1234']);
      expect(s.fixedIn, ['4.16.30']);
      expect(s.fixDate, DateTime.utc(2026, 3, 2));
    });

    test('parseList skips an unknown status rather than guessing', () {
      final parsed =
          CveStreamStatus.parseList([row('fixed'), row('wontfix'), row('')]);
      expect(parsed.length, 1);
      expect(parsed.single.status, CveStreamState.fixed);
    });

    test('productLabel maps the CPE token', () {
      expect(_stream('4.16').productLabel, 'OpenShift Container Platform');
      expect(_stream('2.10', product: 'multicluster_engine').productLabel,
          'Multicluster Engine');
    });

    test('an unknown token falls back to the token itself', () {
      expect(_stream('1.0', product: 'brand_new_operator').productLabel,
          'brand_new_operator');
    });
  });

  group('streamLabel', () {
    test('a minor stream shows as itself', () {
      final s = _stream('4.16');
      expect(streamLabel(s, [s]), '4.16');
    });

    test('an unversioned stream is empty (caller shows the product)', () {
      final s = _stream('', product: 'quay');
      expect(streamLabel(s, [s]), '');
    });

    test('major-only with a same-product minor sibling: other versions', () {
      final major = _stream('4', majorOnly: true);
      final siblings = [major, _stream('4.16')];
      expect(streamLabel(major, siblings), '4.x (other versions)');
    });

    test('major-only alone is plain <major>.x', () {
      final major = _stream('4', majorOnly: true);
      expect(streamLabel(major, [major]), '4.x');
    });

    test('a minor sibling of a different product does not count', () {
      final major = _stream('2', majorOnly: true, product: 'acm');
      final siblings = [major, _stream('2.10', product: 'multicluster_engine')];
      expect(streamLabel(major, siblings), '2.x');
    });

    // Red Hat uses two CPE tokens for each of these products.
    for (final (a, b) in [
      ('serverless', 'openshift_serverless'),
      ('workload_availability_nhc', 'workload_availability_node_healthcheck'),
    ]) {
      test('a minor sibling under the other token counts: $a, $b', () {
        for (final (one, other) in [(a, b), (b, a)]) {
          final major = _stream('1', majorOnly: true, product: one);
          final siblings = [major, _stream('1.33', product: other)];
          expect(streamLabel(major, siblings), '1.x (other versions)');
        }
      });
    }

    test('OCP 4 and 5 both major-only with only a 4.22 minor row', () {
      final four = _stream('4', majorOnly: true);
      final five = _stream('5', majorOnly: true);
      final siblings = [four, five, _stream('4.22')];
      expect(streamLabel(four, siblings), '4.x (other versions)');
      expect(streamLabel(five, siblings), '5.x');
    });

    test('major 4 is not matched by a 40.x stream', () {
      final four = _stream('4', majorOnly: true);
      expect(streamLabel(four, [four, _stream('40.1')]), '4.x');
    });
  });

  group('RhAdvisory', () {
    test('parses a fetched advisory', () {
      final a = RhAdvisory.fromJson({
        'advisory_id': 'RHSA-2026:1234',
        'title': 'Important: OpenShift Container Platform 4.16.30 security update',
        'release_date': '2026-03-02T10:00:00+00:00',
        'versions': {'openshift|4.16': ['4.16.30']},
        'fetch_error': null,
      });
      expect(a.advisoryId, 'RHSA-2026:1234');
      expect(a.releaseDate, DateTime.utc(2026, 3, 2, 10));
      expect(a.versions['openshift|4.16'], ['4.16.30']);
      expect(a.isError, isFalse);
    });

    test('an error row has only fetch_error', () {
      final a = RhAdvisory.fromJson({
        'advisory_id': 'RHBA-2026:9',
        'title': null,
        'release_date': null,
        'versions': {},
        'fetch_error': 'HTTP 404',
      });
      expect(a.isError, isTrue);
      expect(a.versions, isEmpty);
    });
  });
}
