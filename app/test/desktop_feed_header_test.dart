// The desktop feed's top area, in the real HomeScreen. It has the table
// sections' collapsed shape (CLAUDE.md, "One divider position"): _gap, a
// pill-high row (empty on purpose), then the header band (_gap, the header
// line, _gap, the divider). So:
// - its divider and header line sit at The Daily Shift's and the CVE,
//   releases and versions tables' y, at text scale 1.0 and 1.3;
// - the divider doesn't move between the feed's own states (loading, rows,
//   empty, error, searching, search results, search empty);
// - it scrolls away with the cards, in one scroll view kept through every
//   state, clipped at the shell's header band;
// - the end of the page loads the next one;
// - the pill-high row holds nothing, and the feed has no pills.
//
// Supabase runs against a fake HTTP client, as in desktop_header_test.dart.
// Every response stays under 10 kB: past that, postgrest decodes in an
// isolate, which never finishes under the test clock.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/screens/desktop_sections.dart';
import 'package:shiftfeed/screens/home_screen.dart';
import 'package:shiftfeed/screens/releases_screen.dart';
import 'package:shiftfeed/services/entitlement_service.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/widgets/article_card.dart';
import 'package:shiftfeed/widgets/briefing_entry.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';
import 'package:shiftfeed/widgets/ocp_version_row.dart';
import 'package:shiftfeed/widgets/main_app_bar.dart' show digestIsWeb;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'cve_test_support.dart';

Map<String, dynamic> _cve(String id) => {
  'cve_id': id,
  'cve_year': 2026,
  'title': 'title of $id',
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

Map<String, dynamic> _article(int i) => {
  'id': '$i',
  'title': 'article $i',
  'url': 'https://example.com/$i',
  'source': 'Istio Blog',
  'tags': ['release', 'istio'],
  'published_at': '2026-12-01T00:00:00Z',
  'created_at': '2026-12-01T00:00:00Z',
};

enum _Articles { rows, empty, fail }

class _FakeHttp extends http.BaseClient {
  _Articles articles = _Articles.rows;

  /// While set, every feed `articles` request waits on it.
  Completer<void>? holdFeed;

  /// While set, every search request waits on it.
  Completer<void>? holdSearch;

  int searchRows = 3;

  /// The Daily Shift's answer; [holdDigests] keeps it waiting.
  _Articles digests = _Articles.rows;
  Completer<void>? holdDigests;

  /// Rows on the feed's first page; 30 is a full one. Later pages are short.
  int feedRows = 29;

  /// The `offset` of every feed page requested.
  final List<String> feedOffsets = [];

  void reset() {
    feedRows = 29;
    feedOffsets.clear();
    articles = _Articles.rows;
    holdFeed = null;
    holdSearch = null;
    searchRows = 3;
    digests = _Articles.rows;
    holdDigests = null;
  }

  static bool _isSearch(Uri u) =>
      u.queryParameters.values.any((v) => v.contains('fts'));

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = request.url;
    var status = 200;
    var rows = <Map<String, dynamic>>[];
    switch (url.pathSegments.last) {
      case 'cve_records':
        rows = [for (var i = 1001; i <= 1010; i++) _cve('CVE-2026-$i')];
      case 'ocp_versions':
        rows = [
          for (final m in ['4.22', '4.21', '4.20'])
            {
              'id': 'row-$m',
              'minor_version': m,
              'latest_stable': '$m.9',
              'updated_at': '2026-12-08T00:00:00Z',
            },
        ];
      case 'digests':
        await holdDigests?.future;
        switch (digests) {
          case _Articles.rows:
            rows = digestRows(url);
          case _Articles.empty:
            break;
          case _Articles.fail:
            status = 400;
        }
      case 'articles':
        if (_isSearch(url)) {
          await holdSearch?.future;
          rows = [for (var i = 0; i < searchRows; i++) _article(i)];
        } else {
          final offset = url.queryParameters['offset'] ?? '0';
          // The feed's own page, not the sidebars' queries.
          final isPage = url.queryParameters['limit'] == '30' &&
              url.queryParameters['select'] == '*';
          if (isPage) feedOffsets.add(offset);
          await holdFeed?.future;
          switch (articles) {
            case _Articles.rows:
              final from = int.parse(offset);
              final n = !isPage ? 29 : (from == 0 ? feedRows : 5);
              rows = [for (var i = 0; i < n; i++) _article(from + i)];
            case _Articles.empty:
              break;
            case _Articles.fail:
              status = 500;
          }
        }
    }
    return http.StreamedResponse(
      Stream.value(
        utf8.encode(status == 200 ? jsonEncode(rows) : '{"message":"boom"}'),
      ),
      status,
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

  /// [settle] false leaves held requests pending (the loading states).
  Future<void> pumpHome(
    WidgetTester tester, {
    double textScale = 1.0,
    double width = 1280,
    bool settle = true,
  }) async {
    setSurface(tester, width, heightDp: 800);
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
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> nav(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).hitTestable().first);
    await tester.pumpAndSettle();
  }

  final feedHeader = find.byKey(const ValueKey('feed-header'));
  final feedSlot = find.byKey(const ValueKey('feed-controls-slot'));
  Finder dividerOf(Finder box) =>
      find.descendant(of: box, matching: find.byType(Divider));

  /// The feed's header line: the Semantics header around its words.
  final feedLine = find
      .ancestor(
        of: find.byKey(const ValueKey('feed-header-title')),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.header == true,
        ),
      )
      .first;

  final shiftHeader = find.byKey(const ValueKey('daily-shift-header'));
  final shiftLine = find
      .ancestor(
        of: find.byKey(const ValueKey('daily-shift-header-title')),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.header == true,
        ),
      )
      .first;

  double feedDivider(WidgetTester tester) =>
      tester.getRect(dividerOf(feedHeader)).top;

  Future<void> search(WidgetTester tester, String text) async {
    final field = find.descendant(
      of: find.byKey(const ValueKey('desktop-header-band')),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, text);
    await tester.pump(const Duration(milliseconds: 500));
  }

  for (final scale in [1.0, 1.3]) {
    testWidgets('the divider and header line match the tables at $scale', (
      tester,
    ) async {
      await pumpHome(tester, textScale: scale);
      final feed = (
        divider: feedDivider(tester),
        line: tester.getRect(feedLine),
      );

      Future<({double divider, Rect line})> table(
        String navLabel,
        String headerKey,
        Type lineType,
      ) async {
        await nav(tester, navLabel);
        final band = find.byKey(ValueKey(headerKey));
        expect(band, findsOneWidget, reason: '$navLabel shows no header');
        return (
          divider: tester.getRect(dividerOf(band)).top,
          line: tester.getRect(
            find.descendant(of: band, matching: find.byType(lineType)),
          ),
        );
      }

      final tables = {
        'versions': await table(
          'OCP Versions',
          'versions-header',
          OcpVersionsTableHeader,
        ),
        'cves': await table('CVE Alerts', 'cve-header', CveTableHeader),
        'releases': await table(
          'Releases',
          'releases-header',
          ReleasesTableHeader,
        ),
      };
      // ignore: avoid_print
      print(
        'scale $scale: feed divider ${feed.divider} line top '
        '${feed.line.top} h ${feed.line.height}',
      );
      for (final MapEntry(:key, :value) in tables.entries) {
        // ignore: avoid_print
        print(
          'scale $scale: $key divider ${value.divider} line top '
          '${value.line.top} h ${value.line.height}',
        );
        expect(value.divider, closeTo(feed.divider, 0.5), reason: key);
        expect(value.line.top, closeTo(feed.line.top, 0.5), reason: key);
        expect(value.line.height, closeTo(feed.line.height, 0.5), reason: key);
      }

      // The Daily Shift has the feed's shape: the same divider and line.
      await nav(tester, 'The Daily Shift');
      expect(tester.getRect(dividerOf(shiftHeader)).top, feed.divider);
      final line = tester.getRect(shiftLine);
      expect(line.top, feed.line.top);
      expect(line.height, feed.line.height);

      // And back: the feed's divider is where it was.
      await nav(tester, 'All News');
      expect(feedDivider(tester), feed.divider);
    });
  }

  testWidgets('at a 1100 window the tables use two-line rows, no header', (
    tester,
  ) async {
    // Below a 1240 window the tables use their two-line layouts, which
    // have no header band, so there is no divider to line up with. The
    // feed keeps its own.
    await pumpHome(tester, width: 1100);
    expect(dividerOf(feedHeader), findsOneWidget);
    await nav(tester, 'OCP Versions');
    expect(find.byKey(const ValueKey('versions-header')), findsNothing);
    await nav(tester, 'CVE Alerts');
    expect(find.byKey(const ValueKey('cve-header')), findsNothing);
    await nav(tester, 'Releases');
    expect(find.byKey(const ValueKey('releases-header')), findsNothing);
  });

  group("the feed's divider doesn't move between its states", () {
    late double rowsY;

    setUp(() => rowsY = double.nan);

    Future<double> rows(WidgetTester tester) async {
      await pumpHome(tester);
      expect(find.byType(ArticleCard), findsWidgets);
      return rowsY = feedDivider(tester);
    }

    testWidgets('loading', (tester) async {
      fake.holdFeed = Completer();
      await pumpHome(tester, settle: false);
      expect(find.byType(ArticleCard), findsNothing);
      final loading = feedDivider(tester);
      fake.holdFeed!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(ArticleCard), findsWidgets);
      expect(feedDivider(tester), loading);
    });

    testWidgets('empty', (tester) async {
      fake.articles = _Articles.empty;
      await pumpHome(tester);
      expect(find.text('No articles yet'), findsOneWidget);
      final empty = feedDivider(tester);
      expect(
        find.byKey(const ValueKey('feed-header-count')),
        findsOneWidget,
      );
      expect(find.text('0 ARTICLES'), findsOneWidget);
      fake.articles = _Articles.rows;
      await tester.pumpWidget(const SizedBox());
      expect(await rows(tester), empty);
    });

    testWidgets('error', (tester) async {
      fake.articles = _Articles.fail;
      await pumpHome(tester);
      expect(find.text("Couldn't reach the server"), findsOneWidget);
      final error = feedDivider(tester);
      fake.articles = _Articles.rows;
      await tester.pumpWidget(const SizedBox());
      expect(await rows(tester), error);
    });

    testWidgets('search: searching, results, empty', (tester) async {
      final y = await rows(tester);
      expect(find.text('29 ARTICLES'), findsOneWidget);

      fake.holdSearch = Completer();
      await search(tester, 'istio');
      expect(find.text('Searching...'), findsOneWidget);
      expect(feedDivider(tester), y);

      fake.holdSearch!.complete();
      await tester.pumpAndSettle();
      expect(find.text('3 RESULTS'), findsOneWidget);
      expect(feedDivider(tester), y);

      fake.searchRows = 0;
      fake.holdSearch = null;
      await search(tester, 'nothing');
      await tester.pumpAndSettle();
      expect(find.text('0 RESULTS'), findsOneWidget);
      expect(find.byType(ArticleCard), findsNothing);
      expect(feedDivider(tester), y);
      expect(rowsY, y);
    });
  });

  for (final scale in [1.0, 1.3]) {
    for (final width in [1280.0, 1000.0]) {
      testWidgets("The Daily Shift's divider is the feed's in every state, "
          '${width.toInt()} at $scale', (tester) async {
        await pumpHome(tester, textScale: scale, width: width);
        final y = feedDivider(tester);
        void check(String state) {
          expect(
            tester.getRect(dividerOf(shiftHeader)).top,
            y,
            reason: state,
          );
          expect(
            find.text('THE DAILY SHIFT').hitTestable(),
            findsOneWidget,
            reason: state,
          );
          expect(
            find.text('WRITTEN BY AI').hitTestable(),
            findsOneWidget,
            reason: state,
          );
        }

        fake.holdDigests = Completer();
        await tester.tap(find.text('The Daily Shift'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(BriefingEntry), findsNothing);
        check('loading');
        fake.holdDigests!.complete();
        fake.holdDigests = null;
        await tester.pumpAndSettle();
        check('rows');

        // The words and the entries share both edges.
        final entry = tester.getRect(find.byType(BriefingEntry).first);
        final divider = tester.getRect(dividerOf(shiftHeader));
        expect(divider.left, 240 + 12);
        expect(divider.right, width - 280 - 12);
        expect(entry.left, divider.left);
        expect(tester.getRect(shiftLine).left, divider.left);
        expect(tester.getRect(shiftLine).right, divider.right);

        for (final (answer, text) in [
          (_Articles.fail, "Couldn't load briefings"),
          (_Articles.empty, 'No briefings yet'),
        ]) {
          fake.digests = answer;
          await tester.pumpWidget(const SizedBox());
          await pumpHome(tester, textScale: scale, width: width);
          await nav(tester, 'The Daily Shift');
          expect(find.text(text), findsOneWidget);
          check(text);
        }
      });
    }
  }

  final feedView = find.descendant(
    of: find.byType(DesktopSectionStack),
    matching: find.byType(CustomScrollView),
  );
  ScrollPosition feedPosition(WidgetTester tester) =>
      theVerticalScrollable(tester, find.byType(DesktopSectionStack)).position;

  testWidgets('the top area scrolls with the cards, clipped at the band', (
    tester,
  ) async {
    await pumpHome(tester);
    expect(feedView, findsOneWidget);
    final divider = tester.getRect(dividerOf(feedHeader));

    // The cards start one _gap under the divider.
    final first = tester.getRect(find.byType(ArticleCard).first);
    expect(first.top - divider.bottom, closeTo(8, 0.01));
    final viewRect = tester.getRect(feedView);
    expect(first.left - viewRect.left, 12);
    expect(viewRect.right - first.right, greaterThanOrEqualTo(12 - 0.01));

    final moving = [
      feedSlot,
      find.byKey(const ValueKey('feed-header-title')),
      dividerOf(feedHeader),
      find.byType(ArticleCard).first,
    ];
    final before = [for (final f in moving) tester.getRect(f).top];
    final position = feedPosition(tester);
    await tester.drag(feedView, const Offset(0, -60));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    for (final (i, f) in moving.indexed) {
      expect(
        tester.getRect(f).top,
        moreOrLessEquals(before[i] - position.pixels),
        reason: '$f',
      );
    }

    // Further down nothing is pinned, and the clip at the header band is
    // what keeps the cards off it.
    await tester.drag(feedView, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(feedHeader.hitTestable(), findsNothing);
    final band = tester.getRect(
      find.byKey(const ValueKey('desktop-header-band')),
    );
    final cards = find.byType(ArticleCard);
    final above = [
      for (var i = 0; i < cards.evaluate().length; i++)
        tester.getRect(cards.at(i)),
    ].where((r) => r.top < band.bottom);
    expect(above, isNotEmpty, reason: 'nothing scrolled past the band');
    final viewport = tester.renderObject<RenderViewportBase>(
      find.descendant(of: feedView, matching: find.byType(Viewport)),
    );
    expect(viewport.clipBehavior, isNot(Clip.none));
    expect(
      viewport.localToGlobal(Offset.zero).dy,
      moreOrLessEquals(band.bottom),
    );
  });

  testWidgets('one scroll view through every state', (tester) async {
    fake.holdFeed = Completer();
    await pumpHome(tester, settle: false);
    final position = feedPosition(tester);
    final band = find.byKey(const ValueKey('desktop-header-band'));
    void check(String state) {
      expect(feedPosition(tester), same(position), reason: state);
      expect(position.pixels, 0, reason: state);
      // The slot is empty, so it can't be hit: its place is checked instead.
      expect(
        tester.getRect(feedSlot).top,
        moreOrLessEquals(tester.getRect(band).bottom + 8),
        reason: state,
      );
      expect(feedHeader.hitTestable(), findsOneWidget, reason: state);
    }

    check('loading');
    fake.holdFeed!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ArticleCard), findsWidgets);
    check('rows');

    // A search from a scrolled feed starts at the top.
    await tester.drag(feedView, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    fake.holdSearch = Completer();
    await search(tester, 'istio');
    await tester.pump();
    expect(find.text('Searching...'), findsOneWidget);
    check('searching');
    fake.holdSearch!.complete();
    await tester.pumpAndSettle();
    expect(find.text('3 RESULTS'), findsOneWidget);
    check('results');
    fake.searchRows = 0;
    await search(tester, 'nothing');
    await tester.pumpAndSettle();
    expect(find.text('0 RESULTS'), findsOneWidget);
    check('no results');
  });

  testWidgets('the error state shares the scroll view with its retry', (
    tester,
  ) async {
    fake.articles = _Articles.fail;
    await pumpHome(tester);
    expect(find.text("Couldn't reach the server"), findsOneWidget);
    final position = feedPosition(tester);
    fake.articles = _Articles.rows;
    await tester.tap(find.text('Retry').hitTestable());
    await tester.pumpAndSettle();
    expect(find.byType(ArticleCard), findsWidgets);
    expect(feedPosition(tester), same(position));
  });

  /// Free users stop at page one, so paging needs the debug Pro override.
  /// Flipped back after the test: EntitlementService is a singleton.
  Future<void> asPro() async {
    await EntitlementService.instance.toggleDevProOverride();
    addTearDown(EntitlementService.instance.toggleDevProOverride);
  }

  testWidgets('paging: the end of the page loads offset 30', (tester) async {
    await asPro();
    fake.feedRows = 30;
    await pumpHome(tester);
    expect(fake.feedOffsets, ['0']);
    for (var i = 0; i < 6; i++) {
      await tester.drag(feedView, const Offset(0, -3000));
      await tester.pumpAndSettle();
    }
    expect(fake.feedOffsets, ['0', '30'], reason: 'a short page ends paging');
    expect(find.text('35 ARTICLES', skipOffstage: false), findsOneWidget);
  });

  testWidgets('paging: never from an empty search', (tester) async {
    await asPro();
    fake
      ..feedRows = 30
      ..searchRows = 0;
    await pumpHome(tester);
    await search(tester, 'nothing');
    await tester.pumpAndSettle();
    expect(find.text('0 RESULTS'), findsOneWidget);
    // Even if the position moves (iOS-style overscroll does this).
    final position = feedPosition(tester);
    position.jumpTo(10);
    await tester.pumpAndSettle();
    expect(fake.feedOffsets, ['0']);
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets('the controls slot is empty and one pill high at $scale', (
      tester,
    ) async {
      await pumpHome(tester, textScale: scale);
      expect(tester.widget<SizedBox>(feedSlot).child, isNull);
      final feed = find.byType(DesktopSectionStack);
      for (final gone in [
        find.byType(FilterPill),
        find.text('LATEST'),
        find.text('TOP'),
      ]) {
        expect(
          find.descendant(of: feed, matching: gone),
          findsNothing,
          reason: '$gone',
        );
      }

      // Exactly one pill high, one _gap under the top, header right below.
      final slot = tester.getRect(feedSlot);
      final area = tester.getRect(find.byKey(const ValueKey('feed-top-area')));
      expect(slot.top - area.top, closeTo(8, 0.01));
      expect(
        slot.height,
        closeTo(FilterPill.heightOf(tester.element(feedSlot)), 0.01),
      );
      expect(tester.getRect(feedHeader).top, closeTo(slot.bottom, 0.01));

      // And as high as a rendered pill, the Releases FILTERS toggle.
      await nav(tester, 'Releases');
      final toggle = find.byKey(const ValueKey('releases-filters-toggle'));
      expect(tester.getSize(toggle).height, closeTo(slot.height, 0.01));
    });
  }

  testWidgets('the header line is a header, each word read once', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpHome(tester);
    final node = tester.getSemantics(
      find.byKey(const ValueKey('feed-header-title')),
    );
    // Both words, once each, and nothing from the height reserve.
    final label = node.getSemanticsData().label;
    expect(RegExp('ENGINEERING FEED').allMatches(label), hasLength(1));
    expect(RegExp('29 ARTICLES').allMatches(label), hasLength(1));
    expect(label, isNot(contains('30 May 2026')));
    expect(label, isNot(contains('CRITICAL')));
    expect(find.bySemanticsLabel(RegExp('ENGINEERING FEED')), findsOneWidget);
    SemanticsNode? n = node;
    var isHeader = false;
    while (n != null && !isHeader) {
      isHeader = n.getSemanticsData().flagsCollection.isHeader;
      n = n.parent;
    }
    expect(isHeader, isTrue);
    handle.dispose();
  });
}
