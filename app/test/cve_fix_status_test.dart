// Tests for CveFixStatus: the wire contract with the scraper's rollup() and
// the per-theme status colours' contrast.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/theme/app_theme.dart';

/// WCAG 2.x relative contrast ratio. Re-derived here rather than imported,
/// as in filter_pill_test.dart: a test reusing the app's own math could
/// agree with a broken implementation.
double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  group('wire contract', () {
    test('the three wire strings round-trip', () {
      for (final s in CveFixStatus.values) {
        expect(CveFixStatus.fromWire(s.wire), s);
      }
      expect(CveFixStatus.values.map((s) => s.wire).toSet(),
          {'none', 'partial', 'full'});
    });

    test('anything else is null, never a guess', () {
      // A guess either shows an unfixed CVE as fixed or hides a fix.
      for (final raw in [null, '', 'FULL', 'Full', ' full', 'fixed', 'n/a']) {
        expect(CveFixStatus.fromWire(raw), isNull, reason: '$raw');
      }
    });

    test('labels', () {
      expect(CveFixStatus.none.label, 'Not fixed');
      expect(CveFixStatus.partial.label, 'Partially fixed');
      expect(CveFixStatus.full.label, 'Fixed');
    });
  });

  group('colorOf contrast against surfaceOf (WCAG non-text, >= 3:1)', () {
    for (final brightness in Brightness.values) {
      testWidgets('${brightness.name} theme', (tester) async {
        late BuildContext ctx;
        await tester.pumpWidget(MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Builder(builder: (context) {
            ctx = context;
            return const SizedBox();
          }),
        ));
        final surface = surfaceOf(ctx);
        expect(surface,
            brightness == Brightness.dark ? kSurface : kLightSurface);

        final colors = <Color>{};
        for (final s in CveFixStatus.values) {
          final c = s.colorOf(ctx);
          final ratio = _contrast(c, surface);
          // Visible with `flutter test -r expanded`; the measured numbers
          // are also recorded on CveFixStatus.colorOf.
          debugPrint('${brightness.name} ${s.name}: '
              '${ratio.toStringAsFixed(2)}:1');
          expect(ratio, greaterThanOrEqualTo(3.0),
              reason: '${s.name} on ${brightness.name} surface is '
                  '${ratio.toStringAsFixed(2)}:1');
          colors.add(c);
        }
        expect(colors.length, CveFixStatus.values.length,
            reason: 'two statuses share a colour');
      });
    }
  });
}
