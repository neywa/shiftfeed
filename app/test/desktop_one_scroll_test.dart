// "One scroll" on the desktop shell, in the real HomeScreen at 1280x800:
// - the wheel over the right panel and the left menu moves the centre;
// - the right panel follows the centre 1:1, clamped to its own range, and
//   gets whatever the centre can't use;
// - a program's scroll (a tag click, a filter change) never moves it.
//
// Wheel events are real PointerScrollEvents from a TestPointer, so they go
// through the pointer-signal resolver exactly as in the app.
//
// Deliberately imports nothing from desktop_scroll_link.dart, so this file
// also compiles on main, where the wheel and follow tests fail.
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/screens/desktop_sections.dart';
import 'package:shiftfeed/screens/home_screen.dart';
import 'package:shiftfeed/screens/settings_screen.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';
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
  'source': i.isEven ? 'Istio Blog' : 'Tekton Blog',
  'tags': ['release', 'istio'],
  'published_at': '2026-12-01T00:00:00Z',
  'created_at': '2026-12-01T00:00:00Z',
};

/// A full first feed page (30) so the feed pages, then 5 more. Every
/// response stays under 10 kB: past that, postgrest decodes in an isolate,
/// which never finishes under the test clock.
class _FakeHttp extends http.BaseClient {
  final List<Uri> requests = [];

  /// The sources list (`fetchSources`, the `article_sources` view) gets 40
  /// sources, more than the left panel can show.
  bool manySources = false;

  List<Uri> get feedPages => [
    for (final u in requests)
      if (u.pathSegments.last == 'articles' &&
          u.queryParameters['select'] == '*')
        u,
  ];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = request.url;
    requests.add(url);
    var rows = <Map<String, dynamic>>[];
    final table = url.pathSegments.last;
    if (table == 'cve_records') {
      final id = url.queryParameters['cve_id'];
      if (id != null && id.startsWith('eq.')) {
        rows = [_cve(id.replaceFirst('eq.', ''))];
      } else if (url.queryParameters['limit'] == '4') {
        rows = [for (var i = 1; i <= 4; i++) _cve('CVE-2026-900$i')];
      } else {
        rows = [for (var i = 1001; i <= 1025; i++) _cve('CVE-2026-$i')];
      }
    }
    if (table == 'articles') {
      final offset = int.tryParse(url.queryParameters['offset'] ?? '') ?? 0;
      rows = offset == 0
          ? [for (var i = 0; i < 30; i++) _article(i)]
          : [for (var i = 0; i < 5; i++) _article(offset + i)];
    }
    if (table == 'article_sources') {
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
    if (table == 'cve_family_facets') {
      // The real ten families, so the expanded controls outgrow their cap.
      rows = [
        for (final (i, f) in const [
          'OpenShift',
          'Advanced Cluster Management',
          'Advanced Cluster Security',
          'GitOps',
          'Pipelines',
          'Service Mesh',
          'Virtualization',
          'Logging',
          'Observability',
          'Other Red Hat operators',
        ].indexed)
          {'family': f, 'cve_count': 900 - i},
      ];
    }
    if (table == 'ocp_versions') {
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
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(rows))),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
  }
}

void main() {
  final fake = _FakeHttp();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // Dev PRO (debug builds only), so the feed pages past its first 30.
    SharedPreferences.setMockInitialValues({'dev_pro_override': true});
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

  setUp(() {
    fake.requests.clear();
    fake.manySources = false;
  });

  Future<void> pumpHome(
    WidgetTester tester, {
    double width = 1280,
    double height = 800,
  }) async {
    setSurface(tester, width, heightDp: height);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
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
        child: host(const HomeScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> wheel(WidgetTester tester, Offset at, double dy) async {
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(at));
    await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
    await tester.pumpAndSettle();
  }

  /// The showing section's centre: its largest onstage vertical scroll view
  /// (IndexedStack and the Overlay report only what is on stage).
  ScrollPosition? centreOrNull(WidgetTester tester) {
    final states =
        tester
            .stateList<ScrollableState>(
              find.descendant(
                of: find.byType(DesktopSectionStack),
                matching: find.byType(Scrollable),
              ),
            )
            .where((s) => s.position.axis == Axis.vertical)
            .toList()
          ..sort(
            (a, b) => b.position.viewportDimension.compareTo(
              a.position.viewportDimension,
            ),
          );
    return states.isEmpty ? null : states.first.position;
  }

  ScrollPosition centre(WidgetTester tester) => centreOrNull(tester)!;

  final panelFinder = find.byKey(const ValueKey('desktop-right-sidebar'));
  ScrollPosition panel(WidgetTester tester) => tester
      .state<ScrollableState>(
        find.descendant(of: panelFinder, matching: find.byType(Scrollable)),
      )
      .position;

  ScrollPosition sources(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .ancestor(
              of: find.text('Source 00'),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  /// Points inside the right panel's content and on the left menu.
  Offset overPanel(WidgetTester tester) =>
      tester.getRect(panelFinder).center;
  Offset overMenu(WidgetTester tester) =>
      tester.getCenter(find.text('Saved').hitTestable());

  Future<void> nav(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).hitTestable());
    await tester.pumpAndSettle();
  }

  testWidgets('the wheel over the right panel moves the feed', (
    tester,
  ) async {
    await pumpHome(tester);
    expect(centre(tester).pixels, 0);
    await wheel(tester, overPanel(tester), 120);
    expect(centre(tester).pixels, 120);
  });

  testWidgets('the wheel over the left menu moves the feed', (tester) async {
    await pumpHome(tester);
    await wheel(tester, overMenu(tester), 120);
    expect(centre(tester).pixels, 120);
    // The SOURCES heading too.
    await wheel(tester, tester.getCenter(find.text('SOURCES')), 30);
    expect(centre(tester).pixels, 150);
  });

  testWidgets('the wheel over a pinned LINKS block moves the feed', (
    tester,
  ) async {
    await pumpHome(tester);
    final links = find.byKey(const ValueKey('left-panel-links'));
    expect(links.hitTestable(), findsOneWidget);
    await wheel(tester, tester.getCenter(links), 90);
    expect(centre(tester).pixels, 90);
  });

  testWidgets('the right panel follows 1:1, stops at its end, comes back', (
    tester,
  ) async {
    await pumpHome(tester);
    final max = panel(tester).maxScrollExtent;
    debugPrint('right panel range at 1280x800: ${max.toStringAsFixed(1)}');
    expect(max, greaterThan(100), reason: 'the panel must be scrollable');
    expect(centre(tester).maxScrollExtent, greaterThan(max + 400));

    await wheel(tester, overPanel(tester), 60);
    expect(centre(tester).pixels, 60);
    expect(panel(tester).pixels, 60);

    // Over the centre the panel follows too.
    final over = tester.getCenter(find.byType(DesktopSectionStack));
    await wheel(tester, over, 40);
    expect(centre(tester).pixels, 100);
    expect(panel(tester).pixels, 100);

    // Past the panel's end the feed goes on alone.
    await wheel(tester, overPanel(tester), max + 200);
    expect(centre(tester).pixels, max + 300);
    expect(panel(tester).pixels, max);

    // Scrolling up moves the panel back at once.
    await wheel(tester, overPanel(tester), -50);
    expect(centre(tester).pixels, max + 250);
    expect(panel(tester).pixels, max - 50);

    // A drag on the centre (touch) is followed as well.
    await tester.dragFrom(over, const Offset(0, 30));
    await tester.pumpAndSettle();
    expect(
      panel(tester).pixels,
      moreOrLessEquals(max - 50 - (max + 250 - centre(tester).pixels)),
    );
  });

  testWidgets('a long sources list scrolls first, then the feed', (
    tester,
  ) async {
    fake.manySources = true;
    await pumpHome(tester);
    final src = sources(tester);
    expect(src.maxScrollExtent, greaterThan(100));
    final over = tester.getCenter(find.text('Source 02'));
    await wheel(tester, over, 80);
    expect(src.pixels, 80);
    expect(centre(tester).pixels, 0);

    // To the end of the sources: the Scrollable clamps and eats the rest.
    await wheel(tester, over, 5000);
    expect(src.pixels, src.maxScrollExtent);
    expect(centre(tester).pixels, 0);

    // Now the sources can't move down: the feed does.
    await wheel(tester, over, 70);
    expect(src.pixels, src.maxScrollExtent);
    expect(centre(tester).pixels, 70);

    // Up: the sources move first again.
    await wheel(tester, over, -40);
    expect(src.pixels, src.maxScrollExtent - 40);
    expect(centre(tester).pixels, 70);
  });

  testWidgets('the header band and the left title block scroll nothing', (
    tester,
  ) async {
    await pumpHome(tester);
    final band = tester.getRect(
      find.byKey(const ValueKey('desktop-header-band')),
    );
    final title = tester.getRect(
      find.byKey(const ValueKey('desktop-sidebar-header')),
    );
    for (final at in [band.topLeft + const Offset(4, 4), title.center]) {
      await wheel(tester, at, 100);
      expect(centre(tester).pixels, 0);
      expect(panel(tester).pixels, 0);
    }
  });

  group('every section', () {
    /// The rule on any screen: the centre moves by what it can, and the
    /// panel by the whole delta, both clamped. Then all the way down and
    /// back up.
    Future<void> check(WidgetTester tester, String name) async {
      // Saved, signed out, is an empty state with no scroll view at all.
      double cPx() => centreOrNull(tester)?.pixels ?? 0;
      final c0 = cPx();
      final cMax = centreOrNull(tester)?.maxScrollExtent ?? 0;
      final p0 = panel(tester).pixels;
      final pMax = panel(tester).maxScrollExtent;
      debugPrint(
        '$name: centre range ${cMax.toStringAsFixed(1)}, '
        'panel range ${pMax.toStringAsFixed(1)}',
      );
      await wheel(tester, overPanel(tester), 150);
      expect(
        cPx(),
        moreOrLessEquals((c0 + 150).clamp(0, cMax)),
        reason: '$name: centre',
      );
      expect(
        panel(tester).pixels,
        moreOrLessEquals((p0 + 150).clamp(0, pMax)),
        reason: '$name: panel',
      );
      await wheel(tester, overPanel(tester), 10000);
      expect(panel(tester).pixels, pMax, reason: '$name: panel at its end');
      await wheel(tester, overPanel(tester), -20000);
      expect(panel(tester).pixels, 0, reason: '$name: panel back');
      expect(cPx(), 0, reason: '$name: centre back');
    }

    for (final label in [
      'All News',
      'OCP Versions',
      'CVE Alerts',
      'Releases',
      'Saved',
      'Submit a Link',
      'Settings',
    ]) {
      testWidgets(label, (tester) async {
        await pumpHome(tester);
        await nav(tester, label);
        await check(tester, label);
      });
    }

    testWidgets('a CVE detail', (tester) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      await tester.tap(find.byType(CveRecordRow).at(1));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('desktop-header-back')),
        findsOneWidget,
      );
      await check(tester, 'CVE detail');
    });

    testWidgets('About', (tester) async {
      await pumpHome(tester);
      await nav(tester, 'Settings');
      await tester.scrollUntilVisible(
        find.text('About').hitTestable(),
        200,
        scrollable: find
            .descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(find.text('About').hitTestable());
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('desktop-header-back')),
        findsOneWidget,
      );
      // scrollUntilVisible scrolled Settings (a user-like drag) and the
      // panel followed; About starts at 0, the panel wherever it is.
      await check(tester, 'About');
    });
  });

  group('a program scroll leaves the panel alone', () {
    testWidgets('clicking a popular tag', (tester) async {
      await pumpHome(tester);
      await wheel(tester, overPanel(tester), 300);
      final chip = find.descendant(
        of: panelFinder,
        matching: find.text('#istio'),
      );
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      final p = panel(tester).pixels;
      expect(p, greaterThan(0));
      expect(centre(tester).pixels, greaterThan(0));
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(panel(tester).pixels, p);
    });

    testWidgets('changing a CVE filter', (tester) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      await wheel(tester, overPanel(tester), 250);
      expect(centre(tester).pixels, 250);
      final p = panel(tester).pixels;
      expect(p, greaterThan(0));
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterPill, 'HIGH'));
      await tester.pumpAndSettle();
      expect(centre(tester).pixels, 0, reason: 'the list went to the top');
      expect(panel(tester).pixels, p);
    });

    testWidgets('changing the release project', (tester) async {
      await pumpHome(tester);
      await nav(tester, 'Releases');
      await wheel(tester, overPanel(tester), 250);
      expect(centre(tester).pixels, 250);
      final p = panel(tester).pixels;
      await tester.tap(find.byKey(const ValueKey('releases-filters-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterPill, 'ISTIO'));
      await tester.pumpAndSettle();
      expect(centre(tester).pixels, 0, reason: 'the list went to the top');
      expect(panel(tester).pixels, p);
    });
  });

  testWidgets('switching sections keeps the panel and the hidden lists', (
    tester,
  ) async {
    await pumpHome(tester);
    await wheel(tester, overPanel(tester), 200);
    expect(panel(tester).pixels, 200);

    await nav(tester, 'CVE Alerts');
    expect(panel(tester).pixels, 200);
    expect(centre(tester).pixels, 0);
    await wheel(tester, overPanel(tester), 100);
    expect(centre(tester).pixels, 100);
    expect(panel(tester).pixels, 300);

    await nav(tester, 'All News');
    expect(centre(tester).pixels, 200, reason: 'the feed kept its place');
    expect(panel(tester).pixels, 300);

    await nav(tester, 'CVE Alerts');
    expect(centre(tester).pixels, 100, reason: 'the CVE list kept its place');
    expect(panel(tester).pixels, 300);
  });

  group('a sheet open in a section', () {
    Future<void> openSheet(WidgetTester tester, Type screen) async {
      showModalBottomSheet<void>(
        context: tester.element(find.byType(screen)),
        builder: (_) => SizedBox(
          height: 300,
          child: ListView(
            children: [for (var i = 0; i < 40; i++) Text('sheet row $i')],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('sheet row 0'), findsOneWidget);
    }

    for (final (label, screen) in [
      ('Settings', SettingsScreen),
      ('CVE Alerts', CveScreen),
    ]) {
      testWidgets('$label: the side panels move nothing', (tester) async {
        fake.manySources = true;
        await pumpHome(tester);
        await nav(tester, label);
        await openSheet(tester, screen);
        final c = centre(tester).pixels;
        for (final at in [
          overPanel(tester),
          overMenu(tester),
          tester.getCenter(find.text('Source 02')),
        ]) {
          await wheel(tester, at, 120);
          expect(centre(tester).pixels, c);
          expect(panel(tester).pixels, 0);
          expect(sources(tester).pixels, 0);
        }
        expect(find.text('sheet row 0'), findsOneWidget);
      });
    }
  });

  testWidgets('expanded CVE filters scroll first, then the rows', (
    tester,
  ) async {
    await pumpHome(tester);
    await nav(tester, 'CVE Alerts');
    await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
    await tester.pumpAndSettle();
    final controlsFinder = find.byKey(const ValueKey('cve-controls-scroll'));
    expect(controlsFinder, findsOneWidget);
    final controls = tester
        .state<ScrollableState>(
          find
              .descendant(of: controlsFinder, matching: find.byType(Scrollable))
              .first,
        )
        .position;
    expect(controls.maxScrollExtent, greaterThan(20));
    final rows = centre(tester);
    expect(identical(rows, controls), isFalse);
    // A point on the controls clear of every pill.
    final at = tester.getRect(controlsFinder).centerRight - const Offset(8, 0);

    await wheel(tester, at, 10);
    expect(controls.pixels, 10);
    expect(rows.pixels, 0);
    expect(panel(tester).pixels, 0);

    await wheel(tester, at, 5000);
    expect(controls.pixels, controls.maxScrollExtent);
    expect(rows.pixels, 0);

    await wheel(tester, at, 60);
    expect(rows.pixels, 60);
    expect(panel(tester).pixels, 60);
  });

  testWidgets('reaching the feed end through the right panel loads more', (
    tester,
  ) async {
    await pumpHome(tester);
    Iterable<Uri> page2() =>
        fake.feedPages.where((u) => u.queryParameters['offset'] == '30');
    expect(page2(), isEmpty);
    final before = centre(tester).maxScrollExtent;
    for (var i = 0; i < 40 && page2().isEmpty; i++) {
      await wheel(tester, overPanel(tester), 400);
    }
    expect(page2(), hasLength(1));
    await tester.pumpAndSettle();
    expect(centre(tester).maxScrollExtent, greaterThan(before));
  });

  testWidgets('400dp: no scroll link, and the phone feed scrolls as before', (
    tester,
  ) async {
    await pumpHome(tester, width: 400, height: 800);
    expect(find.byType(DesktopSectionStack), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == 'DesktopScrollLinkScope',
      ),
      findsNothing,
    );
    final list = tester.stateList<ScrollableState>(
      find.byType(Scrollable),
    ).where((s) => s.position.axis == Axis.vertical).toList()
      ..sort(
        (a, b) => b.position.viewportDimension.compareTo(
          a.position.viewportDimension,
        ),
      );
    final feed = list.first.position;
    await wheel(tester, tester.getCenter(find.byType(Scaffold).first), 90);
    expect(feed.pixels, 90);
    await tester.drag(find.text('article 2'), const Offset(0, -50));
    await tester.pumpAndSettle();
    expect(feed.pixels, moreOrLessEquals(140, epsilon: 25));
  });
}
