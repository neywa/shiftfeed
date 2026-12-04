// CveDetailView: stream grouping and labels, advisory text, the components
// collapse, the outbound URLs, and the load/error/retry states.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';
import 'package:shiftfeed/widgets/error_state.dart';

import 'cve_test_support.dart';

const _ocp = 'OpenShift Container Platform';

CveStreamStatus _s(
  String stream, {
  bool majorOnly = false,
  CveStreamState status = CveStreamState.affected,
  String family = _ocp,
  String product = 'openshift',
  List<String> components = const ['etcd'],
  List<String> advisories = const [],
  List<String> fixedIn = const [],
}) => CveStreamStatus(
  cveId: 'CVE-2026-1',
  family: family,
  product: product,
  stream: stream,
  majorOnly: majorOnly,
  status: status,
  components: components,
  advisories: advisories,
  fixedIn: fixedIn,
);

/// OCP 4.22 fixed + the 4.x aggregate + 5.x, in the repository's text
/// order ("4" < "4.22" < "5"), which is not the display order.
final _ocpStreams = [
  _s('4', majorOnly: true),
  _s(
    '4.22',
    status: CveStreamState.fixed,
    fixedIn: ['4.22.3'],
    advisories: ['RHSA-2026:1001'],
  ),
  _s('5', majorOnly: true),
];

void main() {
  group('stream grouping and labels', () {
    test('OCP 4.22 fixed + 4 + 5 → 4.22, 4.x (other versions), 5.x', () {
      final groups = groupStreams(_ocpStreams);
      expect(groups, hasLength(1));
      expect(groups.single.family, _ocp);
      final streams = groups.single.products.single.streams;
      expect(
        [for (final s in streams) streamDisplayLabel(s, streams)],
        ['4.22', '4.x (other versions)', '5.x'],
      );
    });

    test('minors sort numerically, not as text', () {
      final streams = groupStreams([
        _s('4.9'),
        _s('4.16'),
        _s('4.14'),
      ]).single.products.single.streams;
      expect(streams.map((s) => s.stream), ['4.9', '4.14', '4.16']);
    });

    test('families and products keep their arrival order', () {
      final groups = groupStreams([
        _s('2.11', family: 'ACM', product: 'acm'),
        _s('2.6', family: 'ACM', product: 'multicluster_engine'),
        _s('4.16'),
      ]);
      expect(groups.map((g) => g.family), ['ACM', _ocp]);
      expect(groups.first.products.map((p) => p.product), [
        'acm',
        'multicluster_engine',
      ]);
    });

    test('an unversioned stream shows its product name', () {
      final s = _s('', product: 'quay', family: 'Other Red Hat operators');
      expect(streamDisplayLabel(s, [s]), 'Red Hat Quay');
    });

    testWidgets('renders the labels and status chips', (tester) async {
      await _pumpDetail(tester, streams: _ocpStreams);
      expect(find.text('4.22'), findsOneWidget);
      expect(find.text('4.x (other versions)'), findsOneWidget);
      expect(find.text('5.x'), findsOneWidget);
      expect(find.text('Fixed in 4.22.3'), findsOneWidget);
      expect(find.text('Affected'), findsNWidgets(2));
      expect(find.text('RHSA-2026:1001'), findsOneWidget);
    });
  });

  group('advisory text', () {
    final noVersions = RhAdvisory(
      advisoryId: 'RHSA-2026:73165',
      releaseDate: DateTime.utc(2026, 12, 3, 14),
    );

    test('an advisory without versions shows its release date', () {
      expect(
        advisoryText('RHSA-2026:73165', noVersions),
        'RHSA-2026:73165 · 3 Dec 2026',
      );
    });

    test('an advisory with versions shows just the id', () {
      final withVersions = RhAdvisory(
        advisoryId: 'RHSA-2026:1',
        releaseDate: DateTime.utc(2026, 12, 3),
        versions: const {'4.16': '4.16.30'},
      );
      expect(advisoryText('RHSA-2026:1', withVersions), 'RHSA-2026:1');
    });

    test('an unknown or failed advisory shows just the id', () {
      expect(advisoryText('RHSA-2026:2', null), 'RHSA-2026:2');
      expect(
        advisoryText(
          'RHSA-2026:3',
          RhAdvisory(
            advisoryId: 'RHSA-2026:3',
            releaseDate: DateTime.utc(2026, 12, 3),
            fetchError: '404',
          ),
        ),
        'RHSA-2026:3',
      );
    });

    testWidgets('rendered on the stream line', (tester) async {
      await _pumpDetail(
        tester,
        streams: [
          _s('4.16', advisories: ['RHSA-2026:73165']),
        ],
        advisories: {'RHSA-2026:73165': noVersions},
      );
      expect(find.text('RHSA-2026:73165 · 3 Dec 2026'), findsOneWidget);
    });
  });

  group('components collapse', () {
    final six = ['a1', 'a2', 'a3', 'a4', 'a5', 'a6'];

    testWidgets('more than 5 collapse behind "N components"', (tester) async {
      await _pumpDetail(tester, streams: [_s('4.16', components: six)]);
      expect(find.text('6 components'), findsOneWidget);
      expect(find.text(six.join(', ')), findsNothing);

      await tester.tap(find.text('6 components'));
      await tester.pump();
      expect(find.text(six.join(', ')), findsOneWidget);
    });

    testWidgets('5 or fewer are listed inline', (tester) async {
      final five = six.take(5).toList();
      await _pumpDetail(tester, streams: [_s('4.16', components: five)]);
      expect(find.text('5 components'), findsNothing);
      expect(find.text(five.join(', ')), findsOneWidget);
    });
  });

  group('the whole-product marker', () {
    testWidgets('renders as "Entire product", muted italic, last', (
      tester,
    ) async {
      await _pumpDetail(
        tester,
        streams: [
          _s('4.16', components: [kWholeProductComponent, 'runc', 'crun']),
        ],
      );
      expect(find.textContaining(kWholeProductComponent), findsNothing);
      final line = find.text('runc, crun, Entire product');
      expect(line, findsOneWidget);

      final rich = tester.widget<Text>(line).textSpan! as TextSpan;
      final entire = rich.children!.whereType<TextSpan>().last;
      expect(entire.text, 'Entire product');
      expect(entire.style!.fontStyle, FontStyle.italic);
      expect(rich.style!.color, textMutedOf(tester.element(line)));
    });

    testWidgets('alone, it is the whole list', (tester) async {
      await _pumpDetail(
        tester,
        streams: [_s('4.16', components: [kWholeProductComponent])],
      );
      expect(find.text('Entire product'), findsOneWidget);
      expect(find.textContaining(kWholeProductComponent), findsNothing);
    });

    testWidgets('collapsed, the toggle does not count it as a component', (
      tester,
    ) async {
      await _pumpDetail(
        tester,
        streams: [
          _s(
            '4.16',
            components: [
              kWholeProductComponent,
              'a1', 'a2', 'a3', 'a4', 'a5',
            ],
          ),
        ],
      );
      expect(find.text('5 components + entire product'), findsOneWidget);
      await tester.tap(find.text('5 components + entire product'));
      await tester.pump();
      expect(find.text('a1, a2, a3, a4, a5, Entire product'), findsOneWidget);
    });
  });

  group('links', () {
    test('Red Hat CVE page', () {
      expect(
        redHatCveUrl('CVE-2026-12143'),
        'https://access.redhat.com/security/cve/CVE-2026-12143',
      );
    });
    test('VEX data: year from the id, id lowercased', () {
      expect(
        vexDataUrl('CVE-2025-9999'),
        'https://security.access.redhat.com/data/csaf/v2/vex/2025/cve-2025-9999.json',
      );
      expect(
        vexDataUrl('CVE-2025-9999', year: 2025),
        'https://security.access.redhat.com/data/csaf/v2/vex/2025/cve-2025-9999.json',
      );
    });
    test('errata', () {
      expect(
        advisoryUrl('RHSA-2026:73165'),
        'https://access.redhat.com/errata/RHSA-2026:73165',
      );
    });
  });

  group('load states', () {
    testWidgets('error shows ErrorState, and Retry refetches', (tester) async {
      final repo = FakeCveRepository()..failDetail = true;
      setSurface(tester, 384);
      await tester.pumpWidget(
        host(
          Scaffold(
            body: CveDetailView(cveId: 'CVE-2026-1', repository: repo),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ErrorState), findsOneWidget);

      repo
        ..failDetail = false
        ..detail = _detail(streams: _ocpStreams);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(repo.detailCalls, ['CVE-2026-1', 'CVE-2026-1']);
      expect(find.byType(ErrorState), findsNothing);
      expect(find.text('4.22'), findsOneWidget);
    });

    testWidgets('the header carries id, CVSS, fix light and links', (
      tester,
    ) async {
      await _pumpDetail(tester, streams: _ocpStreams);
      expect(find.text('CVE-2026-1'), findsOneWidget);
      expect(find.text('CVSS 7.5'), findsOneWidget);
      expect(find.text('Partially fixed'), findsOneWidget);
      expect(find.text('Red Hat CVE page'), findsOneWidget);
      expect(find.text('VEX data'), findsOneWidget);
    });
  });
}

CveDetail _detail({
  required List<CveStreamStatus> streams,
  Map<String, RhAdvisory> advisories = const {},
}) => CveDetail(
  record: record('CVE-2026-1'),
  streams: streams,
  advisories: advisories,
);

Future<void> _pumpDetail(
  WidgetTester tester, {
  required List<CveStreamStatus> streams,
  Map<String, RhAdvisory> advisories = const {},
}) async {
  setSurface(tester, 384, heightDp: 2000);
  final repo = FakeCveRepository(
    detail: _detail(streams: streams, advisories: advisories),
  );
  await tester.pumpWidget(
    host(
      Scaffold(
        body: CveDetailView(cveId: 'CVE-2026-1', repository: repo),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}
