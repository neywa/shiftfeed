// The CVE filter sheet and panel: the sheet's sections (SORT and SEVERITY
// above the panel's), the Filters button's count, the RHCOS switch
// default, the component-search debounce, Clear, and "apply on close,
// reload once".
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/widgets/cve_filter_panel.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';

import 'cve_test_support.dart';

final _button = find.byKey(const ValueKey('cve-filters-button'));

Future<FakeCveRepository> _openSheet(
  WidgetTester tester, {
  double textScale = 1.0,
}) async {
  final repo = FakeCveRepository();
  setSurface(tester, 384);
  await tester.pumpWidget(
    host(CveScreen(repository: repo), textScale: textScale),
  );
  await tester.pumpAndSettle();
  await tester.tap(_button);
  await tester.pumpAndSettle();
  return repo;
}

Future<void> _closeWithDone(WidgetTester tester) async {
  await tester.tap(find.text('Done'));
  await tester.pumpAndSettle();
}

void main() {
  group('CveFilterSelection.activeCount', () {
    test('counts each value, plus one for the RHCOS switch', () {
      expect(const CveFilterSelection().activeCount, 0);
      expect(
        const CveFilterSelection(
          fixStatuses: {CveFixStatus.none, CveFixStatus.partial},
          families: {'ACM'},
          components: {'etcd', 'oauth'},
          hideNodeOsOnly: true,
        ).activeCount,
        6,
      );
    });

    test('moreCount counts fix status and equals activeCount', () {
      // moreCount is the mobile sheet's set, one definition with
      // activeCount, so none counts twice. (Desktop's FILTERS toggle adds
      // the severities on top, in the screen, not here.)
      for (final sel in const [
        CveFilterSelection(),
        CveFilterSelection(fixStatuses: {CveFixStatus.none}),
        CveFilterSelection(
          fixStatuses: {CveFixStatus.none},
          families: {'OpenShift'},
        ),
        CveFilterSelection(
          fixStatuses: {CveFixStatus.none, CveFixStatus.full},
          families: {'ACM'},
          components: {'etcd'},
          hideNodeOsOnly: true,
        ),
      ]) {
        expect(sel.moreCount, sel.activeCount);
      }
      expect(
        const CveFilterSelection(fixStatuses: {CveFixStatus.none}).moreCount,
        1,
      );
      expect(
        const CveFilterSelection(
          fixStatuses: {CveFixStatus.none},
          families: {'OpenShift'},
        ).moreCount,
        2,
      );
    });

    test('equality ignores set order', () {
      expect(
        const CveFilterSelection(families: {'A', 'B'}),
        const CveFilterSelection(families: {'B', 'A'}),
      );
    });
  });

  testWidgets('Hide RHCOS-only defaults to off', (tester) async {
    await _openSheet(tester);
    final tile = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
    expect(tile.value, isFalse);
  });

  testWidgets('mobile sheet keeps the RHCOS tile and the taller field', (
    tester,
  ) async {
    // The compact, pill-high rows are desktop only. On a phone a 28dp field
    // is too small a touch target, and the tile keeps its explanation.
    await _openSheet(tester);
    expect(find.byType(SwitchListTile), findsOneWidget);
    expect(find.text('Hide RHCOS-only'), findsOneWidget);
    expect(
      find.text('CVEs whose only exposure is the node OS'),
      findsOneWidget,
    );
    final field = find.byType(TextField);
    expect(
      tester.getSize(field).height,
      greaterThan(FilterPill.heightOf(tester.element(field))),
    );
  });

  testWidgets('closing with no change does not reload', (tester) async {
    final repo = await _openSheet(tester);
    await _closeWithDone(tester);
    expect(repo.calls, hasLength(1));
    expect(find.text('FILTERS'), findsOneWidget);
  });

  testWidgets('changes apply on close, reloading once, and badge the count', (
    tester,
  ) async {
    final repo = await _openSheet(tester);
    await tester.tap(find.widgetWithText(FilterPill, 'NOT FIXED'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilterPill, 'PARTIALLY FIXED'));
    await tester.pump();
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    // Nothing reloads while the sheet is open.
    expect(repo.calls, hasLength(1));

    await _closeWithDone(tester);
    expect(repo.calls, hasLength(2));
    final f = repo.calls.last.filters;
    expect(f.fixStatuses, {CveFixStatus.none, CveFixStatus.partial});
    expect(f.hideNodeOsOnly, isTrue);
    expect(repo.calls.last.offset, 0);
    expect(find.text('FILTERS · 3'), findsOneWidget);
  });

  testWidgets('mobile FILTERS count: one fix status, then plus a family', (
    tester,
  ) async {
    // The mobile count is the panel's set (moreCount) plus the severities,
    // the same as desktop's FILTERS toggle. Sort is never counted.
    await _openSheet(tester);
    await tester.tap(find.widgetWithText(FilterPill, 'NOT FIXED'));
    await tester.pump();
    await _closeWithDone(tester);
    expect(find.text('FILTERS · 1'), findsOneWidget);

    await tester.tap(_button);
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(FilterPill, 'OPENSHIFT CONTAINER PLATFORM'),
    );
    await tester.pump();
    await _closeWithDone(tester);
    expect(find.text('FILTERS · 2'), findsOneWidget);

    // A severity adds one; a sort change adds nothing.
    await tester.tap(_button);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterPill, 'LOW'));
    await tester.tap(find.byKey(const ValueKey('cve-sort-number')));
    await tester.pump();
    await _closeWithDone(tester);
    expect(find.text('FILTERS · 3'), findsOneWidget);
  });

  testWidgets('sheet sections: SORT, SEVERITY, then the panel\'s', (
    tester,
  ) async {
    await _openSheet(tester);
    final sheet = find.byType(BottomSheet);
    double top(Finder f) => tester.getRect(f).top;
    Finder inSheet(Finder f) => find.descendant(of: sheet, matching: f);
    final order = [
      for (final h in [
        'SORT',
        'SEVERITY',
        'FIX STATUS',
        'PRODUCT FAMILY',
        'COMPONENT',
      ])
        top(inSheet(find.text(h))),
      top(inSheet(find.byType(SwitchListTile))),
    ];
    for (var i = 1; i < order.length; i++) {
      expect(order[i], greaterThan(order[i - 1]), reason: 'section $i');
    }
    // SORT and SEVERITY wear the panel's own heading style.
    final fix = tester.widget<Text>(inSheet(find.text('FIX STATUS')));
    for (final h in ['SORT', 'SEVERITY']) {
      expect(tester.widget<Text>(inSheet(find.text(h))).style, fix.style);
    }
    // Every sort and severity pill is in the sheet, none on the screen.
    for (final k in ['published', 'fixDate', 'number']) {
      expect(inSheet(find.byKey(ValueKey('cve-sort-$k'))), findsOneWidget);
    }
    for (final s in CveSeverity.values) {
      expect(
        find.widgetWithText(FilterPill, s.label),
        findsOneWidget,
        reason: s.label,
      );
      expect(inSheet(find.widgetWithText(FilterPill, s.label)), findsOneWidget);
    }
  });

  testWidgets('a sort change alone reloads once, with the new sort', (
    tester,
  ) async {
    final repo = await _openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('cve-sort-fixDate')));
    await tester.pump();
    expect(repo.calls, hasLength(1), reason: 'nothing reloads while open');
    await _closeWithDone(tester);
    expect(repo.calls, hasLength(2));
    expect(repo.calls.last.sort, CveSort.fixDate);
    expect(repo.calls.last.offset, 0);
    // Sort is not a filter: the button still reads FILTERS.
    expect(find.text('FILTERS'), findsOneWidget);
  });

  testWidgets('two severities, closed by the barrier: one reload, both '
      'buckets\' words', (tester) async {
    final repo = await _openSheet(tester);
    await tester.tap(find.widgetWithText(FilterPill, 'HIGH'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilterPill, 'CRITICAL'));
    await tester.pump();
    await tester.tapAt(const Offset(192, 20)); // above the sheet
    await tester.pumpAndSettle();
    expect(repo.calls, hasLength(2), reason: 'one reload');
    final sent = repo.calls.last.filters.severities;
    expect(sent, {CveSeverity.high, CveSeverity.critical});
    // HIGH must send Red Hat's `important` AND NVD's `high`: dropping
    // `important` empties the bucket (see CLAUDE.md, Tag conventions).
    final words = {for (final s in sent) ...CveSeverity.wordsFor(s)};
    expect(words, containsAll(['important', 'high', 'critical']));
    expect(find.text('FILTERS · 2'), findsOneWidget);
  });

  testWidgets('Clear resets severities and filters, keeps the sort', (
    tester,
  ) async {
    await _openSheet(tester);
    final sheet = find.byType(BottomSheet);
    TextButton clear() =>
        tester.widget<TextButton>(find.widgetWithText(TextButton, 'Clear'));
    bool selected(Finder f) => tester.widget<FilterPill>(f).selected;
    final high = find.descendant(
      of: sheet,
      matching: find.widgetWithText(FilterPill, 'HIGH'),
    );
    final notFixed = find.widgetWithText(FilterPill, 'NOT FIXED');
    final byId = find.byKey(const ValueKey('cve-sort-number'));

    expect(clear().onPressed, isNull, reason: 'nothing set yet');
    // A sort change alone is not a filter: Clear stays disabled.
    await tester.tap(byId);
    await tester.pump();
    expect(clear().onPressed, isNull);

    await tester.tap(high);
    await tester.tap(notFixed);
    await tester.pump();
    expect(clear().onPressed, isNotNull);

    await tester.tap(find.text('Clear'));
    await tester.pump();
    expect(selected(high), isFalse);
    expect(selected(notFixed), isFalse);
    expect(selected(byId), isTrue, reason: 'Clear keeps the sort');
    expect(clear().onPressed, isNull);
  });

  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('sheet: no overflow at 384dp, text scale $scale', (
      tester,
    ) async {
      await loadAppFonts();
      await _openSheet(tester, textScale: scale);
      expect(tester.takeException(), isNull);
      final sheet = find.byType(BottomSheet);
      // The title row: Clear and Done fully on screen.
      for (final label in ['Clear', 'Done']) {
        final r = tester.getRect(find.widgetWithText(TextButton, label));
        expect(r.right, lessThanOrEqualTo(384), reason: label);
      }
      // Pull the sheet to its max, then scroll its list to the bottom.
      // Both go through the list: the sheet grows by its scroll controller
      // first, and only then does the list scroll.
      final list = find.descendant(of: sheet, matching: find.byType(ListView));
      await tester.drag(list, const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.drag(list, const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // Every pill sits inside the list's 16dp side padding.
      for (final e
          in find
              .descendant(of: sheet, matching: find.byType(FilterPill))
              .evaluate()) {
        final r = tester.getRect(find.byWidget(e.widget));
        expect(r.left, greaterThanOrEqualTo(16));
        expect(r.right, lessThanOrEqualTo(384 - 16));
      }
      expect(find.byType(SwitchListTile).hitTestable(), findsOneWidget);
      final content = tester.getSize(
        find.byKey(const ValueKey('cve-sheet-content')),
      );
      // ignore: avoid_print
      print(
        'sheet content at 384dp, text scale $scale: '
        '${content.height.toStringAsFixed(1)}dp high',
      );
    });
  }

  testWidgets('a barrier dismiss applies the draft too', (tester) async {
    final repo = await _openSheet(tester);
    // Scoped to the sheet: the sort row also has a FIXED pill now.
    await tester.tap(
      find.descendant(
        of: find.byType(CveFilterPanel),
        matching: find.widgetWithText(FilterPill, 'FIXED'),
      ),
    );
    await tester.pump();
    await tester.tapAt(const Offset(192, 20)); // above the sheet
    await tester.pumpAndSettle();
    expect(repo.calls, hasLength(2));
    expect(repo.calls.last.filters.fixStatuses, {CveFixStatus.full});
  });

  testWidgets('family pills are the upper-case name, no count', (tester) async {
    await _openSheet(tester);
    expect(find.text('OPENSHIFT CONTAINER PLATFORM'), findsOneWidget);
    expect(find.textContaining('120'), findsNothing);
  });

  testWidgets('sheet: a family pill selects the stored value', (tester) async {
    final repo = FakeCveRepository(
      families: const [CveFacet('OpenShift', 1234)],
    );
    setSurface(tester, 384);
    await tester.pumpWidget(host(CveScreen(repository: repo)));
    await tester.pumpAndSettle();
    await tester.tap(_button);
    await tester.pumpAndSettle();

    final pill = find.widgetWithText(FilterPill, 'OPENSHIFT');
    expect(pill, findsOneWidget);
    expect(find.textContaining('1234'), findsNothing);
    // The mobile sheet keeps its headings above the sections.
    expect(find.text('PRODUCT FAMILY'), findsOneWidget);

    await tester.tap(pill);
    await tester.pumpAndSettle();
    await _closeWithDone(tester);
    expect(repo.calls.last.filters.families, {'OpenShift'});
  });

  testWidgets('the soft keyboard never covers the focused component search', (
    tester,
  ) async {
    // Regression from the S22 Ultra: the keyboard inset padded the list, not
    // the sheet, so the list's viewport ran behind the keyboard and the
    // focused field was never scrolled into view.
    await _openSheet(tester);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    const keyboardDp = 330.0;
    tester.view.viewInsets = FakeViewPadding(
      bottom: keyboardDp * tester.view.devicePixelRatio,
    );
    await tester.pumpAndSettle();
    final screenH =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final field = tester.getRect(find.byType(TextField));
    expect(field.bottom, lessThanOrEqualTo(screenH - keyboardDp));
    expect(field.top, greaterThanOrEqualTo(0));
  });

  group('component search', () {
    Future<List<String>> pumpPanel(WidgetTester tester) async {
      final queries = <String>[];
      var selection = const CveFilterSelection();
      setSurface(tester, 384);
      await tester.pumpWidget(
        host(
          Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SingleChildScrollView(
                child: CveFilterPanel(
                  selection: selection,
                  onChanged: (s) => setState(() => selection = s),
                  familyFacets: const [],
                  searchComponents: (q) async {
                    queries.add(q);
                    return [CveFacet('$q-x', 2)];
                  },
                ),
              ),
            ),
          ),
        ),
      );
      return queries;
    }

    testWidgets('is debounced to one request per 300ms pause', (tester) async {
      final queries = await pumpPanel(tester);
      final field = find.byType(TextField);
      await tester.enterText(field, 'k');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(field, 'ku');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(field, 'kub');
      await tester.pump(const Duration(milliseconds: 299));
      expect(queries, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(queries, ['kub']);
    });

    testWidgets('a suggestion becomes a removable chip', (tester) async {
      await pumpPanel(tester);
      await tester.enterText(find.byType(TextField), 'etcd');
      await tester.pump(CveFilterPanel.debounce);
      await tester.pump();
      await tester.tap(find.text('etcd-x'));
      await tester.pump();
      expect(find.widgetWithText(InputChip, 'etcd-x'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove etcd-x'));
      await tester.pump();
      expect(find.byType(InputChip), findsNothing);
    });
  });

  group('selected fix-status pills', () {
    for (final theme in [appTheme(), lightTheme()]) {
      testWidgets('fill with their own colour, onAccent text '
          '(${theme.brightness.name})', (tester) async {
        setSurface(tester, 384);
        await tester.pumpWidget(
          host(
            Scaffold(
              body: CveFixStatusPills(
                selection: CveFilterSelection(
                  fixStatuses: CveFixStatus.values.toSet(),
                ),
                onChanged: (_) {},
              ),
            ),
            theme: theme,
          ),
        );
        for (final s in CveFixStatus.values) {
          final pill = find.widgetWithText(FilterPill, s.label.toUpperCase());
          final ctx = tester.element(pill);
          final fill = tester
              .widget<Material>(
                find.descendant(of: pill, matching: find.byType(Material)),
              )
              .color!;
          final text = tester
              .widget<Text>(
                find.descendant(
                  of: pill,
                  matching: find.text(s.label.toUpperCase()),
                ),
              )
              .style!
              .color!;
          final dot = tester.widget<CveDot>(
            find.descendant(of: pill, matching: find.byType(CveDot)),
          );

          expect(
            fill,
            s.selectedFillOf(ctx),
            reason: '${s.wire} not its own colour',
          );
          expect(fill, isNot(kRed));
          expect(text, onAccent(fill));
          expect(dot.color, text, reason: 'dot must read on the fill');
          expect(dot.ring, text);

          final ratio = contrast(text, fill);
          // ignore: avoid_print
          print(
            '${theme.brightness.name} ${s.wire}: '
            '${ratio.toStringAsFixed(2)}:1',
          );
          // All six, dark "Not fixed" included: it once filled #FF5C5C
          // with white text at 3.03:1, now #C62828 at 5.62:1.
          expect(ratio, greaterThanOrEqualTo(4.5), reason: s.wire);
        }
      });

      testWidgets('unselected dots keep the surface-tuned colorOf '
          '(${theme.brightness.name})', (tester) async {
        setSurface(tester, 384);
        await tester.pumpWidget(
          host(
            Scaffold(
              body: CveFixStatusPills(
                selection: const CveFilterSelection(),
                onChanged: (_) {},
              ),
            ),
            theme: theme,
          ),
        );
        for (final s in CveFixStatus.values) {
          final pill = find.widgetWithText(FilterPill, s.label.toUpperCase());
          final dot = tester.widget<CveDot>(
            find.descendant(of: pill, matching: find.byType(CveDot)),
          );
          expect(dot.color, s.colorOf(tester.element(pill)), reason: s.wire);
          expect(dot.ring, isNull);
        }
      });
    }
  });
}
