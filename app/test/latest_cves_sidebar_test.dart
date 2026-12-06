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
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/screens/home_screen.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';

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
  testWidgets('four records render four rows under the header', (tester) async {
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

  Finder rowOf(String cveId) =>
      find.ancestor(of: find.text(cveId), matching: find.byType(InkWell));

  testWidgets(
    'the severity square comes first and shows the record\'s letter',
    (tester) async {
      setSurface(tester, 1280);
      await tester.pumpWidget(
        host(_sidebar([record('CVE-2026-7', severity: 'critical')])),
      );
      final row = rowOf('CVE-2026-7');
      final squares = find.descendant(
        of: row,
        matching: find.byType(CveSeverityLetter),
      );
      expect(squares, findsOneWidget);
      expect(
        tester.widget<CveSeverityLetter>(squares).severity,
        CveSeverity.critical,
      );
      final letter = find.descendant(
        of: squares,
        matching: find.byKey(const ValueKey('cve-severity-letter-text')),
      );
      expect(
        tester.widget<Text>(letter).data,
        CveSeverity.critical.label.substring(0, 1),
      );
      // First on line 1: its left edge is the row's left edge, before the id.
      expect(
        tester.getRect(squares).left,
        closeTo(tester.getRect(row).left, 0.5),
      );
      expect(
        tester.getRect(squares).right,
        lessThan(tester.getRect(find.text('CVE-2026-7')).left),
      );
    },
  );

  testWidgets('an unrated record shows no square, but its id stays aligned', (
    tester,
  ) async {
    setSurface(tester, 1280);
    await tester.pumpWidget(
      host(
        _sidebar([
          record('CVE-2026-7', severity: 'low'),
          record('CVE-2026-8', severity: null),
        ]),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('CVE-2026-8'), findsOneWidget);
    expect(
      find.descendant(
        of: rowOf('CVE-2026-8'),
        matching: find.byType(CveSeverityLetter),
      ),
      findsNothing,
    );
    expect(find.byType(CveSeverityLetter), findsOneWidget);
    expect(
      tester.getRect(find.text('CVE-2026-8')).left,
      closeTo(tester.getRect(find.text('CVE-2026-7')).left, 0.5),
    );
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

  // The live right sidebar's content column is 240dp wide (280 minus 20dp
  // padding each side). Line 1 is measured at its widest realistic content:
  // a 7-digit id and the widest date. Every severity square is one size.
  group('at the real 240dp sidebar width', () {
    const width = 240.0;
    const title =
        'runc: github.com/opencontainers/runc: runc: CRIU external mount '
        'key delimiter injection via symlink allows host path bind-mount '
        'on restore';
    const id7 = 'CVE-2017-1000117';
    const id6 = 'CVE-2026-119100';

    RenderParagraph paraOf(WidgetTester tester, Finder text) =>
        tester.renderObject<RenderParagraph>(
          find.descendant(of: text, matching: find.byType(RichText)),
        );

    for (final scale in [1.0, 1.3]) {
      testWidgets('two lines, widest line 1, text scale $scale', (
        tester,
      ) async {
        await loadAppFonts();
        setSurface(tester, 1280);

        // The widest date the sidebar can show: day 30 of every month,
        // rendered by the sidebar itself and measured.
        final days = [for (var m = 1; m <= 12; m++) DateTime.utc(2026, m, 30)];
        await tester.pumpWidget(
          host(
            _sidebar([
              for (final d in days)
                record('CVE-2026-${d.month}', severity: null, published: d),
            ], width: width),
            textScale: scale,
          ),
        );
        final published = days.reduce(
          (a, b) =>
              tester
                      .getSize(find.text(LatestCvesSidebar.formatDate(a)))
                      .width >=
                  tester
                      .getSize(find.text(LatestCvesSidebar.formatDate(b)))
                      .width
              ? a
              : b,
        );
        final date = LatestCvesSidebar.formatDate(published);
        // ignore: avoid_print
        print('scale $scale: widest date $date');

        final live = [
          for (final id in [id7, id6])
            record(
              id,
              title: title,
              severity: 'critical',
              published: published,
            ),
        ];
        await tester.pumpWidget(
          host(_sidebar(live, width: width), textScale: scale),
        );
        // a) no overflow.
        expect(tester.takeException(), isNull);
        expect(find.text(date), findsNWidgets(2));

        for (final id in [id7, id6]) {
          final row = rowOf(id);
          final rowRect = tester.getRect(row);

          // b) the title is one ellipsised line.
          final titleText = find.descendant(
            of: row,
            matching: find.text(title),
          );
          final text = tester.widget<Text>(titleText);
          expect(text.maxLines, 1);
          expect(text.overflow, TextOverflow.ellipsis);
          // One line's height, from the paragraph's own resolved span and
          // scaler (a TextPainter in a test, not in build).
          final titlePara = paraOf(tester, titleText);
          final oneLine = TextPainter(
            text: titlePara.text,
            textDirection: TextDirection.ltr,
            textScaler: titlePara.textScaler,
            maxLines: 1,
          )..layout();
          expect(titlePara.size.height, closeTo(oneLine.height, 0.5));
          oneLine.dispose();

          // c) square, id and date share one line, in that order: the
          // square starts the row, the date ends it.
          final idText = find.text(id);
          final square = find.descendant(
            of: row,
            matching: find.byType(CveSeverityLetter),
          );
          final dateText = find.descendant(of: row, matching: find.text(date));
          final idRect = tester.getRect(idText);
          final squareRect = tester.getRect(square);
          final dateRect = tester.getRect(dateText);
          expect(squareRect.center.dy, closeTo(idRect.center.dy, 0.5));
          expect(dateRect.center.dy, closeTo(idRect.center.dy, 0.5));
          expect(squareRect.left, closeTo(rowRect.left, 0.5));
          expect(squareRect.right, lessThan(idRect.left));
          expect(dateRect.right, closeTo(rowRect.right, 0.5));
          expect(tester.getRect(titleText).top, greaterThan(idRect.bottom));

          // d) square (still square) and date at their full intrinsic widths.
          final squareBox = tester.renderObject<RenderBox>(square);
          expect(
            squareBox.size.width,
            greaterThanOrEqualTo(
              squareBox.getMaxIntrinsicWidth(double.infinity) - 0.5,
            ),
          );
          expect(squareBox.size.width, closeTo(squareBox.size.height, 0.5));
          final datePara = paraOf(tester, dateText);
          expect(datePara.didExceedMaxLines, isFalse);
          expect(
            datePara.size.width,
            greaterThanOrEqualTo(
              datePara.getMaxIntrinsicWidth(double.infinity) - 0.5,
            ),
          );

          // e) report the id: its slot (the Expanded id's paragraph box)
          // vs its intrinsic width, and ellipsis. With the severity a fixed
          // square ahead of it, neither id ellipsises, even at 1.3.
          final idPara = paraOf(tester, idText);
          final intrinsic = idPara.getMaxIntrinsicWidth(double.infinity);
          final ellipsised = idPara.didExceedMaxLines;
          // ignore: avoid_print
          print(
            'scale $scale: $id slot '
            '${idPara.size.width.toStringAsFixed(1)} / intrinsic '
            '${intrinsic.toStringAsFixed(1)}, ellipsised: $ellipsised',
          );
          expect(ellipsised, isFalse);
        }
      });
    }
  });
}
