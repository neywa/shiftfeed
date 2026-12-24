// The desktop shell inside the real HomeScreen.
// - The CVE section: a detail opens in the centre column's nested Navigator,
//   and system back, the left nav and the LATEST CVES rows all act on it.
// - The Settings section: Settings and the screens it pushes (About) open
//   in the centre column's own Navigator, the same way.
// - The right panel: on every section, its filters lead to the feed, and the
//   760dp centre it leaves at 1280 still gets the table layouts.
//
// Supabase runs against a fake HTTP client, so this covers HomeScreen's
// actual wiring rather than a stand-in host.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/screens/about_screen.dart';
import 'package:shiftfeed/screens/bookmarks_screen.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/screens/home_screen.dart';
import 'package:shiftfeed/screens/releases_screen.dart';
import 'package:shiftfeed/screens/settings_screen.dart';
import 'package:shiftfeed/screens/submit_screen.dart';
import 'package:shiftfeed/screens/versions_screen.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/widgets/article_card.dart';
import 'package:shiftfeed/widgets/brand_title.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';
import 'package:shiftfeed/widgets/main_app_bar.dart';
import 'package:shiftfeed/widgets/ocp_version_row.dart';
import 'package:shiftfeed/widgets/source_icon.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'cve_test_support.dart';
import 'painted_text.dart';

Map<String, dynamic> _row(String id) => {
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

/// One `articles` row. Every row is on a release, so the Releases section
/// has rows too.
Map<String, dynamic> _article(int i) => {
  'id': '$i',
  'title': 'article $i',
  'url': 'https://example.com/$i',
  'source': i.isEven ? 'Istio Blog' : 'Tekton Blog',
  'tags': ['release', 'istio'],
  'published_at': '2026-12-01T00:00:00Z',
  'created_at': '2026-12-01T00:00:00Z',
};

/// Serves `cve_records`, `articles`, three `ocp_versions` rows and one
/// `cve_product_status` row, and
/// answers `[]` to everything else. The sidebar block asks for 4 CVEs, the
/// list for 50, a detail for one id.
class _FakeHttp extends http.BaseClient {
  final List<Uri> requests = [];
  bool failList = false;

  /// A CVE number search (`cve_id=ilike.…`) finds nothing.
  bool searchEmpty = false;

  /// The left panel's sources list (`fetchSources`, the `article_sources`
  /// view) gets 40 sources, more than the panel can show.
  bool manySources = false;

  Iterable<Uri> get _cves =>
      requests.where((u) => u.pathSegments.last == 'cve_records');
  List<Uri> get listRequests => [
    for (final u in _cves)
      if (u.queryParameters['limit'] == '50') u,
  ];

  /// Feed loads and searches: not the sidebar's `select=source` / `tags`.
  Iterable<Uri> get articleRequests => requests.where(
    (u) =>
        u.pathSegments.last == 'articles' && u.queryParameters['select'] == '*',
  );
  List<String> get detailRequests => [
    for (final u in _cves)
      if (u.queryParameters['cve_id'] case final String id
          when id.startsWith('eq.'))
        id.replaceFirst('eq.', ''),
  ];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = request.url;
    requests.add(url);
    var status = 200;
    var rows = <Map<String, dynamic>>[];
    if (url.pathSegments.last == 'cve_records') {
      final id = url.queryParameters['cve_id'];
      if (id != null && id.startsWith('ilike.')) {
        // A CVE number search on the list.
        rows = searchEmpty
            ? []
            : [_row('CVE-2026-1201'), _row('CVE-2026-1202')];
      } else if (id != null) {
        rows = [_row(id.replaceFirst('eq.', ''))];
      } else if (url.queryParameters['limit'] == '4') {
        // The sidebar's ids are deliberately not on the list's first page.
        rows = [for (var i = 1; i <= 4; i++) _row('CVE-2026-900$i')];
      } else if (failList) {
        status = 400;
      } else {
        // Keep this under 10 kB: past that, postgrest decodes in an isolate,
        // which never finishes under the test clock.
        rows = [for (var i = 1001; i <= 1025; i++) _row('CVE-2026-$i')];
      }
    }
    if (url.pathSegments.last == 'digests') rows = digestRows(url);
    if (url.pathSegments.last == 'articles') {
      // One short of the feed's page, so it never asks for a second one.
      // Enough to scroll, and under the 10 kB limit above.
      rows = [for (var i = 0; i < 29; i++) _article(i)];
    }
    if (url.pathSegments.last == 'article_sources') {
      // The sources list (`fetchSources`). By default the two sources of
      // the article rows above.
      rows = manySources
          ? [
              for (var i = 0; i < 40; i++)
                {'source': 'Source ${i.toString().padLeft(2, '0')}'},
            ]
          : [
              {'source': 'Istio Blog'},
              {'source': 'Tekton Blog'},
            ];
    }
    if (url.pathSegments.last == 'ocp_versions') {
      // So the mobile Versions tab has cards to measure.
      rows = [
        for (final (minor, latest) in [
          ('4.20', '4.20.8'),
          ('4.19', '4.19.21'),
          ('4.18', '4.18.30'),
        ])
          {
            'id': 'row-$minor',
            'minor_version': minor,
            'latest_stable': latest,
            'updated_at': '2026-12-08T00:00:00Z',
          },
      ];
    }
    if (url.pathSegments.last == 'cve_product_status') {
      rows = [
        {
          'cve_id': 'CVE-2026-1002',
          'family': 'OpenShift',
          'product': 'openshift',
          'stream': '4.20',
          'status': 'affected',
          'components': ['etcd'],
        },
      ];
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(status == 200 ? rows : {}))),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
  }
}

void main() {
  final fake = _FakeHttp();
  late List<MethodCall> platformCalls;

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

  setUp(() {
    fake.requests.clear();
    fake.failList = false;
    fake.searchEmpty = false;
    fake.manySources = false;
    platformCalls = [];
  });

  Future<void> pumpHome(
    WidgetTester tester, {
    double width = 1280,
    double height = 800,
    double textScale = 1.0,
    ThemeData? theme,
  }) async {
    setSurface(tester, width, heightDp: height);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platformCalls.add(call);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => ThemeNotifier(initial: ThemeMode.dark),
          ),
        ],
        child: host(const HomeScreen(), textScale: textScale, theme: theme),
      ),
    );
    await tester.pumpAndSettle();
  }

  int exits() =>
      platformCalls.where((c) => c.method == 'SystemNavigator.pop').length;

  final feed = find
      .byKey(const ValueKey('feed-header-title'))
      .hitTestable();
  // On desktop the sections have no AppBars: find them by type, and a
  // sub-page's Back by the shared header band's arrow.
  final list = find.byType(CveScreen).hitTestable();
  final headerBack = find.byKey(const ValueKey('desktop-header-back'));
  final detail = find.byType(CveDetailView).hitTestable();
  Finder detailOf(String id) => find.byWidgetPredicate(
    (w) => w is CveDetailView && w.cveId == id,
    skipOffstage: false,
  );

  Future<void> nav(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).hitTestable());
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Future<void> openRow(WidgetTester tester, {int index = 1}) async {
    await tester.tap(find.byType(CveRecordRow).at(index));
    await tester.pumpAndSettle();
  }

  testWidgets('a row opens its detail in the centre, beside the left nav', (
    tester,
  ) async {
    await pumpHome(tester);
    await nav(tester, 'CVE Alerts');
    expect(list, findsOneWidget);
    expect(headerBack, findsNothing);
    expect(find.byType(BackButton), findsNothing);

    await openRow(tester);
    expect(detail, findsOneWidget);
    expect(headerBack.hitTestable(), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(find.byType(BackButton), findsNothing);
    expect(tester.getRect(find.byType(CveDetailView)).left, 240);
    // The left nav is on screen and works.
    expect(find.text('All News').hitTestable(), findsOneWidget);
    await nav(tester, 'Saved');
    expect(find.byType(BookmarksScreen).hitTestable(), findsOneWidget);
    expect(headerBack, findsNothing, reason: 'Saved has no sub-page');
  });

  testWidgets('the header Back returns to the list as it was', (tester) async {
    await pumpHome(tester);
    await nav(tester, 'CVE Alerts');
    await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterPill, 'CVE ID'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterPill, 'HIGH'));
    await tester.pumpAndSettle();
    final requests = fake.listRequests.length;

    await tester.drag(find.byType(CveRecordRow).at(2), const Offset(0, -250));
    await tester.pumpAndSettle();
    double top() => tester.getRect(find.text('CVE-2026-1008')).top;
    final before = top();
    await tester.tap(find.text('CVE-2026-1008'));
    await tester.pumpAndSettle();
    expect(detail, findsOneWidget);

    await tester.tap(headerBack);
    await tester.pumpAndSettle();
    expect(detail, findsNothing);
    expect(headerBack, findsNothing);
    expect(top(), before);
    expect(fake.listRequests, hasLength(requests), reason: 'no reload');
    for (final label in ['CVE ID', 'HIGH']) {
      expect(
        tester
            .widget<FilterPill>(find.widgetWithText(FilterPill, label))
            .selected,
        isTrue,
      );
    }
  });

  testWidgets('one system back shows the list, a second the feed', (
    tester,
  ) async {
    await pumpHome(tester);
    await nav(tester, 'CVE Alerts');
    await openRow(tester);
    expect(headerBack, findsOneWidget);

    await back(tester);
    expect(detail, findsNothing);
    expect(list, findsOneWidget);
    expect(feed, findsNothing);
    expect(headerBack, findsNothing, reason: 'the arrow follows the stack');

    await back(tester);
    expect(feed, findsOneWidget);
    expect(list, findsNothing);
    expect(exits(), 0);
  });

  testWidgets('back from Releases leaves a hidden CVE detail open', (
    tester,
  ) async {
    await pumpHome(tester);
    await nav(tester, 'CVE Alerts');
    await openRow(tester);
    await nav(tester, 'Releases');

    await back(tester);
    expect(feed, findsOneWidget);
    expect(detailOf('CVE-2026-1002'), findsOneWidget);

    await nav(tester, 'CVE Alerts');
    expect(detail, findsOneWidget);
    expect(exits(), 0);
  });

  testWidgets('CVE Alerts clicked again returns to the list', (tester) async {
    await pumpHome(tester);
    await nav(tester, 'CVE Alerts');
    await openRow(tester);
    await nav(tester, 'CVE Alerts');
    expect(detail, findsNothing);
    expect(list, findsOneWidget);
  });

  testWidgets('a LATEST CVES row opens that detail over the list, once', (
    tester,
  ) async {
    await pumpHome(tester);
    // First visit: the section's Navigator doesn't exist yet.
    expect(find.byType(CveScreen, skipOffstage: false), findsNothing);
    await tester.tap(find.text('CVE-2026-9003'));
    await tester.pumpAndSettle();
    expect(detail, findsOneWidget);
    expect(detailOf('CVE-2026-9003'), findsOneWidget);
    expect(fake.detailRequests, ['CVE-2026-9003']);
    expect(find.text('All News').hitTestable(), findsOneWidget);

    // Leave it open and pick another: it replaces the first.
    await nav(tester, 'All News');
    await tester.tap(find.text('CVE-2026-9001').hitTestable());
    await tester.pumpAndSettle();
    expect(detailOf('CVE-2026-9001'), findsOneWidget);
    expect(detailOf('CVE-2026-9003'), findsNothing);
    expect(fake.detailRequests, ['CVE-2026-9003', 'CVE-2026-9001']);

    await back(tester);
    expect(list, findsOneWidget);
    expect(detail, findsNothing);
  });

  testWidgets('VIEW ALL leaves the section\'s stack as it was', (
    tester,
  ) async {
    await pumpHome(tester);
    await nav(tester, 'CVE Alerts');
    await openRow(tester);
    await nav(tester, 'All News');
    await nav(tester, 'LATEST CVES');
    expect(detail, findsOneWidget);
  });

  // The nested Navigator's first route has to see isActive change, or the
  // revisit reload never runs.
  testWidgets('a revisit still reaches the list inside the Navigator', (
    tester,
  ) async {
    fake.failList = true;
    await pumpHome(tester);
    await nav(tester, 'CVE Alerts');
    expect(find.text("Couldn't load CVEs"), findsOneWidget);
    expect(fake.listRequests, hasLength(1));

    fake.failList = false;
    await nav(tester, 'All News');
    expect(fake.listRequests, hasLength(1));
    await nav(tester, 'CVE Alerts');
    expect(fake.listRequests, hasLength(2));
    expect(find.byType(CveRecordRow), findsWidgets);
  });

  // Android drops a back press the app says it won't handle.
  testWidgets('back stays the app\'s after a detail closes', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpHome(tester);
    bool handlesBack() =>
        platformCalls
                .lastWhere(
                  (c) =>
                      c.method == 'SystemNavigator.setFrameworkHandlesBack',
                )
                .arguments
            as bool;

    await nav(tester, 'CVE Alerts');
    expect(handlesBack(), isTrue);
    await openRow(tester);
    await back(tester);
    expect(list, findsOneWidget);
    expect(handlesBack(), isTrue);
    await back(tester);
    expect(handlesBack(), isFalse);
  });

  testWidgets('LATEST RELEASES asks for 3 rows without OpenShift', (
    tester,
  ) async {
    fake.requests.clear();
    await pumpHome(tester);
    // The sidebar's query: the releases overlap and a limit of 3. The
    // Releases section isn't built yet, so it is the only releases query.
    final sidebar = [
      for (final u in fake.articleRequests)
        if (u.queryParameters['tags'] == 'ov.{"release","layered-release"}')
          u,
    ];
    expect(sidebar, hasLength(1));
    expect(sidebar.single.queryParameters['limit'], '3');
    expect(sidebar.single.queryParameters['source'], 'neq.OCP Versions');
  });

  group('header search', () {
    Finder field(String mode) =>
        find.byKey(ValueKey('desktop-search-$mode'));
    TextField tf(WidgetTester tester, String mode) =>
        tester.widget<TextField>(field(mode));
    const cveHint = 'Search CVE number, e.g. 2026-1234';
    const feedHint = 'Search articles or #tag...';
    const noneHint = 'No search on this screen';
    const cveBackHint = 'Go back to the list to search';

    /// Types into the CVE field. The first pump builds the frame in which
    /// CveScreen sees the new searchQuery and starts its debounce.
    Future<void> searchCves(WidgetTester tester, String text) async {
      await tester.enterText(field('cves'), text);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
    }

    testWidgets('a. enabled on the feed and CVEs, each with its hint; '
        'disabled on Releases', (tester) async {
      await pumpHome(tester);
      expect(tf(tester, 'feed').enabled, isTrue);
      expect(tf(tester, 'feed').decoration!.hintText, feedHint);

      await nav(tester, 'CVE Alerts');
      expect(field('feed'), findsNothing);
      expect(tf(tester, 'cves').enabled, isTrue);
      expect(tf(tester, 'cves').decoration!.hintText, cveHint);

      await nav(tester, 'Releases');
      expect(field('cves'), findsNothing);
      // Its own field, not a disabled feed field.
      expect(field('feed'), findsNothing);
      expect(tf(tester, 'none').enabled, isFalse);
      expect(tf(tester, 'none').decoration!.hintText, noneHint);
    });

    testWidgets('b. typing on CVEs makes one cve_id ilike request after '
        '300 ms, and no article search', (tester) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      fake.requests.clear();

      await tester.enterText(field('cves'), '2026-12');
      // This frame hands CveScreen the new searchQuery; its debounce
      // starts here.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 299));
      expect(fake.listRequests, isEmpty, reason: 'nothing before 300 ms');
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pumpAndSettle();
      expect(fake.listRequests, hasLength(1));
      expect(
        fake.listRequests.single.queryParameters['cve_id'],
        'ilike.%2026-12%',
      );
      expect(fake.articleRequests, isEmpty);
      expect(find.text('CVE-2026-1201').hitTestable(), findsOneWidget);
    });

    testWidgets('c. feed text and CVE text are independent across '
        'section switches', (tester) async {
      await pumpHome(tester);
      await tester.enterText(field('feed'), 'kube');
      // Past the feed search's 400 ms debounce.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      await nav(tester, 'CVE Alerts');
      expect(tf(tester, 'cves').controller!.text, isEmpty);
      await searchCves(tester, '2026-12');

      await nav(tester, 'All News');
      expect(tf(tester, 'feed').controller!.text, 'kube');
      await nav(tester, 'CVE Alerts');
      expect(tf(tester, 'cves').controller!.text, '2026-12');
      // Clicked again while current: pops to the list, keeps the text.
      await nav(tester, 'CVE Alerts');
      expect(tf(tester, 'cves').controller!.text, '2026-12');
      expect(find.text('CVE-2026-1201').hitTestable(), findsOneWidget);
    });

    testWidgets('d. a detail disables the field and keeps its text; Back '
        're-enables it over the searched list', (tester) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      await searchCves(tester, '2026-12');
      final requests = fake.listRequests.length;

      await tester.tap(find.text('CVE-2026-1201').hitTestable());
      await tester.pumpAndSettle();
      expect(detail, findsOneWidget);
      expect(tf(tester, 'cves').enabled, isFalse);
      expect(tf(tester, 'cves').controller!.text, '2026-12');

      await tester.tap(headerBack);
      await tester.pumpAndSettle();
      expect(detail, findsNothing);
      expect(tf(tester, 'cves').enabled, isTrue);
      expect(tf(tester, 'cves').controller!.text, '2026-12');
      expect(find.text('CVE-2026-1201').hitTestable(), findsOneWidget);
      expect(fake.listRequests, hasLength(requests), reason: 'no reload');
    });

    testWidgets('d2. a LATEST CVES row keeps the search under the detail', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      await searchCves(tester, '2026-12');
      await nav(tester, 'All News');

      await tester.tap(find.text('CVE-2026-9003').hitTestable());
      await tester.pumpAndSettle();
      expect(detailOf('CVE-2026-9003'), findsOneWidget);
      expect(tf(tester, 'cves').enabled, isFalse);
      expect(tf(tester, 'cves').controller!.text, '2026-12');

      await back(tester);
      expect(list, findsOneWidget);
      expect(tf(tester, 'cves').enabled, isTrue);
      expect(find.text('CVE-2026-1201').hitTestable(), findsOneWidget);
      expect(
        fake.listRequests.last.queryParameters['cve_id'],
        'ilike.%2026-12%',
      );
    });

    testWidgets('e. no match offers Clear search, which empties the header '
        'field and refetches without cve_id', (tester) async {
      fake.searchEmpty = true;
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      await searchCves(tester, '9999');
      expect(find.text('No CVEs match "9999"'), findsOneWidget);

      final requests = fake.listRequests.length;
      await tester.tap(find.widgetWithText(OutlinedButton, 'Clear search'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(tf(tester, 'cves').controller!.text, isEmpty);
      expect(fake.listRequests, hasLength(requests + 1));
      expect(
        fake.listRequests.last.queryParameters.containsKey('cve_id'),
        isFalse,
      );
      expect(find.text('CVE-2026-1001').hitTestable(), findsOneWidget);
    });

    // The four looks. Every colour is a theme helper's or kRed.
    final box = find.byKey(const ValueKey('desktop-search-box'));
    BoxDecoration fillOf(WidgetTester t) =>
        t.widget<Container>(box).decoration! as BoxDecoration;
    BorderSide sideOf(WidgetTester t) =>
        ((t.widget<Container>(box).foregroundDecoration! as BoxDecoration)
                    .border!
                as Border)
            .top;
    Color? iconOf(WidgetTester t) =>
        t.widget<Icon>(find.byKey(const ValueKey('desktop-search-icon'))).color;
    bool isRed(WidgetTester t) => sideOf(t).color == kRed;
    Future<void> unfocus(WidgetTester t) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
    }

    for (final light in [false, true]) {
      final name = light ? 'light' : 'dark';
      final surface = light ? kLightSurface : kSurface;
      final bg = light ? kLightBg : kBg;
      final secondary = light ? kLightTextSecondary : kTextSecondary;
      final primary = light ? kLightTextPrimary : kTextPrimary;
      final muted = light ? kLightTextMuted : kTextMuted;
      final hairline = light ? kLightBorder : kBorder;

      /// [mode]'s field looks enabled: Ready, or Searching when [red].
      void expectEnabled(WidgetTester t, String mode, String hint, bool red) {
        final why = '$name $mode red=$red';
        expect(tf(t, mode).enabled, isTrue, reason: why);
        expect(fillOf(t).color, surface, reason: why);
        expect(sideOf(t).color, red ? kRed : secondary, reason: why);
        expect(sideOf(t).width, red ? 2 : 1, reason: why);
        expect(iconOf(t), secondary, reason: why);
        expect(tf(t, mode).decoration!.hintText, hint, reason: why);
        expect(tf(t, mode).decoration!.hintStyle!.color, secondary);
        expect(tf(t, mode).style!.color, primary, reason: why);
      }

      /// [mode]'s field looks disabled (states 3 and 4).
      void expectDisabled(WidgetTester t, String mode, String hint) {
        final why = '$name $mode disabled';
        expect(tf(t, mode).enabled, isFalse, reason: why);
        expect(fillOf(t).color, bg, reason: why);
        expect(sideOf(t).color, hairline, reason: why);
        expect(sideOf(t).width, 1, reason: why);
        expect(iconOf(t), muted, reason: why);
        expect(tf(t, mode).decoration!.hintText, hint, reason: why);
        expect(tf(t, mode).decoration!.hintStyle!.color, secondary);
        expect(tf(t, mode).style!.color, secondary, reason: why);
        expect(find.byTooltip('Clear search'), findsNothing, reason: why);
      }

      testWidgets('g. $name: Ready on the feed and CVEs, No search here '
          'everywhere else', (tester) async {
        await pumpHome(tester, theme: light ? lightTheme() : appTheme());
        expectEnabled(tester, 'feed', feedHint, false);
        await nav(tester, 'CVE Alerts');
        expectEnabled(tester, 'cves', cveHint, false);
        for (final section in [
          'The Daily Shift',
          'OCP Versions',
          'Releases',
          'Saved',
          'Submit a Link',
          'Settings',
        ]) {
          await nav(tester, section);
          expectDisabled(tester, 'none', noneHint);
          expect(tf(tester, 'none').controller?.text ?? '', isEmpty);
        }
      });

      testWidgets('h. $name: red on focus, kept with text after unfocus, '
          'gone after clear and unfocus', (tester) async {
        await pumpHome(tester, theme: light ? lightTheme() : appTheme());
        await tester.tap(field('feed'));
        await tester.pump();
        expectEnabled(tester, 'feed', feedHint, true);
        await unfocus(tester);
        expectEnabled(tester, 'feed', feedHint, false);

        await tester.enterText(field('feed'), 'kube');
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        expectEnabled(tester, 'feed', feedHint, true);
        await unfocus(tester);
        expectEnabled(tester, 'feed', feedHint, true);
        expect(find.byTooltip('Clear search'), findsOneWidget);
        // The clear button is textSecondaryOf.
        expect(
          tester
              .widget<Icon>(
                find.descendant(
                  of: find.byTooltip('Clear search'),
                  matching: find.byIcon(Icons.clear),
                ),
              )
              .color,
          secondary,
        );

        await tester.tap(find.byTooltip('Clear search'));
        await tester.pumpAndSettle();
        await unfocus(tester);
        expect(tf(tester, 'feed').controller!.text, isEmpty);
        expectEnabled(tester, 'feed', feedHint, false);
      });

      testWidgets('i. $name: a CVE detail over a typed search is grey with '
          'the text kept; Back makes it red again', (tester) async {
        await pumpHome(tester, theme: light ? lightTheme() : appTheme());
        await nav(tester, 'CVE Alerts');
        await tester.tap(field('cves'));
        await tester.pump();
        expectEnabled(tester, 'cves', cveHint, true);
        await searchCves(tester, '2026-12');

        await tester.tap(find.text('CVE-2026-1201').hitTestable());
        await tester.pumpAndSettle();
        expect(detail, findsOneWidget);
        expectDisabled(tester, 'cves', cveBackHint);
        expect(isRed(tester), isFalse);
        expect(tf(tester, 'cves').controller!.text, '2026-12');

        await tester.tap(headerBack);
        await tester.pumpAndSettle();
        expectEnabled(tester, 'cves', cveHint, true);
      });

      testWidgets('j. $name: a CVE detail with no search says go back', (
        tester,
      ) async {
        await pumpHome(tester, theme: light ? lightTheme() : appTheme());
        await nav(tester, 'CVE Alerts');
        await openRow(tester);
        expectDisabled(tester, 'cves', cveBackHint);
      });
    }

    testWidgets('k. focus does not follow a section switch', (tester) async {
      await pumpHome(tester);
      for (final section in ['CVE Alerts', 'Releases']) {
        await nav(tester, 'All News');
        await tester.tap(field('feed'));
        await tester.pump();
        expect(tf(tester, 'feed').focusNode!.hasFocus, isTrue);
        expect(isRed(tester), isTrue);

        await nav(tester, section);
        final mode = section == 'CVE Alerts' ? 'cves' : 'none';
        expect(tf(tester, mode).focusNode!.hasFocus, isFalse, reason: section);
        expect(
          tester
              .widget<EditableText>(
                find.descendant(
                  of: field(mode),
                  matching: find.byType(EditableText),
                ),
              )
              .focusNode
              .hasFocus,
          isFalse,
          reason: section,
        );
        expect(isRed(tester), isFalse, reason: section);
      }
    });

    testWidgets('l. the feed text and query survive Releases', (tester) async {
      await pumpHome(tester);
      await tester.enterText(field('feed'), 'kube');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      int searches() =>
          fake.articleRequests.where((u) => '$u'.contains('kube')).length;
      final before = searches();
      expect(before, greaterThan(0), reason: 'the feed searched');

      await nav(tester, 'Releases');
      expect(find.text('kube'), findsNothing, reason: 'not shown here');
      await nav(tester, 'All News');
      expect(tf(tester, 'feed').controller!.text, 'kube');
      expect(find.byTooltip('Clear search'), findsOneWidget);
      expect(isRed(tester), isTrue);
      expect(searches(), before, reason: 'the query was kept, not re-run');
    });

    testWidgets('m. clearing within the debounce sends no search', (
      tester,
    ) async {
      await pumpHome(tester);
      int searches() =>
          fake.articleRequests.where((u) => '$u'.contains('kube')).length;

      await tester.enterText(field('feed'), 'kube');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump();
      // Past the feed search's 400 ms debounce.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      expect(searches(), 0, reason: 'the cancelled search never ran');
      expect(tf(tester, 'feed').controller!.text, isEmpty);
      // The normal feed: a count of articles, not of results.
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('feed-header-count')))
            .data,
        endsWith('ARTICLES'),
      );
      await unfocus(tester);
      expect(isRed(tester), isFalse);
    });

    testWidgets('f. mobile: one back closes only the CVE search; the next '
        'is not swallowed by the feed search left open', (tester) async {
      await pumpHome(tester, width: 384);
      await tester.tap(find.byTooltip('Search').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text(feedHint), findsOneWidget, reason: 'feed search open');

      await tester.tap(find.text('CVEs').hitTestable().last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Search').hitTestable());
      await tester.pumpAndSettle();
      final cveField = find.byKey(const ValueKey('cve-search-field'));
      expect(cveField.hitTestable(), findsOneWidget);

      await back(tester);
      expect(cveField, findsNothing, reason: 'the CVE search closed');
      expect(find.byType(MainAppBar).hitTestable(), findsOneWidget);
      expect(exits(), 0);

      await back(tester);
      expect(exits(), 1, reason: 'not swallowed by the feed search');

      // The feed search was never closed by a back on another tab.
      await tester.tap(find.text('Feed').hitTestable().last);
      await tester.pumpAndSettle();
      // (Not hitTestable: the EditableText sits over its hint.)
      expect(find.text(feedHint), findsOneWidget);
      expect(find.byKey(const ValueKey('cve-search-field')), findsNothing);
    });
  });

  group('settings section', () {
    const panel = ValueKey('desktop-right-sidebar');
    final settings = find.byType(SettingsScreen).hitTestable();
    final about = find.byType(AboutScreen).hitTestable();

    /// The About row sits at the bottom of the Settings list.
    Future<void> openAbout(WidgetTester tester) async {
      final row = find.descendant(
        of: find.byType(SettingsScreen),
        matching: find.text('About'),
      );
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find
            .descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      // scrollUntilVisible stops once the row is built, which can be in the
      // cache extent just past the window's bottom edge.
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
    }

    /// Whether the left nav marks [label] as the current item (its red
    /// left border).
    bool navSelected(WidgetTester tester, String label) {
      final box = tester.widget<Container>(
        find
            .ancestor(
              of: find.text(label).hitTestable(),
              matching: find.byType(Container),
            )
            .first,
      );
      final border = (box.decoration! as BoxDecoration).border! as Border;
      return border.left.color == kRed;
    }

    testWidgets('opens in the centre, beside both sidebars, without an arrow', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'Settings');
      expect(settings, findsOneWidget);
      expect(headerBack, findsNothing);
      expect(find.byType(BackButton), findsNothing);
      expect(tester.getRect(find.byType(SettingsScreen)).left, 240);
      expect(find.text('All News').hitTestable(), findsOneWidget);
      expect(find.byKey(panel), findsOneWidget);
      expect(navSelected(tester, 'Settings'), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('About opens inside it; back twice reaches the feed', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'Settings');
      await openAbout(tester);
      expect(about, findsOneWidget);
      expect(headerBack.hitTestable(), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);
      expect(tester.getRect(find.byType(AboutScreen)).left, 240);
      expect(find.text('All News').hitTestable(), findsOneWidget);
      expect(find.byKey(panel), findsOneWidget);

      await back(tester);
      expect(about, findsNothing);
      expect(settings, findsOneWidget);
      expect(feed, findsNothing);
      expect(headerBack, findsNothing);

      await back(tester);
      expect(feed, findsOneWidget);
      expect(settings, findsNothing);
      expect(exits(), 0);
    });

    testWidgets('the header Back returns to Settings', (tester) async {
      await pumpHome(tester);
      await nav(tester, 'Settings');
      await openAbout(tester);
      await tester.tap(headerBack);
      await tester.pumpAndSettle();
      expect(settings, findsOneWidget);
      expect(about, findsNothing);
      expect(headerBack, findsNothing);
    });

    testWidgets('Settings clicked again returns from About to Settings', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'Settings');
      await openAbout(tester);
      await nav(tester, 'Settings');
      expect(about, findsNothing);
      expect(settings, findsOneWidget);
    });

    testWidgets('back from another section leaves a hidden About open', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'Settings');
      await openAbout(tester);
      await nav(tester, 'Releases');
      await back(tester);
      expect(feed, findsOneWidget);
      await nav(tester, 'Settings');
      expect(about, findsOneWidget);
    });

    /// The InkWell of the left nav item labelled [label].
    Rect navItemRect(WidgetTester tester, String label) => tester.getRect(
      find
          .ancestor(
            of: find.text(label).hitTestable(),
            matching: find.byType(InkWell),
          )
          .first,
    );

    for (final scale in [1.0, 1.3]) {
      testWidgets(
        'no gear in the header band; Settings sits below Submit a Link '
        '(text scale $scale)',
        (tester) async {
          await pumpHome(tester, textScale: scale);
          final band = find.byKey(const ValueKey('desktop-header-band'));
          void expectNoGear(String where) {
            expect(
              find.descendant(
                of: band,
                matching: find.byWidgetPredicate(
                  (w) => w is IconButton && w.tooltip == 'Settings',
                ),
              ),
              findsNothing,
              reason: where,
            );
            expect(
              find.descendant(of: band, matching: find.byIcon(Icons.settings)),
              findsNothing,
              reason: where,
            );
          }

          expect(feed, findsOneWidget);
          expectNoGear('All News');

          final submit = navItemRect(tester, 'Submit a Link');
          final item = navItemRect(tester, 'Settings');
          final sources = tester.getRect(find.text('SOURCES'));
          expect(item.top, moreOrLessEquals(submit.bottom, epsilon: 0.5));
          expect(submit.bottom, lessThanOrEqualTo(sources.top));
          expect(item.bottom, lessThanOrEqualTo(sources.top));

          // Settings last: on it, its own Submit a Link row is a second
          // hit-testable 'Submit a Link'.
          for (final label in [
            'The Daily Shift',
            'OCP Versions',
            'CVE Alerts',
            'Releases',
            'Saved',
            'Submit a Link',
            'Settings',
          ]) {
            await nav(tester, label);
            expect(navSelected(tester, label), isTrue, reason: label);
            expectNoGear(label);
          }
          expect(settings, findsOneWidget);
        },
      );
    }

    testWidgets('a long sources list scrolls with the menu, as one column', (
      tester,
    ) async {
      fake.manySources = true;
      await pumpHome(tester);
      final before = navItemRect(tester, 'Settings');
      final last = find.text('Source 39');
      expect(last.hitTestable(), findsNothing, reason: 'below the window');
      final sourceTop = tester.getRect(find.text('Source 00')).top;
      await tester.drag(find.text('Source 03'), const Offset(0, -150));
      await tester.pumpAndSettle();
      final moved = sourceTop - tester.getRect(find.text('Source 00')).top;
      expect(moved, greaterThan(100));
      expect(
        before.top - navItemRect(tester, 'Settings').top,
        closeTo(moved, 0.5),
        reason: 'the menu moves with the sources',
      );
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      expect(last.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    group('LINKS block', () {
      const docsUrl =
          'https://docs.redhat.com/en/documentation/openshift_container_platform';
      final links = find.byKey(const ValueKey('left-panel-links'));
      Finder linkRow(int i) => find.byKey(ValueKey('left-panel-link-$i'));

      testWidgets('shows on every section, lined up with SOURCES', (
        tester,
      ) async {
        fake.manySources = true;
        await pumpHome(tester);
        for (final label in [
          'All News',
          'The Daily Shift',
          'OCP Versions',
          'CVE Alerts',
          'Releases',
          'Saved',
          'Submit a Link',
          'Settings',
        ]) {
          await nav(tester, label);
          // Below the 40 sources: the page scrolls to it on every section.
          await tester.ensureVisible(linkRow(1));
          await tester.pumpAndSettle();
          expect(linkRow(1).hitTestable(), findsOneWidget, reason: label);
          expect(find.text('LINKS').hitTestable(), findsOneWidget);
          await tester.ensureVisible(find.text('All News'));
          await tester.pumpAndSettle();
        }
        await nav(tester, 'All News');
        final favicon = tester.getRect(
          find
              .descendant(
                of: find
                    .ancestor(
                      of: find.text('Source 00'),
                      matching: find.byType(InkWell),
                    )
                    .first,
                // 'Source 00' has no favicon entry: its icon is the
                // neutral one, so find the SourceIcon, not an Image.
                matching: find.byType(SourceIcon),
              )
              .first,
        );
        final sourceLabel = tester.getRect(find.text('Source 00'));
        for (final (icon, label) in [
          (Icons.menu_book_outlined, 'OpenShift Documentation'),
          (Icons.article_outlined, 'Red Hat Blog'),
        ]) {
          final iconRect = tester.getRect(
            find.descendant(of: links, matching: find.byIcon(icon)),
          );
          final labelRect = tester.getRect(
            find.descendant(of: links, matching: find.text(label)),
          );
          expect(iconRect.left, closeTo(favicon.left, 0.5), reason: label);
          expect(iconRect.width, closeTo(favicon.width, 0.5), reason: label);
          expect(
            labelRect.left,
            closeTo(sourceLabel.left, 0.5),
            reason: label,
          );
        }
      });

      testWidgets('a link row changes no section, source or search', (
        tester,
      ) async {
        fake.manySources = true;
        await pumpHome(tester);
        await nav(tester, 'Source 01');
        final selected = tester.widget<Container>(
          find
              .ancestor(
                of: find.text('Source 01'),
                matching: find.byType(Container),
              )
              .first,
        );
        final requests = fake.articleRequests.length;
        await tester.ensureVisible(links);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(of: links, matching: find.text('Red Hat Blog')),
        );
        await tester.pumpAndSettle();
        // The heading may have scrolled away: the feed is the page showing.
        expect(
          find.byKey(const ValueKey('feed-header-title'), skipOffstage: false),
          findsOneWidget,
          reason: 'still on the feed',
        );
        expect(find.byType(ArticleCard).hitTestable(), findsWidgets);
        expect(
          tester
              .widget<Container>(
                find
                    .ancestor(
                      of: find.text('Source 01'),
                      matching: find.byType(Container),
                    )
                    .first,
              )
              .decoration,
          selected.decoration,
          reason: 'the source stays selected',
        );
        expect(fake.articleRequests.length, requests, reason: 'no reload');
      });

      for (final (width, height, scale) in [
        (1280.0, 800.0, 1.0),
        (900.0, 600.0, 1.0),
        (900.0, 600.0, 1.3),
      ]) {
        testWidgets(
          '${width.toInt()}x${height.toInt()}, text scale $scale: '
          'menu, SOURCES, LINKS in one column, LINKS last',
          (tester) async {
            fake.manySources = true;
            await pumpHome(
              tester,
              width: width,
              height: height,
              textScale: scale,
            );
            expect(tester.takeException(), isNull);
            expect(
              tester.getRect(find.text('SOURCES')).top,
              greaterThan(navItemRect(tester, 'Settings').bottom),
            );
            expect(links.hitTestable(), findsNothing, reason: 'not pinned');
            final lastSource = tester.getRect(
              find
                  .ancestor(
                    of: find.text('Source 39'),
                    matching: find.byType(InkWell),
                  )
                  .first,
            );
            expect(
              tester.getRect(links).top,
              closeTo(lastSource.bottom, 0.5),
              reason: 'right below the last source, at any window height',
            );
            await tester.ensureVisible(links);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            for (var i = 0; i < 2; i++) {
              expect(linkRow(i).hitTestable(), findsOneWidget, reason: '$i');
              expect(
                tester.getRect(linkRow(i)).bottom,
                lessThanOrEqualTo(height + 0.5),
              );
            }
          },
        );
      }

      testWidgets('Settings has no Links card on desktop; About stays', (
        tester,
      ) async {
        await pumpHome(tester);
        await nav(tester, 'Settings');
        Finder inSettings(String text) => find.descendant(
          of: find.byType(SettingsScreen),
          matching: find.text(text),
          skipOffstage: false,
        );
        await tester.scrollUntilVisible(
          inSettings('About'),
          200,
          scrollable: find
              .descendant(
                of: find.byType(SettingsScreen),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(inSettings('Links'), findsNothing);
        expect(inSettings('OpenShift Documentation'), findsNothing);
        expect(
          find.descendant(
            of: find.byType(SettingsScreen),
            matching: find.byIcon(Icons.open_in_browser),
            skipOffstage: false,
          ),
          findsNothing,
        );
        expect(inSettings('About'), findsOneWidget);
      });

      testWidgets('nor a Sources card; About follows at the normal gap', (
        tester,
      ) async {
        await pumpHome(tester, height: 2000);
        await nav(tester, 'Settings');
        Finder inSettings(Finder f) =>
            find.descendant(of: find.byType(SettingsScreen), matching: f);
        expect(inSettings(find.text('Sources')), findsNothing);
        expect(
          find.byKey(const ValueKey('settings-sources-card')),
          findsNothing,
        );
        final cards = inSettings(find.byType(Card));
        final n = cards.evaluate().length;
        expect(
          find.descendant(of: cards.at(n - 1), matching: find.text('About')),
          findsOneWidget,
        );
        expect(
          tester.getRect(cards.at(n - 1)).top -
              tester.getRect(cards.at(n - 2)).bottom,
          closeTo(8, 0.01),
        );
      });

      testWidgets('an 899dp window keeps the Sources card', (tester) async {
        await pumpHome(tester, width: 899, height: 4000);
        await nav(tester, 'Settings');
        expect(find.text('Sources').hitTestable(), findsOneWidget);
        expect(
          find.byKey(const ValueKey('settings-sources-card')).hitTestable(),
          findsOneWidget,
        );
      });

      testWidgets('mobile: Settings keeps both links, with the new docs url', (
        tester,
      ) async {
        setSurface(tester, 400, heightDp: 800);
        final opened = <String>[];
        await tester.pumpWidget(
          host(SettingsScreen(isTab: false, onOpenUrl: opened.add)),
        );
        await tester.pumpAndSettle();
        final docs = find.text('OpenShift Documentation');
        await tester.scrollUntilVisible(
          docs,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(docs);
        await tester.pumpAndSettle();
        expect(find.text('Links'), findsOneWidget);
        expect(find.byIcon(Icons.open_in_browser), findsNWidgets(2));
        await tester.tap(docs);
        await tester.pump();
        expect(opened, [docsUrl]);
      });
    });

    testWidgets('its Submit a Link row switches to the Submit section', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'Settings');
      await tester.tap(
        find.descendant(
          of: find.byType(SettingsScreen),
          matching: find.text('Submit a Link'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SubmitScreen).hitTestable(), findsOneWidget);
      expect(settings, findsNothing);
      expect(headerBack, findsNothing, reason: 'not pushed');
      expect(find.byType(BackButton), findsNothing, reason: 'not pushed');
      expect(navSelected(tester, 'Submit a Link'), isTrue);
      expect(navSelected(tester, 'Settings'), isFalse);
    });

    testWidgets('Settings and About cards span the centre column at 1920', (
      tester,
    ) async {
      await pumpHome(tester, width: 1920, height: 1080);
      await nav(tester, 'Settings');
      Rect cardOf(Finder screen, String text) => tester.getRect(
        find
            .ancestor(
              of: find.descendant(of: screen, matching: find.text(text)),
              matching: find.byType(Card),
            )
            .first,
      );
      // Each card spans its screen (the centre column) minus the list's
      // 16dp padding on each side, like the other sections.
      void expectSpans(Rect card, Rect column) {
        expect(card.left, closeTo(column.left + 16, 0.5));
        expect(card.right, closeTo(column.right - 16, 0.5));
      }

      final settingsColumn = tester.getRect(find.byType(SettingsScreen));
      // The centre is 1920 - 240 - 280 = 1400 wide.
      expect(settingsColumn.width, 1920 - 240 - 280);
      expectSpans(
        cardOf(find.byType(SettingsScreen), 'Submit a Link'),
        settingsColumn,
      );

      await openAbout(tester);
      final aboutColumn = tester.getRect(find.byType(AboutScreen));
      expect(aboutColumn, settingsColumn);
      expectSpans(cardOf(find.byType(AboutScreen), 'ShiftFeed'), aboutColumn);
    });

    // Settings' sheets keep showModalBottomSheet's default (the nearest
    // Navigator), so they open over the centre column only, and back closes
    // one before it leaves the section.
    testWidgets('a sheet from Settings stays in the centre; back closes it', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'Settings');
      showModalBottomSheet<void>(
        context: tester.element(find.byType(SettingsScreen)),
        builder: (_) => const SizedBox(height: 100, child: Text('a sheet')),
      );
      await tester.pumpAndSettle();
      final sheet = find.text('a sheet').hitTestable();
      expect(sheet, findsOneWidget);
      // canPop() is true under a sheet, but a sheet is no page.
      expect(headerBack, findsNothing, reason: 'no Back over a sheet');
      final rect = tester.getRect(find.byType(BottomSheet));
      expect(rect.left, greaterThanOrEqualTo(240));
      expect(rect.right, lessThanOrEqualTo(1280 - 280));
      expect(find.text('All News').hitTestable(), findsOneWidget);

      await back(tester);
      expect(sheet, findsNothing);
      expect(settings, findsOneWidget);
      await back(tester);
      expect(feed, findsOneWidget);
    });

    // Where the About contact row's copy fallback lands: the app's one
    // ScaffoldMessenger presents in root scaffolds only, so the snackbar
    // spans the whole window under the shell, not the centre column.
    testWidgets('a snackbar from About shows across the window', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'Settings');
      await openAbout(tester);
      ScaffoldMessenger.of(
        tester.element(find.byType(AboutScreen)),
      ).showSnackBar(const SnackBar(content: Text('copied')));
      await tester.pumpAndSettle();
      expect(find.text('copied').hitTestable(), findsOneWidget);
      final bar = tester.getRect(find.byType(SnackBar));
      expect(bar.left, 0);
      expect(bar.right, 1280);
    });

    testWidgets('mobile: About is still a root route', (
      tester,
    ) async {
      await pumpHome(tester, width: 400);
      await tester.tap(find.text('Settings').hitTestable());
      await tester.pumpAndSettle();
      expect(
        tester.widget<SettingsScreen>(find.byType(SettingsScreen)),
        isA<SettingsScreen>()
            .having((s) => s.isTab, 'isTab', isTrue)
            .having((s) => s.onSubmitLink, 'onSubmitLink', isNull),
      );
      await openAbout(tester);
      expect(about, findsOneWidget);
      expect(find.byType(BackButton).hitTestable(), findsOneWidget);
      // Over the whole window: the bottom nav is covered.
      expect(find.byType(BottomNavigationBar).hitTestable(), findsNothing);
      expect(tester.getRect(find.byType(AboutScreen)).width, 400);

      await back(tester);
      expect(find.byType(BottomNavigationBar).hitTestable(), findsOneWidget);
      expect(about, findsNothing);
    });

    // Mobile has no DesktopSectionScope: the tabs keep MainAppBar and a
    // pushed screen keeps its own titled AppBar with the back arrow.
    testWidgets('mobile: tabs wear MainAppBar; a CVE detail its own AppBar', (
      tester,
    ) async {
      await pumpHome(tester, width: 384);
      for (final tab in ['Versions', 'CVEs', 'Saved', 'Settings']) {
        await tester.tap(find.text(tab).hitTestable().last);
        await tester.pumpAndSettle();
        expect(find.byType(MainAppBar).hitTestable(), findsOneWidget,
            reason: tab);
      }
      expect(headerBack, findsNothing);

      await tester.tap(find.text('CVEs').hitTestable().last);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      expect(detail, findsOneWidget);
      final id = tester.widget<CveDetailView>(find.byType(CveDetailView)).cveId;
      expect(find.widgetWithText(AppBar, id).hitTestable(), findsOneWidget);
      expect(find.byType(BackButton).hitTestable(), findsOneWidget);
      expect(tester.getRect(find.byType(CveDetailView)).width, 384);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(detail, findsNothing);
      expect(find.byType(MainAppBar).hitTestable(), findsOneWidget);
    });

    // There is no view mode: every tab's MainAppBar has the same three
    // shared actions, search, The Daily Shift and theme, in that order, and no
    // 'View mode' action.
    testWidgets('mobile: three shared actions and no View mode on any tab', (
      tester,
    ) async {
      await pumpHome(tester, width: 384);
      final bar = find.byType(MainAppBar).hitTestable();
      for (final tab in ['Feed', 'Versions', 'CVEs', 'Saved', 'Settings']) {
        await tester.tap(find.text(tab).hitTestable().last);
        await tester.pumpAndSettle();
        expect(find.byTooltip('View mode'), findsNothing, reason: tab);
        double x(Finder f) => tester
            .getCenter(find.descendant(of: bar, matching: f))
            .dx;
        final search = x(find.byIcon(Icons.search));
        final briefing = x(find.byTooltip('The Daily Shift'));
        final theme = x(find.byIcon(Icons.light_mode));
        expect(search, lessThan(briefing), reason: tab);
        expect(briefing, lessThan(theme), reason: tab);
      }
    });

    // FilterPill.heightOf once measured the ambient DefaultTextStyle. From
    // HomeScreen's context (above any Material) that gave 23.0 against a
    // rendered 28.0, so the feed's bottomHeight was 5dp short. AppBar
    // lays its toolbar out as a Flexible, so the toolbar shrank to 51dp
    // with no overflow, and the wordmark, icons and red rule jumped when
    // switching tabs. Pin the bar's geometry to be one across all tabs.
    final pillHeights = <double, double>{};
    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('mobile: MainAppBar geometry is the same on every tab '
          'at text scale $scale', (tester) async {
        await pumpHome(tester, width: 384, textScale: scale);
        final bar = find.byType(MainAppBar).hitTestable();
        Finder inBar(Finder f) => find.descendant(of: bar, matching: f);
        final rule = inBar(find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.color == kRed &&
              w.constraints?.maxHeight == 1,
        ));

        // The scale really applies: the feed's pills grow with it.
        final pill = tester.getSize(inBar(find.byType(FilterPill)).first);
        pillHeights[scale] = pill.height;
        for (final s in pillHeights.keys.where((s) => s < scale)) {
          expect(pill.height, greaterThan(pillHeights[s]!),
              reason: 'pill at $scale vs $s');
        }

        const tabs = ['Feed', 'Versions', 'CVEs', 'Saved', 'Settings'];
        final rects = <String, List<Rect>>{};
        for (final tab in tabs) {
          await tester.tap(find.text(tab).hitTestable().last);
          await tester.pumpAndSettle();
          expect(bar, findsOneWidget, reason: tab);
          rects[tab] = [
            tester.getRect(inBar(find.byType(NavigationToolbar))),
            tester.getRect(inBar(find.byType(BrandTitle))),
            tester.getRect(inBar(find.byIcon(Icons.search))),
            tester.getRect(rule),
          ];
          final r = rects[tab]!;
          // ignore: avoid_print
          print('scale $scale ${tab.padRight(8)} toolbar ${r[0]}  '
              'brand ${r[1]}  search ${r[2]}  rule top ${r[3].top}');
          expect(tester.takeException(), isNull, reason: tab);
          expect(r[0].height, kToolbarHeight, reason: '$tab toolbar');
        }
        // ignore: avoid_print
        print('scale $scale feed pill ${pill.height}');

        const names = ['toolbar', 'brand', 'search'];
        final feedRects = rects['Feed']!;
        for (final tab in tabs.skip(1)) {
          for (var i = 0; i < names.length; i++) {
            final a = feedRects[i], b = rects[tab]![i];
            for (final (edge, x, y) in [
              ('left', a.left, b.left),
              ('top', a.top, b.top),
              ('right', a.right, b.right),
              ('bottom', a.bottom, b.bottom),
            ]) {
              expect(y, closeTo(x, 0.5),
                  reason: '$tab ${names[i]} $edge vs Feed');
            }
          }
          expect(rects[tab]![3].top, closeTo(feedRects[3].top, 0.5),
              reason: '$tab red rule vs Feed');
        }
      });
    }

    // Feed, Versions and CVEs share one band under the red rule: _gap, a
    // pill-high row, _gap, a 1dp grey divider, _gap, the first card. The
    // first card must not move when switching between them.
    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('mobile: the first card sits at one height on Feed, '
          'Versions and CVEs at text scale $scale', (tester) async {
        await pumpHome(tester, width: 384, textScale: scale);
        final bar = find.byType(MainAppBar).hitTestable();
        final rule = find.descendant(
          of: bar,
          matching: find.byWidgetPredicate(
            (w) =>
                w is Container &&
                w.color == kRed &&
                w.constraints?.maxHeight == 1,
          ),
        );
        final pill = tester
            .getSize(
              find.descendant(of: bar, matching: find.byType(FilterPill)).first,
            )
            .height;

        final tabs = <String, (Finder, Finder)>{
          'Feed': (
            find.descendant(of: bar, matching: find.byType(Divider)).first,
            find.byType(ArticleCard).first,
          ),
          'Versions': (
            find
                .descendant(
                  of: find.byType(VersionsScreen),
                  matching: find.byType(Divider),
                )
                .first,
            find
                .descendant(
                  of: find.byType(OcpVersionRow).first,
                  matching: find.byType(Card),
                )
                .first,
          ),
          'CVEs': (
            find
                .descendant(
                  of: find.byType(CveScreen),
                  matching: find.byType(Divider),
                )
                .first,
            find.byType(CveRecordRow).first,
          ),
        };
        final cards = <String, double>{};
        final dividers = <String, double>{};
        for (final MapEntry(key: tab, value: (divider, card))
            in tabs.entries) {
          await tester.tap(find.text(tab).hitTestable().last);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: tab);
          final ruleBottom = tester.getRect(rule).bottom;
          cards[tab] = tester.getRect(card).top;
          dividers[tab] = tester.getRect(divider).top;
          // ignore: avoid_print
          print('scale $scale ${tab.padRight(8)} rule bottom $ruleBottom  '
              'divider ${dividers[tab]}  first card ${cards[tab]}  '
              'pill $pill');
          expect(dividers[tab], closeTo(ruleBottom + 8 + pill + 8, 0.5),
              reason: '$tab divider');
          expect(cards[tab], closeTo(ruleBottom + 8 + pill + 8 + 1 + 8, 0.5),
              reason: '$tab first card');
        }
        for (final tab in ['Versions', 'CVEs']) {
          expect(cards[tab], closeTo(cards['Feed']!, 0.5),
              reason: '$tab first card vs Feed');
          expect(dividers[tab], closeTo(dividers['Feed']!, 0.5),
              reason: '$tab divider vs Feed');
        }
      });
    }
  });

  group('right panel', () {
    const panel = ValueKey('desktop-right-sidebar');

    const sections = [
      'All News',
      'The Daily Shift',
      'OCP Versions',
      'CVE Alerts',
      'Releases',
      'Saved',
      'Submit a Link',
      'Settings',
    ];

    for (final width in [1280.0, 1500.0]) {
      testWidgets('is beside every section at ${width.toInt()}dp', (
        tester,
      ) async {
        await pumpHome(tester, width: width);
        // The header band runs above all three columns.
        final top = tester
            .getRect(find.byKey(const ValueKey('desktop-header-band')))
            .bottom;
        expect(top, greaterThan(0));
        void expectPanel(String where) {
          expect(
            tester.getRect(find.byKey(panel)),
            Rect.fromLTRB(width - 280, top, width, 800),
            reason: where,
          );
          expect(
            find.text('LATEST CVES').hitTestable(),
            findsOneWidget,
            reason: where,
          );
        }

        for (final label in sections) {
          await nav(tester, label);
          expectPanel(label);
          expect(tester.takeException(), isNull, reason: label);
        }
        await nav(tester, 'CVE Alerts');
        await openRow(tester);
        expect(detail, findsOneWidget);
        expectPanel('a CVE detail');
      });
    }

    testWidgets('a TOP SOURCES row shows the feed with that source', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      expect(feed, findsNothing);
      fake.requests.clear();

      final row = find.descendant(
        of: find.byKey(panel),
        matching: find.text('Istio Blog'),
      );
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(feed, findsOneWidget);
      expect(list, findsNothing);
      expect(
        fake.articleRequests.map((u) => u.queryParameters['source']),
        ['eq.Istio Blog'],
      );

      // Already the selected source: no reload, but still back to the feed.
      await nav(tester, 'CVE Alerts');
      // The menu click started the page at its top again.
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(feed, findsOneWidget);
      expect(fake.articleRequests, hasLength(1));
    });

    testWidgets('a POPULAR TAGS chip shows the feed searched by that tag', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      fake.requests.clear();

      final chip = find.descendant(
        of: find.byKey(panel),
        matching: find.text('#istio'),
      );
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      // Past the search box's 400 ms debounce.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, '#istio').hitTestable(),
          findsOneWidget);
      expect(list, findsNothing);
      expect(
        fake.articleRequests.map((u) => u.queryParameters['tags']),
        ['cs.{"istio"}'],
      );
    });

    testWidgets('at 1280 the 760dp centre keeps the tables', (tester) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      expect(tester.getSize(find.byType(CveScreen)).width, 760);
      expect(find.byType(CveTableHeader), findsOneWidget);
      expect(
        tester
            .widgetList<CveRecordRow>(find.byType(CveRecordRow))
            .every((r) => r.wide),
        isTrue,
      );

      await openRow(tester);
      expect(
        find.byKey(const ValueKey('cve-detail-header-version')),
        findsOneWidget,
      );

      await nav(tester, 'Releases');
      expect(tester.getSize(find.byType(ReleasesScreen)).width, 760);
      expect(find.byType(ReleasesTableHeader), findsOneWidget);
      expect(
        tester
            .widgetList<ReleaseRow>(find.byType(ReleaseRow))
            .every((r) => r.wide),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('the feed keeps its width and scroll across a section', (
      tester,
    ) async {
      await pumpHome(tester);
      // Scoped to the feed: other sections have lists too.
      final feedList = find.ancestor(
        of: find.byKey(const ValueKey('feed-top-area'), skipOffstage: false),
        matching: find.byType(CustomScrollView, skipOffstage: false),
      );
      expect(feedList, findsOneWidget);
      ScrollController controller() =>
          tester.widget<CustomScrollView>(feedList).controller!;
      controller().jumpTo(600);
      await tester.pumpAndSettle();
      final width = tester.getSize(feedList).width;
      expect(width, 760);

      await nav(tester, 'CVE Alerts');
      expect(tester.getSize(feedList).width, width);
      await back(tester);
      expect(controller().offset, 600);
      await nav(tester, 'CVE Alerts');
      await nav(tester, 'All News');
      expect(controller().offset, 0, reason: 'a menu click starts at the top');
    });
  });

  // Muted is under 3:1, so it is never a text colour. The rule and the uses
  // that are left are in muted_text_test.dart; this checks what is painted.
  group('no painted text is muted', () {
    for (final theme in [appTheme(), lightTheme()]) {
      final name = theme.brightness.name;
      void check(WidgetTester tester, String where, int atLeast) {
        final home = find.byType(HomeScreen);
        expect(
          paintedTexts(tester, home).length,
          greaterThan(atLeast),
          reason: where,
        );
        expectNoMutedText(tester, home, where: where);
      }

      testWidgets('desktop, every section ($name)', (tester) async {
        await pumpHome(tester, theme: theme);
        check(tester, 'All News', 40);
        for (final section in [
          'The Daily Shift',
          'OCP Versions',
          'CVE Alerts',
          'Releases',
          'Saved',
          'Submit a Link',
          'Settings',
        ]) {
          await nav(tester, section);
          check(tester, section, 40);
          if (section != 'CVE Alerts') continue;
          await tester.tap(
            find.byKey(const ValueKey('cve-more-filters-toggle')),
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('Search components'), findsOneWidget);
          check(tester, 'CVE Alerts, filters expanded', 40);
        }
      });

      testWidgets('mobile, every tab ($name)', (tester) async {
        await pumpHome(tester, width: 390, height: 844, theme: theme);
        for (final tab in ['Feed', 'Versions', 'CVEs', 'Saved', 'Settings']) {
          await tester.tap(find.text(tab).hitTestable().last);
          await tester.pumpAndSettle();
          // The five nav labels, plus the tab's own text.
          check(tester, tab, 6);
        }
      });
    }
  });
}
