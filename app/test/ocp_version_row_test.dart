// The Versions table's row and header (OcpVersionRow, OcpVersionsTableHeader):
// height parity with the CVE and release tables, header/row column
// alignment, reserved empty cells, overflow and the type scale.
//
// Pumped alone, without Supabase.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/models/ocp_lifecycle.dart';
import 'package:shiftfeed/models/ocp_version.dart';
import 'package:shiftfeed/repositories/cve_repository.dart' show CveSort;
import 'package:shiftfeed/screens/releases_screen.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';
import 'package:shiftfeed/widgets/ocp_version_row.dart';

import 'cve_test_support.dart';

/// 4.14: non-EUS. The ends date is maintenanceEnd.
final _nonEus = OcpLifecycleEntry(
  ga: DateTime.utc(2023, 10, 31),
  isEus: false,
  fullSupportEnd: DateTime.utc(2025, 5, 30),
  maintenanceEnd: DateTime.utc(2026, 5, 30),
);

/// EUS-eligible, with an EUS end on the widest month (May, day 30).
final _eus = OcpLifecycleEntry(
  ga: DateTime.utc(2025, 2, 25),
  isEus: true,
  fullSupportEnd: DateTime.utc(2026, 5, 30),
  maintenanceEnd: DateTime.utc(2027, 2, 25),
  eusEnd: DateTime.utc(2028, 5, 30),
);

OcpVersion _version(
  String minor, {
  OcpLifecycleEntry? lifecycle,
  String? latest,
}) => OcpVersion(
  id: minor,
  minorVersion: minor,
  latestStable: latest ?? '$minor.147',
  updatedAt: DateTime.utc(2026, 5, 30, 12),
  lifecycle: lifecycle,
);

OcpVersionRow _row(OcpVersion v, {bool wide = true, VoidCallback? onTap}) =>
    OcpVersionRow(
      version: v,
      phase: v.lifecycle == null
          ? OcpSupportPhase.unknown
          : ocpPhaseFor(v.lifecycle, now: DateTime.utc(2026, 12, 16)),
      wide: wide,
      onTap: onTap,
    );

final _versions = {
  '4.14 non-EUS': _version('4.14', lifecycle: _nonEus),
  '10.20 EUS': _version('10.20', lifecycle: _eus),
  'unknown lifecycle': _version('4.22'),
};

final _release = Article(
  id: 'r',
  title: 'Istio 1.28.1',
  url: 'https://example.com/r',
  source: 'GitHub Releases',
  tags: const ['release', 'istio'],
  publishedAt: DateTime.utc(2026, 5, 30, 12),
  createdAt: DateTime.utc(2026, 12, 1),
);

/// [children] stacked at [width], top-left.
Widget _column(
  double width,
  List<Widget> children, {
  double textScale = 1,
  ThemeData? theme,
}) => host(
  theme: theme,
  Scaffold(
    // Scrollable, so tall narrow rows at large text scales never
    // overflow the test surface (only a row's own overflow counts).
    body: SingleChildScrollView(
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    ),
  ),
  textScale: textScale,
);

const _cols = ['version', 'latest', 'phase', 'eus', 'ends', 'updated'];

Finder _rowCol(int i, String name) => find.descendant(
  of: find.byType(OcpVersionRow).at(i),
  matching: find.byKey(ValueKey('ocp-row-col-$name')),
);

/// One painted span with its resolved style.
typedef _Span = (String text, TextStyle style);

/// Every visible span under [of]. Skips invisible reserve copies (under
/// `Visibility(visible: false)`), by widget ancestry only.
List<_Span> _paintedSpans(WidgetTester tester, Finder of) {
  final out = <_Span>[];
  void visit(Element e) {
    final w = e.widget;
    if (w is Visibility && !w.visible) return;
    final ro = e.renderObject;
    if (w is RichText && ro is RenderParagraph) {
      void walk(InlineSpan s, TextStyle inherited) {
        final st = s.style == null ? inherited : inherited.merge(s.style);
        if (s is TextSpan) {
          if (s.text != null && s.text!.isNotEmpty) out.add((s.text!, st));
          for (final c in s.children ?? const <InlineSpan>[]) {
            walk(c, st);
          }
        }
      }

      walk(ro.text, const TextStyle());
    }
    e.visitChildren(visit);
  }

  for (final e in of.evaluate()) {
    visit(e);
  }
  return out;
}

bool _isSans(TextStyle s) =>
    s.fontFamily == kFontSans &&
    s.fontSize == 14 &&
    s.fontWeight == FontWeight.w600;
bool _isBadge(TextStyle s) =>
    s.fontSize == 9 && s.fontWeight == FontWeight.w700;
bool _isHeader(TextStyle s) =>
    s.fontSize == FilterPill.fontSize &&
    s.fontWeight == FontWeight.w700 &&
    s.letterSpacing == 1.5;

void main() {
  setUpAll(loadAppFonts);

  group('height parity with the CVE and release tables', () {
    for (final width in [760.0, kWideTableMinWidth]) {
      for (final scale in [1.0, 1.3]) {
        testWidgets('rows at ${width.toInt()}dp @ $scale', (tester) async {
          setSurface(tester, 1280);
          await tester.pumpWidget(
            _column(width, [
              _row(_versions['10.20 EUS']!),
              ReleaseRow(article: _release, wide: true, onTap: () {}),
              CveRecordRow(
                record: record('CVE-2026-1000117'),
                wide: true,
                onTap: () {},
              ),
            ], textScale: scale),
          );
          final ocp = tester.getSize(find.byType(OcpVersionRow)).height;
          final rel = tester.getSize(find.byType(ReleaseRow)).height;
          final cve = tester.getSize(find.byType(CveRecordRow)).height;
          debugPrint(
            'row heights @ ${width.toInt()} / $scale: '
            'ocp $ocp, release $rel, cve $cve',
          );
          expect(ocp, closeTo(rel, 0.5));
          expect(ocp, closeTo(cve, 0.5));
          expect(tester.takeException(), isNull);
        });

        testWidgets('headers at ${width.toInt()}dp @ $scale', (tester) async {
          setSurface(tester, 1280);
          await tester.pumpWidget(
            _column(width, const [
              OcpVersionsTableHeader(),
              ReleasesTableHeader(),
              CveTableHeader(sort: CveSort.published),
            ], textScale: scale),
          );
          final ocp = tester
              .getSize(find.byType(OcpVersionsTableHeader))
              .height;
          final rel = tester.getSize(find.byType(ReleasesTableHeader)).height;
          final cve = tester.getSize(find.byType(CveTableHeader)).height;
          debugPrint(
            'header heights @ ${width.toInt()} / $scale: '
            'ocp $ocp, release $rel, cve $cve',
          );
          expect(ocp, closeTo(rel, 0.5));
          expect(ocp, closeTo(cve, 0.5));
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  group('header words sit in the row columns', () {
    for (final scale in [1.0, 1.3]) {
      testWidgets('760dp @ $scale', (tester) async {
        setSurface(tester, 1280);
        final rows = _versions.values.toList();
        await tester.pumpWidget(
          _column(760, [
            const OcpVersionsTableHeader(),
            for (final v in rows) _row(v),
          ], textScale: scale),
        );
        expect(tester.takeException(), isNull);
        for (final name in _cols) {
          final h = tester.getRect(
            find.byKey(ValueKey('ocp-header-col-$name')),
          );
          for (var i = 0; i < rows.length; i++) {
            final r = tester.getRect(_rowCol(i, name));
            final label = '$name, ${rows[i].minorVersion}';
            expect(r.left, closeTo(h.left, 0.5), reason: label);
            expect(r.right, closeTo(h.right, 0.5), reason: label);
          }
          // The header word lies inside its column.
          final word = tester.getRect(find.byKey(ValueKey('ocp-header-$name')));
          expect(word.left, greaterThanOrEqualTo(h.left - 0.01), reason: name);
          expect(word.right, lessThanOrEqualTo(h.right + 0.01), reason: name);
        }
        if (scale == 1.0) {
          final widths = {
            for (final n in _cols)
              n: tester
                  .getSize(find.byKey(ValueKey('ocp-header-col-$n')))
                  .width,
          };
          debugPrint('column widths @ 760 / 1.0: $widths');
        }
      });
    }

    // 720 / 1.3 is left out: the screen never builds the table there
    // (useOcpVersionsTable), and 10.20.147 doesn't fit at that size.
    for (final (width, scale) in [
      (760.0, 1.0),
      (760.0, 1.3),
      (kWideTableMinWidth, 1.0),
    ]) {
      {
        testWidgets('LATEST STABLE at ${width.toInt()}dp @ $scale', (
          tester,
        ) async {
          setSurface(tester, 1280);
          await tester.pumpWidget(
            _column(width, [
              const OcpVersionsTableHeader(),
              _row(_versions['10.20 EUS']!),
            ], textScale: scale),
          );
          expect(tester.takeException(), isNull);
          final v = tester.getSize(_rowCol(0, 'version')).width;
          final w = tester.getSize(_rowCol(0, 'latest')).width;
          final p = tester.renderObject<RenderParagraph>(
            find.byKey(const ValueKey('ocp-row-latest')),
          );
          final need = p.getMaxIntrinsicWidth(double.infinity);
          debugPrint(
            'widths @ ${width.toInt()} / $scale: version $v, '
            'latest stable $w (10.20.147 needs $need)',
          );
          // 10.20.147 still renders whole.
          expect(p.didExceedMaxLines, isFalse);
          expect(w, greaterThanOrEqualTo(need - 0.01));
        });
      }
    }
  });

  testWidgets('an unknown lifecycle reserves every column', (tester) async {
    setSurface(tester, 1280);
    await tester.pumpWidget(
      _column(760, [
        _row(_versions['10.20 EUS']!),
        _row(_versions['unknown lifecycle']!),
      ]),
    );
    final unknown = find.byType(OcpVersionRow).at(1);
    Finder inUnknown(String key) =>
        find.descendant(of: unknown, matching: find.byKey(ValueKey(key)));
    expect(inUnknown('ocp-row-ends'), findsNothing);
    expect(inUnknown('ocp-row-eus'), findsNothing);
    expect(
      (tester.widget<CveBadge>(inUnknown('ocp-row-phase'))).label,
      'UNKNOWN',
    );
    for (final name in _cols) {
      final full = tester.getRect(_rowCol(0, name));
      final empty = tester.getRect(_rowCol(1, name));
      expect(empty.left, closeTo(full.left, 0.5), reason: name);
      expect(empty.right, closeTo(full.right, 0.5), reason: name);
    }
  });

  group('the EUS badge', () {
    test('ocpShowsEusBadge: eligible and not already in the EUS phase', () {
      expect(ocpShowsEusBadge(_eus, OcpSupportPhase.maintenance), isTrue);
      expect(ocpShowsEusBadge(_eus, OcpSupportPhase.fullSupport), isTrue);
      expect(ocpShowsEusBadge(_eus, OcpSupportPhase.eus), isFalse);
      expect(ocpShowsEusBadge(_nonEus, OcpSupportPhase.maintenance), isFalse);
      expect(ocpShowsEusBadge(null, OcpSupportPhase.unknown), isFalse);
    });

    // 4.16 in the EUS phase, 10.20 in maintenance + EUS-eligible, 4.14
    // non-EUS.
    List<OcpVersionRow> rows({required bool wide}) => [
      OcpVersionRow(
        version: _version('4.16', lifecycle: _eus),
        phase: OcpSupportPhase.eus,
        wide: wide,
      ),
      _row(_versions['10.20 EUS']!, wide: wide),
      _row(_versions['4.14 non-EUS']!, wide: wide),
    ];
    Finder inRow(int i, String key) => find.descendant(
      of: find.byType(OcpVersionRow).at(i),
      matching: find.byKey(ValueKey(key)),
    );

    for (final wide in [true, false]) {
      testWidgets('${wide ? 'wide' : 'narrow'}: shown only on maintenance '
          '+ EUS-eligible', (tester) async {
        setSurface(tester, wide ? 1280 : 384);
        await tester.pumpWidget(_column(wide ? 760 : 352, rows(wide: wide)));
        expect(tester.widget<CveBadge>(inRow(0, 'ocp-row-phase')).label, 'EUS');
        expect(inRow(0, 'ocp-row-eus'), findsNothing);
        expect(
          tester.widget<CveBadge>(inRow(1, 'ocp-row-phase')).label,
          'MAINTENANCE',
        );
        expect(inRow(1, 'ocp-row-eus'), findsOneWidget);
        expect(inRow(2, 'ocp-row-eus'), findsNothing);
      });
    }

    testWidgets('wide: an EUS-phase row keeps every column edge', (
      tester,
    ) async {
      setSurface(tester, 1280);
      await tester.pumpWidget(_column(760, rows(wide: true)));
      for (final name in _cols) {
        final ref = tester.getRect(_rowCol(1, name));
        for (final i in [0, 2]) {
          final r = tester.getRect(_rowCol(i, name));
          expect(r.left, closeTo(ref.left, 0.5), reason: '$name, row $i');
          expect(r.right, closeTo(ref.right, 0.5), reason: '$name, row $i');
        }
      }
    });

    testWidgets('narrow: badges are their own width, no fixed columns', (
      tester,
    ) async {
      setSurface(tester, 384);
      await tester.pumpWidget(
        _column(352, [
          ...rows(wide: false),
          _row(_versions['4.14 non-EUS']!, wide: false),
          OcpVersionRow(
            version: _version('4.22', lifecycle: _nonEus),
            phase: OcpSupportPhase.fullSupport,
          ),
        ]),
      );
      expect(find.byKey(const ValueKey('ocp-row-col-phase')), findsNothing);
      expect(find.byKey(const ValueKey('ocp-row-col-eus')), findsNothing);
      final eusPhase = tester.getSize(inRow(0, 'ocp-row-phase')).width;
      final fullSupport = tester.getSize(inRow(4, 'ocp-row-phase')).width;
      debugPrint(
        'narrow phase badge: EUS $eusPhase, FULL SUPPORT $fullSupport',
      );
      expect(eusPhase, lessThan(fullSupport));
      // The EUS-phase badge is as wide as a plain EUS badge.
      expect(
        eusPhase,
        closeTo(tester.getSize(inRow(1, 'ocp-row-eus')).width, 0.5),
      );
    });
  });

  testWidgets('support ends follows ocpSupportEndsOf', (tester) async {
    setSurface(tester, 1280);
    await tester.pumpWidget(
      _column(760, [
        _row(_versions['4.14 non-EUS']!),
        _row(_versions['10.20 EUS']!),
      ]),
    );
    String endsOf(int i) => tester
        .widget<Text>(
          find.descendant(
            of: find.byType(OcpVersionRow).at(i),
            matching: find.byKey(const ValueKey('ocp-row-ends')),
          ),
        )
        .data!;
    expect(endsOf(0), '30 May 2026');
    expect(endsOf(1), '30 May 2028');
  });

  group('no overflow', () {
    for (final width in [760.0, kWideTableMinWidth]) {
      for (final scale in [1.0, 1.3]) {
        testWidgets('wide at ${width.toInt()}dp @ $scale', (tester) async {
          setSurface(tester, 1280);
          await tester.pumpWidget(
            _column(width, [
              const OcpVersionsTableHeader(),
              for (final v in _versions.values) _row(v),
            ], textScale: scale),
          );
          expect(tester.takeException(), isNull);
        });
      }
    }

    // 384dp minus the list's 16dp side padding.
    const narrowWidth = 384.0 - 32;
    for (var s = 10; s <= 20; s++) {
      final scale = s / 10;
      testWidgets('narrow at 384dp @ $scale', (tester) async {
        setSurface(tester, 384);
        await tester.pumpWidget(
          _column(narrowWidth, [
            for (final v in _versions.values) _row(v, wide: false),
          ], textScale: scale),
        );
        expect(tester.takeException(), isNull);
        for (final e
            in find.byKey(const ValueKey('ocp-row-updated')).evaluate()) {
          final p = e.renderObject! as RenderParagraph;
          final intrinsic = p.getMaxIntrinsicWidth(double.infinity);
          expect(
            p.size.width,
            greaterThanOrEqualTo(intrinsic - 0.01),
            reason: 'ocp-row-updated clipped at $scale',
          );
          expect(p.didExceedMaxLines, isFalse, reason: 'updated @ $scale');
        }
        // "Support ends …" may wrap, but never inside the date, and is
        // never clipped or ellipsised.
        final ends = find.byKey(const ValueKey('ocp-row-ends')).evaluate();
        expect(ends, isNotEmpty);
        for (final e in ends) {
          final t = e.widget as Text;
          expect(t.maxLines, isNull);
          expect(t.overflow, isNull);
          final p = e.renderObject! as RenderParagraph;
          expect(p.didExceedMaxLines, isFalse, reason: 'ends @ $scale');
          final text = p.text.toPlainText();
          final lineTops = {
            for (final b in p.getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: text.length),
            ))
              b.top.round(),
          };
          expect(
            lineTops.length,
            lessThanOrEqualTo(2),
            reason: 'ends lines @ $scale',
          );
          final start = 'Support ends '.length;
          expect(text.substring(0, start), 'Support ends ');
          final boxes = p.getBoxesForSelection(
            TextSelection(baseOffset: start, extentOffset: text.length),
          );
          expect(boxes, isNotEmpty);
          for (final b in boxes) {
            expect(
              b.top,
              closeTo(boxes.first.top, 0.01),
              reason: 'date split across lines @ $scale',
            );
          }
        }
      });
    }
  });

  group('narrow: three lines', () {
    Finder inRow(int i, String key) => find.descendant(
      of: find.byType(OcpVersionRow).at(i),
      matching: find.byKey(ValueKey(key)),
    );

    testWidgets('line order: version and badges, latest + updated, ends', (
      tester,
    ) async {
      setSurface(tester, 384);
      await tester.pumpWidget(
        _column(352, [_row(_versions['10.20 EUS']!, wide: false)]),
      );
      expect(tester.takeException(), isNull);
      final version = tester.getRect(inRow(0, 'ocp-row-version'));
      final phase = tester.getRect(inRow(0, 'ocp-row-phase'));
      final eus = tester.getRect(inRow(0, 'ocp-row-eus'));
      final latest = tester.getRect(inRow(0, 'ocp-row-latest'));
      final updated = tester.getRect(inRow(0, 'ocp-row-updated'));
      final ends = tester.getRect(inRow(0, 'ocp-row-ends'));
      for (final (name, r) in [
        ('version', version),
        ('phase', phase),
        ('eus', eus),
      ]) {
        expect(r.top, lessThan(latest.top), reason: name);
        expect(r.bottom, lessThanOrEqualTo(latest.top), reason: name);
      }
      expect(latest.top, lessThan(ends.top));
      expect(latest.bottom, lessThanOrEqualTo(ends.top));
      // "Updated …" shares line 2 at 1.0.
      expect(updated.center.dy, closeTo(latest.center.dy, 0.5));
      expect(updated.left, greaterThan(latest.right));
      expect(
        tester.widget<Text>(inRow(0, 'ocp-row-ends')).data,
        'Support ends 30 May 2028',
      );
    });

    for (final scale in [1.0, 2.0]) {
      testWidgets('badges right-aligned at 352dp @ $scale', (tester) async {
        setSurface(tester, 384);
        await tester.pumpWidget(
          _column(352, [
            _row(_versions['10.20 EUS']!, wide: false), // MAINTENANCE + EUS
            _row(_versions['4.14 non-EUS']!, wide: false), // phase only
          ], textScale: scale),
        );
        expect(tester.takeException(), isNull);
        for (var i = 0; i < 2; i++) {
          final card = tester.getRect(
            find.descendant(
              of: find.byType(OcpVersionRow).at(i),
              matching: find.byType(Card),
            ),
          );
          final contentRight = card.right - ReleaseRow.contentPadding.right;
          final phase = tester.getRect(inRow(i, 'ocp-row-phase'));
          final eusFinder = inRow(i, 'ocp-row-eus');
          final hasEus = eusFinder.evaluate().isNotEmpty;
          expect(hasEus, i == 0);
          final last = hasEus ? tester.getRect(eusFinder) : phase;
          expect(last.right, closeTo(contentRight, 0.5), reason: 'row $i');
          if (hasEus) {
            expect(phase.right, lessThanOrEqualTo(last.left), reason: 'row $i');
          }
        }
      });
    }

    testWidgets('widest line 1 keeps both badges on one run at 352 @ 2.0', (
      tester,
    ) async {
      setSurface(tester, 384);
      await tester.pumpWidget(
        _column(352, [
          _row(_versions['10.20 EUS']!, wide: false),
        ], textScale: 2.0),
      );
      expect(tester.takeException(), isNull);
      final version = tester.getRect(inRow(0, 'ocp-row-version'));
      final phase = tester.getRect(inRow(0, 'ocp-row-phase'));
      final eus = tester.getRect(inRow(0, 'ocp-row-eus'));
      expect(
        tester.widget<CveBadge>(inRow(0, 'ocp-row-phase')).label,
        'MAINTENANCE',
      );
      final card = tester.getRect(find.byType(Card));
      final content = card.width - ReleaseRow.contentPadding.horizontal;
      final used = version.width + 8 + phase.width + 6 + eus.width;
      debugPrint(
        'narrow line 1 @ 352 / 2.0: content $content, version '
        '${version.width}, phase ${phase.width}, eus ${eus.width}, '
        'gap left ${content - used}',
      );
      expect(phase.top, closeTo(eus.top, 0.5));
      expect(phase.center.dy, closeTo(version.center.dy, 0.5));
      expect(eus.center.dy, closeTo(version.center.dy, 0.5));
    });

    testWidgets('no lifecycle: no line 3, line 2 is last', (tester) async {
      setSurface(tester, 384);
      await tester.pumpWidget(
        _column(352, [_row(_versions['unknown lifecycle']!, wide: false)]),
      );
      expect(tester.takeException(), isNull);
      expect(inRow(0, 'ocp-row-ends'), findsNothing);
      final column = tester.widget<Column>(
        find
            .ancestor(
              of: inRow(0, 'ocp-row-latest'),
              matching: find.descendant(
                of: find.byType(OcpVersionRow),
                matching: find.byType(Column),
              ),
            )
            .first,
      );
      final last = column.children.last;
      expect(last, isA<Wrap>());
      expect(
        (last as Wrap).children.first.key,
        const ValueKey('ocp-row-latest'),
      );
    });
  });

  group('type scale', () {
    for (final wide in [true, false]) {
      testWidgets('${wide ? 'wide' : 'narrow'} row', (tester) async {
        setSurface(tester, wide ? 1280 : 384);
        await tester.pumpWidget(
          _column(wide ? 760 : 352, [
            if (wide) const OcpVersionsTableHeader(),
            for (final v in _versions.values) _row(v, wide: wide),
          ]),
        );
        final rowSpans = _paintedSpans(tester, find.byType(OcpVersionRow));
        expect(rowSpans, isNotEmpty);
        if (wide) {
          for (final (text, st) in rowSpans) {
            expect(
              st.fontFamily != kFontMono && (_isSans(st) || _isBadge(st)),
              isTrue,
              reason:
                  '"$text": ${st.fontFamily} ${st.fontSize} ${st.fontWeight}',
            );
          }
        } else {
          // Exactly two Sans 14 styles: w600 primary (the values) and w400
          // secondary (the grey labels), plus the badges.
          final ctx = tester.element(find.byType(OcpVersionRow).first);
          final primary = textPrimaryOf(ctx);
          final secondary = textSecondaryOf(ctx);
          bool sans14(TextStyle st) =>
              st.fontFamily == kFontSans && st.fontSize == 14;
          bool isValue(TextStyle st) =>
              sans14(st) &&
              st.fontWeight == FontWeight.w600 &&
              st.color == primary;
          bool isLabel(TextStyle st) =>
              sans14(st) &&
              st.fontWeight == FontWeight.w400 &&
              st.color == secondary;
          for (final (text, st) in rowSpans) {
            expect(
              st.fontFamily != kFontMono &&
                  (isValue(st) || isLabel(st) || _isBadge(st)),
              isTrue,
              reason:
                  '"$text": ${st.fontFamily} ${st.fontSize} '
                  '${st.fontWeight} ${st.color}',
            );
          }
          // Per part.
          List<_Span> spansOf(String key) =>
              _paintedSpans(tester, find.byKey(ValueKey(key)));
          for (final (text, st) in spansOf('ocp-row-version')) {
            expect(isValue(st), isTrue, reason: 'version "$text"');
          }
          final latest = spansOf('ocp-row-latest');
          expect(latest.where((s) => s.$1 == 'Latest stable '), isNotEmpty);
          for (final (text, st) in latest) {
            expect(
              text == 'Latest stable ' ? isLabel(st) : isValue(st),
              isTrue,
              reason: 'latest "$text"',
            );
          }
          for (final key in ['ocp-row-updated', 'ocp-row-ends']) {
            final spans = spansOf(key);
            expect(spans, isNotEmpty, reason: key);
            for (final (text, st) in spans) {
              expect(isLabel(st), isTrue, reason: '$key "$text"');
            }
          }
        }
        if (wide) {
          final headerSpans = _paintedSpans(
            tester,
            find.byType(OcpVersionsTableHeader),
          );
          expect(headerSpans.map((s) => s.$1), [
            'VERSION',
            'LATEST STABLE',
            'PHASE',
            'EUS',
            'SUPPORT ENDS',
            'UPDATED',
          ]);
          for (final (text, st) in headerSpans) {
            expect(_isHeader(st), isTrue, reason: text);
          }
        }
      });
    }
  });

  group('tap', () {
    testWidgets('null onTap is not tappable', (tester) async {
      setSurface(tester, 1280);
      await tester.pumpWidget(_column(760, [_row(_versions['10.20 EUS']!)]));
      final ink = tester.widget<InkWell>(
        find.descendant(
          of: find.byType(OcpVersionRow),
          matching: find.byType(InkWell),
        ),
      );
      expect(ink.onTap, isNull);
    });

    testWidgets('a tap fires onTap', (tester) async {
      setSurface(tester, 1280);
      var taps = 0;
      await tester.pumpWidget(
        _column(760, [_row(_versions['10.20 EUS']!, onTap: () => taps++)]),
      );
      await tester.tap(find.byType(OcpVersionRow));
      expect(taps, 1);
    });
  });

  for (final (name, theme) in [('dark', appTheme()), ('light', lightTheme())]) {
    testWidgets('wide ($name): "OpenShift" secondary, the number primary', (
      tester,
    ) async {
      setSurface(tester, 1280);
      await tester.pumpWidget(
        _column(760, [_row(_versions['4.14 non-EUS']!)], theme: theme),
      );
      final context = tester.element(find.byType(OcpVersionRow));
      final cell = tester.widget<Text>(
        find.byKey(const ValueKey('ocp-row-version')),
      );
      expect(cell.data, isNull);
      final root = cell.textSpan! as TextSpan;
      expect(root.toPlainText(), 'OpenShift 4.14');
      final spans = root.children!.cast<TextSpan>();
      expect(spans.map((s) => s.text), ['OpenShift ', '4.14']);
      final word = root.style!.merge(spans[0].style);
      final number = root.style!.merge(spans[1].style);
      for (final st in [word, number]) {
        expect(st.fontFamily, kFontSans);
        expect(st.fontSize, 14);
        expect(st.fontWeight, FontWeight.w600);
        expect(st.height, ReleaseRow.titleStyle(context).height);
      }
      expect(word.color, textSecondaryOf(context));
      expect(number.color, textPrimaryOf(context));
      expect(word.color, isNot(number.color));
    });
  }

  testWidgets('wide: the cell reads "OpenShift 4.14", once', (tester) async {
    setSurface(tester, 1280);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_column(760, [_row(_versions['4.14 non-EUS']!)]));
    final cell = tester.widget<Text>(
      find.byKey(const ValueKey('ocp-row-version')),
    );
    expect(cell.textSpan!.toPlainText(), 'OpenShift 4.14');
    expect(cell.maxLines, 1);
    expect(cell.softWrap, isFalse);
    final label = tester.getSemantics(find.byType(OcpVersionRow)).label;
    expect(
      RegExp('OpenShift 4\\.14').allMatches(label).length,
      1,
      reason: label,
    );
    expect(RegExp('OpenShift').allMatches(label).length, 1, reason: label);
    handle.dispose();
  });

  testWidgets('useOcpVersionsTable: 760dp of own width above scale 1.0', (
    tester,
  ) async {
    setSurface(tester, 1280);
    final got = <String, bool>{};
    for (final (width, scale) in [
      (760.0, 1.0),
      (760.0, 1.3),
      (kWideTableMinWidth, 1.0),
      (kWideTableMinWidth, 1.3),
      (759.0, 1.1),
      (760.0, 1.31),
    ]) {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(
            size: const Size(1280, 800),
            textScaler: TextScaler.linear(scale),
          ),
          child: Builder(
            builder: (context) {
              got['$width @ $scale'] = useOcpVersionsTable(context, width);
              return const SizedBox();
            },
          ),
        ),
      );
    }
    expect(got, {
      '760.0 @ 1.0': true,
      '760.0 @ 1.3': true,
      '720.0 @ 1.0': true,
      '720.0 @ 1.3': false,
      '759.0 @ 1.1': false,
      '760.0 @ 1.31': false,
    });
  });

  testWidgets('the header is one header node, each word read once', (
    tester,
  ) async {
    setSurface(tester, 1280);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_column(760, const [OcpVersionsTableHeader()]));
    final node = tester.getSemantics(find.byType(OcpVersionsTableHeader));
    expect(node.flagsCollection.isHeader, isTrue);
    final label = node.label;
    for (final w in ['VERSION', 'PHASE', 'UPDATED']) {
      expect(RegExp('\\b$w\\b').allMatches(label).length, 1, reason: label);
    }
    handle.dispose();
  });
}
