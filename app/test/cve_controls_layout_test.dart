// Layout tests for the CVE screen's sort/filter control block.
//
// These pin things that are easy to break silently and invisible to the
// analyzer: the sort buttons matching the pills' height, the two rows
// sharing a left edge, the 8dp rhythm, and the control block staying out
// of MainAppBar.bottom (which would need a measured bottomHeight).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';
import 'package:shiftfeed/widgets/toggle_button.dart';

import 'cve_test_support.dart';

Widget _host(Widget child) => MaterialApp(
  theme: appTheme(),
  home: Scaffold(body: child),
);

void main() {
  group('dense ToggleButton matches FilterPill height', () {
    testWidgets('same height at default text scale', (tester) async {
      await tester.pumpWidget(
        _host(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ToggleButton(
                label: 'Date',
                selected: true,
                dense: true,
                onTap: () {},
              ),
              FilterPill(label: 'CRITICAL', selected: false, onTap: () {}),
            ],
          ),
        ),
      );
      final toggle = tester.getSize(find.byType(ToggleButton)).height;
      final pill = tester.getSize(find.byType(FilterPill)).height;
      expect(toggle, pill);
    });

    testWidgets('same height at a large text scale', (tester) async {
      // Pinned to heightOf() rather than a hardcoded padding precisely so
      // this holds when the user scales type up.
      await tester.pumpWidget(
        _host(
          MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.8)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ToggleButton(
                  label: 'Date',
                  selected: true,
                  dense: true,
                  onTap: () {},
                ),
                FilterPill(label: 'CRITICAL', selected: false, onTap: () {}),
              ],
            ),
          ),
        ),
      );
      final toggle = tester.getSize(find.byType(ToggleButton)).height;
      final pill = tester.getSize(find.byType(FilterPill)).height;
      expect(toggle, pill);
    });

    testWidgets('non-dense keeps the full-size button for the feed', (
      tester,
    ) async {
      // The feed's desktop Latest/Top must NOT shrink — dense is opt-in.
      await tester.pumpWidget(
        _host(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ToggleButton(label: 'Latest', selected: true, onTap: () {}),
              FilterPill(label: 'ALL', selected: false, onTap: () {}),
            ],
          ),
        ),
      );
      final toggle = tester.getSize(find.byType(ToggleButton)).height;
      final pill = tester.getSize(find.byType(FilterPill)).height;
      expect(toggle, greaterThan(pill));
      expect(toggle, 48.0, reason: "Material's default tap target");
    });
  });

  group('dense button still has a usable hit area', () {
    testWidgets('responds to a tap at its centre', (tester) async {
      // shrinkWrap removes the 48dp padded tap target; make sure the
      // button is still actually tappable at its rendered size.
      var taps = 0;
      await tester.pumpWidget(
        _host(
          Center(
            child: ToggleButton(
              label: 'Date',
              selected: false,
              dense: true,
              onTap: () => taps++,
            ),
          ),
        ),
      );
      await tester.tap(find.byType(ToggleButton));
      await tester.pump();
      expect(taps, 1);
    });
  });

  group('the CVE screen control block', () {
    Future<void> pumpScreen(WidgetTester tester, {double scale = 1.0}) async {
      setSurface(tester, 384);
      await tester.pumpWidget(
        host(CveScreen(repository: FakeCveRepository()), textScale: scale),
      );
      await tester.pumpAndSettle();
    }

    Rect rectOf(WidgetTester tester, Finder f) => tester.getRect(f.first);

    for (final scale in [1.0, 1.3]) {
      testWidgets('8dp rhythm and a shared left edge at text scale $scale', (
        tester,
      ) async {
        await pumpScreen(tester, scale: scale);
        expect(tester.takeException(), isNull);

        final appBarBottom = tester.getRect(find.byType(AppBar)).bottom;
        final sort = rectOf(tester, find.byType(ToggleButton));
        // The sort row may wrap; its last run ends at the lowest button.
        final sortBottom = [
          for (final e in find.byType(ToggleButton).evaluate())
            tester.getRect(find.byWidget(e.widget)).bottom,
        ].reduce((a, b) => a > b ? a : b);
        final pills = find.byType(FilterPill);
        final firstPill = rectOf(tester, pills);
        final divider = rectOf(tester, find.byType(Divider));
        final lastPillBottom = [
          for (final e in pills.evaluate())
            tester.getRect(find.byWidget(e.widget)).bottom,
        ].reduce((a, b) => a > b ? a : b);

        // red rule -> sort row -> filter row -> divider: 8dp each.
        expect(sort.top - appBarBottom, moreOrLessEquals(8));
        expect(firstPill.top - sortBottom, moreOrLessEquals(8));
        expect(divider.top - lastPillBottom, moreOrLessEquals(8));

        // No control is pushed off the right edge (the sort row wraps).
        for (final e in [
          ...find.byType(ToggleButton).evaluate(),
          ...pills.evaluate(),
        ]) {
          expect(
            tester.getRect(find.byWidget(e.widget)).right,
            lessThanOrEqualTo(384 - 16),
          );
        }

        // Sort buttons and severity pills start at the same x.
        expect(sort.left, moreOrLessEquals(firstPill.left));
      });
    }

    testWidgets('the Filters button is a pill of the pills\' height', (
      tester,
    ) async {
      await pumpScreen(tester);
      final button = find.byKey(const ValueKey('cve-filters-button'));
      expect(button, findsOneWidget);
      final ctx = tester.element(button);
      expect(tester.getSize(button).height, FilterPill.heightOf(ctx));
      expect(
        tester.getSize(find.byType(ToggleButton).first).height,
        FilterPill.heightOf(ctx),
      );
    });

    testWidgets('all three sort options fit one line at 384dp, scale 1.0', (
      tester,
    ) async {
      // Measured with real fonts, as arithmetic over the laid-out pieces.
      // The buttons can't simply be pumped: ToggleButton's text style has
      // no fontFamily (a ButtonStyle.textStyle replaces the theme's
      // labelLarge), which Android renders in Roboto but flutter_test
      // renders in its square-glyph font, and that can't be overridden.
      // So the label column and button positions come from the real layout,
      // and each label is measured in Roboto with ToggleButton's own style.
      // The device screenshot is the final check.
      await loadAppFonts();
      await pumpScreen(tester);
      final buttons = find.byType(ToggleButton);
      expect(buttons, findsNWidgets(3));
      final firstLeft = tester.getRect(buttons.first).left;
      const contentRight = 384.0 - 16; // the block's right padding

      const style = TextStyle(
        fontFamily: 'Roboto',
        fontSize: 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 1.0,
      );
      const buttonPadding = 16.0 * 2; // ToggleButton's horizontal padding
      const spacing = 6.0; // the sort Wrap's spacing
      var width = 0.0;
      final labels = ['PUBLISHED', 'FIXED', 'CVE ID'];
      for (final label in labels) {
        expect(find.widgetWithText(ToggleButton, label), findsOneWidget);
        final painter = TextPainter(
          text: TextSpan(text: label, style: style),
          textDirection: TextDirection.ltr,
        )..layout();
        width += painter.width + buttonPadding;
      }
      width += spacing * (labels.length - 1);
      final room = contentRight - firstLeft;
      // ignore: avoid_print
      print(
        'sort row: ${width.toStringAsFixed(1)}dp of '
        '${room.toStringAsFixed(1)}dp',
      );
      expect(
        width,
        lessThanOrEqualTo(room),
        reason: 'sort row would wrap at 384dp / 1.0',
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
