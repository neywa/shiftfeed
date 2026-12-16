// Layout tests for the CVE screen's sort/filter control block.
//
// These pin things that are easy to break silently and invisible to the
// analyzer: the mobile block being the FILTERS pill alone on the 8dp
// rhythm, the desktop sort row using the same pill as the filter rows, the
// desktop label column, and the control block staying out of
// MainAppBar.bottom (which would need a measured bottomHeight).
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
    final button = find.byKey(const ValueKey('cve-filters-button'));
    final controls = find.byKey(const ValueKey('cve-controls'));

    // The two-line layout: the FILTERS pill is the only control above the
    // list. Sort, severity and the rest are in the sheet it opens.
    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('mobile: the FILTERS pill alone, 8dp rhythm, at text scale '
          '$scale', (tester) async {
        // The bundled IBM Plex, as on the device: under the test font (a
        // full-em square per glyph) a CVE row itself overflows at 2.0.
        await loadAppFonts();
        await pumpScreen(tester, scale: scale);
        expect(tester.takeException(), isNull);

        // Exactly one control: the FILTERS pill.
        expect(
          find.descendant(of: controls, matching: find.byType(FilterPill)),
          findsOneWidget,
        );
        expect(button, findsOneWidget);
        // No label column, no sort or severity pills.
        expect(
          find.byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith('cve-row-label-'),
          ),
          findsNothing,
        );
        expect(find.text('SORT'), findsNothing);
        expect(find.text('FILTER'), findsNothing);
        for (final f in [...sortPills, ...severityPills]) {
          expect(f, findsNothing);
        }

        final pill = tester.getRect(button);
        final appBarBottom = tester.getRect(find.byType(AppBar)).bottom;
        final divider = tester.getRect(
          find.descendant(of: controls, matching: find.byType(Divider)),
        );
        // Left-aligned at hPad, one pill high.
        expect(pill.left, 16);
        expect(pill.height, FilterPill.heightOf(tester.element(button)));
        expect(pill.right, lessThanOrEqualTo(384 - 16));
        // red rule -> [_gap] -> pill -> [_gap] -> divider.
        expect(pill.top - appBarBottom, moreOrLessEquals(8));
        expect(divider.top - pill.bottom, moreOrLessEquals(8));
        if (scale != 1.3) {
          // ignore: avoid_print
          print(
            'FILTERS pill at 384dp, text scale $scale: '
            '${pill.height.toStringAsFixed(1)}dp high',
          );
        }
      });
    }

    testWidgets('mobile: the FILTERS pill counts severities plus filters, '
        'not sort', (tester) async {
      await pumpScreen(tester);
      expect(find.text('FILTERS'), findsOneWidget);
      // The pill is unselected: its icon is the secondary text colour.
      Icon icon() => tester.widget<Icon>(
        find.descendant(of: button, matching: find.byIcon(Icons.tune)),
      );
      expect(icon().color, textSecondaryOf(tester.element(button)));

      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cve-sort-number')));
      await tester.tap(find.widgetWithText(FilterPill, 'LOW'));
      await tester.tap(find.widgetWithText(FilterPill, 'NOT FIXED'));
      await tester.pump();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      expect(find.text('FILTERS · 2'), findsOneWidget);
      expect(tester.widget<FilterPill>(button).selected, isTrue);
      expect(icon().color, onAccent(kRed));
    });

    testWidgets('desktop: sort and severity rows use the same pill', (
      tester,
    ) async {
      // On mobile both rows are in the sheet; desktop keeps them together
      // in its FILTERS panel, so the one-look guarantee is pinned there.
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: FakeCveRepository())));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pumpAndSettle();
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

    testWidgets('row labels use the pills\' font size at 1280dp', (
      tester,
    ) async {
      // Desktop builds its rows only behind the FILTERS toggle; SORT and
      // SEVERITY are checked expanded, the other four in
      // cve_screen_layout_test.dart. Mobile has no row labels.
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: FakeCveRepository())));
      await tester.pumpAndSettle();
      expect(1280, greaterThanOrEqualTo(kCveDesktopBreakpoint));
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pumpAndSettle();
      for (final label in ['SORT', 'SEVERITY']) {
        final text = tester.widget<Text>(
          find.byKey(ValueKey('cve-row-label-$label')),
        );
        expect(text.style?.fontSize, FilterPill.fontSize, reason: label);
      }
    });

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
