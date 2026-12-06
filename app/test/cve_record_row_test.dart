// CveRecordRow content: the dot-only fix light (colour, tooltip, semantics,
// the hollow unknown ring), the sort-dependent date and its style, the
// fixed-width severity and CVSS badges, and that families, components and
// the RHCOS chip are not shown.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';

import 'cve_test_support.dart';

Future<void> _pump(
  WidgetTester tester,
  CveRecord r, {
  CveSort sort = CveSort.published,
  ThemeData? theme,
  double? width,
  bool wide = false,
  VoidCallback? onTap,
}) async {
  setSurface(tester, width ?? (wide ? 1280 : 384));
  await tester.pumpWidget(
    host(
      Scaffold(
        body: CveRecordRow(
          record: r,
          sort: sort,
          wide: wide,
          onTap: onTap ?? () {},
        ),
      ),
      theme: theme,
    ),
  );
}

/// The visible date, id and title. `find.text` would also find the
/// invisible copies the fixed-width columns are sized by.
final _date = find.byKey(const ValueKey('cve-row-date'));
final _id = find.byKey(const ValueKey('cve-row-id'));
final _title = find.byKey(const ValueKey('cve-row-title'));

/// The visible badge of a fixed-width column: the last [T] under it (the
/// reserve copies come first in its Stack).
Finder _visibleIn<T>(String column) => find
    .descendant(
      of: find.byKey(ValueKey('cve-row-col-$column')),
      matching: find.byType(T),
    )
    .last;

/// The natural (label-wide) width of [badge], laid out on its own.
Future<double> _naturalWidth(WidgetTester tester, Widget badge) async {
  await tester.pumpWidget(host(Scaffold(body: Center(child: badge))));
  return tester.getSize(find.byWidget(badge)).width;
}

bool _overlapsVertically(Rect a, Rect b) =>
    a.top < b.bottom && b.top < a.bottom;

void main() {
  testWidgets('wide: no title tooltip; the fix-dot tooltip stays; the '
      'title is read once', (tester) async {
    final handle = tester.ensureSemantics();
    final title = 'git: a much longer title that has to ellipsise ' * 4;
    await _pump(
      tester,
      record('CVE-2026-1', title: title, fix: CveFixStatus.partial),
      wide: true,
    );
    expect(tester.takeException(), isNull);
    final row = find.byType(CveRecordRow);
    final tips = tester
        .widgetList<Tooltip>(
          find.descendant(of: row, matching: find.byType(Tooltip)),
        )
        .toList();
    expect(tips.where((t) => t.message == title), isEmpty);
    // The fix dot's tooltip is the row's only one, unchanged.
    expect(tips.map((t) => t.message), [CveFixStatus.partial.label]);
    expect(
      find.descendant(
        of: find.byType(CveFixDot),
        matching: find.byType(Tooltip),
      ),
      findsOneWidget,
    );
    // Screen readers get the title once, from the Text itself.
    var reads = 0;
    bool visit(SemanticsNode n) {
      reads += RegExp(RegExp.escape(title.trim())).allMatches(n.label).length;
      n.visitChildren(visit);
      return true;
    }

    visit(tester.getSemantics(find.byType(Scaffold)));
    expect(reads, 1);
    handle.dispose();
  });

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

  group('no RHCOS chip on the row', () {
    for (final wide in [false, true]) {
      testWidgets(wide ? 'wide' : 'narrow', (tester) async {
        final r = record('CVE-2026-1', nodeOsOnly: true);
        expect(r.nodeOsOnly, isTrue);
        await _pump(tester, r, wide: wide);
        expect(find.textContaining('RHCOS'), findsNothing);
      });
    }
  });

  group('fixed-width badges', () {
    for (final wide in [false, true]) {
      final layout = wide ? 'wide' : 'narrow';
      testWidgets('every severity badge is the widest label\'s width, '
          'label centred ($layout)', (tester) async {
        await loadAppFonts();
        var widest = 0.0;
        for (final s in CveSeverity.values) {
          final w = await _naturalWidth(
            tester,
            CveBadge(label: s.label, color: s.color),
          );
          if (w > widest) widest = w;
        }
        if (wide) {
          // The desktop column also reserves its header word, which is
          // wider than every severity badge, so the header never spills.
          final word = await _naturalWidth(
            tester,
            Builder(
              builder: (c) =>
                  Text('SEVERITY', softWrap: false, style: cveHeaderStyle(c)),
            ),
          );
          // ignore: avoid_print
          print('severity column: badges $widest, SEVERITY word $word');
          if (word > widest) widest = word;
        }
        final natural = {
          for (final s in CveSeverity.values)
            s: await _naturalWidth(tester, CveSeverityBadge(s)),
        };
        // The labels really differ, or this test proves nothing.
        expect(natural.values.toSet().length, greaterThan(1));
        for (final s in CveSeverity.values) {
          await _pump(
            tester,
            record('CVE-2026-1', severity: s.label.toLowerCase()),
            wide: wide,
          );
          expect(tester.takeException(), isNull);
          final badge = _visibleIn<CveSeverityBadge>('severity');
          expect(tester.widget<CveSeverityBadge>(badge).severity, s);
          final rect = tester.getRect(badge);
          expect(rect.width, closeTo(widest, 0.01), reason: s.label);
          final label = tester.getRect(
            find.descendant(of: badge, matching: find.text(s.label)),
          );
          expect(label.center.dx, closeTo(rect.center.dx, 0.5));
        }
      });

      testWidgets('CVSS 1.0 and CVSS 10.0 badges have one width '
          '($layout)', (tester) async {
        await loadAppFonts();
        final widest = await _naturalWidth(
          tester,
          const CveBadge(label: 'CVSS 10.0', color: Colors.white),
        );
        final narrow = await _naturalWidth(
          tester,
          const CveBadge(label: 'CVSS 1.0', color: Colors.white),
        );
        expect(narrow, lessThan(widest));
        for (final score in [1.0, 10.0]) {
          await _pump(tester, record('CVE-2026-1', cvss: score), wide: wide);
          final badge = _visibleIn<CveBadge>('cvss');
          final label = 'CVSS ${score.toStringAsFixed(1)}';
          expect(tester.widget<CveBadge>(badge).label, label);
          expect(tester.getSize(badge).width, closeTo(widest, 0.01));
        }
      });
    }
  });

  group('the date takes the title\'s face, in textSecondary', () {
    for (final wide in [false, true]) {
      for (final sort in CveSort.values) {
        testWidgets('${wide ? 'wide' : 'narrow'}, ${sort.name}', (
          tester,
        ) async {
          await loadAppFonts();
          await _pump(
            tester,
            record(
              'CVE-2026-1',
              published: DateTime.utc(2026, 5, 30),
              lastFix: DateTime.utc(2026, 5, 30),
            ),
            sort: sort,
            wide: wide,
          );
          final date = tester.widget<Text>(_date);
          final title = tester.widget<Text>(_title);
          expect(date.style!.fontFamily, title.style!.fontFamily);
          expect(date.style!.fontFamily, kFontSans);
          expect(date.style!.fontSize, title.style!.fontSize);
          expect(date.style!.fontWeight, title.style!.fontWeight);
          final ctx = tester.element(_date);
          expect(date.style!.color, textSecondaryOf(ctx));
          expect(date.maxLines, 1);
          expect(date.softWrap, isFalse);
          expect(date.overflow, isNot(TextOverflow.ellipsis));
          final p = tester.renderObject<RenderParagraph>(_date);
          expect(
            p.size.width,
            closeTo(p.getMaxIntrinsicWidth(double.infinity), 0.01),
          );
        });
      }
    }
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
      final date = tester.getRect(_date);
      final id = tester.getRect(_id);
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

  group('the date is legible text (>= 4.5:1 on the card)', () {
    for (final theme in [appTheme(), lightTheme()]) {
      testWidgets(theme.brightness.name, (tester) async {
        await _pump(
          tester,
          record('CVE-2026-1', published: DateTime.utc(2026, 11, 20)),
          theme: theme,
        );
        final ctx = tester.element(find.byType(CveRecordRow));
        final color = tester.widget<Text>(_date).style!.color!;
        expect(contrast(color, surfaceOf(ctx)), greaterThanOrEqualTo(4.5));
      });
    }
  });
}
