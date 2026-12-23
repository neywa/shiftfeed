// The releases screen: loading by project, paging, empty / error states,
// the desktop table and the mobile two-line rows.
//
// The repository is a fake ArticleRepository (only fetchReleases is
// overridden, so no Supabase client is ever touched), in the style of
// FakeCveRepository in cve_test_support.dart.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/models/release_project.dart';
import 'package:shiftfeed/repositories/article_repository.dart';
import 'package:shiftfeed/screens/releases_screen.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart' show kWideTableMinWidth;
import 'package:shiftfeed/widgets/filter_pill.dart';

import 'cve_test_support.dart';

typedef ReleasesCall = ({int limit, int offset, String? projectTag});

class FakeReleasesRepository extends ArticleRepository {
  FakeReleasesRepository(this.handler);

  /// Answers each call. Return a Completer's future to hold a response.
  Future<List<Article>> Function(ReleasesCall call) handler;

  final List<ReleasesCall> calls = [];

  @override
  Future<List<Article>> fetchReleases({
    int limit = 30,
    int offset = 0,
    String? projectTag,
    bool excludeOcp = false,
  }) {
    // Only the desktop sidebar excludes OpenShift; the screen never does.
    if (excludeOcp) throw StateError('ReleasesScreen passed excludeOcp');
    final call = (limit: limit, offset: offset, projectTag: projectTag);
    calls.add(call);
    return handler(call);
  }
}

Article release(
  String title, {
  List<String> tags = const ['release', 'istio'],
  String source = 'GitHub Releases',
  DateTime? published,
}) => Article(
  id: title,
  title: title,
  url: 'https://example.com/$title',
  source: source,
  tags: tags,
  publishedAt: published ?? DateTime.utc(2026, 5, 30, 12),
  createdAt: DateTime.utc(2026, 12, 1),
);

List<Article> page(String prefix, int n) => [
  for (var i = 0; i < n; i++) release('$prefix $i'),
];

Widget screen(
  FakeReleasesRepository repo, {
  ReleaseArticleOpener? onOpen,
  double textScale = 1.0,
}) => host(
  ReleasesScreen(repository: repo, onOpenArticle: onOpen),
  textScale: textScale,
);

Finder pill(String? tag) =>
    find.byKey(ValueKey('releases-project-${tag ?? 'all'}'));

final Finder toggle = find.byKey(const ValueKey('releases-filters-toggle'));

/// Desktop hides the PROJECT row behind the FILTERS toggle: open it, if
/// there is one (the narrow layout keeps the row inline). [settle] false
/// for a test holding a response open, where pumpAndSettle would wait on
/// the spinner.
Future<void> expandFilters(WidgetTester tester, {bool settle = true}) async {
  if (toggle.evaluate().isEmpty) return;
  await tester.tap(toggle);
  settle ? await tester.pumpAndSettle() : await tester.pump();
}

Finder inRow(int i, String key) => find.descendant(
  of: find.byType(ReleaseRow).at(i),
  matching: find.byKey(ValueKey(key)),
);

void main() {
  setUpAll(loadAppFonts);

  group('loading', () {
    testWidgets('default is ALL; a project reloads page one with its tag', (
      tester,
    ) async {
      setSurface(tester, 1280);
      final repo = FakeReleasesRepository((_) async => page('r', 3));
      await tester.pumpWidget(screen(repo));
      await tester.pumpAndSettle();
      expect(repo.calls.single, (limit: 30, offset: 0, projectTag: null));
      expect(find.byType(ReleaseRow), findsNWidgets(3));

      await expandFilters(tester);
      await tester.tap(pill('istio'));
      await tester.pumpAndSettle();
      expect(repo.calls.last, (limit: 30, offset: 0, projectTag: 'istio'));

      // Re-tapping the selected project does not reload.
      final before = repo.calls.length;
      await tester.tap(pill('istio'));
      await tester.pumpAndSettle();
      expect(repo.calls.length, before);
    });

    testWidgets('a slow first response arriving after the second is dropped', (
      tester,
    ) async {
      setSurface(tester, 1280);
      final slowAll = Completer<List<Article>>();
      final fastIstio = Completer<List<Article>>();
      final repo = FakeReleasesRepository(
        (call) => call.projectTag == null ? slowAll.future : fastIstio.future,
      );
      await tester.pumpWidget(screen(repo));
      await tester.pump();
      await expandFilters(tester, settle: false);
      await tester.tap(pill('istio'));
      await tester.pump();
      expect(repo.calls.map((c) => c.projectTag), [null, 'istio']);

      fastIstio.complete([release('istio-only')]);
      await tester.pumpAndSettle();
      slowAll.complete([release('stale-all-1'), release('stale-all-2')]);
      await tester.pumpAndSettle();

      expect(find.byType(ReleaseRow), findsOneWidget);
      expect(
        tester.widget<Text>(inRow(0, 'release-row-title')).data,
        'istio-only',
      );
    });
  });

  group('OpenShift promotions', () {
    final ocp = release(
      'OpenShift 4.20.49 is now stable',
      tags: ['release', 'openshift', 'ocp-4.20', 'stable-channel', 'update'],
      source: 'OCP Versions',
    );

    for (final width in [1280.0, 384.0]) {
      testWidgets('an OCP Versions row is listed under ALL as OPENSHIFT '
          '(${width.toInt()}dp)', (tester) async {
        setSurface(tester, width);
        final repo = FakeReleasesRepository(
          (_) async => [ocp, release('Istio 1.30.0 released')],
        );
        await tester.pumpWidget(screen(repo));
        await tester.pumpAndSettle();
        expect(repo.calls.single.projectTag, isNull);
        expect(
          tester.widget<ReleaseRow>(find.byType(ReleaseRow).first).wide,
          width == 1280,
        );
        expect(
          tester.widget<Text>(inRow(0, 'release-row-project')).data,
          'OPENSHIFT',
        );
        expect(
          tester.widget<Text>(inRow(0, 'release-row-title')).data,
          'OpenShift 4.20.49 is now stable',
        );
      });
    }

    testWidgets('the OPENSHIFT pill follows ALL and sends stable-channel', (
      tester,
    ) async {
      setSurface(tester, 1280);
      final repo = FakeReleasesRepository((_) async => [ocp]);
      await tester.pumpWidget(screen(repo));
      await tester.pumpAndSettle();
      await expandFilters(tester);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('releases-project-stable-channel')),
          matching: find.text('OPENSHIFT'),
        ),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(pill('stable-channel')).dx,
        greaterThan(tester.getTopLeft(pill(null)).dx),
      );
      await tester.tap(pill('stable-channel'));
      await tester.pumpAndSettle();
      expect(repo.calls.last, (
        limit: 30,
        offset: 0,
        projectTag: 'stable-channel',
      ));
    });
  });

  group('reload on revisit', () {
    late DateTime clock;
    setUp(() => clock = DateTime.utc(2026, 12, 14, 12));

    Widget at(FakeReleasesRepository repo, {bool active = true}) => host(
      ReleasesScreen(repository: repo, isActive: active, now: () => clock),
    );

    Future<void> revisit(
      WidgetTester tester,
      FakeReleasesRepository repo,
      Duration away,
    ) async {
      await tester.pumpWidget(at(repo, active: false));
      await tester.pumpAndSettle();
      clock = clock.add(away);
      await tester.pumpWidget(at(repo));
      await tester.pumpAndSettle();
    }

    testWidgets('11 min reloads page one with the project kept', (
      tester,
    ) async {
      setSurface(tester, 1280);
      final repo = FakeReleasesRepository((_) async => page('r', 30));
      await tester.pumpWidget(at(repo));
      await tester.pumpAndSettle();
      await expandFilters(tester);
      await tester.tap(pill('istio'));
      await tester.pumpAndSettle();
      double offset() => tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!
          .offset;
      await tester.drag(find.byType(ReleaseRow).at(3), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(offset(), greaterThan(0));
      final before = repo.calls.length;

      await revisit(tester, repo, const Duration(minutes: 11));
      expect(tester.takeException(), isNull);
      expect(repo.calls, hasLength(before + 1));
      expect(repo.calls.last, (limit: 30, offset: 0, projectTag: 'istio'));
      expect(offset(), 0);
    });

    testWidgets('5 min does not reload', (tester) async {
      setSurface(tester, 1280);
      final repo = FakeReleasesRepository((_) async => page('r', 3));
      await tester.pumpWidget(at(repo));
      await tester.pumpAndSettle();
      await revisit(tester, repo, const Duration(minutes: 5));
      expect(repo.calls, hasLength(1));
    });

    testWidgets('an empty or failed load is retried at once', (tester) async {
      setSurface(tester, 1280);
      final repo = FakeReleasesRepository((_) async => []);
      await tester.pumpWidget(at(repo));
      await tester.pumpAndSettle();

      repo.handler = (_) async => throw Exception('offline');
      await revisit(tester, repo, Duration.zero);
      expect(repo.calls, hasLength(2));
      expect(find.text("Couldn't load releases"), findsOneWidget);

      repo.handler = (_) async => page('r', 3);
      await revisit(tester, repo, Duration.zero);
      expect(repo.calls, hasLength(3));
      expect(find.byType(ReleaseRow), findsNWidgets(3));
    });
  });

  group('paging', () {
    for (final width in [1280.0, 384.0]) {
      testWidgets('the bottom requests offset 30; a short page stops it '
          '(${width.toInt()}dp)', (tester) async {
        setSurface(tester, width);
        final repo = FakeReleasesRepository(
          (call) async =>
              call.offset == 0 ? page('first', 30) : page('second', 5),
        );
        await tester.pumpWidget(screen(repo));
        await tester.pumpAndSettle();
        expect(repo.calls, hasLength(1));

        final list = find.byType(CustomScrollView);
        for (var i = 0; i < 6 && repo.calls.length < 2; i++) {
          await tester.drag(list, const Offset(0, -3000));
          await tester.pumpAndSettle();
        }
        expect(repo.calls, hasLength(2));
        expect(repo.calls.last, (limit: 30, offset: 30, projectTag: null));

        for (var i = 0; i < 4; i++) {
          await tester.drag(list, const Offset(0, -3000));
          await tester.pumpAndSettle();
        }
        expect(repo.calls, hasLength(2), reason: 'a short page ends paging');
        expect(find.byType(ReleaseRow), findsWidgets);
      });
    }
  });

  group('desktop: one scroll view', () {
    for (final scale in [1.0, 1.3]) {
      testWidgets('controls and header scroll with the rows at $scale', (
        tester,
      ) async {
        setSurface(tester, 1280);
        final repo = FakeReleasesRepository((_) async => page('r', 30));
        await tester.pumpWidget(
          host(ReleasesScreen(repository: repo), textScale: scale),
        );
        await tester.pumpAndSettle();
        await expandFilters(tester);
        final position = theVerticalScrollable(
          tester,
          find.byType(ReleasesScreen),
        ).position;
        final moving = [
          find.byKey(const ValueKey('releases-filters-toggle')),
          find.byKey(const ValueKey('releases-row-label')),
          find.byKey(const ValueKey('releases-header')),
          find.byKey(const ValueKey('releases-header-title')),
          find.byType(ReleaseRow).first,
        ];
        final before = [for (final f in moving) tester.getRect(f).top];
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -60));
        await tester.pumpAndSettle();
        expect(position.pixels, greaterThan(0));
        for (final (i, f) in moving.indexed) {
          expect(
            tester.getRect(f).top,
            moreOrLessEquals(before[i] - position.pixels),
            reason: '$f',
          );
        }
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
        await tester.pumpAndSettle();
        for (final f in moving.take(4)) {
          expect(f.hitTestable(), findsNothing);
        }
      });
    }

    testWidgets('kept through every state; the pills work in each', (
      tester,
    ) async {
      setSurface(tester, 1280);
      var next = Completer<List<Article>>();
      final repo = FakeReleasesRepository((_) => next.future);
      await tester.pumpWidget(screen(repo));
      await tester.pump();
      final position = theVerticalScrollable(
        tester,
        find.byType(ReleasesScreen),
      ).position;
      void check(String state) {
        expect(
          theVerticalScrollable(tester, find.byType(ReleasesScreen)).position,
          same(position),
          reason: state,
        );
        expect(position.pixels, 0, reason: state);
      }

      await tester.tap(find.byKey(const ValueKey('releases-filters-toggle')));
      await tester.pump();
      // From loading.
      await tester.tap(pill('istio'));
      await tester.pump();
      expect(repo.calls, hasLength(2));
      check('loading');
      next.complete(page('r', 30));
      await tester.pumpAndSettle();
      expect(find.byType(ReleaseRow), findsWidgets);
      check('rows');
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -40));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));

      next = Completer()..complete([]);
      await tester.tap(pill('layered-release'));
      await tester.pumpAndSettle();
      expect(find.text('No OPERATORS releases yet'), findsOneWidget);
      check('empty');

      next = Completer();
      await tester.tap(pill('istio'));
      await tester.pump();
      next.completeError(Exception('offline'));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't load releases"), findsOneWidget);
      check('error');

      next = Completer()..complete(page('ok', 2));
      await tester.tap(pill(null));
      await tester.pumpAndSettle();
      expect(find.byType(ReleaseRow), findsNWidgets(2));
      check('rows again');
    });
  });

  group('empty and error keep the controls', () {
    for (final width in [1280.0, 384.0]) {
      testWidgets('empty (${width.toInt()}dp)', (tester) async {
        setSurface(tester, width);
        final repo = FakeReleasesRepository((_) async => const []);
        await tester.pumpWidget(screen(repo));
        await tester.pumpAndSettle();
        expect(find.text('No releases yet'), findsOneWidget);
        await expandFilters(tester);
        expect(
          find.byKey(const ValueKey('releases-row-label')),
          findsOneWidget,
        );
        expect(pill(null), findsOneWidget);
        expect(find.byKey(const ValueKey('releases-header')), findsNothing);

        await tester.tap(pill('layered-release'));
        await tester.pumpAndSettle();
        expect(find.text('No OPERATORS releases yet'), findsOneWidget);
        expect(pill('layered-release'), findsOneWidget);
      });

      testWidgets('error, then Retry (${width.toInt()}dp)', (tester) async {
        setSurface(tester, width);
        var fail = true;
        final repo = FakeReleasesRepository((_) async {
          if (fail) throw RepoException('fetchReleases', 'offline');
          return page('ok', 2);
        });
        await tester.pumpWidget(screen(repo));
        await tester.pumpAndSettle();
        expect(find.text("Couldn't load releases"), findsOneWidget);
        await expandFilters(tester);
        expect(
          find.byKey(const ValueKey('releases-row-label')),
          findsOneWidget,
        );
        expect(pill('istio'), findsOneWidget);

        fail = false;
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(repo.calls, hasLength(2));
        expect(find.byType(ReleaseRow), findsNWidgets(2));
      });
    }
  });

  group('desktop FILTERS toggle', () {
    testWidgets('collapsed by default; expand, pick, collapse', (tester) async {
      setSurface(tester, 1280);
      final repo = FakeReleasesRepository((_) async => page('r', 3));
      await tester.pumpWidget(screen(repo));
      await tester.pumpAndSettle();
      FilterPill t() => tester.widget<FilterPill>(toggle);

      // Collapsed: only the toggle, no pill and no PROJECT label built.
      expect(toggle, findsOneWidget);
      expect(t().label, 'FILTERS');
      expect(t().selected, isFalse);
      expect(
        find.byKey(const ValueKey('releases-project-pills')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('releases-row-label')), findsNothing);
      for (final p in kReleaseProjects) {
        expect(pill(p.tag), findsNothing);
      }
      expect(
        tester.getSize(toggle).height,
        closeTo(FilterPill.heightOf(tester.element(toggle)), 0.01),
      );

      // Expanded: the PROJECT row, 2 × 8dp below the toggle.
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(pill(null), findsOneWidget);
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('releases-project-pills')))
            .dy,
        closeTo(tester.getBottomLeft(toggle).dy + 16, 0.5),
      );

      // Picking a project loads it and counts it.
      await tester.tap(pill('istio'));
      await tester.pumpAndSettle();
      expect(repo.calls.last, (limit: 30, offset: 0, projectTag: 'istio'));
      expect(t().label, 'FILTERS · 1');
      expect(t().selected, isTrue);

      // Collapsing keeps the selection.
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(pill('istio'), findsNothing);
      expect(t().label, 'FILTERS · 1');
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterPill>(pill('istio')).selected, isTrue);
      expect(tester.widget<FilterPill>(pill(null)).selected, isFalse);

      // Back to ALL: no count.
      await tester.tap(pill(null));
      await tester.pumpAndSettle();
      expect(t().label, 'FILTERS');
      expect(repo.calls.last.projectTag, isNull);
    });

    testWidgets('expanded at 760, the project pills wrap to two lines', (
      tester,
    ) async {
      setSurface(tester, 1280);
      final repo = FakeReleasesRepository((_) async => page('r', 3));
      await tester.pumpWidget(
        host(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 760,
              child: ReleasesScreen(repository: repo),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expandFilters(tester);
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(pill('layered-release')).top,
        greaterThan(tester.getRect(pill(null)).top),
      );
    });
  });

  // Varied labels: the column edges must not move between them.
  final varied = [
    release('Istio 1.30.0 released', tags: ['release', 'istio']),
    release(
      'operator-sdk v1.42.0 released',
      tags: ['release', 'operators', 'sdk'],
      published: DateTime.utc(2026, 9, 3),
    ),
    release(
      'Red Hat OpenShift GitOps 1.21 is now generally available, with a '
      'title long enough to need ellipsising at any desktop width at all, '
      'because it keeps going well past the edge of a 1280dp window',
      tags: ['layered-release', 'openshift', 'layered-product'],
      source: 'Red Hat Operator Life Cycles',
    ),
    release('ARGO-CD v3.4.0 released', tags: ['release', 'argocd']),
    // No project tag: the row falls back to the source.
    release('Something else released', tags: ['release']),
    release(
      'OpenShift 4.21 stable channel now available — latest: 4.21.0',
      tags: ['release', 'openshift', 'ocp-4.21', 'stable-channel'],
      source: 'OCP Versions',
    ),
  ];

  // Up to text scale 2.0 in the shell's centre column: the table to 1.3,
  // two-line rows above, and never an overflow.
  for (final width in [760.0, kWideTableMinWidth]) {
    for (final scale in [1.0, 1.3, 1.5, 1.75, 2.0]) {
      testWidgets('no overflow in a ${width.toInt()}dp column, text scale '
          '$scale', (tester) async {
        setSurface(tester, 1280, heightDp: 2400);
        final repo = FakeReleasesRepository((_) async => varied);
        await tester.pumpWidget(
          host(
            Center(
              child: SizedBox(
                width: width,
                child: ReleasesScreen(repository: repo),
              ),
            ),
            textScale: scale,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final wide = scale <= 1.3;
        final rows = tester.widgetList<ReleaseRow>(find.byType(ReleaseRow));
        expect(rows, hasLength(varied.length));
        expect(rows.every((r) => r.wide == wide), isTrue);
        expect(
          find.byType(ReleasesTableHeader),
          wide ? findsOneWidget : findsNothing,
        );
      });
    }
  }

  // The shell's centre column: 760dp in a 1280 window, 720dp the narrowest
  // the table is used at.
  for (final width in [760.0, kWideTableMinWidth]) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('table in a ${width.toInt()}dp column, text scale $scale', (
        tester,
      ) async {
        setSurface(tester, 1280);
        final repo = FakeReleasesRepository((_) async => varied);
        await tester.pumpWidget(
          host(
            Center(
              child: SizedBox(
                width: width,
                child: ReleasesScreen(repository: repo),
              ),
            ),
            textScale: scale,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(ReleasesTableHeader), findsOneWidget);
        final title = tester.getSize(inRow(0, 'release-row-title')).width;
        expect(title, greaterThanOrEqualTo(120));
        // ignore: avoid_print
        print(
          'releases title slot @ ${width.toInt()}, text scale $scale: '
          '${title.toStringAsFixed(1)}',
        );
      });
    }
  }

  for (final scale in [1.0, 1.3]) {
    testWidgets('desktop table at 1280dp, text scale $scale', (tester) async {
      setSurface(tester, 1280);
      final repo = FakeReleasesRepository((_) async => varied);
      await tester.pumpWidget(screen(repo, textScale: scale));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ReleaseRow), findsNWidgets(varied.length));

      final rects = <String, List<Rect>>{};
      for (final k in [
        'release-row-col-project',
        'release-row-title',
        'release-row-col-date',
        'release-row-date',
      ]) {
        rects[k] = [
          for (var i = 0; i < varied.length; i++) tester.getRect(inRow(i, k)),
        ];
      }
      double same(List<double> xs, String what) {
        for (final x in xs) {
          expect(x, closeTo(xs.first, 0.5), reason: '$what: $xs');
        }
        return xs.first;
      }

      final projectLeft = same([
        for (final r in rects['release-row-col-project']!) r.left,
      ], 'project left');
      final projectWidth = same([
        for (final r in rects['release-row-col-project']!) r.width,
      ], 'project width');
      final titleLeft = same([
        for (final r in rects['release-row-title']!) r.left,
      ], 'title left');
      final dateRight = same([
        for (final r in rects['release-row-col-date']!) r.right,
      ], 'date right');
      final dateWidth = same([
        for (final r in rects['release-row-col-date']!) r.width,
      ], 'date width');
      // One line: every title is the height of the shortest one's line, and
      // the date sits on that line.
      same([
        for (final r in rects['release-row-title']!) r.height,
      ], 'title height');
      for (var i = 0; i < varied.length; i++) {
        expect(
          rects['release-row-date']![i].center.dy,
          closeTo(rects['release-row-title']![i].center.dy, 0.5),
        );
        expect(
          rects['release-row-date']![i].right,
          closeTo(dateRight, 0.5),
          reason: 'the date is end-aligned in its column',
        );
      }
      // The long title ellipsises rather than pushing the date.
      expect(
        tester
            .renderObject<RenderParagraph>(inRow(2, 'release-row-title'))
            .didExceedMaxLines,
        isTrue,
      );

      // The header words sit over their columns.
      Rect h(String k) => tester.getRect(find.byKey(ValueKey(k)));
      expect(h('releases-header-col-project').left, closeTo(projectLeft, 0.5));
      expect(
        h('releases-header-col-project').width,
        closeTo(projectWidth, 0.5),
      );
      expect(h('releases-header-project').left, closeTo(projectLeft, 0.5));
      expect(h('releases-header-title').left, closeTo(titleLeft, 0.5));
      expect(h('releases-header-col-date').right, closeTo(dateRight, 0.5));
      expect(h('releases-header-date').right, closeTo(dateRight, 0.5));

      // ignore: avoid_print
      print(
        'scale $scale: project ${projectWidth.toStringAsFixed(1)}, '
        'title ${rects['release-row-title']!.first.width.toStringAsFixed(1)}, '
        'date ${dateWidth.toStringAsFixed(1)}',
      );
    });

    testWidgets('mobile rows at 384dp, text scale $scale', (tester) async {
      setSurface(tester, 384);
      final repo = FakeReleasesRepository((_) async => varied);
      await tester.pumpWidget(screen(repo, textScale: scale));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('releases-header')), findsNothing);

      for (var i = 0; i < 3; i++) {
        final date = inRow(i, 'release-row-date');
        final paragraph = tester.renderObject<RenderParagraph>(date);
        expect(
          tester.getSize(date).width,
          closeTo(paragraph.getMaxIntrinsicWidth(double.infinity), 0.5),
          reason: 'row $i date at full width',
        );
        final project = tester.getRect(inRow(i, 'release-row-project'));
        expect(
          tester.getRect(date).center.dy,
          closeTo(project.center.dy, 0.5),
          reason: 'project and date share line 1',
        );
        expect(
          tester.getRect(inRow(i, 'release-row-title')).top,
          greaterThanOrEqualTo(tester.getRect(date).bottom),
          reason: 'title on line 2',
        );
      }
      // The long title wraps to at most two lines and ellipsises.
      final long = tester.renderObject<RenderParagraph>(
        inRow(2, 'release-row-title'),
      );
      expect(long.didExceedMaxLines, isTrue);

      // The PROJECT pills wrap onto more runs rather than overflowing.
      expect(
        tester.getRect(pill('layered-release')).top,
        greaterThan(tester.getRect(pill(null)).top),
      );
      final pills = tester.getRect(
        find.byKey(const ValueKey('releases-project-pills')),
      );
      expect(pills.right, lessThanOrEqualTo(384 - 16 + 0.5));
    });
  }

  for (final (width, desktop) in [(1280.0, true), (384.0, false)]) {
    testWidgets('a row tap opens its article (desktop: $desktop)', (
      tester,
    ) async {
      setSurface(tester, width);
      final opened = <(Article, bool)>[];
      final repo = FakeReleasesRepository((_) async => varied);
      await tester.pumpWidget(
        screen(
          repo,
          onOpen: (context, article, {bool desktop = false}) =>
              opened.add((article, desktop)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(inRow(1, 'release-row-title'));
      expect(opened, [(varied[1], desktop)]);
    });
  }

  group('row icons', () {
    final rows = [
      release(
        'OpenShift 4.20.49 is now stable',
        tags: ['release', 'openshift', 'ocp-4.20', 'stable-channel', 'update'],
        source: 'OCP Versions',
      ),
      release(
        'Red Hat OpenShift GitOps 1.21 GA',
        tags: ['layered-release', 'openshift', 'layered-product', 'gitops'],
        source: 'Red Hat Operator Life Cycles',
      ),
      release('Istio 1.30.0 released'),
      release('Something 2.0', tags: ['release'], source: 'Some Source'),
    ];

    for (final (width, wide) in [(1280.0, true), (384.0, false)]) {
      testWidgets('OpenShift is layers, the rest the rocket (wide: $wide)', (
        tester,
      ) async {
        setSurface(tester, width);
        final repo = FakeReleasesRepository((_) async => rows);
        await tester.pumpWidget(screen(repo));
        await tester.pumpAndSettle();
        expect(find.byType(ReleaseRow), findsNWidgets(4));
        for (var i = 0; i < 4; i++) {
          expect(
            tester.widget<ReleaseRow>(find.byType(ReleaseRow).at(i)).wide,
            wide,
          );
          // The project cell is the Row nearest the label; the column's
          // reserve copies are siblings of it, not inside it.
          final cell = find
              .ancestor(
                of: inRow(i, 'release-row-project'),
                matching: find.byType(Row),
              )
              .first;
          final icon = find.descendant(of: cell, matching: find.byType(Icon));
          expect(icon, findsOneWidget, reason: 'row $i');
          final w = tester.widget<Icon>(icon);
          expect(
            w.icon,
            i == 0 ? kOcpReleaseIcon : kReleaseIcon,
            reason: 'row $i',
          );
          expect(w.color, const Color(0xFF00AA44), reason: 'row $i');
          expect(w.size, 12);
        }
      });
    }
  });
}
