// The desktop right sidebar's LATEST CVES block, and the CveScreen
// `initialCveId` it navigates with.
//
// The block reads the phase9 catalogue (fetchLatestCveRecords), not the
// retired cve_alerts table, and a row opens the CVE screen with that CVE
// pre-selected rather than launching an article URL.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/screens/home_screen.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';

import 'cve_test_support.dart';

final _records = [
  record('CVE-2026-1', fix: CveFixStatus.none),
  record('CVE-2026-2', fix: CveFixStatus.partial),
  record('CVE-2026-3', fix: CveFixStatus.full),
  record('CVE-2026-4', fix: null),
];

Widget _sidebar(
  List<CveRecord> records, {
  VoidCallback? onViewAll,
  FakeCveRepository? repo,
}) => Scaffold(
  body: Align(
    alignment: Alignment.topRight,
    child: SizedBox(
      width: 280,
      child: LatestCvesSidebar(
        records: records,
        onViewAll: onViewAll ?? () {},
        repository: repo,
      ),
    ),
  ),
);

FakeCveRepository _repo() =>
    FakeCveRepository(pageFor: (_) => _records, detail: null);

class _PushCounter extends NavigatorObserver {
  int pushes = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => pushes++;
}

void main() {
  testWidgets('four records render four rows under the header', (
    tester,
  ) async {
    setSurface(tester, 1280);
    await tester.pumpWidget(host(_sidebar(_records)));
    expect(tester.takeException(), isNull);
    expect(find.text('LATEST CVES'), findsOneWidget);
    expect(find.text('VIEW ALL'), findsOneWidget);
    for (final r in _records) {
      expect(find.text(r.cveId), findsOneWidget);
    }
    expect(find.text(_records.first.title), findsNWidgets(4));
  });

  testWidgets('fix dots use CveFixStatus.colorOf; unknown is a ring', (
    tester,
  ) async {
    setSurface(tester, 1280);
    await tester.pumpWidget(host(_sidebar(_records)));
    for (final r in _records) {
      final row = find.ancestor(
        of: find.text(r.cveId),
        matching: find.byType(InkWell),
      );
      final dot = tester
          .widgetList<Container>(
            find.descendant(of: row, matching: find.byType(Container)),
          )
          .firstWhere((c) => c.decoration is BoxDecoration);
      final deco = dot.decoration! as BoxDecoration;
      final fix = r.fixStatus;
      if (fix == null) {
        expect(deco.color, isNull);
        expect(deco.border, isNotNull);
      } else {
        expect(deco.color, fix.colorOf(tester.element(row)));
      }
    }
  });

  testWidgets('an empty list hides the whole block', (tester) async {
    setSurface(tester, 1280);
    await tester.pumpWidget(host(_sidebar(const [])));
    expect(find.text('LATEST CVES'), findsNothing);
    expect(find.text('VIEW ALL'), findsNothing);
    expect(find.byType(Divider), findsNothing);
  });

  testWidgets('the header calls onViewAll', (tester) async {
    setSurface(tester, 1280);
    var opened = 0;
    await tester.pumpWidget(
      host(_sidebar(_records, onViewAll: () => opened++)),
    );
    await tester.tap(find.text('VIEW ALL'));
    expect(opened, 1);
  });

  testWidgets('a row opens CveScreen with that CVE pre-selected', (
    tester,
  ) async {
    setSurface(tester, 1280);
    final repo = _repo();
    await tester.pumpWidget(host(_sidebar(_records, repo: repo)));
    await tester.tap(find.text('CVE-2026-3'));
    await tester.pumpAndSettle();

    final screen = tester.widget<CveScreen>(find.byType(CveScreen));
    expect(screen.initialCveId, 'CVE-2026-3');
    expect(screen.isTab, isFalse);
    // Desktop width: the detail pane shows it with no second tap.
    final detail = tester.widget<CveDetailView>(find.byType(CveDetailView));
    expect(detail.cveId, 'CVE-2026-3');
    expect(repo.detailCalls, ['CVE-2026-3']);
    expect(find.text('Select a CVE'), findsNothing);
  });

  group('CveScreen.initialCveId', () {
    testWidgets('without it, the desktop pane waits for a selection', (
      tester,
    ) async {
      setSurface(tester, 1280);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      expect(find.text('Select a CVE'), findsOneWidget);
      expect(find.byType(CveDetailView), findsNothing);
    });

    testWidgets('need not be on the first page', (tester) async {
      setSurface(tester, 1280);
      final repo = _repo();
      await tester.pumpWidget(
        host(CveScreen(initialCveId: 'CVE-2016-2183', repository: repo)),
      );
      await tester.pumpAndSettle();
      expect(repo.detailCalls, ['CVE-2016-2183']);
    });

    testWidgets('below 900dp it pushes the detail route exactly once', (
      tester,
    ) async {
      setSurface(tester, 384);
      final repo = _repo();
      final pushes = _PushCounter();
      await tester.pumpWidget(
        host(
          CveScreen(initialCveId: 'CVE-2026-2', repository: repo),
          observers: [pushes],
        ),
      );
      await tester.pumpAndSettle();
      final before = pushes.pushes;
      expect(before, 2, reason: "home route + the detail route");
      expect(find.byType(CveDetailView), findsOneWidget);
      expect(repo.detailCalls, ['CVE-2026-2']);

      // A rebuild (e.g. a resize) must not push it again.
      setSurface(tester, 400);
      await tester.pumpAndSettle();
      expect(pushes.pushes, before);
    });
  });
}
