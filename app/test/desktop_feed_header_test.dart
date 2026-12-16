// The desktop feed's fixed area, in the real HomeScreen. It has the table
// sections' collapsed shape (CLAUDE.md, "One divider position"): _gap, a
// pill-high row (LATEST / TOP), then the header band (_gap, the header line,
// _gap, the divider). So:
// - its divider and header line sit at the CVE, releases and versions
//   tables' y, at text scale 1.0 and 1.3;
// - the divider doesn't move between the feed's own states (loading, rows,
//   empty, error, searching, search results, search empty);
// - the grid and the list clip at the divider when scrolled;
// - LATEST is selected and TOP says "Coming soon".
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
import 'package:shiftfeed/theme/layout_notifier.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/widgets/article_card.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';
import 'package:shiftfeed/widgets/ocp_version_row.dart';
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

  void reset() {
    articles = _Articles.rows;
    holdFeed = null;
    holdSearch = null;
    searchRows = 3;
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
      case 'articles':
        if (_isSearch(url)) {
          await holdSearch?.future;
          rows = [for (var i = 0; i < searchRows; i++) _article(i)];
        } else {
          await holdFeed?.future;
          switch (articles) {
            case _Articles.rows:
              rows = [for (var i = 0; i < 29; i++) _article(i)];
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
  });

  setUp(fake.reset);

  /// [settle] false leaves held requests pending (the loading states).
  Future<void> pumpHome(
    WidgetTester tester, {
    double textScale = 1.0,
    double width = 1280,
    ViewMode mode = ViewMode.grid,
    bool settle = true,
  }) async {
    setSurface(tester, width, heightDp: 800);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => LayoutNotifier(initial: mode)),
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

  for (final mode in ViewMode.values) {
    testWidgets('the ${mode.name} clips its cards at the divider', (
      tester,
    ) async {
      await pumpHome(tester, mode: mode);
      final view = find.descendant(
        of: find.byType(DesktopSectionStack),
        matching: find.byType(mode == ViewMode.grid ? GridView : ListView),
      );
      expect(view, findsOneWidget);
      final dividerBottom = tester.getRect(dividerOf(feedHeader)).bottom;

      // The cards start one _gap under the divider.
      final first = tester.getRect(find.byType(ArticleCard).first);
      expect(first.top - dividerBottom, closeTo(8, 0.01));
      final viewRect = tester.getRect(view);
      expect(first.left - viewRect.left, 12);
      expect(viewRect.right - first.right, greaterThanOrEqualTo(12 - 0.01));

      await tester.drag(view, const Offset(0, -300));
      await tester.pumpAndSettle();

      // Some card now lies partly above the divider, so the clip is what
      // keeps it off the fixed area.
      final cards = find.byType(ArticleCard);
      final above = [
        for (var i = 0; i < cards.evaluate().length; i++)
          tester.getRect(cards.at(i)),
      ].where((r) => r.top < dividerBottom);
      expect(above, isNotEmpty, reason: 'nothing scrolled above the divider');

      final viewport = tester.renderObject<RenderViewportBase>(
        find.descendant(of: view, matching: find.byType(Viewport)),
      );
      expect(viewport.clipBehavior, isNot(Clip.none));
      final clipTop = viewport.localToGlobal(Offset.zero).dy;
      expect(clipTop, greaterThanOrEqualTo(dividerBottom - 0.01));
    });
  }

  testWidgets('LATEST is selected and TOP says Coming soon', (tester) async {
    await pumpHome(tester);
    final latest = find.byKey(const ValueKey('feed-sort-latest'));
    final top = find.byKey(const ValueKey('feed-sort-top'));
    expect(tester.widget<FilterPill>(latest).selected, isTrue);
    expect(tester.widget<FilterPill>(top).selected, isFalse);
    expect(find.text('LATEST'), findsOneWidget);

    // The pill row is exactly one pill high, one _gap under the band.
    final fixed = tester.getRect(
      find.byKey(const ValueKey('feed-fixed-area')),
    );
    final line = tester.getRect(feedHeader);
    expect(
      line.top - fixed.top,
      closeTo(8 + tester.getSize(latest).height, 0.01),
    );

    await tester.tap(top);
    await tester.pump();
    expect(find.text('Coming soon'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 3));
  });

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
