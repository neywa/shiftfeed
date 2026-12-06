// Layout selection: below 900dp the non-severity filters sit in a sheet,
// at or above it every control sits behind one FILTERS toggle. At every width a tap pushes the detail route. Pinned at
// the phone's 384dp, a 1280dp desktop window, and 1920dp: the list spans
// the full width there, the pushed detail is capped.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';
import 'package:shiftfeed/widgets/cve_filter_panel.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';

import 'cve_test_support.dart';

class _PushCounter extends NavigatorObserver {
  int pushes = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => pushes++;
}

FakeCveRepository _repo() => FakeCveRepository(
  pageFor: (_) => [record('CVE-2026-1'), record('CVE-2026-2')],
  detail: CveDetail(
    record: record('CVE-2026-1'),
    streams: const [
      CveStreamStatus(
        cveId: 'CVE-2026-1',
        family: 'OpenShift Container Platform',
        product: 'openshift',
        stream: '4.16',
        status: CveStreamState.affected,
      ),
    ],
    advisories: const {},
  ),
);

void main() {
  // isTab: false is the desktop sidebar's pushed route and the plain
  // screen; the tab case differs only in its app bar.
  {
    testWidgets('384dp: list only; a tap pushes the detail route', (
      tester,
    ) async {
      final pushes = _PushCounter();
      setSurface(tester, 384);
      await tester.pumpWidget(
        host(CveScreen(repository: _repo()), observers: [pushes]),
      );
      await tester.pumpAndSettle();
      final before = pushes.pushes;

      expect(find.byType(CveDetailView), findsNothing);
      expect(find.text('Select a CVE'), findsNothing);
      expect(find.byKey(const ValueKey('cve-filters-button')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cve-more-filters-toggle')),
        findsNothing,
      );

      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      expect(pushes.pushes, before + 1);
      expect(find.byType(CveDetailView), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('1280dp: full-width list; a tap pushes the detail route', (
      tester,
    ) async {
      final pushes = _PushCounter();
      setSurface(tester, 1280, heightDp: 800);
      await tester.pumpWidget(
        host(CveScreen(repository: _repo()), observers: [pushes]),
      );
      await tester.pumpAndSettle();
      final before = pushes.pushes;

      expect(find.byType(CveDetailView), findsNothing);
      expect(find.text('Select a CVE'), findsNothing);
      // The desktop controls: the FILTERS toggle, not the mobile FILTERS
      // pill. Collapsed, nothing behind it is built at all.
      expect(find.byKey(const ValueKey('cve-filters-button')), findsNothing);
      expect(
        find.byKey(const ValueKey('cve-more-filters-toggle')),
        findsOneWidget,
      );
      expect(find.byType(CveFixStatusPills), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('cve-more-filters-toggle')),
          matching: find.text('FILTERS'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      expect(pushes.pushes, before + 1);
      expect(find.byType(CveDetailView), findsOneWidget);
      expect(
        tester.widget<CveDetailView>(find.byType(CveDetailView)).cveId,
        'CVE-2026-1',
      );
      expect(find.text('Select a CVE'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('899dp is still mobile, 900dp is desktop', (tester) async {
    setSurface(tester, 899);
    await tester.pumpWidget(host(CveScreen(repository: _repo())));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cve-filters-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('cve-more-filters-toggle')), findsNothing);

    setSurface(tester, 900);
    await tester.pumpWidget(host(CveScreen(repository: _repo())));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cve-filters-button')), findsNothing);
    expect(
      find.byKey(const ValueKey('cve-more-filters-toggle')),
      findsOneWidget,
    );
    expect(kCveDesktopBreakpoint, 900);
  });

  group('widths', () {
    // The row's one-line table layout follows the screen's own breakpoint.
    for (final (width, wide) in [
      (384.0, false),
      (899.0, false),
      (900.0, true),
      (1280.0, true),
    ]) {
      testWidgets(
        '${width.toInt()}dp: rows are ${wide ? 'one line' : 'two lines'}',
        (tester) async {
          setSurface(tester, width, heightDp: 900);
          await tester.pumpWidget(host(CveScreen(repository: _repo())));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final rows = tester.widgetList<CveRecordRow>(
            find.byType(CveRecordRow),
          );
          expect(rows, isNotEmpty);
          for (final r in rows) {
            expect(r.wide, wide);
          }
        },
      );
    }

    testWidgets('1920dp: the list spans the full width', (tester) async {
      setSurface(tester, 1920, heightDp: 1080);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      final row = tester.getRect(find.byType(CveRecordRow).first);
      expect(row.left, 12);
      expect(row.width, 1920 - 2 * 12);
      // Controls and rows share their edges: the controls' padding is the
      // rows' padding. Collapsed, the toggle ends where the card does;
      // expanded, the label column starts where the card does.
      final toggle = find.byKey(const ValueKey('cve-more-filters-toggle'));
      expect(tester.getRect(toggle).right, row.right);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      final label = tester.getRect(
        find.byKey(const ValueKey('cve-row-label-SORT')),
      );
      expect(label.left, row.left);
    });

    testWidgets('1920dp: the pushed detail is capped and centred', (
      tester,
    ) async {
      setSurface(tester, 1920, heightDp: 1080);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      // The header is a direct ListView child, so it spans the content
      // width.
      final header = tester.getRect(
        find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Header'),
      );
      expect(header.width, lessThanOrEqualTo(kCveDetailMaxWidth));
      expect((header.left - (1920 - header.right)).abs(), lessThanOrEqualTo(1));
      expect(tester.getRect(find.byType(ListView)).width, 1920);
      expect(tester.takeException(), isNull);
    });

    testWidgets('384dp: the detail keeps its 16dp padding', (tester) async {
      setSurface(tester, 384);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      final header = tester.getRect(
        find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Header'),
      );
      expect(header.left, 16);
      expect(header.width, 384 - 32);
    });
  });

  group('desktop filters', () {
    testWidgets('the first row does not move when facets load', (tester) async {
      final facets = Completer<List<CveFacet>>();
      final repo = FakeCveRepository(
        pageFor: (_) => [record('CVE-2026-1')],
        familiesCompleter: facets,
      );
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: repo)));
      await tester.pumpAndSettle();
      final before = tester.getRect(find.byType(CveRecordRow).first).top;

      facets.complete(const [CveFacet('OpenShift Container Platform', 7289)]);
      await tester.pumpAndSettle();
      final after = tester.getRect(find.byType(CveRecordRow).first).top;
      expect(after, before);
      final controls = tester.getRect(
        find.byKey(const ValueKey('cve-controls')),
      );
      final toggle = tester.getRect(
        find.byKey(const ValueKey('cve-more-filters-toggle')),
      );
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pumpAndSettle();
      final slot = find
          .ancestor(
            of: find.byKey(const ValueKey('cve-row-label-SORT')),
            matching: find.byType(Stack),
          )
          .first;
      // ignore: avoid_print
      print(
        '1280dp controls top -> first row: ${before - controls.top}dp; '
        'controls height (collapsed): ${controls.height}dp; '
        'toggle right ${toggle.right} vs controls right '
        '${controls.right - 12}; '
        'label column (expanded): ${tester.getSize(slot).width}dp',
      );
    });

    testWidgets('collapsed: the toggle alone, nothing behind it built', (
      tester,
    ) async {
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();

      // By key: once built, the label slots hold invisible copies of all
      // six desktop labels, so find.text would match those.
      for (final label in [
        'SORT',
        'SEVERITY',
        'FILTER',
        'FIX STATUS',
        'PRODUCT FAMILY',
        'COMPONENT',
        'HIDE RHCOS-ONLY',
      ]) {
        expect(
          find.byKey(ValueKey('cve-row-label-$label')),
          findsNothing,
          reason: label,
        );
      }
      for (final s in CveSort.values) {
        expect(find.byKey(ValueKey('cve-sort-${s.name}')), findsNothing);
      }
      for (final s in CveSeverity.values) {
        expect(find.widgetWithText(FilterPill, s.label), findsNothing);
      }
      expect(find.byKey(const ValueKey('cve-desktop-filters')), findsNothing);
      expect(find.byType(CveFixStatusPills), findsNothing);
      expect(find.byType(Switch), findsNothing);
      expect(find.byType(FilterPill), findsOneWidget, reason: 'the toggle');
      expect(find.text('FILTERS'), findsOneWidget);

      // red rule -> 8 -> toggle row (pill height) -> 8 -> divider -> 8 ->
      // first card: the bottom 8 is the divider -> first card gap.
      final controls = tester.getRect(
        find.byKey(const ValueKey('cve-controls')),
      );
      final toggle = find.byKey(const ValueKey('cve-more-filters-toggle'));
      final pillH = FilterPill.heightOf(tester.element(toggle));
      final firstRow = tester.getRect(find.byType(CveRecordRow).first).top;
      // ignore: avoid_print
      print(
        '1280dp collapsed: controls height ${controls.height}dp '
        '(rule -> divider bottom ${controls.height - 8}dp); controls top '
        '-> first row ${firstRow - controls.top}dp; pill $pillH',
      );
      expect(tester.getSize(toggle).height, pillH);
      expect(controls.height, moreOrLessEquals(8 + pillH + 8 + 1 + 8));
      expect(firstRow - controls.top, moreOrLessEquals(controls.height));

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      for (final label in [
        'SORT',
        'SEVERITY',
        'FIX STATUS',
        'PRODUCT FAMILY',
        'COMPONENT',
        'HIDE RHCOS-ONLY',
      ]) {
        expect(
          find.byKey(ValueKey('cve-row-label-$label')),
          findsOneWidget,
          reason: label,
        );
      }
      // The desktop row is SEVERITY, never FILTER.
      expect(find.byKey(const ValueKey('cve-row-label-FILTER')), findsNothing);
      expect(find.byType(CveFixStatusPills), findsOneWidget);
      expect(find.byType(Switch), findsOneWidget);
      expect(find.byType(SwitchListTile), findsNothing);
      // FIX STATUS is shown once, as the row label: no 9px heading too.
      // The label slots also hold invisible width copies of every desktop
      // label, so count only the visible 'FIX STATUS' texts.
      final visibleFix = find
          .descendant(
            of: find.byKey(const ValueKey('cve-more-filters')),
            matching: find.text('FIX STATUS'),
          )
          .evaluate()
          .where(
            (e) => find
                .ancestor(
                  of: find.byWidget(e.widget),
                  matching: find.byWidgetPredicate(
                    (w) => w is Visibility && !w.visible,
                  ),
                )
                .evaluate()
                .isEmpty,
          )
          .toList();
      expect(visibleFix, hasLength(1), reason: 'one visible FIX STATUS');
      expect(
        visibleFix.single.widget.key,
        const ValueKey('cve-row-label-FIX STATUS'),
      );

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cve-row-label-SORT')), findsNothing);
    });

    testWidgets('the toggle counts severities plus the panel filters, not '
        'sort', (tester) async {
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const ValueKey('cve-more-filters-toggle'));
      bool reads(String text) =>
          find
              .descendant(of: toggle, matching: find.text(text))
              .evaluate()
              .length ==
          1;
      FilterPill pill() => tester.widget<FilterPill>(toggle);
      expect(reads('FILTERS'), isTrue);
      expect(pill().selected, isFalse);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilterPill, CveSeverity.values.first.label),
      );
      await tester.pumpAndSettle();
      expect(reads('FILTERS · 1'), isTrue, reason: 'one severity');
      expect(pill().selected, isTrue);

      await tester.tap(find.widgetWithText(FilterPill, 'NOT FIXED'));
      await tester.pumpAndSettle();
      expect(reads('FILTERS · 2'), isTrue, reason: '+ fix status');

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(reads('FILTERS · 3'), isTrue, reason: '+ RHCOS');

      await tester.tap(find.byKey(const ValueKey('cve-sort-fixDate')));
      await tester.pumpAndSettle();
      expect(reads('FILTERS · 3'), isTrue, reason: 'sort is not counted');

      // The count shows collapsed too.
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('FILTERS · 3'), findsOneWidget);
    });

    for (final scale in [1.0, 1.3]) {
      for (final width in [1280.0, 900.0]) {
        testWidgets('collapsed toggle on the controls\' right edge at '
            '${width}dp, text scale $scale', (tester) async {
          setSurface(tester, width, heightDp: 900);
          await tester.pumpWidget(
            host(CveScreen(repository: _repo()), textScale: scale),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final toggle = tester.getRect(
            find.byKey(const ValueKey('cve-more-filters-toggle')),
          );
          final controls = tester.getRect(
            find.byKey(const ValueKey('cve-controls')),
          );
          // ignore: avoid_print
          print(
            '${width}dp scale $scale: toggle right ${toggle.right}, '
            'controls right edge ${controls.right - 12}',
          );
          expect((toggle.right - (width - 12)).abs(), lessThanOrEqualTo(1));
          expect(toggle.right, moreOrLessEquals(controls.right - 12));
          // Expanding doesn't move it.
          await tester.tap(
            find.byKey(const ValueKey('cve-more-filters-toggle')),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            tester.getRect(
              find.byKey(const ValueKey('cve-more-filters-toggle')),
            ),
            toggle,
          );
        });
      }
    }

    for (final scale in [1.0, 1.3]) {
      testWidgets('expanded: every row starts on one axis at text scale '
          '$scale', (tester) async {
        setSurface(tester, 1280, heightDp: 900);
        await tester.pumpWidget(
          host(CveScreen(repository: _repo()), textScale: scale),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        double leftOf(Finder f) => tester.getRect(f.first).left;
        final sortPill = find.byKey(const ValueKey('cve-sort-published'));
        final severityPill = find.widgetWithText(
          FilterPill,
          CveSeverity.values.first.label,
        );
        final fixPills = find.descendant(
          of: find.byType(CveFixStatusPills),
          matching: find.byType(FilterPill),
        );
        final familyPill = find.widgetWithText(
          FilterPill,
          'OPENSHIFT CONTAINER PLATFORM',
        );
        final field = find.descendant(
          of: find.byKey(const ValueKey('cve-more-filters')),
          matching: find.byType(TextField),
        );
        final sw = find.byType(Switch);
        final sort = leftOf(sortPill);
        for (final (name, f) in [
          ('severity pills', severityPill),
          ('fix-status pills', fixPills),
          ('family pills', familyPill),
          ('component search field', field),
          ('RHCOS switch', sw),
        ]) {
          expect((leftOf(f) - sort).abs(), lessThanOrEqualTo(1), reason: name);
        }
        expect(
          tester.getSize(fixPills.first).height,
          tester.getSize(severityPill).height,
          reason: 'fix pill vs severity pill height',
        );

        // Six labelled rows, top to bottom, in the shared column at hPad,
        // the pills' font size, centred on their first control line.
        final order = [
          ('SORT', sortPill),
          ('SEVERITY', severityPill),
          ('FIX STATUS', fixPills),
          ('PRODUCT FAMILY', familyPill),
          ('COMPONENT', field),
          ('HIDE RHCOS-ONLY', sw),
        ];
        double? prevTop;
        for (final (label, control) in order) {
          final key = find.byKey(ValueKey('cve-row-label-$label'));
          final rect = tester.getRect(key);
          expect((rect.left - 12).abs(), lessThanOrEqualTo(1), reason: label);
          if (prevTop != null) {
            expect(rect.top, greaterThan(prevTop), reason: '$label order');
          }
          prevTop = rect.top;
          expect(
            tester.widget<Text>(key).style?.fontSize,
            FilterPill.fontSize,
            reason: '$label size',
          );
          expect(
            (rect.center.dy - tester.getRect(control.first).center.dy).abs(),
            lessThanOrEqualTo(1),
            reason: '$label centred on its control',
          );
        }
      });
    }

    for (final scale in [1.0, 1.3]) {
      testWidgets('compact rows: search field and RHCOS switch are pill '
          'height at text scale $scale', (tester) async {
        setSurface(tester, 1280, heightDp: 900);
        await tester.pumpWidget(
          host(CveScreen(repository: _repo()), textScale: scale),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final familyPill = find.widgetWithText(
          FilterPill,
          'OPENSHIFT CONTAINER PLATFORM',
        );
        expect(familyPill, findsOneWidget, reason: 'facets loaded');
        final pillH = tester.getSize(familyPill).height;
        final field = find.descendant(
          of: find.byKey(const ValueKey('cve-more-filters')),
          matching: find.byType(TextField),
        );
        final fieldH = tester.getSize(field).height;
        expect(fieldH, pillH, reason: 'component field height');
        // The decorated box too, not just the outer SizedBox: the border is
        // painted at InputDecorator's own height.
        expect(
          tester
              .getSize(
                find.descendant(
                  of: field,
                  matching: find.byType(InputDecorator),
                ),
              )
              .height,
          pillH,
          reason: 'InputDecorator height',
        );

        final labelKey = find.byKey(
          const ValueKey('cve-row-label-HIDE RHCOS-ONLY'),
        );
        final label = tester.getRect(labelKey);
        final sortLabel = tester.getRect(
          find.byKey(const ValueKey('cve-row-label-SORT')),
        );
        expect((label.left - sortLabel.left).abs(), lessThanOrEqualTo(1));
        expect(
          tester.widget<Text>(labelKey).style?.fontSize,
          FilterPill.fontSize,
        );

        final sw = tester.getRect(find.byType(Switch));
        final sortPill = tester.getRect(
          find.byKey(const ValueKey('cve-sort-published')),
        );
        expect((sw.left - sortPill.left).abs(), lessThanOrEqualTo(1));
        expect((label.center.dy - sw.center.dy).abs(), lessThanOrEqualTo(1));

        final row = find
            .ancestor(of: labelKey, matching: find.byType(Row))
            .first;
        final rowH = tester.getSize(row).height;
        expect(rowH, FilterPill.heightOf(tester.element(labelKey)));
        expect(rowH, pillH);
        // ignore: avoid_print
        print(
          'text scale $scale: field=${fieldH}dp pill=${pillH}dp '
          'rhcos row=${rowH}dp switch=${sw.width}x${sw.height}dp',
        );
      });
    }

    testWidgets('RHCOS row: no subtitle; the switch reloads once', (
      tester,
    ) async {
      final repo = _repo();
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: repo)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pumpAndSettle();
      expect(find.textContaining('CVEs whose only exposure'), findsNothing);
      expect(
        tester
            .widget<Tooltip>(
              find.ancestor(
                of: find.byType(Switch),
                matching: find.byType(Tooltip),
              ),
            )
            .message,
        'Hide CVEs whose only exposure is the node OS (RHCOS)',
      );

      final before = repo.calls.length;
      expect(repo.calls.last.filters.hideNodeOsOnly, isFalse);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(repo.calls.length, before + 1, reason: 'one reload');
      expect(repo.calls.last.filters.hideNodeOsOnly, isTrue);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    });

    testWidgets('RHCOS switch: announced once, by its own label', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pumpAndSettle();
      final node = tester.getSemantics(find.byType(Switch));
      // ignore: avoid_print
      print(
        'RHCOS switch semantics: label="${node.label}" '
        'tooltip="${node.tooltip}"',
      );
      expect(node.label, 'Hide RHCOS-only CVEs');
      expect(
        node.tooltip,
        'Hide CVEs whose only exposure is the node OS (RHCOS)',
      );
      expect(find.bySemanticsLabel('Hide RHCOS-only CVEs'), findsOneWidget);
      expect(find.bySemanticsLabel('HIDE RHCOS-ONLY'), findsNothing);
      // The other row labels are still read.
      expect(find.bySemanticsLabel('COMPONENT'), findsOneWidget);
      handle.dispose();
    });

    for (final scale in [1.0, 1.3]) {
      testWidgets('SORT, severity, fix-status and family pills share one '
          'height at text scale $scale', (tester) async {
        setSurface(tester, 1280, heightDp: 900);
        await tester.pumpWidget(
          host(CveScreen(repository: _repo()), textScale: scale),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final family = find.widgetWithText(
          FilterPill,
          'OPENSHIFT CONTAINER PLATFORM',
        );
        expect(family, findsOneWidget, reason: 'facets loaded');
        double heightOf(Finder f) => tester.getSize(f.first).height;
        final sort = heightOf(find.byKey(const ValueKey('cve-sort-published')));
        final severity = heightOf(
          find.widgetWithText(FilterPill, CveSeverity.values.first.label),
        );
        final fix = heightOf(
          find.descendant(
            of: find.byType(CveFixStatusPills),
            matching: find.byType(FilterPill),
          ),
        );
        final familyH = heightOf(family);
        // ignore: avoid_print
        print(
          'text scale $scale pill heights: sort=$sort severity=$severity '
          'fix=$fix family=$familyH',
        );
        expect(severity, sort, reason: 'severity vs sort');
        expect(fix, sort, reason: 'fix status vs sort');
        expect(familyH, sort, reason: 'family vs sort');
      });
    }

    testWidgets('desktop 8dp rhythm, collapsed and expanded', (tester) async {
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      Rect rowOf(String label) => tester.getRect(
        find
            .ancestor(
              of: find.byKey(ValueKey('cve-row-label-$label')),
              matching: find.byType(Row),
            )
            .first,
      );
      final toggleKey = find.byKey(const ValueKey('cve-more-filters-toggle'));
      final controls = tester.getRect(
        find.byKey(const ValueKey('cve-controls')),
      );
      // Collapsed: rule -> 8 -> toggle row -> 8 -> divider.
      final toggle = tester.getRect(toggleKey);
      final divider = tester.getRect(find.byType(Divider).first);
      expect(toggle.top - controls.top, moreOrLessEquals(8));
      expect(divider.top - toggle.bottom, moreOrLessEquals(8));

      await tester.tap(toggleKey);
      await tester.pumpAndSettle();
      // Expanded: toggle row -> 16 -> SORT -> 8 -> SEVERITY -> 16 ->
      // FIX STATUS -> 16 -> PRODUCT FAMILY -> 16 -> COMPONENT -> 8 ->
      // HIDE RHCOS-ONLY -> 8 -> divider.
      final sort = rowOf('SORT');
      final severity = rowOf('SEVERITY');
      final panel = tester.getRect(
        find.byKey(const ValueKey('cve-more-filters')),
      );
      expect(sort.top - tester.getRect(toggleKey).bottom, moreOrLessEquals(16));
      expect(severity.top - sort.bottom, moreOrLessEquals(8));
      expect(panel.top - severity.bottom, moreOrLessEquals(16));
      final fix = rowOf('FIX STATUS');
      final family = rowOf('PRODUCT FAMILY');
      final component = rowOf('COMPONENT');
      final rhcos = rowOf('HIDE RHCOS-ONLY');
      expect(fix.top, moreOrLessEquals(panel.top));
      expect(family.top - fix.bottom, moreOrLessEquals(16));
      expect(component.top - family.bottom, moreOrLessEquals(16));
      expect(rhcos.top - component.bottom, moreOrLessEquals(8));
      expect(rhcos.bottom, moreOrLessEquals(panel.bottom));
      final dividerAfter = tester.getRect(find.byType(Divider).first);
      expect(dividerAfter.top - panel.bottom, moreOrLessEquals(8));
    });

    testWidgets('the label column keeps its width across expand / collapse', (
      tester,
    ) async {
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const ValueKey('cve-more-filters-toggle'));
      final sort = find.byKey(const ValueKey('cve-sort-published'));
      final slot = find
          .ancestor(
            of: find.byKey(const ValueKey('cve-row-label-SORT')),
            matching: find.byType(Stack),
          )
          .first;
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      final left = tester.getRect(sort).left;
      final width = tester.getSize(slot).width;
      // Collapsed, no column is built at all.
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cve-row-label-SORT')), findsNothing);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.getRect(sort).left, left);
      expect(tester.getSize(slot).width, width);
      // The column holds all six labels, the widest included.
      for (final label in [
        'SORT',
        'SEVERITY',
        'FIX STATUS',
        'PRODUCT FAMILY',
        'COMPONENT',
        'HIDE RHCOS-ONLY',
      ]) {
        expect(
          width,
          greaterThanOrEqualTo(
            tester.getSize(find.byKey(ValueKey('cve-row-label-$label'))).width,
          ),
          reason: label,
        );
      }
    });

    testWidgets('900dp, text scale 1.3, expanded: no overflow', (tester) async {
      setSurface(tester, 900, heightDp: 900);
      await tester.pumpWidget(
        host(CveScreen(repository: _repo()), textScale: 1.3),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('cve-row-label-COMPONENT')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('family pills: upper-case name, no count, stored value '
        'selected', (tester) async {
      final repo = FakeCveRepository(
        pageFor: (_) => [record('CVE-2026-1')],
        families: const [CveFacet('OpenShift', 1234)],
      );
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: repo)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pumpAndSettle();

      final pill = find.widgetWithText(FilterPill, 'OPENSHIFT');
      expect(pill, findsOneWidget);
      expect(find.text('OpenShift'), findsNothing);
      expect(find.textContaining('1234'), findsNothing);

      await tester.tap(pill);
      await tester.pumpAndSettle();
      expect(repo.calls.last.filters.families, {'OpenShift'});
    });

    testWidgets('expanding FILTERS does not move the toggle', (tester) async {
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: _repo())));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const ValueKey('cve-more-filters-toggle'));
      final before = tester.getRect(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.getRect(toggle), before);
    });

    testWidgets('expanded while loading: one pill-high placeholder', (
      tester,
    ) async {
      final repo = FakeCveRepository(
        pageFor: (_) => [record('CVE-2026-1')],
        familiesCompleter: Completer<List<CveFacet>>(),
      );
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: repo)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pump();
      final placeholder = find.byKey(const ValueKey('cve-family-placeholder'));
      expect(placeholder, findsOneWidget);
      expect(
        tester.getSize(placeholder).height,
        FilterPill.heightOf(tester.element(placeholder)),
      );
    });
  });
}
