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
}) async {
  setSurface(tester, 384);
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
    test('two families shown, the rest as +N', () {
      expect(familySummary(['A', 'B', 'C']), 'A, B +1');
      expect(familySummary(['A', 'B', 'C', 'D']), 'A, B +2');
      expect(familySummary(['A', 'B']), 'A, B');
      expect(familySummary([]), '');
    });

    test('first component, then +N more', () {
      expect(componentSummary(['a', 'b', 'c']), 'a +2 more');
      expect(componentSummary(['a']), 'a');
      expect(componentSummary([]), '');
    });

    testWidgets('renders families · components on the row', (tester) async {
      await _pump(
        tester,
        record(
          'CVE-2026-1',
          families: ['OCP', 'ACM', 'GitOps'],
          components: ['kube-apiserver', 'etcd', 'oauth'],
        ),
      );
      expect(find.text('OCP, ACM +1 · kube-apiserver +2 more'), findsOneWidget);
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
}
