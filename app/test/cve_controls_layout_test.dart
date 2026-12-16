// Layout tests for the CVE screen's sort/filter control block.
//
// These pin things that are easy to break silently and invisible to the
// analyzer: the sort row using the same pill as the filter rows, the rows
// sharing a left edge, the 8dp rhythm, the mobile label column, and the
// control block staying out of MainAppBar.bottom (which would need a
// measured bottomHeight).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart'
    show kCveDesktopBreakpoint;
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';

import 'cve_test_support.dart';

Widget _host(Widget child) => MaterialApp(
  theme: appTheme(),
  home: Scaffold(body: child),
);

void main() {
  testWidgets('a FilterPill is exactly heightOf, under the 48dp target', (
    tester,
  ) async {
    // Every control row (the CVE sort and filters, the tables' FILTERS
    // toggles, the desktop feed's LATEST / TOP) is this pill, sized by
    // FilterPill.heightOf, not Material's 48dp button minimum.
    late double expected;
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (context) {
            expected = FilterPill.heightOf(context);
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FilterPill(label: 'ALL', selected: false, onTap: () {}),
              ],
            );
          },
        ),
      ),
    );
    final pill = tester.getSize(find.byType(FilterPill)).height;
    expect(pill, expected);
    expect(pill, lessThan(48.0), reason: "not Material's default tap target");
  });

  group('the CVE screen control block', () {
    Future<void> pumpScreen(WidgetTester tester, {double scale = 1.0}) async {
      setSurface(tester, 384);
      await tester.pumpWidget(
        host(CveScreen(repository: FakeCveRepository()), textScale: scale),
      );
      await tester.pumpAndSettle();
    }

    const sortKeys = [
      ValueKey('cve-sort-published'),
      ValueKey('cve-sort-fixDate'),
      ValueKey('cve-sort-number'),
    ];
    final sortPills = [for (final k in sortKeys) find.byKey(k)];
    final severityPills = [
      for (final s in CveSeverity.values)
        find.widgetWithText(FilterPill, s.label),
    ];

    double lowest(WidgetTester tester, List<Finder> fs) => [
      for (final f in fs) tester.getRect(f).bottom,
    ].reduce((a, b) => a > b ? a : b);

    for (final scale in [1.0, 1.3]) {
      testWidgets('8dp rhythm and a shared left edge at text scale $scale', (
        tester,
      ) async {
        await pumpScreen(tester, scale: scale);
        expect(tester.takeException(), isNull);

        final appBarBottom = tester.getRect(find.byType(AppBar)).bottom;
        final sort = tester.getRect(sortPills.first);
        // The sort row may wrap; its last run ends at the lowest pill.
        final sortBottom = lowest(tester, sortPills);
        final firstPill = tester.getRect(severityPills.first);
        final divider = tester.getRect(find.byType(Divider).first);
        final pills = find.byType(FilterPill);
        final lastPillBottom = lowest(tester, [
          for (final e in pills.evaluate()) find.byWidget(e.widget),
        ]);

        // red rule -> sort row -> filter row -> divider: 8dp each.
        expect(sort.top - appBarBottom, moreOrLessEquals(8));
        expect(firstPill.top - sortBottom, moreOrLessEquals(8));
        expect(divider.top - lastPillBottom, moreOrLessEquals(8));

        // No control is pushed off the right edge (the rows wrap).
        for (final e in pills.evaluate()) {
          expect(
            tester.getRect(find.byWidget(e.widget)).right,
            lessThanOrEqualTo(384 - 16),
          );
        }

        // Sort pills and severity pills start at the same x.
        expect(sort.left, moreOrLessEquals(firstPill.left));
      });
    }

    testWidgets('sort and severity rows use the same pill', (tester) async {
      await pumpScreen(tester);
      final ctx = tester.element(sortPills.first);
      final height = FilterPill.heightOf(ctx);
      for (final f in [...sortPills, ...severityPills]) {
        expect(f, findsOneWidget);
        expect(tester.getSize(f).height, height);
      }
      // Same decoration: compare an unselected sort pill (FIXED; PUBLISHED
      // is the default sort) with an unselected severity pill. Selection
      // only changes the fill, so equal unselected bodies mean one look.
      Material body(Finder pill) => tester.widget<Material>(
        find.descendant(of: pill, matching: find.byType(Material)).first,
      );
      final sortBody = body(sortPills[1]);
      final severityBody = body(severityPills.first);
      expect(sortBody.color, severityBody.color);
      expect(sortBody.shape, severityBody.shape);
    });

    testWidgets('the Filters button is a pill of the pills\' height', (
      tester,
    ) async {
      await pumpScreen(tester);
      final button = find.byKey(const ValueKey('cve-filters-button'));
      expect(button, findsOneWidget);
      final ctx = tester.element(button);
      expect(tester.getSize(button).height, FilterPill.heightOf(ctx));
      expect(tester.getSize(sortPills.first).height, FilterPill.heightOf(ctx));
    });

    testWidgets('all three sort pills fit one line at 384dp, scale 1.0', (
      tester,
    ) async {
      // FilterPill's text merges over the theme's DefaultTextStyle, so with
      // the bundled IBM Plex loaded this is the real layout, not arithmetic.
      // (The sort row's old ToggleButton text, since deleted, had no
      // fontFamily and couldn't be pumped in its device font.)
      await loadAppFonts();
      await pumpScreen(tester);
      final label = tester.getRect(
        find.byKey(const ValueKey('cve-row-label-SORT')),
      );
      final rects = [for (final f in sortPills) tester.getRect(f)];
      for (final r in rects) {
        expect(r.top, rects.first.top, reason: 'sort row wrapped at 384dp');
        expect(r.left, greaterThan(label.right));
        expect(r.right, lessThanOrEqualTo(384 - 16));
        // On the SORT label's line.
        expect((r.center.dy - label.center.dy).abs(), lessThanOrEqualTo(1));
      }
      // ignore: avoid_print
      print(
        'sort row: ${(rects.last.right - rects.first.left).toStringAsFixed(1)}'
        'dp of ${(384 - 16 - rects.first.left).toStringAsFixed(1)}dp',
      );
    });

    testWidgets('row labels never wrap and share one column width', (
      tester,
    ) async {
      // On web 'FILTER' was measured in build() before IBM Plex loaded, so
      // its slot was sized for the fallback font and the R lost its leg.
      // The slot is now sized at layout time by the widest label. Pin
      // that: no soft wrap, both slots equal, each at least its text.
      await pumpScreen(tester);
      final widths = <double>[];
      for (final label in ['SORT', 'FILTER']) {
        final key = find.byKey(ValueKey('cve-row-label-$label'));
        final text = tester.widget<Text>(key);
        expect(text.softWrap, isFalse, reason: label);
        final slot = find.ancestor(of: key, matching: find.byType(Stack)).first;
        final w = tester.getSize(slot).width;
        expect(w, greaterThanOrEqualTo(tester.getSize(key).width));
        widths.add(w);
      }
      expect(widths[0], widths[1], reason: 'label slots differ in width');
    });

    testWidgets('mobile: FIX STATUS neither shows nor widens the labels', (
      tester,
    ) async {
      // Mobile has no FIX STATUS row (fix status is in the sheet), so the
      // label column is sized by SORT / FILTER alone. A wider column would
      // squeeze the sort pills at 384dp.
      await pumpScreen(tester);
      expect(
        find.byKey(const ValueKey('cve-row-label-FIX STATUS')),
        findsNothing,
      );
      expect(find.text('FIX STATUS'), findsNothing);

      final sortKey = find.byKey(const ValueKey('cve-row-label-SORT'));
      final filterKey = find.byKey(const ValueKey('cve-row-label-FILTER'));
      final widest = [
        tester.getSize(sortKey).width,
        tester.getSize(filterKey).width,
      ].reduce((a, b) => a > b ? a : b);
      final slot = find.ancestor(of: sortKey, matching: find.byType(Stack));
      expect(tester.getSize(slot.first).width, widest);
    });

    for (final (width, labels) in [
      (384.0, ['SORT', 'FILTER']),
      // Desktop builds its rows only behind the FILTERS toggle; SORT and
      // SEVERITY are checked expanded, the other four in
      // cve_screen_layout_test.dart.
      (1280.0, ['SORT', 'SEVERITY']),
    ]) {
      testWidgets('row labels use the pills\' font size at ${width}dp', (
        tester,
      ) async {
        setSurface(tester, width, heightDp: 900);
        await tester.pumpWidget(
          host(CveScreen(repository: FakeCveRepository())),
        );
        await tester.pumpAndSettle();
        if (width >= kCveDesktopBreakpoint) {
          await tester.tap(
            find.byKey(const ValueKey('cve-more-filters-toggle')),
          );
          await tester.pumpAndSettle();
        }
        for (final label in labels) {
          final text = tester.widget<Text>(
            find.byKey(ValueKey('cve-row-label-$label')),
          );
          expect(text.style?.fontSize, FilterPill.fontSize, reason: label);
        }
      });
    }

    testWidgets('desktop: the label column fits all six labels, in Plex', (
      tester,
    ) async {
      // Desktop's label set is all six labels, so the column is the widest
      // of them (HIDE RHCOS-ONLY) on every expand. Collapsed, no column is
      // built. Measured with the bundled IBM Plex, so the printed width is
      // the device's.
      await loadAppFonts();
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: FakeCveRepository())));
      await tester.pumpAndSettle();
      Finder slotOf() => find
          .ancestor(
            of: find.byKey(const ValueKey('cve-row-label-SORT')),
            matching: find.byType(Stack),
          )
          .first;
      final toggle = find.byKey(const ValueKey('cve-more-filters-toggle'));
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      final column = tester.getSize(slotOf()).width;
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cve-row-label-SORT')), findsNothing);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.getSize(slotOf()).width, column);
      final widths = {
        for (final label in [
          'SORT',
          'SEVERITY',
          'FIX STATUS',
          'PRODUCT FAMILY',
          'COMPONENT',
          'HIDE RHCOS-ONLY',
        ])
          label: tester
              .getSize(find.byKey(ValueKey('cve-row-label-$label')))
              .width,
      };
      final widest = widths.values.reduce((a, b) => a > b ? a : b);
      expect(column, widest);
      // ignore: avoid_print
      print(
        'IBM Plex, text scale 1.0: label column ${column.toStringAsFixed(1)}'
        'dp; labels ${widths.map((k, v) => MapEntry(k, v.toStringAsFixed(1)))}',
      );
    });

    test('the control block is not hosted in MainAppBar.bottom', () {
      // MainAppBar.preferredSize is read before `bottom` is laid out, so a
      // block moved into the app bar needs a measured bottomHeight >= its
      // real height. Today it scrolls in the body, and the CVE tab's
      // MainAppBar passes neither bottom nor bottomHeight. If this fails,
      // you moved it: measure the block and pass bottomHeight.
      final src = File('lib/screens/cve_screen.dart').readAsStringSync();
      final call = RegExp(r'MainAppBar\(([^;]*?)\)\s*:').firstMatch(src);
      expect(call, isNotNull, reason: 'MainAppBar( call not found');
      expect(call!.group(1), isNot(contains('bottom')));
    });
  });
}
