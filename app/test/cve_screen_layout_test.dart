// Layout selection: list + pushed detail below 900dp, master-detail at or
// above it. Pinned at the phone's 384dp and a 1280dp desktop window.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';
import 'package:shiftfeed/widgets/cve_filter_panel.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';

import 'cve_test_support.dart';

class _PushCounter extends NavigatorObserver {
  int pushes = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => pushes++;
}

FakeCveRepository _repo() => FakeCveRepository(
  pageFor: (_) => [record('CVE-2026-1'), record('CVE-2026-2')],
  detail: CveDetail(
    record: record('CVE-2026-1'),
    streams: const [
      CveStreamStatus(
        cveId: 'CVE-2026-1',
        family: 'OpenShift Container Platform',
        product: 'openshift',
        stream: '4.16',
        status: CveStreamState.affected,
      ),
    ],
    advisories: const {},
  ),
);

void main() {
  // isTab: false is the desktop sidebar's pushed route and the plain
  // screen; the tab case differs only in its app bar.
  {
    testWidgets('384dp: list only; a tap pushes the detail route', (
      tester,
    ) async {
      final pushes = _PushCounter();
      setSurface(tester, 384);
      await tester.pumpWidget(
        host(CveScreen(repository: _repo()), observers: [pushes]),
      );
      await tester.pumpAndSettle();
      final before = pushes.pushes;

      expect(find.byType(CveDetailView), findsNothing);
      expect(find.text('Select a CVE'), findsNothing);
      expect(find.byKey(const ValueKey('cve-filters-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('cve-inline-filters')), findsNothing);

      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      expect(pushes.pushes, before + 1);
      expect(find.byType(CveDetailView), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('1280dp: master-detail; a tap fills the pane, no route', (
      tester,
    ) async {
      final pushes = _PushCounter();
      setSurface(tester, 1280, heightDp: 800);
      await tester.pumpWidget(
        host(CveScreen(repository: _repo()), observers: [pushes]),
      );
      await tester.pumpAndSettle();
      final before = pushes.pushes;

      expect(find.text('Select a CVE'), findsOneWidget);
      expect(find.byKey(const ValueKey('cve-filters-button')), findsNothing);
      expect(find.byType(CveFilterPanel), findsOneWidget);

      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      expect(pushes.pushes, before, reason: 'desktop must not push a route');
      expect(find.text('Select a CVE'), findsNothing);
      expect(find.byType(CveDetailView), findsOneWidget);

      // The selected row is highlighted.
      final rows = tester.widgetList<CveRecordRow>(find.byType(CveRecordRow));
      expect(rows.map((r) => r.selected), [true, false]);

      // Selecting another row swaps the pane in place.
      await tester.tap(find.byType(CveRecordRow).last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<CveDetailView>(find.byType(CveDetailView)).cveId,
        'CVE-2026-2',
      );
      expect(pushes.pushes, before);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('899dp is still mobile, 900dp is desktop', (tester) async {
    setSurface(tester, 899);
    await tester.pumpWidget(host(CveScreen(repository: _repo())));
    await tester.pumpAndSettle();
    expect(find.text('Select a CVE'), findsNothing);

    setSurface(tester, 900);
    await tester.pumpWidget(host(CveScreen(repository: _repo())));
    await tester.pumpAndSettle();
    expect(find.text('Select a CVE'), findsOneWidget);
    expect(kCveDesktopBreakpoint, 900);
  });
}
