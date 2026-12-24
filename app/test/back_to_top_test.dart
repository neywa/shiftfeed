// The desktop shell's Back to top button, in the real HomeScreen: when it
// shows, where it is, what a click does, that it is out of reach while
// hidden, and that the end of a page leaves room for it.
//
// The harness is desktop_page_scroll_test.dart's: Supabase over a fake HTTP
// client, every response under 10 kB.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/screens/desktop_page_scroll.dart';
import 'package:shiftfeed/screens/home_screen.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/widgets/article_card.dart';
import 'package:shiftfeed/widgets/back_to_top_button.dart';
import 'package:shiftfeed/widgets/briefing_entry.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';
import 'package:shiftfeed/screens/releases_screen.dart';
import 'package:shiftfeed/widgets/main_app_bar.dart' show digestIsWeb;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'cve_test_support.dart';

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

Map<String, dynamic> _article(int i, String source) => {
  'id': '$i',
  'title': 'article $i',
  'url': 'https://example.com/$i',
  'source': source,
  'tags': ['release', 'istio'],
  'published_at': '2026-12-01T00:00:00Z',
  'created_at': '2026-12-01T00:00:00Z',
};

class _FakeHttp extends http.BaseClient {
  /// While set, the centre lists' requests wait on it.
  Completer<void>? hold;
  bool emptyCves = false;
  bool fail = false;
  int listRequests = 0;

  void reset() {
    hold = null;
    emptyCves = false;
    fail = false;
    listRequests = 0;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = request.url;
    final q = url.queryParameters;
    var status = 200;
    var rows = <Map<String, dynamic>>[];

    Future<void> centre() async {
      listRequests++;
      await hold?.future;
      if (fail) status = 400;
    }

    switch (url.pathSegments.last) {
      case 'cve_records':
        if (q['cve_id'] case final String id when id.startsWith('eq.')) {
          rows = [_cve(int.parse(id.split('-').last))];
        } else if (q['limit'] == '4') {
          rows = [for (var i = 9001; i <= 9004; i++) _cve(i)];
        } else {
          await centre();
          if (!emptyCves) rows = [for (var i = 1001; i <= 1025; i++) _cve(i)];
        }
      case 'digests':
        await centre();
        rows = digestRows(url);
      case 'cve_family_facets':
        rows = [
          {'family': 'OpenShift', 'cve_count': 9},
          {'family': 'GitOps', 'cve_count': 5},
        ];
      case 'articles':
        // Releases, the feed and searches; not the sidebars' queries.
        if (q['select'] == '*' && q['limit'] != '3') await centre();
        final few = q['source'] == 'eq.Source 01' ||
            q.values.any((v) => v.contains('fts'));
        rows = [
          for (var i = 0; i < (few ? 1 : 29); i++) _article(i, 'Source 01'),
        ];
      case 'cve_product_status':
        // Enough streams for a long detail.
        rows = [
          for (var i = 10; i < 40; i++)
            {
              'cve_id': 'CVE-2026-1003',
              'family': 'OpenShift',
              'product': 'openshift',
              'stream': '4.$i',
              'status': 'affected',
              'components': ['etcd'],
            },
        ];
      case 'article_sources':
        rows = [
          for (var i = 0; i < 24; i++)
            {'source': 'Source ${i.toString().padLeft(2, '0')}'},
        ];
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

  /// Past a load, a debounce and the frames a resize or a switch needs.
  /// Not pumpAndSettle: a held load spins forever.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpHome(
    WidgetTester tester, {
    double width = 1280,
    double height = 800,
    double textScale = 1.0,
    bool disableAnimations = false,
  }) async {
    setSurface(tester, width, heightDp: height);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => ThemeNotifier(initial: ThemeMode.dark),
          ),
        ],
        child: host(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: disableAnimations,
              ),
              child: const HomeScreen(),
            ),
          ),
          textScale: textScale,
        ),
      ),
    );
    await settle(tester);
  }

  ScrollPosition column(WidgetTester tester, int i) => tester
      .widgetList<DesktopSideColumn>(find.byType(DesktopSideColumn))
      .elementAt(i)
      .controller
      .position;
  ScrollPosition left(WidgetTester tester) => column(tester, 0);
  ScrollPosition right(WidgetTester tester) => column(tester, 1);

  /// The page showing in the centre: exactly one, with exactly one
  /// vertical scroll view.
  ScrollPosition page(WidgetTester tester) {
    final view = find.byType(DesktopPageScrollView);
    expect(view.hitTestable(), findsOneWidget);
    final inside = tester
        .stateList<ScrollableState>(
          find.descendant(
            of: view.hitTestable(),
            matching: find.byType(Scrollable),
          ),
        )
        .where((x) => axisDirectionToAxis(x.axisDirection) == Axis.vertical)
        .toList();
    // A SelectableText (the CVE detail) holds a Scrollable that can't move.
    for (final other in inside.skip(1)) {
      expect(other.position.maxScrollExtent, 0);
    }
    return inside.first.position;
  }

  void expectInStep(WidgetTester tester, [String? reason]) {
    final offset = page(tester).pixels;
    for (final side in [left(tester), right(tester)]) {
      expect(
        side.pixels,
        moreOrLessEquals(math.min(offset, side.maxScrollExtent)),
        reason: reason,
      );
    }
  }

  Future<void> wheel(WidgetTester tester, Offset at, double dy) async {
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    pointer.hover(at);
    await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
    await tester.pump();
  }

  /// Activates a left-column item, also when the menu has scrolled away:
  /// a tap would have to scroll the page to it first.
  Future<void> nav(WidgetTester tester, String label) async {
    final item = find.descendant(
      of: find.byType(DesktopSideColumn).first,
      matching: find.text(label),
    );
    tester
        .widget<InkWell>(
          find.ancestor(of: item, matching: find.byType(InkWell)).first,
        )
        .onTap!();
    await settle(tester);
  }

  Future<void> scrollTo(WidgetTester tester, double offset) async {
    page(tester).jumpTo(offset);
    await tester.pump();
    expect(page(tester).pixels, offset);
    expectInStep(tester);
  }

  final button = find.byType(BackToTopButton);
  final pill = find.descendant(of: button, matching: find.byType(InkWell));

  /// Shown to the user: fully opaque once settled, and clickable.
  bool shown(WidgetTester tester) {
    final opacity = tester
        .widget<FadeTransition>(
          find.descendant(of: button, matching: find.byType(FadeTransition)),
        )
        .opacity
        .value;
    final clickable = pill.hitTestable().evaluate().isNotEmpty;
    expect(opacity, clickable ? 1 : 0);
    return clickable;
  }

  double range(WidgetTester tester) =>
      math.max(left(tester).maxScrollExtent, right(tester).maxScrollExtent);

  Future<void> toEnd(WidgetTester tester) async {
    // A lazy list settles its extent as it builds.
    for (var i = 0; i < 5; i++) {
      page(tester).jumpTo(page(tester).maxScrollExtent);
      await tester.pump();
    }
    await settle(tester);
    expect(page(tester).pixels, page(tester).maxScrollExtent);
  }

  Finder focused() => find.byElementPredicate(
    (e) => e == FocusManager.instance.primaryFocus?.context,
  );
  bool buttonFocused() => find
      .ancestor(of: focused(), matching: button)
      .evaluate()
      .isNotEmpty;

  testWidgets('hidden at 400, shown at 401, on every section and sub-page', (
    tester,
  ) async {
    await pumpHome(tester, height: 500);

    Future<void> check(String where) async {
      expect(page(tester).maxScrollExtent, greaterThan(401), reason: where);
      for (final (offset, expected) in [
        (0.0, false),
        (400.0, false),
        (401.0, true),
        (400.0, false),
        (900.0, true),
      ]) {
        page(tester).jumpTo(math.min(offset, page(tester).maxScrollExtent));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(shown(tester), expected, reason: '$where at $offset');
      }
      page(tester).jumpTo(0);
      await settle(tester);
    }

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
      await check(label);
    }
    while (find.text('About').hitTestable().evaluate().isEmpty) {
      await wheel(tester, const Offset(640, 400), 100);
    }
    await tester.tap(find.text('About'));
    await settle(tester);
    await check('About');
    await nav(tester, 'CVE Alerts');
    await tester.tap(find.byType(CveRecordRow).hitTestable().at(2));
    await settle(tester);
    expect(find.byType(CveDetailView).hitTestable(), findsOneWidget);
    await check('a CVE detail');

    // It follows the page showing: a switch hides it, Back brings it back.
    await scrollTo(tester, 600);
    await settle(tester);
    expect(shown(tester), isTrue);
    await tester.tap(find.byKey(const ValueKey('desktop-header-back')));
    await settle(tester);
    expect(shown(tester), isFalse, reason: 'the list was at its top');
  });

  for (final width in [900.0, 1280.0, 1920.0]) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('its place at ${width.toInt()}, text scale $scale', (
        tester,
      ) async {
        await pumpHome(tester, width: width, textScale: scale);
        await scrollTo(tester, 401);
        await settle(tester);
        final rect = tester.getRect(pill);
        final centreRight = tester.getRect(
          find.byKey(const ValueKey('desktop-right-sidebar')),
        ).left;
        expect(centreRight, width - 280);
        expect(rect.right, closeTo(centreRight - 16, 0.01));
        expect(rect.bottom, closeTo(800 - 16, 0.01));
        expect(rect.left, greaterThan(240), reason: 'not over a side column');
        expect(
          BackToTopButton.heightOf(tester.element(button)),
          closeTo(rect.height, 0.01),
          reason: 'the reserved height is the real one',
        );
        final material = tester.widget<Material>(
          find.descendant(of: button, matching: find.byType(Material)),
        );
        expect(material.color, kRed);
        expect(
          tester
              .widget<Text>(
                find.descendant(of: button, matching: find.text('Back to top')),
              )
              .style!
              .color,
          onAccent(kRed),
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('its corners are FilterPill\'s, 6dp, on the fill and the ink', (
    tester,
  ) async {
    await pumpHome(tester);
    // A real FilterPill of the desktop shell: the Releases FILTERS toggle.
    await nav(tester, 'Releases');
    final toggle = find.byKey(const ValueKey('releases-filters-toggle'));
    expect(tester.widget(toggle), isA<FilterPill>());
    final filterPill = tester.widget<Material>(
      find
          .descendant(
            of: toggle,
            matching: find.byType(Material),
          )
          .first,
    );
    final pillRadius =
        (filterPill.shape! as RoundedRectangleBorder).borderRadius;
    expect(pillRadius, BorderRadius.circular(6));

    await nav(tester, 'All News');
    await scrollTo(tester, 401);
    await settle(tester);
    expect(shown(tester), isTrue);
    final material = tester.widget<Material>(
      find.descendant(of: button, matching: find.byType(Material)),
    );
    for (final (part, shape) in [
      ('Material', material.shape),
      ('InkWell', tester.widget<InkWell>(pill).customBorder),
    ]) {
      expect(
        shape,
        isA<RoundedRectangleBorder>().having(
          (s) => s.borderRadius,
          'borderRadius',
          pillRadius,
        ),
        reason: part,
      );
    }
  });

  testWidgets('a click scrolls all three columns to their top in 300 ms', (
    tester,
  ) async {
    await pumpHome(tester);
    await scrollTo(tester, 2500);
    await settle(tester);
    expect(left(tester).pixels, greaterThan(0));
    expect(right(tester).pixels, greaterThan(0));
    await tester.tap(pill, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(page(tester).pixels, inExclusiveRange(0, 2500), reason: 'smooth');
    expectInStep(tester, 'on the way');
    await tester.pump(const Duration(milliseconds: 160));
    expect(page(tester).pixels, 0);
    expect(left(tester).pixels, 0);
    expect(right(tester).pixels, 0);
    await settle(tester);
    expect(shown(tester), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('animations disabled: it jumps, and does not fade', (
    tester,
  ) async {
    await pumpHome(tester, disableAnimations: true);
    await scrollTo(tester, 2500);
    await tester.pump();
    expect(shown(tester), isTrue, reason: 'opaque at once');
    await tester.tap(pill);
    await tester.pump();
    expect(page(tester).pixels, 0);
    expect(left(tester).pixels, 0);
    expect(right(tester).pixels, 0);
    await tester.pump();
    expect(shown(tester), isFalse);
  });

  testWidgets('out of reach while hidden; Tab and one button when shown', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpHome(tester);

    /// Tab all the way round; whether the button got the focus.
    Future<bool> tabFinds() async {
      for (var i = 0; i < 120; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        if (buttonFocused()) return true;
      }
      return false;
    }

    expect(find.semantics.byLabel('Back to top'), findsNothing);
    expect(pill.hitTestable(), findsNothing);
    final inkFocus = Focus.of(
      tester.element(
        find.descendant(of: button, matching: find.text('Back to top')),
      ),
    );
    inkFocus.requestFocus();
    await tester.pump();
    expect(buttonFocused(), isFalse);

    await scrollTo(tester, 1500);
    await settle(tester);
    final node = find.semantics.byLabel('Back to top').evaluate().single;
    expect(find.semantics.byLabel('Back to top'), findsOneWidget);
    expect(node.label, 'Back to top');
    expect(node.flagsCollection.isButton, isTrue);
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

    // Start next to it, so that Tab doesn't have to pass the whole feed.
    Focus.of(
      tester.element(find.byType(ArticleCard).hitTestable().last),
    ).requestFocus();
    await tester.pump();
    expect(await tabFinds(), isTrue);
    expect(shown(tester), isTrue);
    // The scroll keys still work from it, and Enter activates it.
    final before = page(tester).pixels;
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await settle(tester);
    expect(page(tester).pixels, greaterThan(before));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(page(tester).pixels, 0);
    expect(buttonFocused(), isFalse, reason: 'hidden: it gives focus up');
    expect(find.semantics.byLabel('Back to top'), findsNothing);
    handle.dispose();
  });

  testWidgets('hidden under a sheet, back when it closes', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpHome(tester, width: 1000);
    await nav(tester, 'CVE Alerts');
    // The FILTERS pill scrolls away: open the sheet, as it does, from its
    // own callback.
    final filters = tester.widget<InkWell>(
      find.descendant(
        of: find.byKey(const ValueKey('cve-filters-button')),
        matching: find.byType(InkWell),
      ),
    );
    await scrollTo(tester, 600);
    await settle(tester);
    expect(shown(tester), isTrue);
    filters.onTap!();
    await settle(tester);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(shown(tester), isFalse);
    expect(find.semantics.byLabel('Back to top'), findsNothing);
    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await settle(tester);
    expect(shown(tester), isTrue);
    handle.dispose();
  });

  testWidgets('the wheel over the button scrolls the page', (tester) async {
    await pumpHome(tester);
    await scrollTo(tester, 1000);
    await settle(tester);
    await wheel(tester, tester.getCenter(pill), 100);
    expect(page(tester).pixels, 1100);
    expectInStep(tester);
  });

  for (final (width, scale) in [
    (1280.0, 1.0),
    (1280.0, 1.3),
    (1000.0, 1.0),
    (900.0, 1.3),
  ]) {
    testWidgets('the end of a page is free, ${width.toInt()} at $scale', (
      tester,
    ) async {
      await pumpHome(tester, width: width, textScale: scale);

      Future<void> check(String where, Finder rows) async {
        await toEnd(tester);
        expect(shown(tester), isTrue, reason: where);
        final last = tester.getRect(rows.last);
        final rect = tester.getRect(pill);
        expect(
          last.bottom,
          lessThanOrEqualTo(rect.top - 8 + 0.01),
          reason: where,
        );
      }

      await check('All News', find.byType(ArticleCard));
      await nav(tester, 'CVE Alerts');
      await check('CVE Alerts', find.byType(CveRecordRow));
      await nav(tester, 'CVE Alerts');
      await tester.tap(find.byType(CveRecordRow).hitTestable().at(1));
      await settle(tester);
      await check(
        'a long CVE detail',
        find.descendant(
          of: find.byKey(const ValueKey('cve-detail-links')),
          matching: find.byType(InkWell),
        ),
      );
      await nav(tester, 'Releases');
      await check('Releases', find.byType(ReleaseRow));
      await nav(tester, 'The Daily Shift');
      // Three pages: the end is only the end once the last has loaded.
      for (var i = 0; i < 3; i++) {
        await toEnd(tester);
      }
      await check('The Daily Shift', find.byType(BriefingEntry));
      expect(find.text('30 Nov').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('a short page gets no extra room', (tester) async {
    // Tall enough that both side columns end before 400.
    await pumpHome(tester, height: 1600);
    expect(range(tester), lessThan(400));
    for (final label in ['Submit a Link', 'Saved']) {
      await nav(tester, label);
      expect(
        page(tester).maxScrollExtent,
        closeTo(range(tester), 0.5),
        reason: label,
      );
    }
  });

  testWidgets('not built on mobile', (tester) async {
    await pumpHome(tester, width: 899);
    expect(
      find.byType(BackToTopButton, skipOffstage: false),
      findsNothing,
    );
  });
}
