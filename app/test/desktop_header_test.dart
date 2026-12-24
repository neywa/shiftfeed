// The desktop shell's header band, in the real HomeScreen:
// - one band across the whole window on every section, with one divider,
//   above all three columns, in three slots as wide as those columns;
// - search works on the feed and CVEs only;
// - the actions are Refresh and the theme toggle, no others;
// - refresh reloads The Daily Shift, Versions, CVEs and Releases, and is disabled, with a
//   muted icon, on Saved, Submit and Settings, and while a CVE detail or a
//   sheet is open;
// - it is the only bar: no section, CVE detail, About or CVE notifications
//   shows an AppBar or title, and each starts right under the band;
// - a sub-page on a nested Navigator puts a Back arrow before the search
//   field, never over a bottom sheet;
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
import 'package:shiftfeed/screens/daily_shift_screen.dart';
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
import 'package:shiftfeed/widgets/main_app_bar.dart' show digestIsWeb;
import 'package:shiftfeed/widgets/paywall_sheet.dart';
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

/// Serves `cve_records`, `articles`, `ocp_versions` and one source, `[]` for
/// everything else. Every response stays under 10 kB: past that, postgrest
/// decodes in an isolate, which never finishes under the test clock.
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

  /// The Daily Shift's page one, not the month menu's first date.
  int get briefingLoads => requests
      .where(
        (u) =>
            u.pathSegments.last == 'digests' &&
            u.queryParameters['limit'] == '10' &&
            !u.queryParameters.containsKey('digest_date'),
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
      case 'digests':
        rows = digestRows(url);
      case 'articles':
        rows = [for (var i = 0; i < 29; i++) _article(i)];
      case 'ocp_versions':
        // So the sidebar's block has data, and Refresh reloads only the
        // Versions screen.
        rows = [
          for (final m in ['4.22', '4.21', '4.20'])
            {
              'id': 'row-$m',
              'minor_version': m,
              'latest_stable': '$m.9',
              'updated_at': '2026-12-08T00:00:00Z',
            },
        ];
      case 'article_sources':
        // So the left panel shows its SOURCES heading.
        rows = [
          {'source': 'Istio Blog'},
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

const _sections = [
  'The Daily Shift',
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
    // The Daily Shift is free on the web; a native app here would be asked
    // for Pro.
    digestIsWeb = true;
  });

  setUp(fake.requests.clear);

  Future<void> pumpHome(
    WidgetTester tester, {
    double textScale = 1.0,
    double width = 1280,
    ThemeMode mode = ThemeMode.dark,
  }) async {
    setSurface(tester, width, heightDp: 800);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => ThemeNotifier(initial: mode),
          ),
        ],
        child: host(
          const HomeScreen(),
          textScale: textScale,
          theme: mode == ThemeMode.dark ? appTheme() : lightTheme(),
        ),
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

  final band = find.byKey(const ValueKey('desktop-header-band'));
  final headerBack = find.byKey(const ValueKey('desktop-header-back'));
  final wordmarkSlot = find.byKey(const ValueKey('desktop-header-wordmark'));
  final centreSlot = find.byKey(const ValueKey('desktop-header-centre'));
  final actionsSlot = find.byKey(const ValueKey('desktop-header-actions'));
  final searchBox = find.byKey(const ValueKey('desktop-search-box'));
  final rightSidebar = find.byKey(const ValueKey('desktop-right-sidebar'));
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

  /// One band from the window's left edge to its right, with one divider as
  /// wide, and all three columns starting right under it.
  void expectFullWidthBand(WidgetTester tester, String reason) {
    final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
    expect(band, findsOneWidget, reason: reason);
    expect(dividerOf(band), findsOneWidget, reason: reason);
    for (final box in [band, dividerOf(band)]) {
      final rect = tester.getRect(box);
      expect(rect.left, 0, reason: reason);
      expect(rect.right, moreOrLessEquals(width), reason: reason);
    }
    final bottom = bandBottom(tester);
    final columns = {
      'left': find
          .ancestor(of: find.text('SOURCES'), matching: find.byType(Container))
          .first,
      'centre': centre,
      'right': rightSidebar,
    };
    for (final MapEntry(key: name, value: column) in columns.entries) {
      final rect = tester.getRect(column);
      expect(rect.top, moreOrLessEquals(bottom), reason: '$reason: $name top');
      expect(
        rect.bottom,
        moreOrLessEquals(800, epsilon: 0.5),
        reason: '$reason: $name bottom',
      );
    }
  }

  /// The band is the only bar: no AppBar anywhere (the shell has none
  /// either), no section title in the centre, one divider across the whole
  /// window, and [screen] (the visible page) starting right under the band.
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
    expectFullWidthBand(tester, reason);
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
      testWidgets('one divider, one y on every section and sub-page at '
          '$scale', (tester) async {
        await pumpHome(tester, textScale: scale);
        final tops = <String, double>{};
        void check(String where) {
          expectFullWidthBand(tester, where);
          tops[where] = tester.getRect(dividerOf(band)).top;
        }

        for (final section in ['All News', ..._sections]) {
          if (section != 'All News') await nav(tester, section);
          check(section);
        }
        await openSettingsRow(tester, 'About');
        check('About');
        await tester.tap(headerBack);
        await tester.pumpAndSettle();
        await openSettingsRow(tester, 'CVE notifications');
        check('CVE notifications');
        await openCveDetail(tester);
        check('CVE detail');

        expect(tops, hasLength(11));
        // 82.0 / 93.0: where the two dividers were before the bands merged.
        expect(tops.values.toSet(), {scale == 1.0 ? 82.0 : 93.0});
        debugPrint('desktop header band at text scale $scale: '
            'divider top ${tops.values.first}');
      });
    }

    for (final mode in [ThemeMode.dark, ThemeMode.light]) {
      testWidgets('is one bgOf surface in ${mode.name}', (tester) async {
        await pumpHome(tester, mode: mode);
        final surface = tester.widget<Material>(
          find.descendant(of: band, matching: find.byType(Material)).first,
        );
        expect(surface.color, mode == ThemeMode.dark ? kBg : kLightBg);
        // No column border runs through it.
        final bordered = find.descendant(
          of: band,
          matching: find.byWidgetPredicate((w) {
            final d = w is Container ? w.decoration : null;
            final border = d is BoxDecoration ? d.border : null;
            return border is Border &&
                (border.left != BorderSide.none ||
                    border.right != BorderSide.none);
          }),
        );
        expect(bordered, findsNothing);
      });
    }
  });

  group('the three slots', () {
    for (final width in [900.0, 1240.0, 1280.0, 1920.0]) {
      testWidgets('line up with the columns at $width', (tester) async {
        await pumpHome(tester, width: width);
        void check(String where) {
          final word = tester.getRect(wordmarkSlot);
          final mid = tester.getRect(centreSlot);
          final actions = tester.getRect(actionsSlot);
          final column = tester.getRect(centre);
          expect((word.left, word.right), (0, 240), reason: where);
          expect(mid.left, moreOrLessEquals(column.left), reason: where);
          expect(mid.right, moreOrLessEquals(column.right), reason: where);
          expect(actions.width, 280, reason: where);
          expect(actions.right, moreOrLessEquals(width), reason: where);
          final theme = find.descendant(
            of: actionsSlot,
            matching: find.widgetWithIcon(IconButton, Icons.light_mode),
          );
          expect(
            tester.getRect(theme).right,
            moreOrLessEquals(width - 20),
            reason: where,
          );
          // The order: refresh, theme.
          final xs = [
            for (final icon in [
              Icons.refresh,
              Icons.light_mode,
            ])
              tester
                  .getCenter(
                    find.descendant(
                      of: actionsSlot,
                      matching: find.byIcon(icon),
                    ),
                  )
                  .dx,
          ];
          expect(xs, [...xs]..sort(), reason: where);
        }

        for (final section in const [
          'All News',
          'The Daily Shift',
          'CVE Alerts',
          'Releases',
        ]) {
          await nav(tester, section);
          check(section);
          final field = tester.getRect(searchBox);
          expect(field.left, 240 + 12, reason: section);
          expect(
            field.right,
            moreOrLessEquals(width - 280 - 12),
            reason: section,
          );
          if (section == 'All News') {
            final card = tester.getRect(find.byType(ArticleCard).first);
            expect(field.left, moreOrLessEquals(card.left));
            expect(field.right, moreOrLessEquals(card.right));
          }
        }
        final without = tester.getRect(searchBox);
        await openCveDetail(tester);
        check('CVE detail');
        // Back takes room at the start only: the right edge stays.
        final withBack = tester.getRect(searchBox);
        expect(withBack.left, greaterThan(without.left));
        expect(withBack.right, moreOrLessEquals(without.right));
        debugPrint('search field at $width: ${without.width}dp, '
            'with Back ${withBack.width}dp');
      });
    }
  });

  testWidgets('the actions are Refresh and theme everywhere', (
    tester,
  ) async {
    await pumpHome(tester);
    for (final section in ['All News', ..._sections]) {
      await nav(tester, section);
      final buttons = find.descendant(
        of: actionsSlot,
        matching: find.byType(IconButton),
      );
      expect(
        [for (final b in tester.widgetList<IconButton>(buttons)) b.tooltip],
        ['Refresh', 'Light mode'],
        reason: section,
      );
      final icons = find.descendant(
        of: actionsSlot,
        matching: find.byType(Icon),
      );
      expect(
        [for (final i in tester.widgetList<Icon>(icons)) i.icon],
        [Icons.refresh, Icons.light_mode],
        reason: section,
      );
    }
  });

  // The wordmark (plus the PRO badge) is centred in its 240dp slot.
  group('wordmark', () {
    for (final scale in [1.0, 1.3]) {
      for (final pro in [false, true]) {
        testWidgets('is centred at $scale, ${pro ? 'Pro' : 'signed out'}', (
          tester,
        ) async {
          await pumpHome(tester, textScale: scale);
          final row = find
              .descendant(of: wordmarkSlot, matching: find.byType(Row))
              .first;
          final badge = find.descendant(
            of: wordmarkSlot,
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
          final wordmark = tester.getRect(row);
          expect(wordmark.center.dx, moreOrLessEquals(120, epsilon: 0.5));
          expect(
            wordmark.center.dy,
            moreOrLessEquals(
              tester.getRect(dividerOf(band)).top / 2,
              epsilon: 0.5,
            ),
          );
          debugPrint(
            'wordmark at $scale${pro ? ' Pro' : ''}: '
            '${wordmark.left.toStringAsFixed(1)}..'
            '${wordmark.right.toStringAsFixed(1)}',
          );
        });
      }
    }
  });

  group('the only bar', () {
    final screens = <String, Finder>{
      'The Daily Shift': find.byType(DailyShiftScreen).hitTestable(),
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

        // The CVE desktop top area is the first thing under the band.
        await nav(tester, 'CVE Alerts');
        expect(
          tester.getRect(find.byKey(const ValueKey('cve-top-area'))).top,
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
      // No arrow means no gap: the search field starts at the slot's
      // padding.
      final searchLeft = tester.getRect(searchField()).left;

      await openCveDetail(tester);
      final back = tester.getRect(headerBack);
      expect(back.left, 240 + 12, reason: "at the centre content's left edge");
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

    for (final width in [900.0, 1240.0, 1280.0, 1920.0]) {
      for (final scale in [1.0, 1.3]) {
        testWidgets('no overflow at $width, text scale $scale; the hint is '
            'one line', (tester) async {
          await pumpHome(tester, width: width, textScale: scale);
          for (final section in const [
          'All News',
          'The Daily Shift',
          'CVE Alerts',
          'Releases',
        ]) {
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
          // The other sections, and the sub-pages with Back in the band.
          for (final section in [
            'The Daily Shift',
            'OCP Versions',
            'Saved',
            'Submit a Link',
            'Settings',
          ]) {
            await nav(tester, section);
            expect(tester.takeException(), isNull, reason: section);
          }
          for (final row in ['About', 'CVE notifications']) {
            await openSettingsRow(tester, row);
            expect(headerBack, findsOneWidget, reason: row);
            expect(tester.takeException(), isNull, reason: row);
            await tester.tap(headerBack);
            await tester.pumpAndSettle();
          }
          await openCveDetail(tester);
          expect(tester.takeException(), isNull, reason: 'CVE detail');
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
      'The Daily Shift': () => fake.briefingLoads,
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

    for (final (mode, active, muted) in [
      (ThemeMode.dark, kTextSecondary, kTextMuted),
      (ThemeMode.light, kLightTextSecondary, kLightTextMuted),
    ]) {
      testWidgets('its icon is muted exactly while disabled, ${mode.name}', (
        tester,
      ) async {
        await pumpHome(tester, mode: mode);
        void check(String where, {required bool enabled}) {
          final button = refresh(tester);
          expect(
            button.onPressed,
            enabled ? isNotNull : isNull,
            reason: where,
          );
          expect(
            (button.icon as Icon).color,
            enabled ? active : muted,
            reason: where,
          );
        }

        for (final (section, enabled) in [
          ('All News', true),
          ('The Daily Shift', true),
          ('OCP Versions', true),
          ('CVE Alerts', true),
          ('Releases', true),
          ('Saved', false),
          ('Submit a Link', false),
          ('Settings', false),
        ]) {
          await nav(tester, section);
          check(section, enabled: enabled);
        }

        await openCveDetail(tester);
        check('CVE detail', enabled: false);
        await tester.tap(headerBack);
        await tester.pumpAndSettle();
        check('detail closed', enabled: true);

        showModalBottomSheet<void>(
          context: tester.element(find.byType(CveScreen)),
          builder: (_) => const SizedBox(height: 100, child: Text('a sheet')),
        );
        await tester.pumpAndSettle();
        expect(find.text('a sheet').hitTestable(), findsOneWidget);
        check('sheet', enabled: false);
        Navigator.of(tester.element(find.text('a sheet'))).pop();
        await tester.pumpAndSettle();
        check('sheet closed', enabled: true);
      });
    }
  });

  testWidgets('the feed list clips its cards to its viewport', (tester) async {
    await pumpHome(tester);
    final feedList = find.ancestor(
      of: find.byType(ArticleCard).first,
      matching: find.byType(CustomScrollView),
    );
    expect(feedList, findsOneWidget);
    expect(tester.widget<CustomScrollView>(feedList).clipBehavior, isNot(Clip.none));
  });

  group('The Daily Shift: who may open it', () {
    final screen = find.byType(DailyShiftScreen, skipOffstage: false);
    final paywall = find.byType(PaywallSheet);

    void native() {
      digestIsWeb = false;
      addTearDown(() => digestIsWeb = true);
    }

    testWidgets('web: it opens', (tester) async {
      await pumpHome(tester);
      await nav(tester, 'The Daily Shift');
      expect(screen.hitTestable(), findsOneWidget);
      expect(paywall, findsNothing);
    });

    testWidgets('native without Pro: the paywall, and the section stays', (
      tester,
    ) async {
      native();
      await pumpHome(tester);
      await nav(tester, 'Releases');
      await nav(tester, 'The Daily Shift');
      expect(paywall, findsOneWidget);
      expect(screen, findsNothing);
      Navigator.of(tester.element(paywall)).pop();
      await tester.pumpAndSettle();
      expect(paywall, findsNothing);
      expect(find.byType(ReleasesScreen).hitTestable(), findsOneWidget);
      expect(screen, findsNothing);
      expect(fake.briefingLoads, 0);
    });

    testWidgets('native with Pro: it opens', (tester) async {
      native();
      await EntitlementService.instance.toggleDevProOverride();
      addTearDown(EntitlementService.instance.toggleDevProOverride);
      await pumpHome(tester);
      await nav(tester, 'The Daily Shift');
      expect(screen.hitTestable(), findsOneWidget);
      expect(paywall, findsNothing);
    });
  });
}
