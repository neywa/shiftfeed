// The Daily Shift: paging by date, month headings, the month menu, the
// states, and both layouts.
//
// The repository is a fake over a list of dates (only the two digest reads
// are overridden, so no Supabase client is ever touched).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/digest.dart';
import 'package:shiftfeed/repositories/article_repository.dart';
import 'package:shiftfeed/screens/daily_shift_screen.dart';
import 'package:shiftfeed/screens/desktop_sections.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/widgets/briefing_entry.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';

import 'cve_test_support.dart';
import 'painted_text.dart';

Digest digest(DateTime date) => Digest(
  id: '${date.year}-${date.month}-${date.day}',
  digestDate: date,
  summary:
      '🔴 title\n\n**Top Stories**\n- **OpenShift 4.21.47** is out, see '
      '`oc adm upgrade`\n\n**Releases**\n🚀 **Argo CD** v3.2\n⚠️ Patch now\n\n'
      '---\n\n*Note: a quiet day.*',
  topArticles: const [
    {
      'title': 'OpenShift 4.21.47 is now stable, a headline too long to fit',
      'url': 'https://example.com/a',
    },
  ],
  generatedAt: date,
);

class FakeDigests extends ArticleRepository {
  FakeDigests(this.dates);

  /// Newest first.
  List<DateTime> dates;

  /// Dates whose row "doesn't parse".
  Set<DateTime> bad = {};

  final List<DateTime?> calls = [];
  int firstDateCalls = 0;
  bool failFirstDate = false;

  /// Set to answer a call by hand, or to throw; null uses [answer].
  Future<DigestPage> Function(DateTime? before)? handler;

  DigestPage answer(DateTime? before, {int limit = 10}) {
    final rows = dates
        .where((d) => before == null || d.isBefore(before))
        .take(limit)
        .toList();
    return DigestPage(
      digests: [
        for (final d in rows)
          if (!bad.contains(d)) digest(d),
      ],
      hasMore: rows.length == limit,
      nextBefore: rows.lastOrNull,
    );
  }

  @override
  Future<DigestPage> fetchDigests({int limit = 10, DateTime? before}) async {
    expect(limit, 10);
    calls.add(before);
    return handler?.call(before) ?? answer(before);
  }

  @override
  Future<DateTime?> fetchFirstDigestDate() async {
    firstDateCalls++;
    if (failFirstDate) throw RepoException('first', 'offline');
    return dates.lastOrNull;
  }
}

/// [n] days back from [from].
List<DateTime> days(DateTime from, int n) => [
  for (var i = 0; i < n; i++) DateTime(from.year, from.month, from.day - i),
];

final _pill = find.byKey(const ValueKey('daily-shift-month-pill'));
final _retryMore = find.byKey(const ValueKey('daily-shift-retry-more'));
final _headings = find.byKey(const ValueKey('daily-shift-month-heading'));
Finder _item(String label) => find.byKey(ValueKey('daily-shift-month-$label'));

/// Entries and month headings, top to bottom.
List<String> shown(WidgetTester tester) => [
  for (final e
      in find
          .byWidgetPredicate(
            (w) =>
                w is BriefingEntry ||
                w.key == const ValueKey('daily-shift-month-heading'),
          )
          .evaluate())
    switch (e.widget) {
      BriefingEntry(:final digest) => digest.id,
      Text(:final data) => data!,
      _ => '?',
    },
];

void main() {
  setUpAll(loadAppFonts);

  /// So tall that every entry is built, unless [height] is given.
  Future<void> pump(
    WidgetTester tester,
    FakeDigests repo, {
    double width = 384,
    double height = 20000,
    double textScale = 1.0,
    ThemeData? theme,
    bool settle = true,
  }) async {
    setSurface(tester, width, heightDp: height);
    await tester.pumpWidget(
      host(
        DailyShiftScreen(repository: repo),
        textScale: textScale,
        theme: theme,
      ),
    );
    settle ? await tester.pumpAndSettle() : await tester.pump();
  }

  Future<void> choose(
    WidgetTester tester,
    String label, {
    bool settle = true,
  }) async {
    await tester.tap(_pill);
    await tester.pumpAndSettle();
    await tester.tap(_item(label));
    settle ? await tester.pumpAndSettle() : await tester.pump();
  }

  group('paging', () {
    testWidgets('three pages by scrolling: no repeat, no gap', (tester) async {
      final dates = days(DateTime(2026, 12, 24), 25);
      final repo = FakeDigests(dates);
      await pump(tester, repo, height: 820);
      expect(repo.calls, [null], reason: 'page 2 waits for the scroll');

      final seen = <String>[];
      void note() {
        for (final id in shown(tester).where((s) => s.startsWith('2026'))) {
          if (!seen.contains(id)) seen.add(id);
        }
      }

      note();
      final position = theVerticalScrollable(
        tester,
        find.byType(DailyShiftScreen),
      ).position;
      for (var i = 0; i < 100; i++) {
        final atEnd = position.pixels >= position.maxScrollExtent;
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
        await tester.pumpAndSettle();
        note();
        if (atEnd) break;
      }
      expect(repo.calls, [null, dates[9], dates[19]]);
      expect(seen, [for (final d in dates) digest(d).id]);
    });

    testWidgets('a page of only bad rows does not end the paging', (
      tester,
    ) async {
      final dates = days(DateTime(2026, 12, 24), 25);
      final repo = FakeDigests(dates)..bad = dates.sublist(10, 20).toSet();
      await pump(tester, repo);
      expect(repo.calls, [null, dates[9], dates[19]]);
      expect(find.byType(BriefingEntry), findsNWidgets(15));

      // Also when it is page one.
      final first = FakeDigests(dates)..bad = dates.sublist(0, 10).toSet();
      await tester.pumpWidget(const SizedBox());
      await pump(tester, first);
      expect(find.byType(BriefingEntry), findsNWidgets(15));
    });

    testWidgets('a failed page 2 keeps the rows; only Retry tries again', (
      tester,
    ) async {
      final dates = days(DateTime(2026, 12, 24), 15);
      final repo = FakeDigests(dates);
      repo.handler = (before) async => before == null
          ? repo.answer(null)
          : throw RepoException('fetchDigests', 'offline');
      await pump(tester, repo, height: 820);
      for (var i = 0; i < 40 && _retryMore.evaluate().isEmpty; i++) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
        await tester.pumpAndSettle();
      }
      expect(_retryMore, findsOneWidget);
      expect(repo.calls, [null, dates[9]]);
      expect(shown(tester), contains(digest(dates[9]).id));

      await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
      await tester.pumpAndSettle();
      expect(repo.calls, hasLength(2), reason: 'scrolling does not retry');

      repo.handler = null;
      await tester.tap(_retryMore);
      await tester.pumpAndSettle();
      expect(repo.calls, [null, dates[9], dates[9]]);
      expect(_retryMore, findsNothing);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(shown(tester), contains(digest(dates[10]).id));
    });
  });

  group('month headings', () {
    testWidgets('one per month, also where a page ends inside a month', (
      tester,
    ) async {
      // Page one ends on 25 Nov; November goes on in page two.
      final dates = [
        ...days(DateTime(2026, 12, 4), 4),
        ...days(DateTime(2026, 11, 30), 12),
        DateTime(2026, 9, 2),
      ];
      await pump(tester, FakeDigests(dates));
      expect(shown(tester), [
        'DECEMBER 2026',
        for (final d in dates.take(4)) digest(d).id,
        'NOVEMBER 2026',
        for (final d in dates.sublist(4, 16)) digest(d).id,
        'SEPTEMBER 2026',
        digest(dates.last).id,
      ]);
    });

    testWidgets('are headers in the sectionLabel style', (tester) async {
      final handle = tester.ensureSemantics();
      await pump(tester, FakeDigests([DateTime(2026, 12, 24)]));
      expect(
        tester.getSemantics(find.bySemanticsLabel('December 2026')),
        matchesSemantics(label: 'December 2026', isHeader: true),
      );
      final style = tester.widget<Text>(_headings).style!;
      expect(style.fontSize, AppTextStyles.sectionLabel.fontSize);
      expect(style.letterSpacing, AppTextStyles.sectionLabel.letterSpacing);
      handle.dispose();
    });
  });

  group('month menu', () {
    final dates = [
      DateTime(2027, 1, 2),
      ...days(DateTime(2026, 12, 30), 12),
      // Nothing in November.
      DateTime(2026, 10, 7),
      DateTime(2026, 10, 1),
    ];

    testWidgets('LATEST, then every month from the newest to the first', (
      tester,
    ) async {
      await pump(tester, FakeDigests(dates));
      expect(tester.widget<FilterPill>(_pill).label, 'LATEST');
      await tester.tap(_pill);
      await tester.pumpAndSettle();
      final labels = [
        for (final e in find.byType(MenuItemButton).evaluate())
          ((e.widget as MenuItemButton).child! as Text).data,
      ];
      expect(labels, [
        'LATEST',
        'JANUARY 2027',
        'DECEMBER 2026',
        'NOVEMBER 2026',
        'OCTOBER 2026',
      ]);
    });

    testWidgets('a month starts at its last briefing and goes on into older '
        'ones; LATEST goes back', (tester) async {
      final repo = FakeDigests(dates);
      await pump(tester, repo);
      repo.calls.clear();
      await choose(tester, 'DECEMBER 2026');
      expect(repo.calls, [DateTime(2027, 1, 1), DateTime(2026, 12, 21)]);
      expect(tester.widget<FilterPill>(_pill).label, 'DECEMBER 2026');
      expect(shown(tester), [
        'DECEMBER 2026',
        for (final d in dates.sublist(1, 13)) digest(d).id,
        'OCTOBER 2026',
        '2026-10-7',
        '2026-10-1',
      ]);

      // The menu still starts at the newest month.
      await choose(tester, 'LATEST');
      expect(shown(tester).take(2), ['JANUARY 2027', '2027-1-2']);
      expect(tester.widget<FilterPill>(_pill).label, 'LATEST');
    });

    testWidgets('a late answer after a month change is dropped', (
      tester,
    ) async {
      final repo = FakeDigests(dates);
      await pump(tester, repo);
      final late = Completer<DigestPage>();
      repo.handler = (before) => before == DateTime(2027, 1, 1)
          ? late.future
          : Future.value(repo.answer(before));
      await choose(tester, 'DECEMBER 2026', settle: false);
      // A menu item acts after the frame that closes the menu.
      await tester.pump();
      expect(find.byType(BriefingEntry), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(_pill);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(_item('OCTOBER 2026'));
      await tester.pumpAndSettle();
      const october = ['OCTOBER 2026', '2026-10-7', '2026-10-1'];
      expect(shown(tester), october);

      late.complete(repo.answer(DateTime(2027, 1, 1)));
      await tester.pumpAndSettle();
      expect(shown(tester), october);
    });

    testWidgets('a late next page after a month change is dropped', (
      tester,
    ) async {
      final repo = FakeDigests(dates);
      final late = Completer<DigestPage>();
      repo.handler = (before) => before == dates[9]
          ? late.future
          : Future.value(repo.answer(before));
      await pump(tester, repo, settle: false);
      await tester.pump(const Duration(seconds: 1));
      expect(repo.calls, [null, dates[9]]);
      await tester.tap(_pill);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(_item('OCTOBER 2026'));
      await tester.pumpAndSettle();
      late.complete(repo.answer(dates[9]));
      await tester.pumpAndSettle();
      expect(shown(tester), ['OCTOBER 2026', '2026-10-7', '2026-10-1']);
    });

    testWidgets('a failed month shows the error, not the old rows', (
      tester,
    ) async {
      final repo = FakeDigests(dates);
      await pump(tester, repo);
      repo.handler = (_) async => throw RepoException('x', 'offline');
      await choose(tester, 'OCTOBER 2026');
      expect(find.byType(BriefingEntry), findsNothing);
      expect(find.text("Couldn't load briefings"), findsOneWidget);
      repo.handler = null;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(shown(tester), ['OCTOBER 2026', '2026-10-7', '2026-10-1']);
    });

    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('without the first date: no pill, and nothing moves, at '
          '$scale', (tester) async {
        final divider = find.byKey(const ValueKey('daily-shift-band-divider'));
        final repo = FakeDigests(dates)..failFirstDate = true;
        await pump(tester, repo, textScale: scale);
        expect(_pill, findsNothing);
        final y = tester.getRect(divider);
        final row = tester.getRect(_headings.first);
        final band = tester.getRect(
          find.byKey(const ValueKey('daily-shift-band')),
        );
        expect(
          y.top - band.top,
          closeTo(
            16 + FilterPill.heightOf(tester.element(find.byType(Column).first)),
            0.01,
          ),
        );

        // A reload tries again.
        repo.failFirstDate = false;
        await tester.pumpWidget(
          host(
            DailyShiftScreen(repository: repo, refreshToken: 1),
            textScale: scale,
          ),
        );
        await tester.pumpAndSettle();
        expect(repo.firstDateCalls, 2);
        expect(_pill, findsOneWidget);
        expect(tester.getRect(divider), y);
        expect(tester.getRect(_headings.first), row);
        expect(
          tester.getSize(_pill).height,
          closeTo(FilterPill.heightOf(tester.element(_pill)), 0.01),
        );
      });
    }
  });

  group('states', () {
    testWidgets('loading, then the entries', (tester) async {
      final repo = FakeDigests([DateTime(2026, 12, 24)]);
      final c = Completer<DigestPage>();
      repo.handler = (_) => c.future;
      await pump(tester, repo, height: 820, settle: false);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      c.complete(repo.answer(null));
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(BriefingEntry), findsOneWidget);
    });

    testWidgets('error with Retry', (tester) async {
      final repo = FakeDigests([DateTime(2026, 12, 24)]);
      repo.handler = (_) async => throw RepoException('x', 'offline');
      await pump(tester, repo, height: 820);
      expect(find.text("Couldn't load briefings"), findsOneWidget);
      repo.handler = null;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.byType(BriefingEntry), findsOneWidget);
    });

    testWidgets('empty', (tester) async {
      await pump(tester, FakeDigests([]), height: 820);
      expect(find.text('No briefings yet'), findsOneWidget);
      expect(_pill, findsNothing);
    });
  });

  group('as a section', () {
    testWidgets('no AppBar in a desktop section, one outside it', (
      tester,
    ) async {
      final repo = FakeDigests([DateTime(2026, 12, 24)]);
      await pump(tester, repo, height: 820);
      expect(find.widgetWithText(AppBar, 'THE DAILY SHIFT'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back), findsOneWidget);

      await tester.pumpWidget(
        host(
          DesktopSectionScope(
            section: DesktopSection.releases,
            child: DailyShiftScreen(repository: repo),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsNothing);
      expect(find.byType(BriefingEntry), findsOneWidget);
    });

    testWidgets('a revisit reloads after 11 minutes, not after 5; refresh '
        'always does, with the month kept', (tester) async {
      var clock = DateTime.utc(2026, 12, 24, 12);
      final repo = FakeDigests(days(DateTime(2026, 12, 3), 6));
      Widget at({bool active = true, int token = 0}) => host(
        DailyShiftScreen(
          repository: repo,
          isActive: active,
          refreshToken: token,
          now: () => clock,
        ),
      );
      setSurface(tester, 384, heightDp: 20000);
      await tester.pumpWidget(at());
      await tester.pumpAndSettle();
      await choose(tester, 'NOVEMBER 2026');
      expect(repo.calls, [null, DateTime(2026, 12)]);

      for (final (minutes, count) in [(5, 2), (11, 3)]) {
        await tester.pumpWidget(at(active: false));
        clock = clock.add(Duration(minutes: minutes));
        await tester.pumpWidget(at());
        await tester.pumpAndSettle();
        expect(repo.calls, hasLength(count), reason: '$minutes min');
      }
      await tester.pumpWidget(at(token: 1));
      await tester.pumpAndSettle();
      expect(repo.calls, hasLength(4));
      expect(repo.calls.last, DateTime(2026, 12));
    });
  });

  group('layout', () {
    // 760 is a tablet window (narrow layout); 1280 with 760 of own width is
    // the desktop shell's centre column (wide up to text scale 1.3).
    for (final (name, window, own) in [
      ('384dp', 384.0, 384.0),
      ('760dp window', 760.0, 760.0),
      ('760dp column', 1280.0, 760.0),
      ('720dp column', 1240.0, 720.0),
    ]) {
      for (final (themeName, theme) in [
        ('dark', appTheme()),
        ('light', lightTheme()),
      ]) {
        for (final scale in [1.0, 1.3, 2.0]) {
          testWidgets('$name, $themeName, text scale $scale', (tester) async {
            // Wednesday 30 September is the widest date.
            final repo = FakeDigests(days(DateTime(2026, 9, 30), 12));
            setSurface(tester, window, heightDp: 3000);
            await tester.pumpWidget(
              host(
                Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: own,
                    child: DailyShiftScreen(repository: repo),
                  ),
                ),
                theme: theme,
                textScale: scale,
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            final wide = window >= 900 && scale <= 1.3;
            expect(
              tester.widget<BriefingEntry>(find.byType(BriefingEntry).first).wide,
              wide,
            );
            final root = find.byType(DailyShiftScreen);
            expectNoMutedText(tester, root, where: name);
            final context = tester.element(root);
            for (final t in paintedTexts(tester, root)) {
              for (final (text, st) in t.spans) {
                if (text != 'Top Stories' && text != 'Releases') continue;
                expect(
                  contrast(st.color!, bgOf(context)),
                  greaterThanOrEqualTo(4.5),
                );
              }
            }
            await tester.tap(_pill);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expectNoMutedText(tester, find.byType(MenuItemButton).last);
            await tester.tap(_pill);
            await tester.pumpAndSettle();

            // To the end, so every entry has been laid out.
            final position = theVerticalScrollable(tester, root).position;
            position.jumpTo(position.maxScrollExtent);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          });
        }
      }
    }
  });
}
