// Layout selection: below 900dp the filters sit in a sheet, at or above it
// they are inline. At every width a tap pushes the detail route. Pinned at
// the phone's 384dp, a 1280dp desktop window, and 1920dp: the list spans
// the full width there, the pushed detail is capped.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';
import 'package:shiftfeed/widgets/cve_filter_panel.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';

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

    testWidgets('1280dp: full-width list; a tap pushes the detail route', (
      tester,
    ) async {
      final pushes = _PushCounter();
      setSurface(tester, 1280, heightDp: 800);
      await tester.pumpWidget(
        host(CveScreen(repository: _repo()), observers: [pushes]),
      );
      await tester.pumpAndSettle();
      final before = pushes.pushes;

      expect(find.byType(CveDetailView), findsNothing);
      expect(find.text('Select a CVE'), findsNothing);
      // The inline desktop controls are still there.
      expect(find.byKey(const ValueKey('cve-filters-button')), findsNothing);
      expect(find.byKey(const ValueKey('cve-inline-filters')), findsOneWidget);
      expect(find.byType(CveFixStatusPills), findsOneWidget);

      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      expect(pushes.pushes, before + 1);
      expect(find.byType(CveDetailView), findsOneWidget);
      expect(
        tester.widget<CveDetailView>(find.byType(CveDetailView)).cveId,
        'CVE-2026-1',
      );
      expect(find.text('Select a CVE'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('899dp is still mobile, 900dp is desktop', (tester) async {
    setSurface(tester, 899);
    await tester.pumpWidget(host(CveScreen(repository: _repo())));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cve-filters-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('cve-inline-filters')), findsNothing);

    setSurface(tester, 900);
    await tester.pumpWidget(host(CveScreen(repository: _repo())));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cve-filters-button')), findsNothing);
    expect(find.byKey(const ValueKey('cve-inline-filters')), findsOneWidget);
    expect(kCveDesktopBreakpoint, 900);
  });

  group('widths', () {
    testWidgets('1920dp: the list spans the full width', (tester) async {
      setSurface(tester, 1920, heightDp: 1080);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      final row = tester.getRect(find.byType(CveRecordRow).first);
      expect(row.left, 12);
      expect(row.width, 1920 - 2 * 12);
      // Controls and rows share one left edge: the controls' padding is
      // the rows' padding, so the label column starts where the card does.
      final label = tester.getRect(
        find.byKey(const ValueKey('cve-row-label-SORT')),
      );
      expect(label.left, row.left);
    });

    testWidgets('1920dp: the pushed detail is capped and centred', (
      tester,
    ) async {
      setSurface(tester, 1920, heightDp: 1080);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      // The header is a direct ListView child, so it spans the content
      // width.
      final header = tester.getRect(
        find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Header'),
      );
      expect(header.width, lessThanOrEqualTo(kCveDetailMaxWidth));
      expect((header.left - (1920 - header.right)).abs(), lessThanOrEqualTo(1));
      expect(tester.getRect(find.byType(ListView)).width, 1920);
      expect(tester.takeException(), isNull);
    });

    testWidgets('384dp: the detail keeps its 16dp padding', (tester) async {
      setSurface(tester, 384);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      final header = tester.getRect(
        find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Header'),
      );
      expect(header.left, 16);
      expect(header.width, 384 - 32);
    });
  });

  group('desktop filters', () {
    testWidgets('the first row does not move when facets load', (tester) async {
      final facets = Completer<List<CveFacet>>();
      final repo = FakeCveRepository(
        pageFor: (_) => [record('CVE-2026-1')],
        familiesCompleter: facets,
      );
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: repo)));
      await tester.pumpAndSettle();
      final before = tester.getRect(find.byType(CveRecordRow).first).top;

      facets.complete(const [CveFacet('OpenShift Container Platform', 7289)]);
      await tester.pumpAndSettle();
      final after = tester.getRect(find.byType(CveRecordRow).first).top;
      expect(after, before);
      // ignore: avoid_print
      print(
        '1280dp controls top -> first row: '
        '${before - tester.getRect(find.byKey(const ValueKey('cve-controls'))).top}dp',
      );
    });

    testWidgets('More filters is collapsed by default and holds the rest', (
      tester,
    ) async {
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();

      // Inline: sort, severity, fix status. Not: family, component, RHCOS.
      final fixLabel = find.byKey(const ValueKey('cve-row-label-FIX STATUS'));
      expect(fixLabel, findsOneWidget);
      expect(find.text('PRODUCT FAMILY'), findsNothing);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(find.text('MORE FILTERS'), findsOneWidget);

      await tester.tap(find.text('MORE FILTERS'));
      await tester.pumpAndSettle();
      expect(find.text('PRODUCT FAMILY'), findsOneWidget);
      expect(find.byType(SwitchListTile), findsOneWidget);
      // Not twice: the expanded panel has no FIX STATUS heading of its own.
      // (find.text would also match the label slots' invisible copies.)
      expect(fixLabel, findsOneWidget, reason: 'not twice');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('cve-more-filters')),
          matching: find.text('FIX STATUS'),
        ),
        findsNothing,
      );

      // The toggle counts the filters behind it, like the mobile button.
      await tester.tap(find.text('OpenShift Container Platform  120'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(find.text('MORE FILTERS · 2'), findsOneWidget);

      // Fix status is inline, so it doesn't count toward the toggle.
      await tester.tap(find.text('FIXED').last);
      await tester.pumpAndSettle();
      expect(find.text('MORE FILTERS · 2'), findsOneWidget);
    });

    for (final scale in [1.0, 1.3]) {
      testWidgets('every row starts on one axis at text scale $scale', (
        tester,
      ) async {
        setSurface(tester, 1280, heightDp: 900);
        await tester.pumpWidget(
          host(CveScreen(repository: _repo()), textScale: scale),
        );
        await tester.pumpAndSettle();

        double leftOf(Finder f) => tester.getRect(f.first).left;
        final fixPills = find.descendant(
          of: find.byKey(const ValueKey('cve-inline-filters')),
          matching: find.byType(FilterPill),
        );
        final sort = leftOf(find.byKey(const ValueKey('cve-sort-published')));
        final severity = leftOf(
          find.widgetWithText(FilterPill, CveSeverity.values.first.label),
        );
        final fix = leftOf(fixPills);
        expect(severity, sort, reason: 'FILTER row');
        expect(fix, sort, reason: 'FIX STATUS row');

        // MORE FILTERS sits at the FIX STATUS row's right end: on the
        // controls' right edge (the list's 12dp hPad), on the pills' line.
        final toggle = tester.getRect(
          find.byKey(const ValueKey('cve-more-filters-toggle')),
        );
        expect((toggle.right - (1280 - 12)).abs(), lessThanOrEqualTo(1));
        expect(
          (toggle.center.dy - tester.getRect(fixPills.first).center.dy).abs(),
          lessThanOrEqualTo(1),
        );

        // FIX STATUS is a labelled row: its label sits on the pills' line.
        final label = tester.getRect(
          find.byKey(const ValueKey('cve-row-label-FIX STATUS')),
        );
        expect(
          (label.center.dy - tester.getRect(fixPills.first).center.dy).abs(),
          lessThanOrEqualTo(1),
        );

        await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
        await tester.pumpAndSettle();
        final family = leftOf(
          find.widgetWithText(FilterPill, 'OpenShift Container Platform  120'),
        );
        expect(family, sort, reason: 'expanded more-filters panel');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('900dp, text scale 1.3: the toggle stays on the FIX STATUS '
        'row', (tester) async {
      setSurface(tester, 900, heightDp: 900);
      await tester.pumpWidget(
        host(CveScreen(repository: _repo()), textScale: 1.3),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final firstFix = tester.getRect(
        find
            .descendant(
              of: find.byKey(const ValueKey('cve-inline-filters')),
              matching: find.byType(FilterPill),
            )
            .first,
      );
      final toggle = tester.getRect(
        find.byKey(const ValueKey('cve-more-filters-toggle')),
      );
      expect(
        (toggle.center.dy - firstFix.center.dy).abs(),
        lessThanOrEqualTo(1),
      );
      expect((toggle.right - (900 - 12)).abs(), lessThanOrEqualTo(1));
      expect(toggle.left, greaterThan(firstFix.right));
    });

    testWidgets('desktop 8dp rhythm below the FIX STATUS row', (tester) async {
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      // The row's bottom is its tallest child; nothing sits on a line of
      // its own below it any more.
      final fixRow = find
          .ancestor(
            of: find.byKey(const ValueKey('cve-inline-filters')),
            matching: find.byType(Row),
          )
          .first;
      final rowBottom = tester.getRect(fixRow).bottom;
      final divider = tester.getRect(find.byType(Divider).first);
      expect(divider.top - rowBottom, moreOrLessEquals(8));

      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pumpAndSettle();
      final panel = tester.getRect(
        find.byKey(const ValueKey('cve-more-filters')),
      );
      expect(panel.top - tester.getRect(fixRow).bottom, moreOrLessEquals(16));
    });

    testWidgets('expanding More filters does not move the rows above', (
      tester,
    ) async {
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const ValueKey('cve-more-filters-toggle'));
      final before = tester.getRect(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.getRect(toggle), before);
    });

    testWidgets('expanded while loading: one pill-high placeholder', (
      tester,
    ) async {
      final repo = FakeCveRepository(
        pageFor: (_) => [record('CVE-2026-1')],
        familiesCompleter: Completer<List<CveFacet>>(),
      );
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: repo)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('MORE FILTERS'));
      await tester.pump();
      final placeholder = find.byKey(const ValueKey('cve-family-placeholder'));
      expect(placeholder, findsOneWidget);
      expect(
        tester.getSize(placeholder).height,
        FilterPill.heightOf(tester.element(placeholder)),
      );
    });
  });
}
