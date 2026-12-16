// What the CVE screen asks the repository for, and when.
//
// Rewritten for the phase9 catalogue. The old file pinned the CLIENT-side
// sort/filter over cve-tagged articles (date order + url tiebreak, the
// severity filter's two vocabularies). Both moved server-side:
// `cve_repository_query_test.dart` pins the ORDER BY with its `cve_id`
// tiebreak for every sort, and the `severity in (...)` expansion through
// `CveSeverity.wordsFor`. What's left for the screen, and pinned here, is
// that it sends the right sort/filters/offset and resets pagination.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';

import 'cve_test_support.dart';

/// A severity pill by label. The rows' badges carry the same text.
Finder _pill(String label) => find.widgetWithText(FilterPill, label);

List<CveRecord> _page(int start, int n) => [
  for (var i = 0; i < n; i++) record('CVE-2026-${start + i}'),
];

/// Scripts and counts the family facets request.
class _FacetRepo extends FakeCveRepository {
  Future<List<CveFacet>> Function() facets = () async => const [];
  int facetCalls = 0;

  @override
  Future<List<CveFacet>> fetchFamilyFacets() {
    facetCalls++;
    return facets();
  }
}

/// Mobile: sort and severity live in the filter sheet. Opens it, runs
/// [choose], and closes it with Done. Timed pumps, not pumpAndSettle, so
/// it also works while a load is pending (its spinner never settles).
Future<void> _viaSheet(
  WidgetTester tester,
  Future<void> Function() choose,
) async {
  await tester.tap(find.byKey(const ValueKey('cve-filters-button')));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await choose();
  await tester.pump();
  await tester.tap(find.text('Done'));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

Future<void> _pump(WidgetTester tester, Widget screen) async {
  setSurface(tester, 384);
  await tester.pumpWidget(host(screen));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('first load: published sort, no filters, offset 0', (
    tester,
  ) async {
    final repo = FakeCveRepository();
    await _pump(tester, CveScreen(repository: repo));
    expect(repo.calls, hasLength(1));
    final c = repo.calls.single;
    expect(c.sort, CveSort.published);
    expect(c.offset, 0);
    expect(c.filters.severities, isEmpty);
    expect(
      c.filters.hideNodeOsOnly,
      isFalse,
      reason: 'RHCOS-only CVEs are shown by default',
    );
  });

  testWidgets('each sort button reloads page one with that sort', (
    tester,
  ) async {
    // Mobile: each sort is chosen in the filter sheet, one visit each.
    final repo = FakeCveRepository();
    await _pump(tester, CveScreen(repository: repo));
    Future<void> sortBy(String name) => _viaSheet(
      tester,
      () => tester.tap(find.byKey(ValueKey('cve-sort-$name'))),
    );
    await sortBy('fixDate');
    await sortBy('number');
    // Re-choosing the active sort changes nothing, so nothing reloads.
    await sortBy('number');
    await tester.pumpAndSettle();
    expect(repo.calls.map((c) => c.sort), [
      CveSort.published,
      CveSort.fixDate,
      CveSort.number,
    ]);
    expect(repo.calls.map((c) => c.offset), [0, 0, 0]);
  });

  testWidgets('severity pills are multi-select and reload each time', (
    tester,
  ) async {
    // Mobile: the severity pills are in the filter sheet; one visit each.
    final repo = FakeCveRepository();
    await _pump(tester, CveScreen(repository: repo));
    for (final label in ['HIGH', 'CRITICAL', 'HIGH']) {
      await _viaSheet(tester, () => tester.tap(_pill(label)));
    }
    await tester.pumpAndSettle();
    expect(repo.calls.map((c) => c.filters.severities), [
      <CveSeverity>{},
      {CveSeverity.high},
      {CveSeverity.high, CveSeverity.critical},
      {CveSeverity.critical},
    ]);
  });

  testWidgets('scrolling to the end loads the next page at offset 50', (
    tester,
  ) async {
    final repo = FakeCveRepository(
      pageFor: (c) => c.offset == 0 ? _page(1, 50) : _page(51, 10),
    );
    await _pump(tester, CveScreen(repository: repo));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -20000));
    await tester.pumpAndSettle();
    expect(repo.calls.map((c) => c.offset), [0, 50]);
    // A short page means there is no page 3.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -20000));
    await tester.pumpAndSettle();
    expect(repo.calls, hasLength(2));
  });

  testWidgets('desktop: scrolling the rows to the end loads page 2', (
    tester,
  ) async {
    final repo = FakeCveRepository(
      pageFor: (c) => c.offset == 0 ? _page(1, 50) : _page(51, 10),
    );
    setSurface(tester, 1280, heightDp: 900);
    await tester.pumpWidget(host(CveScreen(repository: repo)));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -20000));
    await tester.pumpAndSettle();
    expect(repo.calls.map((c) => c.offset), [0, 50]);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -20000));
    await tester.pumpAndSettle();
    expect(repo.calls, hasLength(2));
  });

  testWidgets('a filter change after paging starts again at offset 0', (
    tester,
  ) async {
    final repo = FakeCveRepository(
      // A short page 2 means there is no page 3, whatever the row height.
      pageFor: (c) => c.offset == 0 ? _page(1, 50) : _page(51, 10),
    );
    await _pump(tester, CveScreen(repository: repo));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -20000));
    await tester.pumpAndSettle();
    expect(repo.calls.map((c) => c.offset), [0, 50]);

    // Scroll back to the FILTERS button and change a filter in the sheet.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 40000));
    await tester.pumpAndSettle();
    await _viaSheet(tester, () => tester.tap(_pill('LOW')));
    await tester.pumpAndSettle();
    expect(repo.calls.last.offset, 0);
    expect(repo.calls.last.filters.severities, {CveSeverity.low});
  });

  /// Desktop at 1280 with the FILTERS panel open, where SORT and SEVERITY
  /// live.
  Future<void> openDesktopFilters(
    WidgetTester tester,
    FakeCveRepository repo,
  ) async {
    setSurface(tester, 1280, heightDp: 900);
    await tester.pumpWidget(host(CveScreen(repository: repo)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
    await tester.pumpAndSettle();
  }

  testWidgets('desktop: a sort pill in FILTERS reloads page one with that '
      'sort', (tester) async {
    final repo = FakeCveRepository();
    await openDesktopFilters(tester, repo);
    final before = repo.calls.length;
    await tester.tap(find.byKey(const ValueKey('cve-sort-fixDate')));
    await tester.pumpAndSettle();
    expect(repo.calls, hasLength(before + 1), reason: 'one reload');
    expect(repo.calls.last.sort, CveSort.fixDate);
    expect(repo.calls.last.offset, 0);
  });

  testWidgets('desktop: a severity pill in FILTERS reloads page one with '
      'that severity', (tester) async {
    final repo = FakeCveRepository();
    await openDesktopFilters(tester, repo);
    final before = repo.calls.length;
    await tester.tap(_pill(CveSeverity.critical.label));
    await tester.pumpAndSettle();
    expect(repo.calls, hasLength(before + 1), reason: 'one reload');
    expect(repo.calls.last.filters.severities, {CveSeverity.critical});
    expect(repo.calls.last.offset, 0);
  });

  testWidgets('desktop: a fix-status pill in FILTERS reloads page one '
      'with that filter', (tester) async {
    final repo = FakeCveRepository();
    setSurface(tester, 1280, heightDp: 900);
    await tester.pumpWidget(host(CveScreen(repository: repo)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
    await tester.pumpAndSettle();
    final before = repo.calls.length;

    // Scoped to the panel: the SORT row has a FIXED pill too.
    Finder fixPill(String label) => find.descendant(
      of: find.byKey(const ValueKey('cve-more-filters')),
      matching: find.widgetWithText(FilterPill, label),
    );
    await tester.tap(fixPill('NOT FIXED'));
    await tester.pumpAndSettle();
    expect(repo.calls, hasLength(before + 1), reason: 'one reload');
    expect(repo.calls.last.filters.fixStatuses, {CveFixStatus.none});
    expect(repo.calls.last.offset, 0);

    await tester.tap(fixPill('FIXED'));
    await tester.pumpAndSettle();
    expect(repo.calls, hasLength(before + 2));
    expect(repo.calls.last.filters.fixStatuses, {
      CveFixStatus.none,
      CveFixStatus.full,
    });
  });

  testWidgets('a superseded response is dropped', (tester) async {
    final repo = FakeCveRepository(manual: true);
    setSurface(tester, 384);
    await tester.pumpWidget(host(CveScreen(repository: repo)));
    repo.pending[0].complete([record('CVE-2026-1')]);
    await tester.pumpAndSettle();

    // Two quick filter changes (two sheet visits); the first request
    // answers LAST.
    await _viaSheet(tester, () => tester.tap(_pill('HIGH')));
    await _viaSheet(tester, () => tester.tap(_pill('LOW')));
    repo.pending[2].complete([record('CVE-2026-300')]);
    await tester.pump();
    repo.pending[1].complete([record('CVE-2026-200')]);
    await tester.pumpAndSettle();

    expect(find.text('CVE-2026-300'), findsOneWidget);
    expect(find.text('CVE-2026-200'), findsNothing);
  });

  group('self-heal on tab revisit', () {
    Widget screen(FakeCveRepository repo, bool active) =>
        CveScreen(repository: repo, isActive: active);

    testWidgets('refetches after a failed load', (tester) async {
      final repo = FakeCveRepository()..failRecords = true;
      await _pump(tester, screen(repo, false));
      expect(find.text("Couldn't load CVEs"), findsOneWidget);
      repo.failRecords = false;
      await tester.pumpWidget(host(screen(repo, true)));
      await tester.pumpAndSettle();
      expect(repo.calls, hasLength(2));
      expect(find.byType(CveRecordRow), findsOneWidget);
    });

    testWidgets('does not refetch good data', (tester) async {
      final repo = FakeCveRepository();
      await _pump(tester, screen(repo, false));
      await tester.pumpWidget(host(screen(repo, true)));
      await tester.pumpAndSettle();
      expect(repo.calls, hasLength(1));
    });
  });

  group('stale reload on revisit', () {
    late DateTime clock;
    setUp(() => clock = DateTime.utc(2026, 12, 14, 12));

    /// Leaves the screen, lets [away] pass and comes back.
    Future<void> revisit(
      WidgetTester tester,
      FakeCveRepository repo,
      Duration away,
    ) async {
      Widget screen(bool active) =>
          host(CveScreen(repository: repo, isActive: active, now: () => clock));
      await tester.pumpWidget(screen(false));
      await tester.pumpAndSettle();
      clock = clock.add(away);
      await tester.pumpWidget(screen(true));
      await tester.pumpAndSettle();
    }

    for (final width in [384.0, 1280.0]) {
      testWidgets('11 min reloads page one, sort and filters kept ($width)', (
        tester,
      ) async {
        final repo = FakeCveRepository(pageFor: (_) => _page(1, 50));
        setSurface(tester, width);
        await tester.pumpWidget(
          host(CveScreen(repository: repo, now: () => clock)),
        );
        await tester.pumpAndSettle();
        if (width >= 900) {
          await tester.tap(
            find.byKey(const ValueKey('cve-more-filters-toggle')),
          );
          await tester.pumpAndSettle();
          await tester.tap(_pill('CVE ID'));
          await tester.pumpAndSettle();
          await tester.tap(_pill('HIGH'));
          await tester.pumpAndSettle();
        } else {
          // Mobile: both in one visit to the filter sheet.
          await _viaSheet(tester, () async {
            await tester.tap(_pill('CVE ID'));
            await tester.pump();
            await tester.tap(_pill('HIGH'));
          });
          await tester.pumpAndSettle();
        }
        // Scrolled, so the reload's jump to the top has something to do.
        double offset() => tester
            .widget<CustomScrollView>(find.byType(CustomScrollView))
            .controller!
            .offset;
        await tester.drag(
          find.byType(CveRecordRow).at(1),
          const Offset(0, -300),
        );
        await tester.pumpAndSettle();
        expect(offset(), greaterThan(0));
        final before = repo.calls.length;

        await revisit(tester, repo, const Duration(minutes: 11));
        expect(tester.takeException(), isNull);
        expect(repo.calls, hasLength(before + 1));
        expect(repo.calls.last.offset, 0);
        expect(repo.calls.last.sort, CveSort.number);
        expect(repo.calls.last.filters.severities, {CveSeverity.high});
        expect(offset(), 0);
      });
    }

    testWidgets('5 min does not reload', (tester) async {
      final repo = FakeCveRepository();
      await _pump(tester, CveScreen(repository: repo, now: () => clock));
      await revisit(tester, repo, const Duration(minutes: 5));
      expect(repo.calls, hasLength(1));
    });

    testWidgets('not while a load is in flight', (tester) async {
      final repo = FakeCveRepository(manual: true);
      setSurface(tester, 384);
      Widget screen(bool active) =>
          host(CveScreen(repository: repo, isActive: active, now: () => clock));
      await tester.pumpWidget(screen(true));
      await tester.pump();
      await tester.pumpWidget(screen(false));
      clock = clock.add(const Duration(minutes: 11));
      await tester.pumpWidget(screen(true));
      await tester.pump();
      expect(repo.calls, hasLength(1));
      repo.pending.single.complete([]);
      await tester.pumpAndSettle();
    });

    testWidgets('a failed stale reload keeps the rows, next visit retries', (
      tester,
    ) async {
      final repo = FakeCveRepository();
      await _pump(tester, CveScreen(repository: repo, now: () => clock));
      repo.failRecords = true;
      await revisit(tester, repo, const Duration(minutes: 11));
      expect(repo.calls, hasLength(2));
      expect(find.byType(CveRecordRow), findsOneWidget);

      repo.failRecords = false;
      await revisit(tester, repo, const Duration(minutes: 1));
      expect(repo.calls, hasLength(3));
    });
  });

  group('desktop family facets on revisit', () {
    Future<_FacetRepo> visitTwice(
      WidgetTester tester,
      Future<List<CveFacet>> Function() first,
    ) async {
      setSurface(tester, 1280, heightDp: 900);
      final repo = _FacetRepo()..facets = first;
      Widget screen(bool active) =>
          host(CveScreen(repository: repo, isActive: active));
      await tester.pumpWidget(screen(true));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pumpAndSettle();
      expect(repo.facetCalls, 1);

      repo.facets = () async => const [CveFacet('GitOps', 7)];
      await tester.pumpWidget(screen(false));
      await tester.pumpAndSettle();
      expect(repo.facetCalls, 1, reason: 'no retry while hidden');
      await tester.pumpWidget(screen(true));
      await tester.pumpAndSettle();
      // The list itself is fresh, so only the facets may reload.
      expect(repo.calls, hasLength(1));
      return repo;
    }

    testWidgets('failed ones are fetched again', (tester) async {
      final repo = await visitTwice(
        tester,
        () async => throw Exception('offline'),
      );
      expect(repo.facetCalls, 2);
      expect(_pill('GITOPS'), findsOneWidget);
    });

    testWidgets('empty ones are fetched again', (tester) async {
      final repo = await visitTwice(tester, () async => const []);
      expect(repo.facetCalls, 2);
      expect(_pill('GITOPS'), findsOneWidget);
    });

    testWidgets('good ones are not', (tester) async {
      final repo = await visitTwice(
        tester,
        () async => const [CveFacet('OpenShift', 9)],
      );
      expect(repo.facetCalls, 1);
      expect(_pill('OPENSHIFT'), findsOneWidget);
    });
  });

  testWidgets('an empty filtered result offers Clear filters', (tester) async {
    final repo = FakeCveRepository(
      pageFor: (c) => c.filters.severities.isEmpty ? _page(1, 3) : [],
    );
    await _pump(tester, CveScreen(repository: repo));
    await _viaSheet(tester, () => tester.tap(_pill('LOW')));
    await tester.pumpAndSettle();
    expect(find.text('No CVEs match these filters'), findsOneWidget);
    await tester.tap(find.text('Clear filters'));
    await tester.pumpAndSettle();
    expect(repo.calls.last.filters.severities, isEmpty);
    expect(find.byType(CveRecordRow), findsNWidgets(3));
  });
}
