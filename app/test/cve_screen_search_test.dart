// The mobile CVE tab's CVE number search: the search app bar, the
// debounce, what reaches the repository, the hint and no-match states,
// back handling and the stale-response drop.
//
// The screen is pumped as a tab (isTab: true), so it wears MainAppBar,
// which needs the LayoutNotifier and ThemeNotifier providers.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/theme/layout_notifier.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';
import 'package:shiftfeed/widgets/main_app_bar.dart';

import 'cve_test_support.dart';

const _field = ValueKey('cve-search-field');
const _filtersButton = ValueKey('cve-filters-button');

Widget _providers(Widget child) => MultiProvider(
  providers: [
    ChangeNotifierProvider(
      create: (_) => LayoutNotifier(initial: ViewMode.grid),
    ),
    ChangeNotifierProvider(
      create: (_) => ThemeNotifier(initial: ThemeMode.dark),
    ),
  ],
  child: child,
);

Future<void> _pumpTab(
  WidgetTester tester,
  FakeCveRepository repo, {
  double textScale = 1.0,
  bool isActive = true,
  bool settle = true,
}) async {
  setSurface(tester, 384);
  await tester.pumpWidget(
    _providers(
      host(
        CveScreen(repository: repo, isTab: true, isActive: isActive),
        textScale: textScale,
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

Future<void> _openSearch(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Search'));
  await tester.pumpAndSettle();
  expect(find.byKey(_field), findsOneWidget);
}

/// Mobile: severities live in the filter sheet.
Future<void> _viaSheet(
  WidgetTester tester,
  Future<void> Function() choose,
) async {
  await tester.tap(find.byKey(_filtersButton));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await choose();
  await tester.pump();
  await tester.tap(find.text('Done'));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('a. the search icon opens the bar; one fetch per settled '
      'query, after 300 ms', (tester) async {
    final repo = FakeCveRepository();
    await _pumpTab(tester, repo);
    expect(repo.calls, hasLength(1));
    expect(repo.calls.single.idTerm, isNull);

    await _openSearch(tester);
    expect(find.text('Search CVE number, e.g. 2026-1234'), findsOneWidget);

    await tester.enterText(find.byKey(_field), '2026-12');
    await tester.pump(const Duration(milliseconds: 299));
    expect(repo.calls, hasLength(1), reason: 'nothing before 300 ms');
    await tester.pump(const Duration(milliseconds: 1));
    expect(repo.calls, hasLength(2));
    expect(repo.calls.last.idTerm, '2026-12');
    expect(repo.calls.last.offset, 0);
    await tester.pumpAndSettle();

    // Typing fast: one fetch for the burst, not one per keystroke.
    for (final text in ['2026-1', '2026-13', '2026-134', '2026-1345']) {
      await tester.enterText(find.byKey(_field), text);
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(repo.calls, hasLength(3));
    expect(repo.calls.last.idTerm, '2026-1345');
  });

  testWidgets('a pasted full id searches by its number', (tester) async {
    final repo = FakeCveRepository();
    await _pumpTab(tester, repo);
    await _openSearch(tester);
    await tester.enterText(find.byKey(_field), 'CVE-2026-12345');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(repo.calls.last.idTerm, '2026-12345');
  });

  testWidgets('b. text that is not a CVE number makes no fetch and shows '
      'the hint', (tester) async {
    final repo = FakeCveRepository();
    await _pumpTab(tester, repo);
    await _openSearch(tester);

    await tester.enterText(find.byKey(_field), 'openssl');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(repo.calls, hasLength(1), reason: 'no request for "openssl"');
    expect(find.text('Search by CVE number, e.g. 2026-1234'), findsOneWidget);
    expect(find.text('CVE-2026-1000'), findsNothing, reason: 'no rows');
    expect(find.text('Clear search'), findsNothing);
    // The FILTERS pill stays the list's first sliver.
    expect(find.byKey(_filtersButton), findsOneWidget);
  });

  testWidgets('c. a search with no rows offers Clear search, which clears '
      'the field and refetches without it', (tester) async {
    final repo = FakeCveRepository(
      pageFor: (c) => c.idTerm == null ? [record('CVE-2026-1000')] : [],
    );
    await _pumpTab(tester, repo);
    await _openSearch(tester);

    await tester.enterText(find.byKey(_field), '9999');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(repo.calls.last.idTerm, '9999');
    expect(find.text('No CVEs match "9999"'), findsOneWidget);
    expect(find.text('Clear filters'), findsNothing);
    expect(find.byKey(_filtersButton), findsOneWidget);

    final before = repo.calls.length;
    await tester.tap(find.text('Clear search'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byKey(_field)).controller!.text,
      isEmpty,
    );
    expect(repo.calls, hasLength(before + 1));
    expect(repo.calls.last.idTerm, isNull);
    expect(find.text('CVE-2026-1000'), findsOneWidget);
  });

  testWidgets('c2. a filtered search with no rows says so and offers both '
      'buttons', (tester) async {
    final repo = FakeCveRepository(
      pageFor: (c) => c.idTerm == null ? [record('CVE-2026-1000')] : [],
    );
    await _pumpTab(tester, repo);
    await _viaSheet(
      tester,
      () => tester.tap(find.widgetWithText(FilterPill, 'LOW')),
    );
    await tester.pumpAndSettle();
    await _openSearch(tester);
    await tester.enterText(find.byKey(_field), '9999');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(
      find.text('No CVEs match "9999" with these filters'),
      findsOneWidget,
    );
    expect(find.text('Clear search'), findsOneWidget);
    expect(find.text('Clear filters'), findsOneWidget);
  });

  testWidgets('d. search and a severity go together; FILTERS counts only '
      'the severity', (tester) async {
    final repo = FakeCveRepository();
    await _pumpTab(tester, repo);
    await _openSearch(tester);
    await tester.enterText(find.byKey(_field), '2026-12');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    // Drop the keyboard focus so the sheet opens normally.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();

    await _viaSheet(
      tester,
      () => tester.tap(find.widgetWithText(FilterPill, 'HIGH')),
    );
    await tester.pumpAndSettle();
    final last = repo.calls.last;
    expect(last.idTerm, '2026-12');
    expect(last.filters.severities, {CveSeverity.high});
    expect(find.widgetWithText(FilterPill, 'FILTERS · 1'), findsOneWidget);
    // Search is not a filter: the sheet's Clear doesn't touch it either.
    expect(
      tester.widget<TextField>(find.byKey(_field)).controller!.text,
      '2026-12',
    );
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets('e. @ $scale: the search bar is MainAppBar\'s height and '
        'the FILTERS pill does not move', (tester) async {
      final repo = FakeCveRepository();
      await _pumpTab(tester, repo, textScale: scale);
      final closedBar = tester.getSize(find.byType(AppBar));
      final closedPill = tester.getTopLeft(find.byKey(_filtersButton));
      expect(find.byType(MainAppBar), findsOneWidget);
      expect(
        tester.widget<MainAppBar>(find.byType(MainAppBar)).preferredSize,
        const Size.fromHeight(kToolbarHeight + 1),
      );

      await _openSearch(tester);
      expect(find.byType(MainAppBar), findsNothing);
      final openBar = tester.getSize(find.byType(AppBar));
      final openPill = tester.getTopLeft(find.byKey(_filtersButton));
      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.preferredSize, const Size.fromHeight(kToolbarHeight + 1));
      expect(openBar, closedBar);
      expect(openPill, closedPill);
      expect(tester.takeException(), isNull);
    });
  }

  group('f. system back', () {
    /// The screen pushed over a placeholder, so a back that isn't blocked
    /// pops it.
    Future<void> pumpPushed(
      WidgetTester tester,
      FakeCveRepository repo,
      ValueNotifier<bool> active,
    ) async {
      setSurface(tester, 384);
      await tester.pumpWidget(
        _providers(
          host(
            Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => ValueListenableBuilder<bool>(
                          valueListenable: active,
                          builder: (_, isActive, __) => CveScreen(
                            repository: repo,
                            isTab: true,
                            isActive: isActive,
                          ),
                        ),
                      ),
                    ),
                    child: const Text('placeholder'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('placeholder'));
      await tester.pumpAndSettle();
    }

    testWidgets('with the bar open closes it and stays on the tab', (
      tester,
    ) async {
      final repo = FakeCveRepository();
      final active = ValueNotifier(true);
      await pumpPushed(tester, repo, active);
      await _openSearch(tester);
      await tester.enterText(find.byKey(_field), '2026-12');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(repo.calls.last.idTerm, '2026-12');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(_field), findsNothing, reason: 'the bar closed');
      expect(find.byType(MainAppBar), findsOneWidget);
      expect(find.byType(CveScreen), findsOneWidget, reason: 'still here');
      expect(repo.calls.last.idTerm, isNull, reason: 'reloaded without it');

      // Closed, back is no longer blocked.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(CveScreen), findsNothing);
    });

    testWidgets('a hidden tab (isActive false) never blocks back', (
      tester,
    ) async {
      final repo = FakeCveRepository();
      final active = ValueNotifier(true);
      await pumpPushed(tester, repo, active);
      await _openSearch(tester);
      active.value = false;
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(CveScreen), findsNothing);
      expect(find.text('placeholder'), findsOneWidget);
    });
  });

  testWidgets('leaving the tab keeps the query; the field loses focus', (
    tester,
  ) async {
    final repo = FakeCveRepository();
    await _pumpTab(tester, repo);
    await _openSearch(tester);
    await tester.enterText(find.byKey(_field), '2026-12');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(_field)).focusNode!.hasFocus,
        isTrue);

    await _pumpTab(tester, repo, isActive: false);
    expect(tester.widget<TextField>(find.byKey(_field)).focusNode!.hasFocus,
        isFalse);
    await _pumpTab(tester, repo);
    expect(
      tester.widget<TextField>(find.byKey(_field)).controller!.text,
      '2026-12',
    );
    expect(repo.calls.last.idTerm, '2026-12');
  });

  testWidgets('g. a slow response for an older query is dropped', (
    tester,
  ) async {
    final repo = FakeCveRepository(manual: true);
    await _pumpTab(tester, repo, settle: false);
    repo.pending[0].complete([record('CVE-2026-1')]);
    await tester.pumpAndSettle();
    await _openSearch(tester);

    await tester.enterText(find.byKey(_field), '2026-1');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byKey(_field), '2026-2');
    await tester.pump(const Duration(milliseconds: 300));
    expect(repo.calls.map((c) => c.idTerm), [null, '2026-1', '2026-2']);

    // The newer answers first, the older last.
    repo.pending[2].complete([record('CVE-2026-200')]);
    await tester.pump();
    repo.pending[1].complete([record('CVE-2026-100')]);
    await tester.pumpAndSettle();

    expect(find.text('CVE-2026-200'), findsOneWidget);
    expect(find.text('CVE-2026-100'), findsNothing);
  });

  testWidgets('searchQuery from outside: no search UI, debounced, first '
      'load carries it', (tester) async {
    final repo = FakeCveRepository(pageFor: (_) => <CveRecord>[]);
    setSurface(tester, 384);
    Future<void> pump(String? q) => tester.pumpWidget(
      _providers(host(CveScreen(repository: repo, searchQuery: q))),
    );
    await pump('cve-2026-1');
    await tester.pumpAndSettle();
    expect(repo.calls.single.idTerm, '2026-1');
    expect(find.text('Clear search'), findsNothing,
        reason: 'the screen does not own the text');

    await pump('2026-12');
    await tester.pump(const Duration(milliseconds: 299));
    expect(repo.calls, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(repo.calls.last.idTerm, '2026-12');
  });
}
