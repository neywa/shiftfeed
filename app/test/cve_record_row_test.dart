// CveRecordRow content: the fix light's label, the RHCOS chip, family and
// component overflow, and the sort-dependent date.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';

import 'cve_test_support.dart';

Future<void> _pump(
  WidgetTester tester,
  CveRecord r, {
  CveSort sort = CveSort.published,
  ThemeData? theme,
  double width = 384,
}) async {
  setSurface(tester, width);
  await tester.pumpWidget(
    host(
      Scaffold(
        body: CveRecordRow(record: r, sort: sort, onTap: () {}),
      ),
      theme: theme,
    ),
  );
}

void main() {
  group('fix light', () {
    for (final status in CveFixStatus.values) {
      for (final theme in [appTheme(), lightTheme()]) {
        testWidgets('${status.wire} shows its label as text '
            '(${theme.brightness.name})', (tester) async {
          await _pump(tester, record('CVE-2026-1', fix: status), theme: theme);
          final light = find.byType(CveFixLight);
          final label = find.descendant(
            of: light,
            matching: find.text(status.label),
          );
          // Meaning must not rest on colour alone.
          expect(label, findsOneWidget);

          // ...and the label is never drawn in the light's colour, which is
          // tuned as a 3:1 mark, not as 4.5:1 text.
          final ctx = tester.element(light);
          final text = tester.widget<Text>(label);
          expect(text.style!.color, isNot(status.colorOf(ctx)));
          expect(text.style!.color, textSecondaryOf(ctx));

          final dot = tester.widget<CveDot>(
            find.descendant(of: light, matching: find.byType(CveDot)),
          );
          expect(dot.color, status.colorOf(ctx));
        });
      }
    }

    testWidgets('no fix status, no light', (tester) async {
      await _pump(tester, record('CVE-2026-1', fix: null));
      expect(find.byType(CveFixLight), findsNothing);
    });
  });

  group('RHCOS chip', () {
    testWidgets('shown when node_os_only', (tester) async {
      await _pump(tester, record('CVE-2026-1', nodeOsOnly: true));
      expect(find.text('RHCOS'), findsOneWidget);
    });
    testWidgets('hidden otherwise', (tester) async {
      await _pump(tester, record('CVE-2026-1'));
      expect(find.text('RHCOS'), findsNothing);
    });
  });

  group('line 3 summary', () {
    test('two families shown, the rest counted separately', () {
      expect(familyLabels(['A', 'B', 'C']), 'A, B');
      expect(familyOverflow(['A', 'B', 'C']), 1);
      expect(familyOverflow(['A', 'B', 'C', 'D']), 2);
      expect(familyOverflow(['A', 'B']), 0);
      expect(familyLabels([]), '');
    });

    test('first component, the rest counted separately', () {
      expect(componentLabel(['a', 'b', 'c']), 'a');
      expect(componentOverflow(['a', 'b', 'c']), 2);
      expect(componentOverflow(['a']), 0);
      expect(componentLabel([]), '');
    });

    testWidgets('renders families +N · component +N more', (tester) async {
      await _pump(
        tester,
        record(
          'CVE-2026-1',
          families: ['OCP', 'ACM', 'GitOps'],
          components: ['kube-apiserver', 'etcd', 'oauth'],
        ),
        width: 1000,
      );
      expect(find.text('OCP, ACM'), findsOneWidget);
      expect(find.text(' +1'), findsOneWidget);
      expect(find.text(' · '), findsOneWidget);
      expect(find.text('kube-apiserver'), findsOneWidget);
      expect(find.text(' +2 more'), findsOneWidget);
    });

    testWidgets('a long family name never hides the +N', (tester) async {
      // The live case from the device: "Advanced Cluster Management,
      // OpenShift Container Platform" ellipsised the count away.
      await _pump(
        tester,
        record(
          'CVE-2026-1',
          families: [
            'Advanced Cluster Management',
            'OpenShift Container Platform',
            'Other Red Hat operators',
          ],
          components: ['openshift4/ose-kube-apiserver-rhel9', 'b'],
        ),
      );
      expect(tester.takeException(), isNull);
      final plus = find.text(' +1');
      expect(plus, findsOneWidget);
      // Laid out at full width inside the card, i.e. not clipped.
      final card = tester.getRect(find.byType(CveRecordRow));
      final r = tester.getRect(plus);
      expect(r.width, greaterThan(0));
      expect(r.right, lessThanOrEqualTo(card.right));

      // The component is either shown with a usable width or dropped,
      // never squeezed to a bare "…".
      final comp = find.text('openshift4/ose-kube-apiserver-rhel9');
      if (comp.evaluate().isNotEmpty) {
        final box = find.ancestor(of: comp, matching: find.byType(SizedBox));
        expect(tester.getSize(box.first).width,
            greaterThanOrEqualTo(CveRowSummary.minComponentWidth));
      }
    });
  });

  group('trailing meta follows the sort', () {
    final fixed = record(
      'CVE-2026-1',
      published: DateTime.utc(2026, 11, 20),
      lastFix: DateTime.utc(2026, 12, 3),
    );
    final unfixed = record('CVE-2026-2', published: DateTime.utc(2026, 11, 20));

    test('Published for published and CVE number sorts', () {
      expect(rowMeta(fixed, CveSort.published), 'Published 20 Nov 2026');
      expect(rowMeta(fixed, CveSort.number), 'Published 20 Nov 2026');
    });

    test('Fixed <date> or No fix yet for the fix-date sort', () {
      expect(rowMeta(fixed, CveSort.fixDate), 'Fixed 3 Dec 2026');
      expect(rowMeta(unfixed, CveSort.fixDate), 'No fix yet');
    });

    testWidgets('on the row', (tester) async {
      await _pump(tester, unfixed, sort: CveSort.fixDate);
      expect(find.text('No fix yet'), findsOneWidget);
    });
  });

  testWidgets('the card has no default 4dp margin', (tester) async {
    await _pump(tester, record('CVE-2026-1'));
    final card = tester.widget<Card>(find.byType(Card));
    expect(card.margin, EdgeInsets.zero);
  });

  group('line 3 is legible text (>= 4.5:1 on the card)', () {
    for (final theme in [appTheme(), lightTheme()]) {
      testWidgets(theme.brightness.name, (tester) async {
        await _pump(
          tester,
          record(
            'CVE-2026-1',
            families: ['OCP', 'ACM', 'GitOps'],
            nodeOsOnly: true,
          ),
          theme: theme,
        );
        final ctx = tester.element(find.byType(CveRecordRow));
        final surface = surfaceOf(ctx);
        for (final f in [
          find.text(' +1'),
          find.text('RHCOS'),
          find.textContaining('Published'),
        ]) {
          final color = tester.widget<Text>(f).style!.color!;
          expect(
            contrast(color, surface),
            greaterThanOrEqualTo(4.5),
            reason: '$f',
          );
        }
      });
    }
  });

  group('the whole-product marker', () {
    test('is skipped as the name and not counted', () {
      expect(componentLabel([kWholeProductComponent, 'runc']), 'runc');
      expect(componentOverflow([kWholeProductComponent, 'runc']), 0);
      expect(componentLabel([kWholeProductComponent]), '');
      expect(componentOverflow([kWholeProductComponent]), 0);
      expect(componentOverflow(['a', kWholeProductComponent, 'b']), 1);
    });

    testWidgets('["(product)", "runc"] shows runc and no count', (
      tester,
    ) async {
      await loadAppFonts();
      await _pump(
        tester,
        record(
          'CVE-2026-1',
          families: const ['OpenShift Container Platform'],
          components: const [kWholeProductComponent, 'runc'],
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('runc'), findsOneWidget);
      expect(find.textContaining('more'), findsNothing);
      expect(find.textContaining('component'), findsNothing);
      expect(find.textContaining(kWholeProductComponent), findsNothing);
    });

    testWidgets('only ["(product)"] shows only the families', (tester) async {
      await loadAppFonts();
      await _pump(
        tester,
        record(
          'CVE-2016-2183',
          families: const ['OpenShift Container Platform'],
          components: const [kWholeProductComponent],
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('OpenShift Container Platform'), findsOneWidget);
      expect(find.text(' · '), findsNothing);
      expect(find.textContaining('component'), findsNothing);
      expect(find.textContaining(kWholeProductComponent), findsNothing);
    });
  });
}
