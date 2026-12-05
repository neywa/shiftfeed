// CveRecordRow content: the dot-only fix light (colour, tooltip, semantics,
// the hollow unknown ring), the RHCOS chip on line 1, the sort-dependent
// date on line 1, and that families and components are no longer shown.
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
  VoidCallback? onTap,
}) async {
  setSurface(tester, width);
  await tester.pumpWidget(
    host(
      Scaffold(
        body: CveRecordRow(record: r, sort: sort, onTap: onTap ?? () {}),
      ),
      theme: theme,
    ),
  );
}

bool _overlapsVertically(Rect a, Rect b) =>
    a.top < b.bottom && b.top < a.bottom;

void main() {
  group('fix dot', () {
    for (final status in CveFixStatus.values) {
      for (final theme in [appTheme(), lightTheme()]) {
        testWidgets('${status.wire}: coloured dot, tooltip and semantics, '
            'no label text (${theme.brightness.name})', (tester) async {
          final handle = tester.ensureSemantics();
          await _pump(tester, record('CVE-2026-1', fix: status), theme: theme);
          final dotFinder = find.byType(CveFixDot);
          expect(dotFinder, findsOneWidget);

          // The row carries no fix label text; the detail view keeps it.
          expect(
            find.descendant(
              of: find.byType(CveRecordRow),
              matching: find.text(status.label),
            ),
            findsNothing,
          );

          final ctx = tester.element(dotFinder);
          final dot = tester.widget<CveDot>(
            find.descendant(of: dotFinder, matching: find.byType(CveDot)),
          );
          expect(dot.color, status.colorOf(ctx));

          final tip = tester.widget<Tooltip>(
            find.descendant(of: dotFinder, matching: find.byType(Tooltip)),
          );
          expect(tip.message, status.label);

          expect(
            tester.getSemantics(dotFinder).label,
            'Fix status: ${status.label}',
          );
          handle.dispose();
        });
      }
    }

    for (final theme in [appTheme(), lightTheme()]) {
      testWidgets('unknown status: hollow muted ring, never a guessed colour '
          '(${theme.brightness.name})', (tester) async {
        final handle = tester.ensureSemantics();
        await _pump(tester, record('CVE-2026-1', fix: null), theme: theme);
        final dotFinder = find.byType(CveFixDot);
        expect(dotFinder, findsOneWidget);
        expect(
          find.descendant(of: dotFinder, matching: find.byType(CveDot)),
          findsNothing,
        );

        final ctx = tester.element(dotFinder);
        final ring = tester.widget<Container>(
          find.descendant(of: dotFinder, matching: find.byType(Container)),
        );
        final deco = ring.decoration! as BoxDecoration;
        expect(deco.color, isNull);
        expect(deco.shape, BoxShape.circle);
        expect((deco.border! as Border).top.color, textMutedOf(ctx));

        final tip = tester.widget<Tooltip>(
          find.descendant(of: dotFinder, matching: find.byType(Tooltip)),
        );
        expect(tip.message, 'Fix status unknown');
        expect(tester.getSemantics(dotFinder).label, 'Fix status: unknown');
        handle.dispose();
      });
    }

    testWidgets('a plain tap on the dot opens the row', (tester) async {
      var taps = 0;
      await _pump(tester, record('CVE-2026-1'), onTap: () => taps++);
      await tester.tap(find.byType(CveFixDot));
      await tester.pumpAndSettle();
      expect(taps, 1);
    });
  });

  testWidgets('families and components are not on the row', (tester) async {
    await _pump(
      tester,
      record(
        'CVE-2026-1',
        families: const ['OCP', 'ACM'],
        components: const ['runc', 'etcd'],
      ),
    );
    for (final s in ['runc', 'etcd', 'OCP', 'ACM']) {
      expect(find.textContaining(s), findsNothing, reason: s);
    }
  });

  group('RHCOS chip', () {
    testWidgets('shown on line 1 when node_os_only', (tester) async {
      // Real Plex/mono metrics: the test font's square glyphs are wider and
      // would wrap RHCOS to a second badge run at 384dp.
      await loadAppFonts();
      await _pump(tester, record('CVE-2026-1', nodeOsOnly: true));
      expect(find.text('RHCOS'), findsOneWidget);
      expect(
        _overlapsVertically(
          tester.getRect(find.text('RHCOS')),
          tester.getRect(find.text('CVE-2026-1')),
        ),
        isTrue,
      );
    });
    testWidgets('hidden otherwise', (tester) async {
      await _pump(tester, record('CVE-2026-1'));
      expect(find.text('RHCOS'), findsNothing);
    });
  });

  group('the date follows the sort', () {
    final fixed = record(
      'CVE-2026-1',
      published: DateTime.utc(2026, 11, 20),
      lastFix: DateTime.utc(2026, 12, 3),
    );
    final unfixed = record('CVE-2026-2', published: DateTime.utc(2026, 11, 20));

    test('the bare date for published and CVE number sorts', () {
      expect(rowMeta(fixed, CveSort.published), '20 Nov 2026');
      expect(rowMeta(fixed, CveSort.number), '20 Nov 2026');
    });

    test('Fixed <date> or No fix yet for the fix-date sort', () {
      expect(rowMeta(fixed, CveSort.fixDate), 'Fixed 3 Dec 2026');
      expect(rowMeta(unfixed, CveSort.fixDate), 'No fix yet');
    });

    final undated = record('CVE-2026-3', noPublicDate: true);

    test('null for published and CVE number sorts with no public_date', () {
      expect(undated.publicDate, isNull);
      expect(rowMeta(undated, CveSort.published), isNull);
      expect(rowMeta(undated, CveSort.number), isNull);
    });

    for (final sort in [CveSort.published, CveSort.number]) {
      testWidgets('no public_date: no date on the row, the dot stays '
          '(${sort.name})', (tester) async {
        await _pump(tester, undated, sort: sort);
        expect(
          find.textContaining(RegExp(r'\d{1,2} [A-Z][a-z]{2} \d{4}')),
          findsNothing,
        );
        expect(find.text('No fix yet'), findsNothing);
        expect(find.textContaining('Fixed'), findsNothing);
        expect(find.byType(CveFixDot), findsOneWidget);
      });
    }

    testWidgets('on the row', (tester) async {
      await _pump(tester, unfixed, sort: CveSort.fixDate);
      expect(find.text('No fix yet'), findsOneWidget);
    });

    testWidgets('on line 1, left of the fix dot', (tester) async {
      await loadAppFonts();
      await _pump(tester, fixed);
      final date = tester.getRect(find.text('20 Nov 2026'));
      final id = tester.getRect(find.text('CVE-2026-1'));
      final dot = tester.getRect(find.byType(CveFixDot));
      expect(_overlapsVertically(date, id), isTrue);
      expect(date.right, lessThanOrEqualTo(dot.left));
    });
  });

  testWidgets('the card has no default 4dp margin', (tester) async {
    await _pump(tester, record('CVE-2026-1'));
    final card = tester.widget<Card>(find.byType(Card));
    expect(card.margin, EdgeInsets.zero);
  });

  group(
    'the line-1 date and RHCOS are legible text (>= 4.5:1 on the card)',
    () {
      for (final theme in [appTheme(), lightTheme()]) {
        testWidgets(theme.brightness.name, (tester) async {
          await _pump(
            tester,
            record(
              'CVE-2026-1',
              nodeOsOnly: true,
              published: DateTime.utc(2026, 11, 20),
            ),
            theme: theme,
          );
          final ctx = tester.element(find.byType(CveRecordRow));
          final surface = surfaceOf(ctx);
          for (final f in [find.text('20 Nov 2026'), find.text('RHCOS')]) {
            final color = tester.widget<Text>(f).style!.color!;
            expect(
              contrast(color, surface),
              greaterThanOrEqualTo(4.5),
              reason: '$f',
            );
          }
        });
      }
    },
  );
}
