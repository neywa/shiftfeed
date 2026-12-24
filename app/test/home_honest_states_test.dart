// The home screen never claims to be loading, empty or without results when
// it isn't, in the real HomeScreen:
// - a side panel block without data is hidden whole, with its divider;
// - the feed's count shows only when it is true, and nothing moves with it;
// - a failed search is an error with a retry, not "no results", and an older
//   answer or error never replaces a newer search;
// - Refresh, Retry and pull to refresh bring back blocks that failed at
//   launch, and nothing is requested twice;
// - the feed shows the highlighted source or tag, whatever order the answers
//   come in, and Refresh repeats a search that is showing.
//
// Supabase runs against a fake HTTP client. Every response stays under
// 10 kB: past that, postgrest decodes in an isolate, which never finishes
// under the test clock.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/screens/desktop_page_scroll.dart';
import 'package:shiftfeed/screens/home_screen.dart';
import 'package:shiftfeed/services/entitlement_service.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/widgets/article_card.dart';
import 'package:shiftfeed/widgets/briefing_entry.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';
import 'package:shiftfeed/widgets/main_app_bar.dart' show digestIsWeb;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'cve_test_support.dart';

/// What a request is for, told from its url.
enum _Kind {
  feed,
  search,
  sources,
  counts,
  tags,
  ocp,
  cves,
  releases,
  other;

  static _Kind of(Uri u) {
    final q = u.queryParameters;
    return switch (u.pathSegments.last) {
      'article_sources' => sources,
      'ocp_versions' => ocp,
      'cve_records' when q['limit'] == '4' => cves,
      'articles' when q['select'] == 'source' => counts,
      'articles' when q['select'] == 'tags' => tags,
      'articles' when q['limit'] == '3' => releases,
      'articles' when q['limit'] == '50' => search,
      'articles' when q['limit'] == '30' &&
          !(q['tags'] ?? '').startsWith('ov.') => feed,
      _ => other,
    };
  }
}

/// The five loads that run once, at launch.
const _once = [
  _Kind.sources,
  _Kind.tags,
  _Kind.ocp,
  _Kind.cves,
  _Kind.releases,
];

enum _Answer { rows, empty, fail }

Map<String, dynamic> _article(int i, [String title = 'article']) => {
  'id': '$i',
  'title': '$title $i',
  'url': 'https://example.com/$title/$i',
  'source': 'Istio Blog',
  'tags': ['release', 'istio'],
  'published_at': '2026-12-01T00:00:00Z',
  'created_at': '2026-12-01T00:00:00Z',
};

Map<String, dynamic> _cve(int i) => {
  'cve_id': 'CVE-2026-$i',
  'cve_year': 2026,
  'title': 'title of $i',
  'severity': 'important',
  'cvss_score': 7.5,
  'public_date': '2026-12-01T00:00:00Z',
  'vex_modified': '2026-12-01T00:00:00Z',
  'fix_status': 'none',
  'families': ['OpenShift'],
  'products': <String>[],
  'components': <String>[],
  'node_os_only': false,
};

class _FakeHttp extends http.BaseClient {
  final List<Uri> requests = [];

  /// Per kind, `rows` when absent.
  final Map<_Kind, _Answer> answers = {};

  /// While set, requests of that kind wait on it.
  final Map<_Kind, Completer<void>> holds = {};

  /// Rows on the feed's first page; 30 is a full one. Later pages have 5.
  int feedRows = 29;

  /// Leads every feed and search title, so an answer tells its request.
  String edition = '';

  /// While set, a search for that text waits on it.
  final Map<String, Completer<void>> searchHolds = {};

  /// Per search text, over [answers].
  final Map<String, _Answer> searchAnswers = {};

  void reset() {
    requests.clear();
    answers.clear();
    holds.clear();
    searchHolds.clear();
    searchAnswers.clear();
    feedRows = 29;
    edition = '';
  }

  /// The feed requests as `source or tag@offset`.
  List<String> get feeds => [
    for (final u in requests)
      if (_Kind.of(u) == _Kind.feed)
        '${_selection(u)}@${u.queryParameters['offset'] ?? '0'}',
  ];

  static String _selection(Uri u) {
    final q = u.queryParameters;
    if (q['source'] case final String s) return s.replaceFirst('eq.', '');
    if (q['tags'] case final String t) {
      return '#${RegExp('"(.*)"').firstMatch(t)![1]}';
    }
    return '';
  }

  List<Map<String, dynamic>> _feedRows(Uri u, String edition) {
    final of = _selection(u);
    final from = int.parse(u.queryParameters['offset'] ?? '0');
    return [
      for (var i = from; i < from + (from == 0 ? feedRows : 5); i++)
        {
          ..._article(i, '$edition${of.isEmpty ? '' : '$of '}article'),
          if (of.startsWith('#')) 'tags': [of.substring(1)],
        },
    ];
  }

  void all(_Answer answer) {
    for (final k in _Kind.values) {
      answers[k] = answer;
    }
  }

  int count(_Kind kind) => requests.where((u) => _Kind.of(u) == kind).length;
  Map<_Kind, int> get onceCounts => {for (final k in _once) k: count(k)};

  /// The texts searched for, in order.
  List<String> get searches => [
    for (final u in requests)
      if (_Kind.of(u) == _Kind.search) _searchText(u),
  ];

  static String _searchText(Uri u) {
    final fts = u.queryParameters['search_vector'];
    return fts != null
        ? fts.substring(fts.indexOf('.') + 1)
        : '#${RegExp('"(.*)"').firstMatch(u.queryParameters['tags']!)![1]}';
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = request.url;
    requests.add(url);
    final kind = _Kind.of(url);
    final text = kind == _Kind.search ? _searchText(url) : '';
    // Decided when the request is sent, not when it is answered.
    final answer = searchAnswers[text] ?? answers[kind] ?? _Answer.rows;
    final edition = this.edition;
    await holds[kind]?.future;
    await searchHolds[text]?.future;
    final rows = switch (kind) {
      _ when answer != _Answer.rows => const <Map<String, dynamic>>[],
      _Kind.feed => _feedRows(url, edition),
      _Kind.search => [
        for (var i = 0; i < 3; i++) _article(i, '${edition}hit $text'),
      ],
      _Kind.releases => [for (var i = 0; i < 3; i++) _article(i, 'release')],
      _Kind.counts => [
        for (var i = 0; i < 5; i++) {'source': 'Istio Blog'},
      ],
      _Kind.tags => [
        {
          'tags': ['istio', 'mesh'],
        },
      ],
      _Kind.sources => [
        {'source': 'Istio Blog'},
        {'source': 'Tekton Blog'},
      ],
      _Kind.ocp => [
        for (final m in ['4.20', '4.19'])
          {
            'id': 'row-$m',
            'minor_version': m,
            'latest_stable': '$m.9',
            'updated_at': '2026-12-08T00:00:00Z',
          },
      ],
      _Kind.cves => [for (var i = 9001; i <= 9004; i++) _cve(i)],
      _Kind.other when url.pathSegments.last == 'digests' => digestRows(url),
      _Kind.other =>
        url.pathSegments.last == 'cve_records'
            ? [for (var i = 1001; i <= 1010; i++) _cve(i)]
            : const <Map<String, dynamic>>[],
    };
    final failed = answer == _Answer.fail;
    return http.StreamedResponse(
      Stream.value(
        utf8.encode(failed ? '{"message":"boom"}' : jsonEncode(rows)),
      ),
      failed ? 400 : 200,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
  }
}

void main() {
  final fake = _FakeHttp();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://localhost',
      anonKey: 'anon-key',
      httpClient: fake,
      authOptions: FlutterAuthClientOptions(
        localStorage: const EmptyLocalStorage(),
        detectSessionInUri: false,
        autoRefreshToken: false,
      ),
    );
    await loadAppFonts();
    // The Daily Shift is free on the web; a native app here would be asked
    // for Pro.
    digestIsWeb = true;
  });

  setUp(fake.reset);

  /// Not pumpAndSettle: a held load spins forever. Longer than the 400 ms
  /// search debounce.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpHome(
    WidgetTester tester, {
    double width = 1280,
    double textScale = 1.0,
  }) async {
    // Tall enough for both side panels at once.
    setSurface(tester, width, heightDp: 1400);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => ThemeNotifier(initial: ThemeMode.dark),
          ),
        ],
        child: host(const HomeScreen(), textScale: textScale),
      ),
    );
    await settle(tester);
  }

  final right = find.byKey(const ValueKey('desktop-right-sidebar'));
  final left = find.byType(DesktopSideColumn).first;
  Finder inside(Finder box, Finder f) => find.descendant(of: box, matching: f);
  List<Rect> dividers(WidgetTester tester, Finder box) => [
    for (final e in inside(box, find.byType(Divider)).evaluate())
      tester.getRect(find.byWidget(e.widget)),
  ];

  const titles = {
    _Kind.ocp: 'LATEST OCP RELEASES',
    _Kind.cves: 'LATEST CVES',
    _Kind.releases: 'LATEST RELEASES',
    _Kind.counts: "THIS WEEK'S TOP SOURCES",
    _Kind.tags: 'POPULAR TAGS',
  };

  /// Exactly the blocks of [kinds] show, SOURCES included.
  void expectBlocks(WidgetTester tester, Set<_Kind> kinds, String where) {
    for (final MapEntry(key: kind, value: title) in titles.entries) {
      expect(
        inside(right, find.text(title)),
        kinds.contains(kind) ? findsOneWidget : findsNothing,
        reason: '$where: $title',
      );
    }
    expect(
      inside(left, find.text('SOURCES')),
      kinds.contains(_Kind.sources) ? findsOneWidget : findsNothing,
      reason: '$where: SOURCES',
    );
    expect(find.textContaining('Loading'), findsNothing, reason: where);
  }

  final allBlocks = {...titles.keys, _Kind.sources};

  /// The header field on desktop, the search app bar's on the phone.
  Future<void> type(WidgetTester tester, String text) async {
    final band = find.byKey(const ValueKey('desktop-header-band'));
    await tester.enterText(
      band.evaluate().isEmpty
          ? find.byType(TextField).hitTestable()
          : inside(band, find.byType(TextField)),
      text,
    );
    await tester.pump();
  }

  Future<void> search(WidgetTester tester, String text) async {
    await type(tester, text);
    await settle(tester);
  }

  String? count(WidgetTester tester) {
    final f = find.byKey(const ValueKey('feed-header-count'));
    return f.evaluate().isEmpty ? null : tester.widget<Text>(f).data;
  }

  const error = "Couldn't reach the server";

  Future<void> pull(WidgetTester tester) async {
    await tester.fling(
      find.byType(RefreshIndicator).hitTestable().first,
      const Offset(0, 500),
      1000,
    );
    await settle(tester);
  }

  group('side panel blocks without data', () {
    testWidgets('are hidden while loading, then appear', (tester) async {
      for (final k in [..._once, _Kind.counts]) {
        fake.holds[k] = Completer();
      }
      await pumpHome(tester);
      expectBlocks(tester, {}, 'loading');
      for (final hold in fake.holds.values) {
        hold.complete();
      }
      await settle(tester);
      expectBlocks(tester, allBlocks, 'loaded');
    });

    for (final answer in [_Answer.fail, _Answer.empty]) {
      testWidgets('are hidden, ${answer.name}', (tester) async {
        fake.all(answer);
        await pumpHome(tester);
        expectBlocks(tester, {}, answer.name);
        expect(dividers(tester, right), isEmpty);
        expect(dividers(tester, left), hasLength(1), reason: "LINKS' own");
        expect(inside(left, find.text('LINKS')), findsOneWidget);
        // The status card is all that is left, at the panel's top padding.
        final status = find
            .ancestor(
              of: inside(right, find.text('System Status')),
              matching: find.byType(Container),
            )
            .first;
        expect(
          tester.getRect(status).top - tester.getRect(right).top,
          closeTo(16, 0.01),
        );
      });
    }

    testWidgets('one hidden: no double divider and no double gap', (
      tester,
    ) async {
      /// Per heading, its distance to the divider above it, or to the
      /// panel's top for the first one. And the divider count.
      Future<(Map<String, double>, int)> measure() async {
        await tester.pumpWidget(const SizedBox());
        await pumpHome(tester);
        final lines = dividers(tester, right);
        final gaps = <String, double>{};
        for (final title in titles.values) {
          final heading = inside(right, find.text(title));
          if (heading.evaluate().isEmpty) continue;
          final top = tester.getRect(heading).top;
          final above = [
            tester.getRect(right).top,
            for (final l in lines)
              if (l.bottom <= top) l.bottom,
          ].last;
          gaps[title] = top - above;
        }
        final card = tester.getRect(inside(right, find.text('System Status')));
        gaps['status'] = card.top - lines.last.bottom;
        return (gaps, lines.length);
      }

      final (full, lines) = await measure();
      expect(full, hasLength(6));
      expect(lines, 5, reason: 'one under each block');
      final first = titles.values.first;
      for (final MapEntry(key: hidden, value: title) in titles.entries) {
        fake.answers
          ..clear()
          ..[hidden] = _Answer.fail;
        final (gaps, n) = await measure();
        expectBlocks(tester, allBlocks.difference({hidden}), title);
        expect(n, 4, reason: 'without $title');
        expect(gaps, hasLength(5));
        for (final MapEntry(key: heading, value: gap) in gaps.entries) {
          // Without the first block the second starts at the panel's top.
          if (title == first && heading == titles[_Kind.cves]) {
            expect(gap, closeTo(full[first]!, 0.5), reason: 'the new first');
          } else {
            expect(gap, closeTo(full[heading]!, 0.5),
                reason: '$heading without $title');
          }
        }
      }
    });

    testWidgets('left: one divider between the menu and LINKS', (
      tester,
    ) async {
      double menuGap() {
        final settings = tester.getRect(
          find
              .ancestor(
                of: inside(left, find.text('Settings')),
                matching: find.byType(InkWell),
              )
              .first,
        );
        return dividers(tester, left).first.top - settings.bottom;
      }

      await pumpHome(tester);
      expect(dividers(tester, left), hasLength(2));
      final gap = menuGap();

      fake.answers[_Kind.sources] = _Answer.empty;
      await tester.pumpWidget(const SizedBox());
      await pumpHome(tester);
      expectBlocks(tester, allBlocks.difference({_Kind.sources}), 'no sources');
      expect(dividers(tester, left), hasLength(1));
      expect(menuGap(), closeTo(gap, 0.01));
      final links = find.byKey(const ValueKey('left-panel-links'));
      expect(
        tester.getRect(links).top,
        closeTo(dividers(tester, left).single.top, 0.01),
      );
    });
  });

  group("the feed's count", () {
    for (final scale in [1.0, 1.3]) {
      testWidgets('shows only when true, and moves nothing, at $scale', (
        tester,
      ) async {
        Rect rect(String key) => tester.getRect(find.byKey(ValueKey(key)));
        (Rect, Offset) geometry() =>
            (rect('feed-header'), rect('feed-header-title').topLeft);

        fake.holds[_Kind.feed] = Completer();
        await pumpHome(tester, textScale: scale);
        final place = geometry();
        void check(String where, String? expected) {
          expect(count(tester), expected, reason: where);
          expect(geometry(), place, reason: where);
        }

        check('first load', null);
        fake.holds.remove(_Kind.feed)!.complete();
        await settle(tester);
        check('loaded', '29 ARTICLES');

        // A reload keeps the rows, so the count stays true.
        fake.holds[_Kind.feed] = Completer();
        await tester.tap(find.byTooltip('Refresh'));
        await tester.pump();
        check('reloading with rows', '29 ARTICLES');
        fake.holds.remove(_Kind.feed)!.complete();
        await settle(tester);

        fake.searchHolds['kube'] = Completer();
        await search(tester, 'kube');
        expect(find.text('Searching...'), findsOneWidget);
        check('searching', null);
        fake.searchHolds['kube']!.complete();
        await settle(tester);
        check('results', '3 RESULTS');
        fake.searchAnswers['none'] = _Answer.empty;
        await search(tester, 'none');
        check('nothing found', '0 RESULTS');
        expect(find.text('No results for "none"'), findsOneWidget);
        fake.searchAnswers['bad'] = _Answer.fail;
        await search(tester, 'bad');
        check('failed search', null);
      });
    }

    testWidgets('failed without rows, retried, and really empty', (
      tester,
    ) async {
      fake.answers[_Kind.feed] = _Answer.fail;
      await pumpHome(tester);
      expect(find.text(error), findsOneWidget);
      expect(count(tester), isNull);

      fake.answers[_Kind.feed] = _Answer.empty;
      fake.holds[_Kind.feed] = Completer();
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(count(tester), isNull, reason: 'loading again');
      expect(find.text('No articles yet'), findsNothing);
      fake.holds.remove(_Kind.feed)!.complete();
      await settle(tester);
      expect(count(tester), '0 ARTICLES');
      expect(find.text('No articles yet'), findsOneWidget);
    });

    testWidgets('a feed that loads while the user types is not empty', (
      tester,
    ) async {
      fake.holds[_Kind.feed] = Completer();
      await pumpHome(tester);
      await type(tester, 'kube');
      fake.holds[_Kind.feed]!.complete();
      // Within the debounce: no search has started.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(fake.searches, isEmpty);
      expect(count(tester), '29 ARTICLES');
      expect(find.text('No articles yet'), findsNothing);
      await settle(tester);
      expect(count(tester), '3 RESULTS');
    });
  });

  for (final (name, width) in [('desktop', 1280.0), ('phone', 384.0)]) {
    group('search, $name', () {
      Future<void> open(WidgetTester tester) async {
        await pumpHome(tester, width: width);
        if (width < 900) {
          await tester.tap(find.byTooltip('Search').hitTestable());
          await settle(tester);
        }
      }

      Finder hits(String q) => find.text('hit $q 0');
      final noResults = find.textContaining('No results');

      testWidgets('a failure is an error; Retry runs the same search', (
        tester,
      ) async {
        fake.searchAnswers['kube'] = _Answer.fail;
        await open(tester);
        await search(tester, 'kube');
        expect(find.text(error), findsOneWidget);
        expect(noResults, findsNothing);

        // Failing again keeps the error.
        await tester.tap(find.text('Retry'));
        await settle(tester);
        expect(find.text(error), findsOneWidget);

        fake.searchAnswers.clear();
        await tester.tap(find.text('Retry'));
        await settle(tester);
        expect(fake.searches, ['kube', 'kube', 'kube']);
        expect(find.text(error), findsNothing);
        expect(hits('kube'), findsOneWidget);
      });

      testWidgets('a new search and clearing reset the error', (
        tester,
      ) async {
        fake.searchAnswers['bad'] = _Answer.fail;
        await open(tester);
        await search(tester, 'bad');
        expect(find.text(error), findsOneWidget);
        fake.searchHolds['good'] = Completer();
        await search(tester, 'good');
        expect(find.text(error), findsNothing);
        expect(find.text('Searching...'), findsOneWidget);
        fake.searchHolds['good']!.complete();
        await settle(tester);
        expect(hits('good'), findsOneWidget);

        await search(tester, 'bad');
        expect(find.text(error), findsOneWidget);
        await search(tester, '');
        expect(find.text(error), findsNothing);
        expect(find.byType(ArticleCard), findsWidgets);
        expect(find.text('article 0'), findsOneWidget);
      });

      for (final late in [_Answer.rows, _Answer.empty, _Answer.fail]) {
        testWidgets('a late ${late.name} answer never replaces a newer search', (
          tester,
        ) async {
          fake.searchAnswers['old'] = late;
          fake.searchHolds['old'] = Completer();
          fake.searchHolds['new'] = Completer();
          await open(tester);
          await search(tester, 'old');
          await search(tester, 'new');
          expect(fake.searches, ['old', 'new']);

          void expectNoOld(String where) {
            expect(hits('old'), findsNothing, reason: where);
            expect(find.text(error), findsNothing, reason: where);
            expect(noResults, findsNothing, reason: where);
          }

          // Before the newer answer.
          fake.searchHolds['old']!.complete();
          await settle(tester);
          expectNoOld('newer still running');
          expect(find.text('Searching...'), findsOneWidget);
          fake.searchHolds['new']!.complete();
          await settle(tester);
          expectNoOld('newer answered');
          expect(hits('new'), findsOneWidget);

          // After it.
          fake.searchHolds['old'] = Completer();
          await search(tester, 'old');
          await search(tester, 'new');
          expect(hits('new'), findsOneWidget);
          fake.searchHolds['old']!.complete();
          await settle(tester);
          expectNoOld('older answered last');
          expect(hits('new'), findsOneWidget);
        });
      }

      testWidgets('nor lands while the next one is being typed', (
        tester,
      ) async {
        fake.searchHolds['old'] = Completer();
        await open(tester);
        await search(tester, 'old');
        await type(tester, 'new');
        fake.searchHolds['old']!.complete();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        expect(fake.searches, ['old'], reason: 'still in the debounce');
        expect(hits('old'), findsNothing);
        expect(find.text('Searching...'), findsOneWidget);
        await settle(tester);
        expect(hits('new'), findsOneWidget);
      });

      testWidgets('nor after clearing', (tester) async {
        fake.searchAnswers['old'] = _Answer.fail;
        fake.searchHolds['old'] = Completer();
        await open(tester);
        await search(tester, 'old');
        await search(tester, '');
        fake.searchHolds['old']!.complete();
        await settle(tester);
        expect(find.text(error), findsNothing);
        expect(find.text('article 0'), findsOneWidget);
      });

      testWidgets('"no results" names what was searched, not the typing', (
        tester,
      ) async {
        fake.searchAnswers['none'] = _Answer.empty;
        await open(tester);
        await search(tester, 'none');
        expect(find.text('No results for "none"'), findsOneWidget);
        await type(tester, 'none at');
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('No results for "none"'), findsOneWidget);
        expect(find.text('No results for "none at"'), findsNothing);
        await settle(tester);
        expect(hits('none at'), findsOneWidget);
      });
    });
  }

  testWidgets('phone: closing search cancels one waiting or running', (
    tester,
  ) async {
    await pumpHome(tester, width: 384);
    Future<void> openSearch() async {
      await tester.tap(find.byTooltip('Search').hitTestable());
      await settle(tester);
    }

    Future<void> close() async {
      await tester.tap(find.byIcon(Icons.arrow_back).hitTestable());
      await settle(tester);
    }

    await openSearch();
    await type(tester, 'kube');
    await close();
    expect(fake.searches, isEmpty, reason: 'closed within the debounce');
    expect(find.text('article 0'), findsOneWidget);

    fake.searchHolds['kube'] = Completer();
    await openSearch();
    await search(tester, 'kube');
    await close();
    fake.searchHolds['kube']!.complete();
    await settle(tester);
    expect(find.text('hit kube 0'), findsNothing);
    expect(find.text('Searching...'), findsNothing);
    expect(find.text('article 0'), findsOneWidget);
  });

  group('reloading', () {
    const one = {
      _Kind.sources: 1,
      _Kind.tags: 1,
      _Kind.ocp: 1,
      _Kind.cves: 1,
      _Kind.releases: 1,
    };
    final two = {for (final k in _once) k: 2};
    // The phone's Versions tab is built at launch and reads ocp_versions for
    // itself, once.
    final phoneOne = {...one, _Kind.ocp: 2};
    final phoneTwo = {...two, _Kind.ocp: 3};

    testWidgets('launch asks once; blocks with data are not asked again', (
      tester,
    ) async {
      await pumpHome(tester);
      expect(fake.onceCounts, one);
      expect(fake.count(_Kind.feed), 1);
      // At launch and with the feed, as before.
      expect(fake.count(_Kind.counts), 2);

      await tester.tap(find.byTooltip('Refresh'));
      await settle(tester);
      expect(fake.count(_Kind.feed), 2);
      expect(fake.onceCounts, one);
      for (final section in [
        'The Daily Shift',
        'OCP Versions',
        'CVE Alerts',
        'Releases',
      ]) {
        await tester.tap(inside(left, find.text(section)));
        await settle(tester);
        final before = fake.onceCounts;
        final counts = fake.count(_Kind.counts);
        await tester.tap(find.byTooltip('Refresh'));
        await settle(tester);
        // Versions reads the same table for itself.
        expect(
          fake.onceCounts,
          {
            ...before,
            if (section == 'OCP Versions') _Kind.ocp: before[_Kind.ocp]! + 1,
          },
          reason: section,
        );
        expect(fake.count(_Kind.counts), counts, reason: section);
      }
    });

    testWidgets('a source or tag click asks for no block, failed or not', (
      tester,
    ) async {
      for (final k in _once) {
        if (k != _Kind.sources && k != _Kind.tags) {
          fake.answers[k] = _Answer.fail;
        }
      }
      await pumpHome(tester);
      expect(fake.onceCounts, one);
      await tester.tap(inside(left, find.text('Tekton Blog')));
      await settle(tester);
      await tester.tap(inside(right, find.text('#mesh')));
      await settle(tester);
      expect(fake.count(_Kind.feed), 2);
      expect(fake.searches, ['#mesh']);
      expect(fake.onceCounts, one);
    });

    testWidgets('phone: a tag chip asks for no block', (tester) async {
      for (final k in _once) {
        fake.answers[k] = _Answer.fail;
      }
      await pumpHome(tester, width: 384);
      await tester.tap(find.widgetWithText(FilterPill, 'RELEASES'));
      await settle(tester);
      expect(fake.count(_Kind.feed), 2);
      expect(fake.onceCounts, phoneOne);
    });

    for (final (button, target) in [
      ('Refresh', find.byTooltip('Refresh')),
      ('Retry', find.text('Retry')),
    ]) {
      testWidgets('one $button after a failed launch brings all back', (
        tester,
      ) async {
        fake.all(_Answer.fail);
        await pumpHome(tester);
        expectBlocks(tester, {}, 'failed launch');
        expect(find.text(error), findsOneWidget);
        fake.answers.clear();
        await tester.tap(target);
        await settle(tester);
        expectBlocks(tester, allBlocks, 'after $button');
        expect(find.byType(ArticleCard), findsWidgets);
        expect(count(tester), '29 ARTICLES');
        expect(fake.onceCounts, two);
      });
    }

    testWidgets('only the block that is still empty is asked for', (
      tester,
    ) async {
      fake.answers[_Kind.cves] = _Answer.fail;
      await pumpHome(tester);
      fake.answers.clear();
      await tester.tap(find.byTooltip('Refresh'));
      await settle(tester);
      expectBlocks(tester, allBlocks, 'refreshed');
      expect(fake.onceCounts, {...one, _Kind.cves: 2});
    });

    for (final (section, rows) in [
      ('CVE Alerts', find.byType(CveRecordRow)),
      ('The Daily Shift', find.byType(BriefingEntry)),
    ]) {
      testWidgets('Refresh on $section brings the side panels back', (
        tester,
      ) async {
        fake.all(_Answer.fail);
        await pumpHome(tester);
        fake.answers.clear();
        await tester.tap(inside(left, find.text(section)));
        await settle(tester);
        expect(rows, findsWidgets);
        expectBlocks(tester, {}, 'before');
        await tester.tap(find.byTooltip('Refresh'));
        await settle(tester);
        expectBlocks(tester, allBlocks, 'after');
        expect(fake.onceCounts, two);
      });
    }

    for (final bad in [_Answer.fail, _Answer.empty]) {
      testWidgets('source counts survive a refresh, ${bad.name}', (
        tester,
      ) async {
        await pumpHome(tester);
        fake.answers[_Kind.counts] = bad;
        final before = fake.count(_Kind.counts);
        await tester.tap(find.byTooltip('Refresh'));
        await settle(tester);
        expect(fake.count(_Kind.counts), before + 1);
        expectBlocks(tester, allBlocks, 'refreshed');
      });
    }

    // The cards name the source too, so only a pill counts.
    final sourceChip = find.widgetWithText(
      FilterPill,
      'ISTIO BLOG',
      skipOffstage: false,
    );

    testWidgets('phone: Retry brings the sources back', (tester) async {
      fake.all(_Answer.fail);
      await pumpHome(tester, width: 384);
      fake.answers.clear();
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(fake.onceCounts, phoneTwo);
      expect(sourceChip, findsOneWidget);
    });

    testWidgets('phone: a pull keeps the error until the answer, and brings '
        'the sources back', (tester) async {
      fake.all(_Answer.fail);
      await pumpHome(tester, width: 384);
      expect(find.text(error), findsOneWidget);
      fake.answers.clear();
      fake.holds[_Kind.feed] = Completer();
      await pull(tester);
      expect(fake.count(_Kind.feed), 2, reason: 'the pull asked');
      expect(find.text('No articles yet'), findsNothing);
      expect(find.text(error), findsOneWidget);
      fake.holds.remove(_Kind.feed)!.complete();
      await settle(tester);
      expect(find.text(error), findsNothing);
      expect(find.text('article 0'), findsOneWidget);
      expect(fake.onceCounts, phoneTwo);
      expect(sourceChip, findsOneWidget);

      // With data, a pull asks for the feed alone.
      await pull(tester);
      expect(fake.count(_Kind.feed), 3);
      expect(fake.onceCounts, phoneTwo);
    });
  });

  final snack = find.textContaining("Couldn't refresh");
  Finder first(String of) => find.text('${of.isEmpty ? '' : '$of '}article 0');

  /// Makes the next feed request wait, and returns its release.
  Completer<void> holdNextFeed() => fake.holds[_Kind.feed] = Completer();
  void releaseLater() => fake.holds.remove(_Kind.feed);

  Future<void> refresh(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Refresh'));
    await settle(tester);
  }

  /// Free users stop at page one. Flipped back after the test:
  /// EntitlementService is a singleton.
  Future<void> asPro() async {
    await EntitlementService.instance.toggleDevProOverride();
    addTearDown(EntitlementService.instance.toggleDevProOverride);
  }

  Future<void> toEnd(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      final position = tester
          .state<ScrollableState>(
            find
                .ancestor(
                  of: find.byType(ArticleCard).first,
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  group('late feed answers', () {
    Future<void> source(WidgetTester tester, String label) async {
      await tester.tap(inside(left, find.text(label)));
      await settle(tester);
    }

    Future<void> chip(WidgetTester tester, String label) async {
      final pill = find.widgetWithText(FilterPill, label);
      await tester.ensureVisible(pill);
      await tester.tap(pill);
      await settle(tester);
    }

    /// [older] and [newer] start a restart each; what the older one answers
    /// never shows, whichever answers first. [newerIs] is the newer
    /// selection, as in the titles; [never] the older one's.
    Future<void> race(
      WidgetTester tester, {
      required _Answer late,
      required bool olderFirst,
      required Future<void> Function() older,
      required Future<void> Function() newer,
      required String newerIs,
      required Finder never,
      required bool desktop,
    }) async {
      fake.answers[_Kind.feed] = late;
      final a = holdNextFeed();
      await older();
      fake.answers.remove(_Kind.feed);
      final b = holdNextFeed();
      await newer();
      releaseLater();

      void clean(String where) {
        expect(never, findsNothing, reason: where);
        expect(find.text(error), findsNothing, reason: where);
        expect(find.text('No articles yet'), findsNothing, reason: where);
        expect(snack, findsNothing, reason: where);
      }

      void loaded(String where) {
        clean(where);
        expect(first(newerIs), findsOneWidget, reason: where);
        if (desktop) expect(count(tester), '29 ARTICLES', reason: where);
      }

      clean('both running');
      if (olderFirst) {
        a.complete();
        await settle(tester);
        clean('older answered');
        expect(first(newerIs), findsNothing, reason: 'still loading');
        if (desktop) expect(count(tester), isNull);
        b.complete();
        await settle(tester);
        loaded('newer answered');
      } else {
        b.complete();
        await settle(tester);
        loaded('newer answered');
        // An answer that counts reloads the source counts; a dropped one
        // does nothing at all, also where its error would not be visible.
        final counts = fake.count(_Kind.counts);
        a.complete();
        await settle(tester);
        loaded('older answered last');
        expect(fake.count(_Kind.counts), counts, reason: 'dropped');
      }
    }

    for (final late in _Answer.values) {
      for (final olderFirst in [true, false]) {
        final how = '${late.name}, ${olderFirst ? 'first' : 'last'}';

        testWidgets('guard: two source clicks, the older $how', (
          tester,
        ) async {
          await pumpHome(tester);
          await race(
            tester,
            late: late,
            olderFirst: olderFirst,
            older: () => source(tester, 'Istio Blog'),
            newer: () => source(tester, 'Tekton Blog'),
            newerIs: 'Tekton Blog',
            never: first('Istio Blog'),
            desktop: true,
          );
          expect(fake.feeds, ['@0', 'Istio Blog@0', 'Tekton Blog@0']);
        });

        testWidgets('guard: a Refresh, then a source click, the older $how', (
          tester,
        ) async {
          await pumpHome(tester);
          await race(
            tester,
            late: late,
            olderFirst: olderFirst,
            older: () => refresh(tester),
            newer: () => source(tester, 'Tekton Blog'),
            newerIs: 'Tekton Blog',
            never: first(''),
            desktop: true,
          );
        });

        testWidgets('guard: phone, two tag chips, the older $how', (
          tester,
        ) async {
          await pumpHome(tester, width: 384);
          await race(
            tester,
            late: late,
            olderFirst: olderFirst,
            older: () => chip(tester, 'RELEASES'),
            newer: () => chip(tester, 'SECURITY'),
            newerIs: '#security',
            never: first('#release'),
            desktop: false,
          );
          expect(fake.feeds, ['@0', '#release@0', '#security@0']);
        });
      }
    }

    testWidgets('guard: a source and back to All News', (tester) async {
      await pumpHome(tester);
      await race(
        tester,
        late: _Answer.rows,
        olderFirst: false,
        older: () => source(tester, 'Istio Blog'),
        newer: () => source(tester, 'All News'),
        newerIs: '',
        never: first('Istio Blog'),
        desktop: true,
      );
    });

    testWidgets('guard: phone, a pull overtaken by a tag', (tester) async {
      await pumpHome(tester, width: 384);
      await race(
        tester,
        late: _Answer.fail,
        olderFirst: false,
        older: () => pull(tester),
        newer: () => chip(tester, 'SECURITY'),
        newerIs: '#security',
        never: first(''),
        desktop: false,
      );
    });

    for (final (name, restart, then) in [
      ('a source click', 'Tekton Blog', 'Tekton Blog'),
      ('a Refresh', null, ''),
    ]) {
      for (final late in [_Answer.rows, _Answer.fail]) {
        testWidgets('guard: an older page 2 (${late.name}) after $name', (
          tester,
        ) async {
          await asPro();
          fake.feedRows = 30;
          await pumpHome(tester);
          fake.answers[_Kind.feed] = late;
          final page2 = holdNextFeed();
          await toEnd(tester);
          expect(fake.feeds, ['@0', '@30']);
          fake.answers.clear();
          releaseLater();

          if (restart != null) {
            await source(tester, restart);
          } else {
            await refresh(tester);
          }
          expect(count(tester), '30 ARTICLES');
          final counts = fake.count(_Kind.counts);
          page2.complete();
          await settle(tester);
          expect(count(tester), '30 ARTICLES', reason: 'nothing appended');
          expect(fake.count(_Kind.counts), counts, reason: 'dropped');
          expect(snack, findsNothing);
          expect(first(then), findsOneWidget);

          // Paging goes on from the new list.
          await toEnd(tester);
          expect(fake.feeds, ['@0', '@30', '$then@0', '$then@30']);
          expect(
            tester
                .widget<Text>(
                  find.byKey(
                    const ValueKey('feed-header-count'),
                    skipOffstage: false,
                  ),
                )
                .data,
            '35 ARTICLES',
          );
        });
      }
    }

    testWidgets('phone: no next page starts during a pull', (tester) async {
      await asPro();
      fake.feedRows = 30;
      await pumpHome(tester, width: 384);
      final hold = holdNextFeed();
      await pull(tester);
      expect(fake.feeds, ['@0', '@0']);
      await toEnd(tester);
      expect(fake.feeds, ['@0', '@0'], reason: 'the pull is running');
      releaseLater();
      hold.complete();
      await settle(tester);
      // Away from the end first: only a scroll asks for a page.
      await tester.drag(
        find.byType(RefreshIndicator).hitTestable().first,
        const Offset(0, 300),
      );
      await tester.pump();
      await toEnd(tester);
      expect(fake.feeds, ['@0', '@0', '@30']);
    });
  });

  group('a new selection', () {
    testWidgets('desktop: never the old list, an error when it fails', (
      tester,
    ) async {
      await pumpHome(tester);
      fake.answers[_Kind.feed] = _Answer.fail;
      final hold = holdNextFeed();
      await tester.tap(inside(left, find.text('Tekton Blog')));
      await settle(tester);
      expect(find.byType(ArticleCard), findsNothing, reason: 'loading');
      expect(count(tester), isNull);
      releaseLater();
      hold.complete();
      await settle(tester);
      expect(find.text(error), findsOneWidget);
      expect(find.byType(ArticleCard), findsNothing);
      expect(snack, findsNothing);
      expect(count(tester), isNull);

      fake.answers.clear();
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(first('Tekton Blog'), findsOneWidget);
      expect(fake.feeds.last, 'Tekton Blog@0');
    });

    testWidgets('phone: a failed tag is an error too', (tester) async {
      await pumpHome(tester, width: 384);
      fake.answers[_Kind.feed] = _Answer.fail;
      await tester.tap(find.widgetWithText(FilterPill, 'SECURITY'));
      await settle(tester);
      expect(find.text(error), findsOneWidget);
      expect(find.byType(ArticleCard), findsNothing);
      expect(snack, findsNothing);
      fake.answers.clear();
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(first('#security'), findsOneWidget);
    });

    testWidgets('a failed refresh of the same one keeps the list, and paging '
        'goes on', (tester) async {
      await asPro();
      fake.feedRows = 30;
      await pumpHome(tester);
      await tester.tap(inside(left, find.text('Tekton Blog')));
      await settle(tester);
      fake.answers[_Kind.feed] = _Answer.fail;
      await refresh(tester);
      expect(first('Tekton Blog'), findsOneWidget);
      expect(count(tester), '30 ARTICLES');
      expect(find.text(error), findsNothing);
      expect(snack, findsOneWidget);

      fake.answers.clear();
      await toEnd(tester);
      expect(fake.feeds, [
        '@0',
        'Tekton Blog@0',
        'Tekton Blog@0',
        'Tekton Blog@30',
      ]);
    });
  });

  group('refresh with a search showing', () {
    for (final before in _Answer.values) {
      testWidgets('repeats a search that showed ${before.name}', (
        tester,
      ) async {
        await pumpHome(tester);
        fake.searchAnswers['kube'] = before;
        await search(tester, 'kube');
        fake
          ..searchAnswers.clear()
          ..edition = 'fresh ';
        final hold = fake.searchHolds['kube'] = Completer();
        await refresh(tester);
        expect(find.text('Searching...'), findsOneWidget);
        expect(count(tester), isNull);
        hold.complete();
        await settle(tester);
        expect(fake.searches, ['kube', 'kube']);
        expect(fake.feeds, ['@0', '@0']);
        expect(find.text('fresh hit kube 0'), findsOneWidget);
        expect(count(tester), '3 RESULTS');

        // The feed underneath is the reloaded one.
        await search(tester, '');
        expect(find.text('fresh article 0'), findsOneWidget);
      });
    }

    testWidgets('a repeat that fails is a failed search', (tester) async {
      await pumpHome(tester);
      await search(tester, 'kube');
      fake.searchAnswers['kube'] = _Answer.fail;
      await refresh(tester);
      expect(find.text(error), findsOneWidget);
      expect(find.text('hit kube 0'), findsNothing);
      expect(count(tester), isNull);
    });

    for (final late in _Answer.values) {
      testWidgets('search guard: a late repeat (${late.name}) never replaces a '
          'newer search', (tester) async {
        await pumpHome(tester);
        await search(tester, 'old');
        fake.searchAnswers['old'] = late;
        final hold = fake.searchHolds['old'] = Completer();
        await refresh(tester);
        await search(tester, 'new');
        expect(find.text('hit new 0'), findsOneWidget);
        hold.complete();
        await settle(tester);
        expect(find.text('hit new 0'), findsOneWidget);
        expect(find.text(error), findsNothing);
        expect(count(tester), '3 RESULTS');
      });

      testWidgets('search guard: phone, a late pulled repeat (${late.name})', (
        tester,
      ) async {
        await pumpHome(tester, width: 384);
        await tester.tap(find.byTooltip('Search').hitTestable());
        await settle(tester);
        await search(tester, 'old');
        fake.searchAnswers['old'] = late;
        final hold = fake.searchHolds['old'] = Completer();
        await pull(tester);
        await search(tester, 'new');
        hold.complete();
        await settle(tester);
        expect(find.text('hit new 0'), findsOneWidget);
        expect(find.text(error), findsNothing);
      });
    }

    for (final (before, after) in [
      (_Answer.rows, _Answer.rows),
      (_Answer.rows, _Answer.fail),
      (_Answer.empty, _Answer.rows),
      (_Answer.fail, _Answer.rows),
    ]) {
      testWidgets('phone: a pull over ${before.name} waits for the search '
          '(${after.name})', (tester) async {
        final ring = find.byType(RefreshProgressIndicator);
        final shown = switch (before) {
          _Answer.rows => find.text('hit kube 0'),
          _Answer.empty => find.text('No results for "kube"'),
          _Answer.fail => find.text(error),
        };
        await pumpHome(tester, width: 384);
        await tester.tap(find.byTooltip('Search').hitTestable());
        await settle(tester);
        fake.searchAnswers['kube'] = before;
        await search(tester, 'kube');
        expect(shown, findsOneWidget);
        expect(ring, findsNothing);

        fake
          ..searchAnswers['kube'] = after
          ..edition = 'fresh ';
        final hold = fake.searchHolds['kube'] = Completer();
        await pull(tester);
        // The feed has answered long ago; the search hasn't.
        await settle(tester);
        expect(fake.feeds, ['@0', '@0']);
        expect(fake.searches, ['kube', 'kube']);
        expect(ring, findsOneWidget);
        expect(shown, findsOneWidget, reason: 'kept until the answer');
        expect(find.text('Searching...'), findsNothing);

        hold.complete();
        await settle(tester);
        expect(ring, findsNothing);
        expect(
          after == _Answer.rows
              ? find.text('fresh hit kube 0')
              : find.text(error),
          findsOneWidget,
        );
      });
    }
  });

  group('a search and the selection', () {
    String field(WidgetTester tester) => tester
        .widget<TextField>(find.byKey(const ValueKey('desktop-search-feed')))
        .controller!
        .text;

    testWidgets('picking a source closes the search; All News keeps it', (
      tester,
    ) async {
      await pumpHome(tester);
      await search(tester, 'kube');
      await tester.tap(inside(left, find.text('All News')));
      await settle(tester);
      expect(find.text('hit kube 0'), findsOneWidget);
      expect(field(tester), 'kube');

      await tester.tap(inside(left, find.text('Tekton Blog')));
      await settle(tester);
      expect(find.text('hit kube 0'), findsNothing);
      expect(first('Tekton Blog'), findsOneWidget);
      expect(field(tester), isEmpty);
      expect(count(tester), '29 ARTICLES');

      // The selected one again: closed, and nothing to load.
      await search(tester, 'kube');
      expect(find.text('hit kube 0'), findsOneWidget);
      final feeds = fake.feeds;
      await tester.tap(inside(left, find.text('Tekton Blog')));
      await settle(tester);
      expect(first('Tekton Blog'), findsOneWidget);
      expect(field(tester), isEmpty);
      expect(fake.feeds, feeds);

      // All News is a change now.
      await search(tester, 'kube');
      await tester.tap(inside(left, find.text('All News')));
      await settle(tester);
      expect(first(''), findsOneWidget);
      expect(field(tester), isEmpty);
    });

    testWidgets('a source picked within the debounce cancels the search', (
      tester,
    ) async {
      await pumpHome(tester);
      await type(tester, 'kube');
      await tester.tap(inside(left, find.text('Tekton Blog')));
      await settle(tester);
      expect(fake.searches, isEmpty);
      expect(first('Tekton Blog'), findsOneWidget);
      expect(field(tester), isEmpty);
    });

    testWidgets('phone: Clear search keeps the tag and its articles', (
      tester,
    ) async {
      await pumpHome(tester, width: 384);
      final pill = find.widgetWithText(FilterPill, 'SECURITY');
      await tester.tap(pill);
      await settle(tester);
      await tester.tap(find.byTooltip('Search').hitTestable());
      await settle(tester);
      fake.searchAnswers['none'] = _Answer.empty;
      await search(tester, 'none');
      await tester.tap(find.text('Clear search'));
      await settle(tester);
      expect(first('#security'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back).hitTestable());
      await settle(tester);
      expect(tester.widget<FilterPill>(pill).selected, isTrue);
      expect(first('#security'), findsOneWidget);
    });
  });
}
