// Layout selection: below 900dp the non-severity filters sit in a sheet,
// at or above it every control sits behind one FILTERS toggle. At every width a tap pushes the detail route. Pinned at
// the phone's 384dp, a 1280dp desktop window, and 1920dp: the list spans
// the full width there, the pushed detail is capped.
import 'dart:async';

import 'package:flutter/gestures.dart' show HitTestResult;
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
      // rows' padding. The toggle starts where the card does, collapsed
      // and expanded; expanded, so does the label column.
      final toggle = find.byKey(const ValueKey('cve-more-filters-toggle'));
      expect(tester.getRect(toggle).left, row.left);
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
        'toggle left ${toggle.left} vs controls left '
        '${controls.left + 12}; '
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

      // red rule -> 8 -> toggle row (pill height), then the pinned column
      // header (8 -> header line -> 8 -> divider), then 8 -> first card.
      // The controls have no divider of their own while the header shows.
      final controls = tester.getRect(
        find.byKey(const ValueKey('cve-controls')),
      );
      final toggle = find.byKey(const ValueKey('cve-more-filters-toggle'));
      final pillH = FilterPill.heightOf(tester.element(toggle));
      final header = tester.getRect(find.byKey(const ValueKey('cve-header')));
      final line = tester.getRect(find.byType(CveTableHeader));
      final firstRow = tester.getRect(find.byType(CveRecordRow).first).top;
      // ignore: avoid_print
      print(
        '1280dp collapsed: controls height ${controls.height}dp; header '
        '${header.height}dp (line ${line.height}dp); controls top -> first '
        'row ${firstRow - controls.top}dp (was 53.0); pill $pillH',
      );
      expect(tester.getSize(toggle).height, pillH);
      expect(controls.height, moreOrLessEquals(8 + pillH));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('cve-controls')),
          matching: find.byType(Divider),
        ),
        findsNothing,
      );
      expect(header.top, moreOrLessEquals(controls.bottom));
      expect(header.height, moreOrLessEquals(8 + line.height + 8 + 1));
      expect(
        firstRow - controls.top,
        moreOrLessEquals(8 + pillH + header.height + 8),
      );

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
        testWidgets('toggle on the controls\' left edge at '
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
          final row = tester.getRect(find.byType(CveRecordRow).first);
          // ignore: avoid_print
          print(
            '${width}dp scale $scale: toggle left ${toggle.left}, '
            'controls left edge ${controls.left + 12}',
          );
          // hPad is 12 on desktop: the label column's and the card's left.
          expect(toggle.left, moreOrLessEquals(controls.left + 12));
          expect(toggle.left, moreOrLessEquals(12));
          expect(toggle.left, moreOrLessEquals(row.left));
          // Expanding doesn't move it, and it stays on the label column.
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
          expect(
            toggle.left,
            moreOrLessEquals(
              tester
                  .getRect(find.byKey(const ValueKey('cve-row-label-SORT')))
                  .left,
            ),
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
      // Collapsed: rule -> 8 -> toggle row -> 8 -> header line -> 8 ->
      // its divider.
      final toggle = tester.getRect(toggleKey);
      final line = tester.getRect(find.byType(CveTableHeader));
      final divider = tester.getRect(find.byType(Divider).first);
      expect(toggle.top - controls.top, moreOrLessEquals(8));
      expect(line.top - toggle.bottom, moreOrLessEquals(8));
      expect(divider.top - line.bottom, moreOrLessEquals(8));

      await tester.tap(toggleKey);
      await tester.pumpAndSettle();
      // Expanded: toggle row -> 16 -> SORT -> 8 -> SEVERITY -> 16 ->
      // FIX STATUS -> 16 -> PRODUCT FAMILY -> 16 -> COMPONENT -> 8 ->
      // HIDE RHCOS-ONLY -> 8 -> header line -> 8 -> divider.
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
      final lineAfter = tester.getRect(find.byType(CveTableHeader));
      final dividerAfter = tester.getRect(find.byType(Divider).first);
      expect(lineAfter.top - panel.bottom, moreOrLessEquals(8));
      expect(dividerAfter.top - lineAfter.bottom, moreOrLessEquals(8));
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

  group('desktop column header', () {
    // A 5-digit id first, a 7-digit id (the widest real form) after it.
    FakeCveRepository tableRepo({int count = 2}) => FakeCveRepository(
      pageFor: (_) => [
        record('CVE-2026-12345', lastFix: DateTime.utc(2026, 5, 30)),
        record(
          'CVE-2017-1000117',
          severity: 'low',
          cvss: 10.0,
          fix: null,
          title: 'git: a much longer title that has to ellipsise ' * 4,
        ),
        for (var i = 3; i <= count; i++) record('CVE-2026-$i'),
      ],
    );

    Finder header(String col) => find.byKey(ValueKey('cve-header-$col'));
    Finder headerCol(String col) => find.byKey(ValueKey('cve-header-col-$col'));
    Finder inRow(int i, String key) => find.descendant(
      of: find.byType(CveRecordRow).at(i),
      matching: find.byKey(ValueKey(key)),
    );

    Future<void> selectSort(WidgetTester tester, CveSort sort) async {
      final toggle = find.byKey(const ValueKey('cve-more-filters-toggle'));
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('cve-sort-${sort.name}')));
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }

    String dateWord(WidgetTester tester) =>
        tester.widget<Text>(header('date')).data!;

    for (final scale in [1.0, 1.3]) {
      for (final sort in [CveSort.published, CveSort.fixDate]) {
        testWidgets('cells sit in the row columns: ${sort.name}, text scale '
            '$scale', (tester) async {
          await loadAppFonts();
          setSurface(tester, 1280, heightDp: 900);
          await tester.pumpWidget(
            host(CveScreen(repository: tableRepo()), textScale: scale),
          );
          await tester.pumpAndSettle();
          if (sort != CveSort.published) await selectSort(tester, sort);
          expect(tester.takeException(), isNull);

          for (final i in [0, 1]) {
            final why = 'row $i, ${sort.name}, scale $scale';
            void left(Finder h, Finder r, String what) => expect(
              (tester.getRect(h).left - tester.getRect(r).left).abs(),
              lessThanOrEqualTo(0.5),
              reason: '$what left, $why',
            );
            left(header('id'), inRow(i, 'cve-row-id'), 'id');
            for (final col in ['id', 'severity', 'cvss', 'date', 'fix']) {
              left(headerCol(col), inRow(i, 'cve-row-col-$col'), 'col $col');
            }
            left(header('title'), inRow(i, 'cve-row-title'), 'title');
            expect(
              (tester.getRect(header('date')).right -
                      tester.getRect(inRow(i, 'cve-row-date')).right)
                  .abs(),
              lessThanOrEqualTo(0.5),
              reason: 'date right, $why',
            );
            // Centred cells: the badges and the dot centre on the header
            // word above them.
            for (final (h, r) in [
              ('severity', 'cve-row-col-severity'),
              ('cvss', 'cve-row-col-cvss'),
              ('fix', 'cve-row-col-fix'),
            ]) {
              expect(
                (tester.getRect(header(h)).center.dx -
                        tester.getRect(inRow(i, r)).center.dx)
                    .abs(),
                lessThanOrEqualTo(0.5),
                reason: '$h centre, $why',
              );
            }
          }
          // FIX overflows the dot-wide fix column into its gutters, but
          // stays clear of the date column and inside the header band.
          final fix = tester.getRect(header('fix'));
          final dateCol = tester.getRect(headerCol('date'));
          final band = tester.getRect(find.byType(CveTableHeader));
          expect(fix.left, greaterThan(dateCol.right));
          expect(fix.right, lessThan(band.right));

          if (scale == 1.0) {
            double w(String key) => tester.getSize(inRow(0, key)).width;
            final dot = CveFixDot.size;
            // ignore: avoid_print
            print(
              '1280dp ${sort.name} widths: id ${w('cve-row-col-id')}, '
              'severity ${w('cve-row-col-severity')}, '
              'CVSS ${w('cve-row-col-cvss')}, '
              'title ${w('cve-row-title')}, '
              'date ${w('cve-row-col-date')}, '
              'fix ${w('cve-row-col-fix')} '
              '(dot $dot); '
              'header ${tester.getSize(find.byKey(const ValueKey('cve-header'))).height}, '
              'header line ${tester.getSize(find.byType(CveTableHeader)).height}',
            );
          }
        });
      }
    }

    testWidgets('the date header follows the sort', (tester) async {
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: tableRepo())));
      await tester.pumpAndSettle();
      expect(dateWord(tester), 'PUBLISHED');
      await selectSort(tester, CveSort.fixDate);
      expect(dateWord(tester), 'FIXED');
      await selectSort(tester, CveSort.number);
      expect(dateWord(tester), 'PUBLISHED');
    });

    testWidgets('marked as a header for screen readers', (tester) async {
      final handle = tester.ensureSemantics();
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: tableRepo())));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.byType(CveTableHeader)),
        matchesSemantics(
          isHeader: true,
          label: 'ID\nSEVERITY\nCVSS\nTITLE\nPUBLISHED\nFIX',
        ),
      );
      handle.dispose();
    });

    Set<RenderObject> hitsAt(WidgetTester tester, Offset p) {
      final result = HitTestResult();
      WidgetsBinding.instance.hitTestInView(result, p, tester.view.viewId);
      return {
        for (final e in result.path)
          if (e.target is RenderObject) e.target as RenderObject,
      };
    }

    for (final scale in [1.0, 1.3]) {
      for (final expanded in [false, true]) {
        final state = expanded ? 'expanded' : 'collapsed';
        testWidgets('controls and header scroll away with the rows: '
            '$state, text scale $scale', (tester) async {
          setSurface(tester, 1280, heightDp: 900);
          await tester.pumpWidget(
            host(CveScreen(repository: tableRepo(count: 40)), textScale: scale),
          );
          await tester.pumpAndSettle();
          final toggle = find.byKey(const ValueKey('cve-more-filters-toggle'));
          if (expanded) {
            await tester.tap(toggle);
            await tester.pumpAndSettle();
          }
          final page = theVerticalScrollable(tester, find.byType(CveScreen));
          final headerBox = find.byKey(const ValueKey('cve-header'));
          final moving = <String, Finder>{
            'toggle': toggle,
            'header': headerBox,
            'header word': find.byKey(const ValueKey('cve-header-id')),
            'first row': find.byType(CveRecordRow).first,
            if (expanded)
              for (final label in [
                'SORT',
                'SEVERITY',
                'FIX STATUS',
                'PRODUCT FAMILY',
                'COMPONENT',
                'HIDE RHCOS-ONLY',
              ])
                label: find.byKey(ValueKey('cve-row-label-$label')),
          };
          final before = {
            for (final e in moving.entries) e.key: tester.getRect(e.value).top,
          };

          // Short of the top area's height, so everything is still built.
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, -60),
          );
          await tester.pumpAndSettle();
          final scrolled = page.position.pixels;
          expect(scrolled, greaterThan(0));
          for (final e in moving.entries) {
            expect(
              tester.getRect(e.value).top,
              moreOrLessEquals(before[e.key]! - scrolled),
              reason: '${e.key} y, $state, $scale',
            );
          }

          // Further down nothing is pinned: only rows are left.
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, -1000),
          );
          await tester.pumpAndSettle();
          expect(toggle.hitTestable(), findsNothing);
          expect(headerBox.hitTestable(), findsNothing);
          final view = tester.getRect(find.byType(CustomScrollView));
          final rowBoxes = {
            for (final e in find.byType(CveRecordRow).evaluate())
              e.renderObject!,
          };
          // A probe may land in an 8dp separator: step past it.
          final probe = view.topCenter + const Offset(0, 1);
          expect(
            hitsAt(tester, probe)
                .union(hitsAt(tester, probe.translate(0, 8)))
                .intersection(rowBoxes),
            isNotEmpty,
            reason: 'rows reach the top of the page',
          );
        });
      }
    }

    testWidgets('the top area takes its natural height at any window height', (
      tester,
    ) async {
      await loadAppFonts();
      final heights = <double, (double, double)>{};
      for (final window in [800.0, 500.0]) {
        setSurface(tester, 1280, heightDp: window);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          host(CveScreen(repository: tableRepo(count: 40))),
        );
        await tester.pumpAndSettle();
        double height() =>
            tester.getSize(find.byKey(const ValueKey('cve-top-area'))).height;
        final collapsed = height();
        await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
        await tester.pumpAndSettle();
        heights[window] = (collapsed, height());
        theVerticalScrollable(tester, find.byType(CveScreen));
      }
      expect(heights[500], heights[800], reason: 'no cap');
      // Taller than half the 500dp window, where the cap used to be.
      expect(heights[500]!.$2, greaterThan(250));
      debugPrint('CVE top area (collapsed, expanded): ${heights[800]}');
    });

    for (final scale in [1.0, 1.3]) {
      testWidgets('expanded at 1280×500: one scroll reaches the last filter '
          'row, then the CVE rows, text scale $scale', (tester) async {
        await loadAppFonts();
        setSurface(tester, 1280, heightDp: 500);
        await tester.pumpWidget(
          host(CveScreen(repository: tableRepo(count: 40)), textScale: scale),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final page = theVerticalScrollable(tester, find.byType(CveScreen));
        final view = tester.getRect(find.byType(CustomScrollView));
        final last = find.byKey(
          const ValueKey('cve-row-label-HIDE RHCOS-ONLY'),
        );
        final firstRow = find.byType(CveRecordRow, skipOffstage: false).first;
        final lastTop = tester.getRect(last).top - view.top;
        final rowTop = tester.getRect(firstRow).top - view.top;
        expect(rowTop, greaterThan(lastTop));

        // The same scroll view, twice: to the last filter row, then on.
        await tester.drag(find.byType(CustomScrollView), Offset(0, -lastTop));
        await tester.pumpAndSettle();
        expect(last.hitTestable(), findsOneWidget);
        expect(page.position.pixels, greaterThan(0));
        await tester.drag(find.byType(CustomScrollView), Offset(0, -rowTop));
        await tester.pumpAndSettle();
        expect(find.byType(CveRecordRow).hitTestable(), findsWidgets);
        expect(last.hitTestable(), findsNothing);
        expect(tester.takeException(), isNull);
        debugPrint(
          '1280×500 @ $scale: last filter row at $lastTop, first '
          'CVE row at $rowTop',
        );
      });
    }

    testWidgets('one scroll view through loading, rows, error and empty; '
        'filters work in each', (tester) async {
      final repo = FakeCveRepository(manual: true);
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: repo)));
      await tester.pump();
      final position = theVerticalScrollable(
        tester,
        find.byType(CveScreen),
      ).position;
      void check(String state) {
        expect(
          theVerticalScrollable(tester, find.byType(CveScreen)).position,
          same(position),
          reason: state,
        );
        expect(position.pixels, 0, reason: state);
      }

      // Loading: the filters open and a pill reloads.
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pump();
      Future<void> pick(String label) async {
        final before = repo.calls.length;
        await tester.tap(find.widgetWithText(FilterPill, label));
        await tester.pump();
        expect(repo.calls, hasLength(before + 1), reason: label);
      }

      await pick('LOW');
      check('loading');
      repo.pending.last.complete([
        for (var i = 1; i <= 40; i++) record('CVE-2026-$i'),
      ]);
      await tester.pumpAndSettle();
      expect(find.byType(CveRecordRow), findsWidgets);
      check('rows');

      // Scrolled, then a reload: back at the top.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -80));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
      await pick('MEDIUM');
      check('reloading');
      repo.pending.last.complete([]);
      await tester.pumpAndSettle();
      expect(find.text('No CVEs match these filters'), findsOneWidget);
      check('empty');
      expect(position.maxScrollExtent, 0, reason: 'nothing to scroll');

      await pick('HIGH');
      repo.pending.last.completeError(Exception('offline'));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't load CVEs"), findsOneWidget);
      check('error');
      await pick('CRITICAL');
      check('loading after the error');
      repo.pending.last.complete([record('CVE-2026-1')]);
      await tester.pumpAndSettle();
      expect(find.byType(CveRecordRow), findsOneWidget);
    });

    // The app bar looks the same before and after scrolling: the theme
    // turns Material 3's scrolled-under tint off. That tint is elevation ×
    // surfaceTintColor, not a new colour, so all three are compared.
    // `app_bar_tint_test.dart` checks the painted colour in both themes,
    // and MainAppBar, which needs app providers this harness doesn't build.
    (Color?, double, Color?) appBarLook(WidgetTester tester) {
      final m = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(AppBar),
              matching: find.byType(Material),
            )
            .first,
      );
      return (m.color, m.elevation, m.surfaceTintColor);
    }

    // Only a screen outside the desktop shell has this AppBar. Inside it,
    // the shell listens for the notifications instead.
    testWidgets(
      'desktop: scrolling notifies the ancestors, the app bar stays',
      (tester) async {
        setSurface(tester, 1280, heightDp: 500);
        final seen = <ScrollNotification>[];
        await tester.pumpWidget(
          host(
            NotificationListener<ScrollNotification>(
              onNotification: (n) {
                seen.add(n);
                return false;
              },
              child: CveScreen(repository: tableRepo(count: 40)),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final before = appBarLook(tester);
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -800));
        await tester.pumpAndSettle();
        expect(seen.whereType<ScrollUpdateNotification>(), isNotEmpty);
        expect(appBarLook(tester), before);
      },
    );

    testWidgets('mobile: scrolling notifies the ancestors, the app bar stays', (
      tester,
    ) async {
      setSurface(tester, 384);
      final seen = <ScrollNotification>[];
      await tester.pumpWidget(
        host(
          NotificationListener<ScrollNotification>(
            onNotification: (n) {
              seen.add(n);
              return false;
            },
            child: CveScreen(repository: tableRepo(count: 40)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final before = appBarLook(tester);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -800));
      await tester.pumpAndSettle();
      expect(seen.whereType<ScrollUpdateNotification>(), isNotEmpty);
      expect(appBarLook(tester), before);
    });

    testWidgets('mobile: the controls scroll away with the list', (
      tester,
    ) async {
      setSurface(tester, 384);
      await tester.pumpWidget(
        host(CveScreen(repository: tableRepo(count: 40))),
      );
      await tester.pumpAndSettle();
      final filters = find.byKey(const ValueKey('cve-filters-button'));
      expect(filters.hitTestable(), findsOneWidget);
      expect(find.byKey(const ValueKey('cve-top-area')), findsNothing);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1500));
      await tester.pumpAndSettle();
      expect(filters.hitTestable(), findsNothing);
      expect(
        find.byKey(const ValueKey('cve-controls')).hitTestable(),
        findsNothing,
      );
    });

    // Mobile keeps the FILTERS pill as the first sliver in every state, so
    // a filter can still be cleared from an empty or failed result.
    testWidgets('mobile: the FILTERS pill shows when empty', (tester) async {
      setSurface(tester, 384);
      await tester.pumpWidget(
        host(CveScreen(repository: FakeCveRepository(pageFor: (_) => []))),
      );
      await tester.pumpAndSettle();
      expect(find.text('No CVEs tracked yet'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cve-filters-button')).hitTestable(),
        findsOneWidget,
      );
    });

    testWidgets('mobile: the FILTERS pill shows on error', (tester) async {
      final repo = FakeCveRepository()..failRecords = true;
      setSurface(tester, 384);
      await tester.pumpWidget(host(CveScreen(repository: repo)));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't load CVEs"), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cve-filters-button')).hitTestable(),
        findsOneWidget,
      );
    });

    testWidgets('mobile: the FILTERS pill shows while page one loads', (
      tester,
    ) async {
      final repo = FakeCveRepository(manual: true);
      setSurface(tester, 384);
      await tester.pumpWidget(host(CveScreen(repository: repo)));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cve-filters-button')).hitTestable(),
        findsOneWidget,
      );
      repo.pending.single.complete([record('CVE-2026-1')]);
      await tester.pumpAndSettle();
    });

    testWidgets('absent on mobile', (tester) async {
      setSurface(tester, 384);
      await tester.pumpWidget(host(CveScreen(repository: tableRepo())));
      await tester.pumpAndSettle();
      expect(find.byType(CveRecordRow), findsWidgets);
      expect(find.byKey(const ValueKey('cve-header')), findsNothing);
      expect(find.byType(CveTableHeader), findsNothing);
    });

    // Without rows the controls keep their own divider: one line, always.
    // They also stay at the top of the body, in the top area, so filters
    // can still be changed from an empty or failed result.
    void ownDivider(WidgetTester tester) {
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('cve-controls')),
          matching: find.byType(Divider),
        ),
        findsOneWidget,
      );
      final area = find.byKey(const ValueKey('cve-top-area'));
      expect(
        tester.getRect(find.byKey(const ValueKey('cve-controls'))).top,
        moreOrLessEquals(tester.getRect(area).top),
      );
      expect(
        find.byKey(const ValueKey('cve-more-filters-toggle')).hitTestable(),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('cve-header')), findsNothing);
    }

    testWidgets('absent while page one loads', (tester) async {
      final repo = FakeCveRepository(manual: true);
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: repo)));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(CveTableHeader), findsNothing);
      ownDivider(tester);
      repo.pending.single.complete([record('CVE-2026-1')]);
      await tester.pumpAndSettle();
      expect(find.byType(CveTableHeader), findsOneWidget);
    });

    testWidgets('absent when empty', (tester) async {
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(
        host(CveScreen(repository: FakeCveRepository(pageFor: (_) => []))),
      );
      await tester.pumpAndSettle();
      expect(find.text('No CVEs tracked yet'), findsOneWidget);
      expect(find.byType(CveTableHeader), findsNothing);
      ownDivider(tester);
    });

    testWidgets('absent on error', (tester) async {
      final repo = FakeCveRepository()..failRecords = true;
      setSurface(tester, 1280, heightDp: 900);
      await tester.pumpWidget(host(CveScreen(repository: repo)));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't load CVEs"), findsOneWidget);
      expect(find.byType(CveTableHeader), findsNothing);
      ownDivider(tester);
    });
  });
}
