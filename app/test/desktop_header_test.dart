// The desktop shell's header band, in the real HomeScreen:
// - it sits above the centre column on every section, as tall as the left
//   sidebar's title block, so the two dividers share one row;
// - search works on the feed and CVEs only;
// - refresh reloads Versions, CVEs and Releases, and is disabled on Saved,
//   Submit and Settings, and while a CVE detail is open;
// - it is the only bar: no section, CVE detail, About or CVE notifications
//   shows an AppBar or title, and each starts right under the band;
// - a sub-page on a nested Navigator puts a Back arrow at the band's left,
//   never over a bottom sheet;
// - the feed list clips its cards to its own viewport.
//
// Supabase runs against a fake HTTP client, as in home_cve_section_test.dart.
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/screens/about_screen.dart';
import 'package:shiftfeed/screens/bookmarks_screen.dart';
import 'package:shiftfeed/screens/cve_notifications_screen.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/screens/desktop_sections.dart';
import 'package:shiftfeed/screens/home_screen.dart';
import 'package:shiftfeed/screens/releases_screen.dart';
import 'package:shiftfeed/screens/settings_screen.dart';
import 'package:shiftfeed/screens/submit_screen.dart';
import 'package:shiftfeed/screens/versions_screen.dart';
import 'package:shiftfeed/services/entitlement_service.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/widgets/article_card.dart';
import 'package:shiftfeed/widgets/brand_title.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';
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
  'source': 'Istio Blog',
  'tags': ['release', 'istio'],
  'published_at': '2026-12-01T00:00:00Z',
  'created_at': '2026-12-01T00:00:00Z',
};

/// Serves `cve_records` and `articles`, `[]` for everything else. Every
/// response stays under 10 kB: past that, postgrest decodes in an isolate,
/// which never finishes under the test clock.
class _FakeHttp extends http.BaseClient {
  final List<Uri> requests = [];

  int get versionLoads =>
      requests.where((u) => u.pathSegments.last == 'ocp_versions').length;

  /// The CVE list's page one, not the sidebar's 4 or a detail.
  int get cveListLoads => requests
      .where(
        (u) =>
            u.pathSegments.last == 'cve_records' &&
            u.queryParameters['limit'] == '50',
      )
      .length;

  /// The releases screen's page one, not the sidebar block's 3.
  int get releaseLoads => requests
      .where(
        (u) =>
            u.pathSegments.last == 'articles' &&
            (u.queryParameters['tags'] ?? '').startsWith('ov.') &&
            u.queryParameters['limit'] == '30',
      )
      .length;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = request.url;
    requests.add(url);
    var rows = <Map<String, dynamic>>[];
    switch (url.pathSegments.last) {
      case 'cve_records':
        final id = url.queryParameters['cve_id'];
        rows = id != null
            ? [_cve(id.replaceFirst('eq.', ''))]
            : [for (var i = 1001; i <= 1010; i++) _cve('CVE-2026-$i')];
      case 'articles':
        rows = [for (var i = 0; i < 29; i++) _article(i)];
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(rows))),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
  }
}

const _sections = [
  'OCP Versions',
  'CVE Alerts',
  'Releases',
  'Saved',
  'Submit a Link',
  'Settings',
];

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

  setUp(fake.requests.clear);

  Future<void> pumpHome(
    WidgetTester tester, {
    double textScale = 1.0,
    double width = 1280,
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
    await tester.pumpAndSettle();
  }

  /// A left-nav item. The nav comes first in the tree, before any section
  /// title or button that shares its words.
  Future<void> nav(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).hitTestable().first);
    await tester.pumpAndSettle();
  }

  final sidebarHeader = find.byKey(const ValueKey('desktop-sidebar-header'));
  final band = find.byKey(const ValueKey('desktop-header-band'));
  final headerBack = find.byKey(const ValueKey('desktop-header-back'));
  final centre = find.byType(DesktopSectionStack);
  Finder dividerOf(Finder box) =>
      find.descendant(of: box, matching: find.byType(Divider));
  Finder searchField() =>
      find.descendant(of: band, matching: find.byType(TextField));

  /// The bottom of the band's divider: where every section starts.
  double bandBottom(WidgetTester tester) =>
      tester.getRect(dividerOf(band)).bottom;

  /// A row of the Settings list, scrolled fully into the window first.
  Future<void> openSettingsRow(WidgetTester tester, String label) async {
    final row = find.descendant(
      of: find.byType(SettingsScreen),
      matching: find.text(label),
    );
    final list = find
        .descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    // From the top: Settings keeps its scroll offset after a sub-page.
    tester.state<ScrollableState>(list).position.jumpTo(0);
    await tester.pump();
    await tester.scrollUntilVisible(row, 200, scrollable: list);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
  }

  Future<void> openCveDetail(WidgetTester tester) async {
    await nav(tester, 'CVE Alerts');
    await tester.tap(find.byType(CveRecordRow).first);
    await tester.pumpAndSettle();
    expect(find.byType(CveDetailView).hitTestable(), findsOneWidget);
  }

  /// The band is the only bar: no AppBar anywhere (the shell has none
  /// either), no section title in the centre, the band's divider level
  /// with the sidebar's, and [screen] (the visible page) starting right
  /// under the band.
  void expectOnlyTheBand(WidgetTester tester, Finder screen, String reason) {
    expect(find.byType(AppBar), findsNothing, reason: reason);
    for (final title in [
      'OCP VERSIONS',
      'CVE ALERTS',
      'RELEASES',
      'SAVED',
      'SUBMIT A LINK',
    ]) {
      expect(
        find.descendant(of: centre, matching: find.text(title)),
        findsNothing,
        reason: '$reason: $title',
      );
    }
    expect(
      tester.getRect(dividerOf(band)).top,
      moreOrLessEquals(
        tester.getRect(dividerOf(sidebarHeader)).top,
        epsilon: 0.5,
      ),
      reason: '$reason: dividers',
    );
    expect(screen, findsOneWidget, reason: reason);
    expect(
      tester.getRect(screen).top,
      moreOrLessEquals(bandBottom(tester), epsilon: 0.5),
      reason: '$reason: starts under the band',
    );
  }

  IconButton refresh(WidgetTester tester) => tester.widget<IconButton>(
    find.widgetWithIcon(IconButton, Icons.refresh),
  );
  TextField search(WidgetTester tester) => tester.widget<TextField>(
    find.descendant(of: band, matching: find.byType(TextField)),
  );
  EditableText editable(WidgetTester tester) => tester.widget<EditableText>(
    find.descendant(of: band, matching: find.byType(EditableText)),
  );

  group('one header row', () {
    for (final scale in [1.0, 1.3]) {
      testWidgets('dividers share a row on every section at $scale', (
        tester,
      ) async {
        await pumpHome(tester, textScale: scale);
        final heights = <double>{};
        for (final section in ['All News', ..._sections]) {
          if (section != 'All News') await nav(tester, section);
          expect(band, findsOneWidget, reason: section);
          final sidebarTop = tester.getRect(dividerOf(sidebarHeader)).top;
          final bandTop = tester.getRect(dividerOf(band)).top;
          expect(
            bandTop,
            moreOrLessEquals(sidebarTop, epsilon: 0.5),
            reason: section,
          );
          // The band spans the centre column, between the two sidebars.
          final rect = tester.getRect(band);
          expect(rect.left, 240, reason: section);
          expect(rect.right, 1280 - 280, reason: section);
          heights.add(tester.getRect(band).height);
        }
        expect(heights, hasLength(1), reason: 'one band height: $heights');
        // ignore: avoid_print
        print(
          'desktop header band at text scale $scale: '
          '${heights.single - 1} + 1 divider, divider top '
          '${tester.getRect(dividerOf(band)).top}',
        );
      });
    }
  });

  // The sidebar's title block centres the wordmark (plus the PRO badge)
  // in the 240dp sidebar; the centre band stays left-aligned.
  group('sidebar wordmark', () {
    for (final scale in [1.0, 1.3]) {
      for (final pro in [false, true]) {
        testWidgets('is centred at $scale, ${pro ? 'Pro' : 'signed out'}', (
          tester,
        ) async {
          await pumpHome(tester, textScale: scale);
          final row = find
              .descendant(of: sidebarHeader, matching: find.byType(Row))
              .first;
          final badge = find.descendant(
            of: sidebarHeader,
            matching: find.byType(ProBadge),
          );
          expect(badge, findsNothing);
          if (pro) {
            // The debug long-press seam (kDebugMode is true in tests): the
            // dev PRO override, flipped back after the test because
            // EntitlementService is a singleton.
            await tester.longPress(row);
            await tester.pumpAndSettle();
            addTearDown(EntitlementService.instance.toggleDevProOverride);
            expect(badge, findsOneWidget);
          }
          final box = tester.getRect(
            find
                .ancestor(of: row, matching: find.byType(SizedBox))
                .first,
          );
          // The sidebar's 1px right border takes the last of its 240dp.
          expect(box.left, 0);
          final wordmark = tester.getRect(row);
          expect(
            wordmark.center.dx,
            moreOrLessEquals(box.center.dx, epsilon: 0.5),
          );
          expect(
            wordmark.center.dy,
            moreOrLessEquals(box.center.dy, epsilon: 0.5),
          );
          // ignore: avoid_print
          print(
            'sidebar wordmark at $scale${pro ? ' Pro' : ''}: '
            '${wordmark.left.toStringAsFixed(1)}..'
            '${wordmark.right.toStringAsFixed(1)} '
            '(centre ${wordmark.center.dx.toStringAsFixed(1)}), '
            'box ${box.left}..${box.right} x ${box.height}',
          );
        });
      }
    }
  });

  group('the only bar', () {
    final screens = <String, Finder>{
      'OCP Versions': find.byType(VersionsScreen).hitTestable(),
      'CVE Alerts': find.byType(CveScreen).hitTestable(),
      'Releases': find.byType(ReleasesScreen).hitTestable(),
      'Saved': find.byType(BookmarksScreen).hitTestable(),
      'Submit a Link': find.byType(SubmitScreen).hitTestable(),
      'Settings': find.byType(SettingsScreen).hitTestable(),
    };
    for (final scale in [1.0, 1.3]) {
      testWidgets('on every section and sub-page at $scale', (tester) async {
        await pumpHome(tester, textScale: scale);
        for (final MapEntry(key: section, value: screen) in screens.entries) {
          await nav(tester, section);
          expectOnlyTheBand(tester, screen, section);
          expect(headerBack, findsNothing, reason: section);
        }

        // The CVE desktop fixed area is the first thing under the band.
        await nav(tester, 'CVE Alerts');
        expect(
          tester.getRect(find.byKey(const ValueKey('cve-fixed-area'))).top,
          moreOrLessEquals(bandBottom(tester), epsilon: 0.5),
        );

        await openCveDetail(tester);
        expectOnlyTheBand(
          tester,
          find.byType(CveDetailView).hitTestable(),
          'CVE detail',
        );
        expect(headerBack.hitTestable(), findsOneWidget);

        await nav(tester, 'Settings');
        await openSettingsRow(tester, 'About');
        expectOnlyTheBand(
          tester,
          find.byType(AboutScreen).hitTestable(),
          'About',
        );
        await tester.tap(headerBack);
        await tester.pumpAndSettle();

        await openSettingsRow(tester, 'CVE notifications');
        expectOnlyTheBand(
          tester,
          find.byType(CveNotificationsScreen).hitTestable(),
          'CVE notifications',
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('header Back', () {
    testWidgets('a CVE detail: Back returns to the list, then goes', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      expect(headerBack, findsNothing);
      // No arrow means no gap: the search field starts at the padding.
      final searchLeft = tester.getRect(searchField()).left;

      await openCveDetail(tester);
      final back = tester.getRect(headerBack);
      expect(back.left, 240 + 20, reason: "at the band's left padding");
      expect(
        tester.getRect(searchField()).left,
        greaterThan(back.right),
        reason: 'before the search field',
      );

      await tester.tap(headerBack);
      await tester.pumpAndSettle();
      expect(find.byType(CveDetailView), findsNothing);
      expect(find.byType(CveScreen).hitTestable(), findsOneWidget);
      expect(headerBack, findsNothing);
      expect(tester.getRect(searchField()).left, searchLeft);
    });

    testWidgets('About and CVE notifications: Back returns to Settings', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'Settings');
      for (final (row, screen) in [
        ('About', find.byType(AboutScreen)),
        ('CVE notifications', find.byType(CveNotificationsScreen)),
      ]) {
        expect(headerBack, findsNothing, reason: row);
        await openSettingsRow(tester, row);
        expect(screen.hitTestable(), findsOneWidget, reason: row);
        expect(headerBack.hitTestable(), findsOneWidget, reason: row);
        await tester.tap(headerBack);
        await tester.pumpAndSettle();
        expect(screen, findsNothing, reason: row);
        expect(find.byType(SettingsScreen).hitTestable(), findsOneWidget);
        expect(headerBack, findsNothing, reason: row);
      }
    });

    testWidgets('it follows the current section only', (tester) async {
      await pumpHome(tester);
      await openCveDetail(tester);
      expect(headerBack, findsOneWidget);
      await nav(tester, 'Releases');
      expect(headerBack, findsNothing, reason: 'the detail is hidden');
      await nav(tester, 'CVE Alerts');
      expect(headerBack, findsOneWidget);
    });

    // canPop() is true while a sheet is open on a nested Navigator, but a
    // sheet is no page: no arrow over it. Refresh stays disabled, as for
    // any route on top.
    testWidgets('no arrow over a sheet; refresh still disabled', (
      tester,
    ) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      showModalBottomSheet<void>(
        context: tester.element(find.byType(CveScreen)),
        builder: (_) => const SizedBox(height: 100, child: Text('a sheet')),
      );
      await tester.pumpAndSettle();
      expect(find.text('a sheet').hitTestable(), findsOneWidget);
      expect(headerBack, findsNothing);
      expect(refresh(tester).onPressed, isNull);
      Navigator.of(tester.element(find.text('a sheet'))).pop();
      await tester.pumpAndSettle();
      expect(refresh(tester).onPressed, isNotNull);

      // Over a detail too.
      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      expect(headerBack, findsOneWidget);
      showModalBottomSheet<void>(
        context: tester.element(find.byType(CveDetailView)),
        builder: (_) => const SizedBox(height: 100, child: Text('a sheet')),
      );
      await tester.pumpAndSettle();
      expect(headerBack, findsNothing);
      Navigator.of(tester.element(find.text('a sheet'))).pop();
      await tester.pumpAndSettle();
      expect(headerBack, findsOneWidget);
    });
  });

  testWidgets('search acts on the feed and CVEs', (tester) async {
    await pumpHome(tester);

    // On the feed it works.
    expect(search(tester).enabled, isNot(false));
    await tester.enterText(
      find.descendant(of: band, matching: find.byType(TextField)),
      'istio',
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(search(tester).controller!.text, 'istio');

    for (final section in _sections) {
      await nav(tester, section);
      if (section == 'CVE Alerts') {
        // A CVE number search with its own (empty) text, not the feed's.
        expect(search(tester).enabled, isNot(false), reason: section);
        expect(search(tester).controller!.text, isEmpty);
        expect(find.byTooltip('Clear search'), findsNothing, reason: section);
      } else {
        // Its own field, saying so, never the feed's text.
        expect(search(tester).enabled, isFalse, reason: section);
        expect(
          search(tester).key,
          const ValueKey('desktop-search-none'),
          reason: section,
        );
        expect(
          search(tester).decoration!.hintText,
          'No search on this screen',
          reason: section,
        );
        expect(editable(tester).controller.text, isEmpty, reason: section);
        expect(find.text('istio'), findsNothing, reason: section);
        expect(find.byTooltip('Clear search'), findsNothing, reason: section);
      }
    }

    // The feed's text and query were kept underneath.
    await nav(tester, 'All News');
    expect(search(tester).enabled, isNot(false));
    expect(search(tester).controller!.text, 'istio');
    expect(find.byTooltip('Clear search'), findsOneWidget);
  });

  group('search field states', () {
    final box = find.byKey(const ValueKey('desktop-search-box'));
    final icon = find.byKey(const ValueKey('desktop-search-icon'));
    Finder text() =>
        find.descendant(of: band, matching: find.byType(EditableText));
    Color borderColour(WidgetTester t) =>
        ((t.widget<Container>(box).foregroundDecoration! as BoxDecoration)
                    .border!
                as Border)
            .top
            .color;

    testWidgets('the field, icon and text stay put across Ready, Searching '
        'and No search here', (tester) async {
      await pumpHome(tester);
      final ready = (
        tester.getRect(box),
        tester.getRect(icon),
        tester.getRect(text()).left,
        bandBottom(tester),
      );

      await tester.tap(searchField());
      await tester.enterText(searchField(), 'istio');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(borderColour(tester), kRed, reason: 'Searching');
      final searching = (
        tester.getRect(box),
        tester.getRect(icon),
        tester.getRect(text()).left,
        bandBottom(tester),
      );

      await nav(tester, 'Releases');
      expect(search(tester).enabled, isFalse);
      final none = (
        tester.getRect(box),
        tester.getRect(icon),
        tester.getRect(text()).left,
        bandBottom(tester),
      );
      debugPrint(
        'search field: box ${ready.$1}, icon ${ready.$2}, '
        'text left ${ready.$3}, band bottom ${ready.$4}',
      );
      expect(searching, ready);
      expect(none, ready);
      expect(ready.$1.height, 40);
    });

    // WCAG ratios from the theme constants: the hint is read text, the
    // enabled borders are UI marks.
    test('contrast: hints >= 4.5, Ready and Searching borders >= 3', () {
      for (final light in [false, true]) {
        final name = light ? 'light' : 'dark';
        final bg = light ? kLightBg : kBg;
        final surface = light ? kLightSurface : kSurface;
        final secondary = light ? kLightTextSecondary : kTextSecondary;
        final hintEnabled = contrast(secondary, surface);
        final hintDisabled = contrast(secondary, bg);
        final readyBorder = contrast(secondary, bg);
        final redBorder = contrast(kRed, bg);
        debugPrint(
          '$name: hint enabled ${hintEnabled.toStringAsFixed(2)}, '
          'hint disabled ${hintDisabled.toStringAsFixed(2)}, '
          'Ready border ${readyBorder.toStringAsFixed(2)}, '
          'kRed border ${redBorder.toStringAsFixed(2)}',
        );
        expect(hintEnabled, greaterThanOrEqualTo(4.5), reason: name);
        expect(hintDisabled, greaterThanOrEqualTo(4.5), reason: name);
        expect(readyBorder, greaterThanOrEqualTo(3), reason: name);
        expect(redBorder, greaterThanOrEqualTo(3), reason: name);
      }
    });

    testWidgets('disabled: the basic cursor, enabled: the text cursor', (
      tester,
    ) async {
      await pumpHome(tester);
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        pointer: 1,
      );
      await gesture.addPointer(location: tester.getCenter(text()));
      addTearDown(gesture.removePointer);
      await tester.pump();
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.text,
      );

      await nav(tester, 'Releases');
      await gesture.moveTo(tester.getCenter(text()));
      await tester.pump();
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.basic,
      );
    });

    /// Tabs from no focus until [target]'s node gets focus or the
    /// traversal comes round again. True when it got focus.
    Future<bool> tabReaches(WidgetTester tester, FocusNode target) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      final seen = <FocusNode>{};
      for (var i = 0; i < 200; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final node = FocusManager.instance.primaryFocus;
        if (node == target) return true;
        if (node == null || !seen.add(node)) return false;
      }
      return false;
    }

    testWidgets('Tab reaches the field on the feed and skips it elsewhere', (
      tester,
    ) async {
      await pumpHome(tester);
      expect(await tabReaches(tester, editable(tester).focusNode), isTrue);
      await tester.pumpAndSettle();

      await nav(tester, 'Releases');
      expect(await tabReaches(tester, editable(tester).focusNode), isFalse);
    });

    for (final width in [900.0, 1240.0, 1280.0]) {
      for (final scale in [1.0, 1.3]) {
        testWidgets('no overflow at $width, text scale $scale; the hint is '
            'one line', (tester) async {
          await pumpHome(tester, width: width, textScale: scale);
          for (final section in ['All News', 'CVE Alerts', 'Releases']) {
            await nav(tester, section);
            expect(tester.takeException(), isNull, reason: section);
            final hint = search(tester).decoration!.hintText!;
            final paragraph = tester.renderObject<RenderParagraph>(
              find.descendant(of: band, matching: find.text(hint)),
            );
            final why = '$section at $width / $scale';
            expect(
              paragraph.size.height,
              lessThan(2 * 13 * scale),
              reason: '$why: one line',
            );
            expect(
              paragraph.text.style?.overflow ?? paragraph.overflow,
              TextOverflow.ellipsis,
              reason: why,
            );
            debugPrint(
              '$why: hint width ${paragraph.size.width}, '
              'ellipsised ${paragraph.didExceedMaxLines}',
            );
          }
        });
      }
    }
  });

  testWidgets('the band holds no view-mode switch', (tester) async {
    await pumpHome(tester);
    for (final section in ['All News', ..._sections]) {
      await nav(tester, section);
      for (final icon in [Icons.view_list_rounded, Icons.grid_view_rounded]) {
        expect(
          find.descendant(of: band, matching: find.byIcon(icon)),
          findsNothing,
          reason: section,
        );
      }
    }
  });

  group('refresh', () {
    final loads = <String, int Function()>{
      'OCP Versions': () => fake.versionLoads,
      'CVE Alerts': () => fake.cveListLoads,
      'Releases': () => fake.releaseLoads,
    };
    for (final MapEntry(key: section, value: count) in loads.entries) {
      testWidgets('reloads $section', (tester) async {
        await pumpHome(tester);
        await nav(tester, section);
        final before = count();
        expect(before, greaterThan(0), reason: 'the first visit loads');
        expect(refresh(tester).onPressed, isNotNull);
        await tester.tap(find.byTooltip('Refresh'));
        await tester.pumpAndSettle();
        expect(count(), before + 1);
      });
    }

    // A refresh reloads page one with the section's current sort and
    // filters: it is the same _load() a filter change runs, not a reset.
    testWidgets('keeps the CVE sort and severity filter', (tester) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterPill, 'CVE ID'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterPill, 'HIGH'));
      await tester.pumpAndSettle();

      List<Uri> listLoads() => fake.requests
          .where(
            (u) =>
                u.pathSegments.last == 'cve_records' &&
                u.queryParameters['limit'] == '50',
          )
          .toList();
      final before = listLoads().length;
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pumpAndSettle();

      final loads = listLoads();
      expect(loads, hasLength(before + 1));
      final p = loads.last.queryParameters;
      expect(
        p['order'],
        'cve_year.desc.nullslast,cve_seq.desc.nullslast,cve_id.asc.nullslast',
      );
      expect(p['severity'], 'in.("high","important")');
      expect(p['offset'] ?? '0', '0', reason: 'page one');
      // The controls still show the choice.
      for (final label in ['CVE ID', 'HIGH']) {
        expect(
          tester
              .widget<FilterPill>(find.widgetWithText(FilterPill, label))
              .selected,
          isTrue,
          reason: label,
        );
      }
    });

    testWidgets('is disabled on Saved, Submit and Settings', (tester) async {
      await pumpHome(tester);
      expect(refresh(tester).onPressed, isNotNull, reason: 'feed');
      for (final section in ['Saved', 'Submit a Link', 'Settings']) {
        await nav(tester, section);
        expect(refresh(tester).onPressed, isNull, reason: section);
      }
    });

    testWidgets('is disabled while a CVE detail is open', (tester) async {
      await pumpHome(tester);
      await nav(tester, 'CVE Alerts');
      expect(refresh(tester).onPressed, isNotNull);
      await tester.tap(find.byType(CveRecordRow).first);
      await tester.pumpAndSettle();
      expect(find.byType(CveDetailView).hitTestable(), findsOneWidget);
      expect(refresh(tester).onPressed, isNull);

      await tester.tap(headerBack);
      await tester.pumpAndSettle();
      expect(find.byType(CveDetailView), findsNothing);
      expect(refresh(tester).onPressed, isNotNull);
    });
  });

  testWidgets('the feed list clips its cards to its viewport', (tester) async {
    await pumpHome(tester);
    final feedList = find.ancestor(
      of: find.byType(ArticleCard).first,
      matching: find.byType(ListView),
    );
    expect(feedList, findsOneWidget);
    expect(tester.widget<ListView>(feedList).clipBehavior, isNot(Clip.none));
  });
}
