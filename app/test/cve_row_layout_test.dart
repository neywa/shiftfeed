// Layout tests for CveRecordRow: the two-line row at the real phone width,
// and the one-line table row (`wide`) at a desktop width.
//
// What can go wrong is invisible to the analyzer: line 1 (id + severity +
// CVSS on the left, the date and fix dot on the right) overflowing or
// clipping the date at 384dp, which is a render error or a silent cut, not
// a compile one; the title growing past two lines; or, on desktop, a
// column drifting between rows, so the table stops lining up.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';

import 'cve_test_support.dart';

Future<double> _rowHeight(
  WidgetTester tester,
  CveRecord r, {
  double textScale = 1.0,
  CveSort sort = CveSort.published,
}) async {
  setSurface(tester, 384);
  await tester.pumpWidget(
    host(
      Scaffold(
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Align(
            alignment: Alignment.topCenter,
            child: CveRecordRow(record: r, sort: sort, onTap: () {}),
          ),
        ),
      ),
      textScale: textScale,
    ),
  );
  return tester.getSize(find.byType(CveRecordRow)).height;
}

const _long =
    'A flaw was found in the Kubernetes API server where a crafted request '
    'with chunked transfer encoding bypasses admission and allows an '
    'authenticated user to smuggle a second request past the proxy layer';

final _date = find.byKey(const ValueKey('cve-row-date'));
final _title = find.byKey(const ValueKey('cve-row-title'));

/// The desktop rows: 5-, 6- and 7-digit ids (CVE-2017-1000117 is a real
/// 7-digit id in the catalogue), each severity and none, CVSS
/// present (1.0 to 10.0) and absent, short and long titles, fixed and
/// unfixed, with and without a public date. May is the widest month in
/// IBM Plex Sans.
final _desktopRows = [
  record(
    'CVE-2026-12345',
    severity: 'critical',
    cvss: 10.0,
    published: DateTime.utc(2026, 5, 30),
    lastFix: DateTime.utc(2026, 5, 30),
    title: 'Short title',
  ),
  record(
    'CVE-2026-123456',
    severity: 'important',
    cvss: null,
    title: '$_long $_long',
    published: DateTime.utc(2026, 1, 1),
  ),
  record(
    'CVE-2025-1234',
    severity: 'moderate',
    cvss: 1.0,
    lastFix: DateTime.utc(2026, 7, 1),
  ),
  record('CVE-2024-99999', severity: 'low', cvss: 5.3, title: _long),
  record(
    'CVE-2017-1000117',
    severity: 'important',
    cvss: 8.8,
    lastFix: DateTime.utc(2017, 8, 10),
    title: 'git: arbitrary code execution via a crafted ssh:// URL',
  ),
  record(
    'CVE-2026-100000',
    severity: null,
    cvss: null,
    fix: null,
    noPublicDate: true,
    title: 'Unrated',
  ),
];

void main() {
  // Longest real line 1: a 6-digit sequence, CRITICAL, CVSS 10.0, and the
  // widest dates ("30 May 2026", "Fixed 30 May 2026"; May is the widest
  // month in Plex). The badges may wrap to a second run; the date must
  // never be clipped or ellipsised, and the row stays two lines.
  for (final scale in [1.0, 1.3]) {
    for (final (sort, date) in [
      (CveSort.published, '30 May 2026'),
      (CveSort.fixDate, 'Fixed 30 May 2026'),
      (CveSort.fixDate, 'No fix yet'),
    ]) {
      testWidgets('the widest line 1 does not overflow at 384dp '
          '("$date", text scale $scale)', (tester) async {
        await loadAppFonts();
        await _rowHeight(
          tester,
          record(
            'CVE-2026-123456',
            severity: 'critical',
            cvss: 10.0,
            fix: CveFixStatus.partial,
            published: DateTime.utc(2026, 5, 30),
            lastFix: date == 'No fix yet' ? null : DateTime.utc(2026, 5, 30),
          ),
          textScale: scale,
          sort: sort,
        );
        expect(tester.takeException(), isNull);
        expect(tester.widget<Text>(_date).data, date);
        final p = tester.renderObject<RenderParagraph>(_date);
        expect(p.didExceedMaxLines, isFalse);
        expect(
          p.size.width,
          greaterThanOrEqualTo(p.getMaxIntrinsicWidth(double.infinity) - 0.01),
        );
        // Still two lines: the title sits below line 1.
        expect(
          tester.getRect(_title).top,
          greaterThanOrEqualTo(tester.getRect(_date).bottom),
        );
      });
    }
  }

  group('desktop: one line per row, columns aligned', () {
    for (final scale in [1.0, 1.3]) {
      for (final sort in [CveSort.published, CveSort.fixDate]) {
        testWidgets('1280dp, ${sort.name}, text scale $scale', (tester) async {
          await loadAppFonts();
          setSurface(tester, 1280);
          await tester.pumpWidget(
            host(
              Scaffold(
                body: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    children: [
                      for (final r in _desktopRows) ...[
                        CveRecordRow(
                          record: r,
                          sort: sort,
                          wide: true,
                          onTap: () {},
                        ),
                        const SizedBox(height: 8),
                      ],
                    ],
                  ),
                ),
              ),
              textScale: scale,
            ),
          );
          expect(tester.takeException(), isNull);

          final rows = find.byType(CveRecordRow);
          expect(rows, findsNWidgets(_desktopRows.length));
          Rect part(int i, String key) => tester.getRect(
            find.descendant(
              of: rows.at(i),
              matching: find.byKey(ValueKey(key)),
            ),
          );
          final edges = <String, List<double>>{
            'severity left': [],
            'CVSS left': [],
            'title left': [],
            'date right': [],
            'id width': [],
            'row height': [],
          };
          for (var i = 0; i < _desktopRows.length; i++) {
            edges['severity left']!.add(part(i, 'cve-row-col-severity').left);
            edges['CVSS left']!.add(part(i, 'cve-row-col-cvss').left);
            edges['title left']!.add(part(i, 'cve-row-title').left);
            edges['date right']!.add(part(i, 'cve-row-col-date').right);
            edges['id width']!.add(part(i, 'cve-row-col-id').width);
            edges['row height']!.add(tester.getSize(rows.at(i)).height);

            // One line: the title is one line, and it shares the id's line.
            final title = part(i, 'cve-row-title');
            final id = part(i, 'cve-row-id');
            expect(title.center.dy, closeTo(id.center.dy, 0.5));
            final p = tester.renderObject<RenderParagraph>(
              find.descendant(
                of: rows.at(i),
                matching: find.byKey(const ValueKey('cve-row-title')),
              ),
            );
            expect(p.maxLines, 1);
            // The title ends before the date column starts: it ellipsises
            // instead of pushing the date.
            expect(
              title.right,
              lessThanOrEqualTo(part(i, 'cve-row-col-date').left),
            );
            final isLong = _desktopRows[i].title.startsWith(_long);
            expect(p.didExceedMaxLines, isLong, reason: 'row $i');

            // The gaps: card edge to id 24, id column to severity 24,
            // severity to CVSS 8, CVSS to title 24, title to date 12.
            final card = tester.getRect(rows.at(i));
            final idCol = part(i, 'cve-row-col-id');
            final sev = part(i, 'cve-row-col-severity');
            final cvss = part(i, 'cve-row-col-cvss');
            for (final (what, gap, want) in [
              ('card to id', idCol.left - card.left, 24.0),
              ('id to severity', sev.left - idCol.right, 24.0),
              ('severity to CVSS', cvss.left - sev.right, 8.0),
              ('CVSS to title', title.left - cvss.right, 24.0),
              (
                'title to date',
                part(i, 'cve-row-col-date').left - title.right,
                12.0,
              ),
            ]) {
              expect(gap, closeTo(want, 0.01), reason: '$what, row $i');
            }

            // The fix dot has 24dp of clear space on both sides: to the
            // date column's right edge and to the card's right edge.
            final dot = part(i, 'cve-row-col-fix');
            expect(dot.width, CveFixDot.size, reason: 'row $i');
            expect(
              dot.left - part(i, 'cve-row-col-date').right,
              closeTo(24, 0.01),
              reason: 'date to dot, row $i',
            );
            expect(
              tester.getRect(rows.at(i)).right - dot.right,
              closeTo(24, 0.01),
              reason: 'dot to row edge, row $i',
            );
          }
          for (final MapEntry(:key, :value) in edges.entries) {
            for (final v in value) {
              expect(v, closeTo(value.first, 0.5), reason: key);
            }
          }

          // Every date renders at its full intrinsic width.
          for (final e
              in find.descendant(of: rows, matching: _date).evaluate()) {
            final p = e.renderObject! as RenderParagraph;
            expect(
              p.size.width,
              greaterThanOrEqualTo(
                p.getMaxIntrinsicWidth(double.infinity) - 0.01,
              ),
            );
          }

          // ignore: avoid_print
          print(
            'CVE row columns @ 1280, ${sort.name}, text scale $scale: '
            'id ${part(0, 'cve-row-col-id').width.toStringAsFixed(1)}, '
            'severity '
            '${part(0, 'cve-row-col-severity').width.toStringAsFixed(1)}, '
            'CVSS ${part(0, 'cve-row-col-cvss').width.toStringAsFixed(1)}, '
            'date ${part(0, 'cve-row-col-date').width.toStringAsFixed(1)}, '
            'title ${part(0, 'cve-row-title').width.toStringAsFixed(1)}, '
            'row height ${edges['row height']!.first.toStringAsFixed(1)}',
          );
        });
      }
    }
  });

  // The desktop shell's centre column: 760dp in a 1280 window, and 720dp,
  // the narrowest the table is used at (kWideTableMinWidth). The title is
  // what gives way, so its slot is measured. Under Fixed at text scale 1.3
  // it is under 120dp at both widths: known and accepted.
  group('wide row in a narrow centre column', () {
    for (final width in [760.0, kWideTableMinWidth]) {
      for (final scale in [1.0, 1.3]) {
        for (final sort in [CveSort.published, CveSort.fixDate]) {
          testWidgets('${width.toInt()}dp, ${sort.name}, text scale $scale', (
            tester,
          ) async {
            await loadAppFonts();
            setSurface(tester, 1280);
            await tester.pumpWidget(
              host(
                Scaffold(
                  body: Center(
                    child: SizedBox(
                      width: width,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Column(
                          children: [
                            CveTableHeader(sort: sort),
                            for (final r in _desktopRows)
                              CveRecordRow(
                                record: r,
                                sort: sort,
                                wide: true,
                                onTap: () {},
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                textScale: scale,
              ),
            );
            expect(tester.takeException(), isNull);
            final card = tester.getRect(find.byType(CveRecordRow).first);
            final dateCol = tester.getRect(
              find.byKey(const ValueKey('cve-row-col-date')).first,
            );
            final cvss = tester.getRect(
              find.byKey(const ValueKey('cve-row-col-cvss')).first,
            );
            expect(dateCol.right, lessThan(card.right));
            final slot = dateCol.left - 12 - (cvss.right + 24);
            final accepted = sort == CveSort.fixDate && scale == 1.3;
            expect(slot, greaterThanOrEqualTo(accepted ? 60 : 120));
            // ignore: avoid_print
            print(
              'CVE title slot @ ${width.toInt()}, ${sort.name}, text scale '
              '$scale: ${slot.toStringAsFixed(1)}',
            );
          });
        }
      }
    }
  });

  // The whole screen in the desktop shell's centre column, up to text scale
  // 2.0. The table must never overflow: above 1.3 the two-line rows take
  // over, and so does the bottom sheet for the filters.
  group('no overflow at any text scale', () {
    final rows = [
      // The widest of everything in one row.
      record(
        'CVE-2017-1000117',
        severity: 'critical',
        cvss: 10.0,
        published: DateTime.utc(2026, 5, 30),
        lastFix: DateTime.utc(2026, 5, 30),
        title: _long,
      ),
      ..._desktopRows,
    ];
    for (final width in [760.0, kWideTableMinWidth]) {
      for (final scale in [1.0, 1.3, 1.5, 1.75, 2.0]) {
        for (final sort in [CveSort.published, CveSort.fixDate]) {
          testWidgets('${width.toInt()}dp, ${sort.name}, text scale $scale', (
            tester,
          ) async {
            await loadAppFonts();
            // Tall, so every row is built.
            setSurface(tester, 1280, heightDp: 2400);
            await tester.pumpWidget(
              host(
                Center(
                  child: SizedBox(
                    width: width,
                    child: CveScreen(
                      repository: FakeCveRepository(pageFor: (_) => rows),
                    ),
                  ),
                ),
                textScale: scale,
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            final wide = scale <= 1.3;
            final filters = find.byKey(
              ValueKey(wide ? 'cve-more-filters-toggle' : 'cve-filters-button'),
            );
            if (wide) {
              await tester.tap(filters);
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull, reason: 'filters open');
            }
            if (sort == CveSort.fixDate) {
              if (wide) {
                await tester.tap(
                  find.widgetWithText(FilterPill, 'FIXED').first,
                );
                await tester.pumpAndSettle();
              } else {
                // The two-line layout keeps sort in the filter sheet. By
                // key: fix status has a FIXED pill too.
                await tester.tap(filters);
                await tester.pumpAndSettle();
                await tester.tap(
                  find.byKey(const ValueKey('cve-sort-fixDate')),
                );
                await tester.pumpAndSettle();
                await tester.tap(find.text('Done'));
                await tester.pumpAndSettle();
              }
            }
            expect(tester.takeException(), isNull);
            final built = tester.widgetList<CveRecordRow>(
              find.byType(CveRecordRow),
            );
            expect(built, hasLength(rows.length));
            for (final r in built) {
              expect(r.wide, wide);
              expect(r.sort, sort);
            }
            expect(
              find.byType(CveTableHeader),
              wide ? findsOneWidget : findsNothing,
            );
            if (!wide) {
              await tester.tap(filters);
              await tester.pumpAndSettle();
              expect(find.byType(BottomSheet), findsOneWidget);
              expect(tester.takeException(), isNull, reason: 'filters open');
            }
          });
        }
      }
    }
  });

  testWidgets('an unrated, unscored record without fix status renders', (
    tester,
  ) async {
    await _rowHeight(
      tester,
      record(
        'CVE-2026-1',
        severity: null,
        cvss: null,
        fix: null,
        families: [],
        components: [],
      ),
    );
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets('a long title clamps at 2 lines at text scale $scale', (
      tester,
    ) async {
      final twoLine = await _rowHeight(
        tester,
        record(
          'CVE-2026-1',
          title:
              'kube-apiserver: request smuggling via chunked encoding '
              'in the aggregated API proxy',
        ),
        textScale: scale,
      );
      final long = await _rowHeight(
        tester,
        record('CVE-2026-1', title: '$_long $_long'),
        textScale: scale,
      );
      expect(tester.takeException(), isNull);
      final title = tester.widget<Text>(_title);
      expect(title.maxLines, 2);
      expect(title.overflow, TextOverflow.ellipsis);
      // The long title must not make the card taller than a title that
      // already fills two lines.
      expect(long, twoLine);
    });
  }
}
