// The desktop right sidebar's LATEST CVES block, and the CveScreen
// `initialCveId` it navigates with.
//
// The block reads the phase9 catalogue (fetchLatestCveRecords), not the
// retired cve_alerts table, and a row opens the CVE screen, which pushes
// that CVE's detail route, rather than launching an article URL.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
  double width = 280,
}) => Scaffold(
  body: Align(
    alignment: Alignment.topRight,
    child: SizedBox(
      width: width,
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

  testWidgets('a row opens CveScreen, which pushes that CVE\'s detail', (
    tester,
  ) async {
    setSurface(tester, 1280);
    final repo = _repo();
    await tester.pumpWidget(host(_sidebar(_records, repo: repo)));
    await tester.tap(find.text('CVE-2026-3'));
    await tester.pumpAndSettle();

    // The CveScreen route is under the detail route, so look offstage too.
    final screen = tester.widget<CveScreen>(
      find.byType(CveScreen, skipOffstage: false),
    );
    expect(screen.initialCveId, 'CVE-2026-3');
    expect(screen.isTab, isFalse);
    // Desktop width: the detail opens with no second tap.
    final detail = tester.widget<CveDetailView>(find.byType(CveDetailView));
    expect(detail.cveId, 'CVE-2026-3');
    expect(repo.detailCalls, ['CVE-2026-3']);
    expect(find.text('Select a CVE'), findsNothing);
  });

  group('CveScreen.initialCveId', () {
    testWidgets('without it, no detail is shown', (tester) async {
      setSurface(tester, 1280);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      expect(find.byType(CveDetailView), findsNothing);
      expect(find.text('Select a CVE'), findsNothing);
    });

    testWidgets('at desktop width it pushes the detail route exactly once', (
      tester,
    ) async {
      setSurface(tester, 1280);
      final repo = _repo();
      final pushes = _PushCounter();
      await tester.pumpWidget(
        host(
          CveScreen(initialCveId: 'CVE-2026-2', repository: repo),
          observers: [pushes],
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.pump();
      expect(pushes.pushes, 2, reason: 'home route + the detail route');
      expect(find.byType(CveDetailView), findsOneWidget);
      expect(repo.detailCalls, ['CVE-2026-2']);

      // A resize rebuilds the LayoutBuilder; it must not push again.
      setSurface(tester, 1400);
      await tester.pumpAndSettle();
      expect(pushes.pushes, 2);

      // Back lands on the list.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(CveDetailView), findsNothing);
      expect(find.text('CVE-2026-1'), findsOneWidget);
      expect(pushes.pushes, 2);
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

  // The live right sidebar's content column is ~240dp wide (measured on the
  // 1440 web capture: x 1181 to 1420). A single-line row there left the
  // title ~8 characters ("runc: git…") once a 6-digit id and "20 hours
  // ago" took their share, hence the two-line row.
  group('at the real ~240dp sidebar width', () {
    const width = 240.0;
    const title =
        'runc: github.com/opencontainers/runc: runc: CRIU external mount '
        'key delimiter injection via symlink allows host path bind-mount '
        'on restore';
    final live = [
      for (var i = 0; i < 4; i++)
        record(
          'CVE-2026-11910$i',
          title: title,
          fix: i == 3 ? null : CveFixStatus.none,
          published: DateTime.now().subtract(const Duration(hours: 20)),
        ),
    ];

    for (final scale in [1.0, 1.3]) {
      testWidgets('title shows >= 30 characters, no overflow, '
          'text scale $scale', (tester) async {
        await loadAppFonts();
        setSurface(tester, 1280);
        await tester.pumpWidget(
          host(_sidebar(live, width: width), textScale: scale),
        );
        expect(tester.takeException(), isNull);
        expect(find.text('20 hours ago'), findsNWidgets(4));

        final titles = find.text(title);
        expect(titles, findsNWidgets(4));
        final text = tester.widget<Text>(titles.first);
        expect(text.maxLines, 2);
        expect(text.overflow, TextOverflow.ellipsis);

        // How many characters are actually visible: the text position at
        // the end of the last laid-out line.
        final para = tester.renderObject<RenderParagraph>(
          find.descendant(of: titles.first, matching: find.byType(RichText)),
        );
        final size = para.size;
        final visible = para
            .getPositionForOffset(Offset(size.width, size.height - 1))
            .offset;
        // ignore: avoid_print
        print('scale $scale: $visible visible title characters');
        expect(visible, greaterThanOrEqualTo(30));

        // The id isn't squeezed: it sits on line 1 with the age.
        final id = tester.getRect(find.text('CVE-2026-119100'));
        final age = tester.getRect(find.text('20 hours ago').first);
        expect(age.left, greaterThanOrEqualTo(id.right));
        expect(tester.getRect(titles.first).top, greaterThan(id.bottom));
      });
    }
  });
}
