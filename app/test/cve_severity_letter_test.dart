// CveSeverityLetter: the LATEST CVES sidebar's compact severity mark. A
// square holding the first letter of the severity label, the same size for
// every severity at every text scale, by layout alone.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';

import 'cve_test_support.dart';

const _letterKey = ValueKey('cve-severity-letter-text');

Widget _all({bool withBlank = false}) => Scaffold(
  body: Wrap(
    spacing: 8,
    children: [
      for (final s in CveSeverity.values)
        CveSeverityLetter(s, key: ValueKey(s)),
      if (withBlank) CveSeverityLetter.blank(key: const ValueKey('blank')),
    ],
  ),
);

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  for (final scale in [1.0, 1.3]) {
    testWidgets('square, one size for all four, text scale $scale', (
      tester,
    ) async {
      await loadAppFonts();
      setSurface(tester, 1280);
      await tester.pumpWidget(host(_all(withBlank: true), textScale: scale));
      expect(tester.takeException(), isNull);

      final first = tester.getSize(find.byKey(ValueKey(CveSeverity.critical)));
      for (final s in CveSeverity.values) {
        final square = find.byKey(ValueKey(s));
        final size = tester.getSize(square);
        // Square.
        expect(size.width, closeTo(size.height, 0.5), reason: s.label);
        // The same size as every other severity.
        expect(size.width, closeTo(first.width, 0.5), reason: s.label);
        expect(size.height, closeTo(first.height, 0.5), reason: s.label);

        // The visible letter is the label's first letter, from the enum.
        final letter = find.descendant(
          of: square,
          matching: find.byKey(_letterKey),
        );
        final text = tester.widget<Text>(letter);
        expect(text.data, s.label.substring(0, 1));
        // Centred in the square.
        expect(
          tester.getCenter(letter).dx,
          closeTo(tester.getCenter(square).dx, 0.5),
        );
        expect(
          tester.getCenter(letter).dy,
          closeTo(tester.getCenter(square).dy, 0.5),
        );
      }
      // The unrated slot is exactly the square's size.
      final blank = tester.getSize(find.byKey(const ValueKey('blank')));
      expect(blank.width, closeTo(first.width, 0.5));
      expect(blank.height, closeTo(first.height, 0.5));
      // ignore: avoid_print
      print(
        'scale $scale: square side ${first.width.toStringAsFixed(1)} x '
        '${first.height.toStringAsFixed(1)} dp',
      );
    });
  }

  testWidgets('solid severity fill, letter in maxContrastOn(fill)', (
    tester,
  ) async {
    setSurface(tester, 1280);
    await tester.pumpWidget(host(_all()));
    for (final s in CveSeverity.values) {
      final square = find.byKey(ValueKey(s));
      final text = tester.widget<Text>(
        find.descendant(of: square, matching: find.byKey(_letterKey)),
      );
      expect(text.style!.color, maxContrastOn(s.color), reason: s.label);
      expect(text.style!.fontSize, CveSeverityLetter.fontSize);
      expect(text.style!.fontWeight, FontWeight.w700);
      final box = tester.widget<DecoratedBox>(
        find.descendant(of: square, matching: find.byType(DecoratedBox)).first,
      );
      final deco = box.decoration as BoxDecoration;
      expect(deco.color, s.color, reason: s.label);
      expect(deco.border, isNull);
      expect(deco.borderRadius, BorderRadius.circular(3));
    }
  });

  // A lone 9px letter is the whole signal: it must clear 4.5:1 on its fill.
  test('letter vs fill is at least 4.5:1 for every severity', () {
    for (final s in CveSeverity.values) {
      final ratio = _contrast(maxContrastOn(s.color), s.color);
      // ignore: avoid_print
      print('${s.label}: letter vs fill ${ratio.toStringAsFixed(2)}:1');
      expect(ratio, greaterThanOrEqualTo(4.5), reason: s.label);
    }
  });

  group('maxContrastOn', () {
    test('black on light fills, white on dark ones', () {
      for (final c in const [
        Color(0xFFFFFFFF),
        Color(0xFFFFAA00),
        Color(0xFFFF0000),
      ]) {
        expect(maxContrastOn(c), Colors.black, reason: '$c');
      }
      for (final c in const [
        Color(0xFF000000),
        Color(0xFF1A1A1A),
        Color(0xFF0D0D0D),
      ]) {
        expect(maxContrastOn(c), Colors.white, reason: '$c');
      }
    });

    test('its pick never contrasts less than the other one', () {
      final fills = [
        for (final s in CveSeverity.values) s.color,
        for (var v = 0; v <= 255; v += 15) Color.fromARGB(255, v, v, v),
      ];
      for (final c in fills) {
        final pick = maxContrastOn(c);
        final other = pick == Colors.black ? Colors.white : Colors.black;
        expect(
          _contrast(pick, c),
          greaterThanOrEqualTo(_contrast(other, c)),
          reason: '$c',
        );
      }
    });
  });

  testWidgets('semantics: "Severity: <Title>", read once', (tester) async {
    setSurface(tester, 1280);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(host(_all(withBlank: true)));
    const titles = {
      CveSeverity.critical: 'Severity: Critical',
      CveSeverity.high: 'Severity: High',
      CveSeverity.medium: 'Severity: Medium',
      CveSeverity.low: 'Severity: Low',
    };
    for (final s in CveSeverity.values) {
      expect(
        tester.getSemantics(find.byKey(ValueKey(s))),
        matchesSemantics(label: titles[s]),
      );
      expect(find.bySemanticsLabel(titles[s]!), findsOneWidget);
      // The bare letter is never a node of its own.
      expect(find.bySemanticsLabel(s.label.substring(0, 1)), findsNothing);
      // The tooltip carries the full label.
      final tip = tester.widget<Tooltip>(
        find.descendant(
          of: find.byKey(ValueKey(s)),
          matching: find.byType(Tooltip),
        ),
      );
      expect(tip.message, s.label);
      expect(tip.excludeFromSemantics, isTrue);
    }
    // The blank slot says nothing and has no letter.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('blank')),
        matching: find.byKey(_letterKey),
      ),
      findsNothing,
    );
    expect(find.bySemanticsLabel(RegExp('^Severity')), findsNWidgets(4));
    handle.dispose();
  });

  // Report only (CLAUDE.md "Known gap"): the solid square as a 3:1 UI mark
  // against the sidebar's surfaceOf, in both themes.
  test('square vs surface (report only)', () {
    for (final (name, surface) in [
      ('dark', kSurface),
      ('light', kLightSurface),
    ]) {
      for (final s in CveSeverity.values) {
        // ignore: avoid_print
        print(
          '$name ${s.label}: square vs surface '
          '${_contrast(s.color, surface).toStringAsFixed(2)}:1',
        );
      }
    }
  });
}
