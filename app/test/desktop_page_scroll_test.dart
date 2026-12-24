// Whole-page scrolling in the desktop shell, in the real HomeScreen with
// real pointer events. Everything below the header band moves as one page:
// the page offset is the centre page's scroll offset, and each side column
// shows its content at min(page offset, its own maximum).
//
// Supabase runs against a fake HTTP client, as in home_cve_section_test.dart.
// Every response stays under 10 kB: past that, postgrest decodes in an
// isolate, which never finishes under the test clock.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/screens/cve_notifications_screen.dart';
import 'package:shiftfeed/screens/desktop_page_scroll.dart';
import 'package:shiftfeed/screens/desktop_sections.dart';
import 'package:shiftfeed/screens/home_screen.dart';
import 'package:shiftfeed/screens/settings_screen.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';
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

  /// Pages of briefings, not the month menu's first date.
  int digestRequests = 0;

  void reset() {
    hold = null;
    emptyCves = false;
    fail = false;
    listRequests = 0;
    digestRequests = 0;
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
        if (q['limit'] == '10') digestRequests++;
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

/// Keeps the last rect drawn: the scrollbar's thumb.
class _ThumbCanvas implements Canvas {
  Rect? last;

  @override
  void drawRect(Rect rect, Paint paint) => last = rect;

  @override
  void drawRRect(RRect rrect, Paint paint) => last = rrect.outerRect;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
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

  void resize(WidgetTester tester, double width, double height) =>
      tester.view.physicalSize =
          Size(width, height) * tester.view.devicePixelRatio;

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
  }) async {
    setSurface(tester, width, heightDp: height);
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

  double range(WidgetTester tester) =>
      math.max(left(tester).maxScrollExtent, right(tester).maxScrollExtent);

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

  /// A point over the left column, the centre and the right column.
  List<Offset> columns(double width, double height) => [
    Offset(120, height - 100),
    Offset(240 + (width - 520) / 2, height - 100),
    Offset(width - 140, height - 100),
  ];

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

  Rect thumb(WidgetTester tester) {
    final paint = find.descendant(
      of: find.byType(Scrollbar),
      matching: find.byWidgetPredicate(
        (w) => w is CustomPaint && w.foregroundPainter is ScrollbarPainter,
      ),
    );
    expect(paint, findsOneWidget, reason: 'one scrollbar in the shell');
    final canvas = _ThumbCanvas();
    tester
        .widget<CustomPaint>(paint)
        .foregroundPainter!
        .paint(canvas, tester.getSize(paint));
    return canvas.last!;
  }

  /// The thumb is where the page's own offset says, without a scroll.
  void expectThumb(WidgetTester tester, [String? reason]) {
    final p = page(tester);
    final track = tester.getSize(find.byType(DesktopPageFrame)).height;
    final rect = thumb(tester);
    final extent = p.viewportDimension + p.maxScrollExtent;
    expect(
      rect.height,
      closeTo(
        math.max(48, track * p.viewportDimension / extent),
        1.5,
      ),
      reason: reason,
    );
    expect(
      rect.top,
      closeTo(
        (track - rect.height) * p.pixels / p.maxScrollExtent,
        1.5,
      ),
      reason: reason,
    );
  }

  final search = find.descendant(
    of: find.byKey(const ValueKey('desktop-header-band')),
    matching: find.byType(TextField),
  );
  final headerBack = find.byKey(const ValueKey('desktop-header-back'));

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

  // 1000: every table section in its narrow layout.
  for (final width in [1280.0, 1000.0]) {
    group('at ${width.toInt()}x800', () {
      testWidgets('100 of wheel over any column moves all three by 100', (
        tester,
      ) async {
        await pumpHome(tester, width: width);
        for (final label in sections) {
          await nav(tester, label);
          expect(page(tester).pixels, 0, reason: label);
          for (final (i, at) in columns(width, 800).indexed) {
            final before = (
              page(tester).pixels,
              tester.getRect(find.text('SOURCES')).top,
              tester.getRect(find.text('POPULAR TAGS')).top,
            );
            await wheel(tester, at, 100);
            final where = '$label, column $i';
            // Same frame: one pump after the event.
            expect(page(tester).pixels - before.$1, 100, reason: where);
            expect(
              before.$2 - tester.getRect(find.text('SOURCES')).top,
              closeTo(100, 0.5),
              reason: where,
            );
            expect(
              before.$3 - tester.getRect(find.text('POPULAR TAGS')).top,
              closeTo(
                math.min(100, right(tester).maxScrollExtent - before.$1),
                0.5,
              ),
              reason: where,
            );
            expectInStep(tester, where);
          }
        }
      });

      testWidgets('short pages scroll to the longest side column\'s end', (
        tester,
      ) async {
        await pumpHome(tester, width: width);

        Future<void> check(String state) async {
          await scrollTo(tester, 0);
          for (final at in columns(width, 800)) {
            await wheel(tester, at, 5000);
            expect(
              page(tester).pixels,
              moreOrLessEquals(range(tester), epsilon: 0.5),
              reason: state,
            );
            expect(
              page(tester).maxScrollExtent,
              moreOrLessEquals(range(tester), epsilon: 0.5),
              reason: state,
            );
            expectInStep(tester, state);
            await wheel(tester, at, -5000);
            expect(page(tester).pixels, 0, reason: state);
            expectInStep(tester, state);
          }
        }

        expect(range(tester), greaterThan(100));
        await nav(tester, 'Submit a Link');
        await check('Submit a Link');
        await nav(tester, 'Saved');
        await check('Saved, empty');

        fake.emptyCves = true;
        await nav(tester, 'CVE Alerts');
        expect(find.byType(CveRecordRow), findsNothing);
        await check('CVEs, empty');

        fake.hold = Completer();
        await tester.tap(find.byTooltip('Refresh'));
        await settle(tester);
        expect(
          find.byType(CircularProgressIndicator).hitTestable(),
          findsOneWidget,
        );
        await check('CVEs, loading');
        fake.fail = true;
        fake.hold!.complete();
        fake.hold = null;
        await settle(tester);
        expect(find.text("Couldn't load CVEs"), findsOneWidget);
        await check('CVEs, error');
        await nav(tester, 'Releases');
        expect(find.text("Couldn't load releases"), findsOneWidget);
        await check('Releases, error');

        fake.fail = false;
        fake.hold = Completer();
        await tester.tap(find.byTooltip('Refresh'));
        await settle(tester);
        await check('Releases, loading');
        fake.hold!.complete();
        await settle(tester);
      });
    });
  }

  testWidgets('far down the sides are at their end; back up from the exact '
      'offset', (tester) async {
    await pumpHome(tester);
    final shorter = math.min(
      left(tester).maxScrollExtent,
      right(tester).maxScrollExtent,
    );
    await scrollTo(tester, 2500);
    expect(left(tester).pixels, left(tester).maxScrollExtent);
    expect(right(tester).pixels, right(tester).maxScrollExtent);
    // Up over each column in turn, odd steps, through both ends.
    final at = columns(1280, 800);
    for (var i = 0; page(tester).pixels > 0; i++) {
      await wheel(tester, at[i % 3], -73);
      expectInStep(tester, 'at ${page(tester).pixels}');
    }
    expect(shorter, greaterThan(0));
    expect(left(tester).pixels, 0);
  });

  for (final width in [1280.0, 1000.0]) {
    testWidgets('a filter click leaves the page where it is, ${width.toInt()}'
        'x500', (tester) async {
      await pumpHome(tester, width: width, height: 500);
      await nav(tester, 'CVE Alerts');
      if (width == 1280) {
        await tester.tap(find.byKey(const ValueKey('cve-more-filters-toggle')));
        await settle(tester);
        await scrollTo(tester, 40);
        final pill = find.widgetWithText(FilterPill, 'GITOPS');
        final top = tester.getRect(pill).top;
        final requests = fake.listRequests;
        fake.hold = Completer();
        await tester.tap(pill);
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          expect(tester.getRect(pill).top, top, reason: 'loading');
          expectInStep(tester);
        }
        expect(fake.listRequests, requests + 1, reason: 'it did reload');
        fake.hold!.complete();
        fake.hold = null;
        await settle(tester);
        expect(tester.getRect(pill).top, top, reason: 'loaded');
        expect(page(tester).pixels, 40);
      } else {
        await scrollTo(tester, 15);
        await tester.tap(find.byKey(const ValueKey('cve-filters-button')));
        await settle(tester);
        final sheet = find.byType(BottomSheet);
        await tester.tap(
          find.descendant(of: sheet, matching: find.text('CRITICAL')),
        );
        final requests = fake.listRequests;
        Navigator.of(tester.element(sheet)).pop();
        await settle(tester);
        expect(sheet, findsNothing);
        expect(fake.listRequests, requests + 1, reason: 'it did reload');
        expect(page(tester).pixels, 15);
      }

      await nav(tester, 'Releases');
      if (width == 1280) {
        await tester.tap(find.byKey(const ValueKey('releases-filters-toggle')));
        await settle(tester);
      }
      await scrollTo(tester, 20);
      final pill = find.widgetWithText(FilterPill, 'ISTIO');
      final top = tester.getRect(pill).top;
      fake.hold = Completer();
      await tester.tap(pill);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.getRect(pill).top, top, reason: 'loading');
      fake.hold!.complete();
      await settle(tester);
      expect(tester.getRect(pill).top, top, reason: 'loaded');
      expect(tester.takeException(), isNull);
    });
  }

  group('where the page starts', () {
    testWidgets('a menu item, a source and a tag start at the top', (
      tester,
    ) async {
      await pumpHome(tester);

      Future<void> expectTopAfter(String what, Finder target) async {
        await scrollTo(tester, page(tester).maxScrollExtent);
        // The click itself, wherever the target is by now.
        final ink = find.ancestor(of: target, matching: find.byType(InkWell));
        if (ink.evaluate().isNotEmpty) {
          tester.widget<InkWell>(ink.first).onTap!();
        } else {
          tester
              .widget<GestureDetector>(
                find
                    .ancestor(of: target, matching: find.byType(GestureDetector))
                    .first,
              )
              .onTap!();
        }
        await tester.pump();
        await tester.pump();
        expect(page(tester).pixels, 0, reason: what);
        expectInStep(tester, what);
        await settle(tester);
        expect(page(tester).pixels, 0, reason: '$what, loaded');
        expectInStep(tester, what);
        expectThumb(tester, what);
      }

      // Already selected.
      await expectTopAfter('All News again', find.text('All News'));
      final source = find.descendant(
        of: find.byType(DesktopSideColumn).first,
        matching: find.text('Source 01'),
      );
      await expectTopAfter('a source with one article', source);
      expect(page(tester).maxScrollExtent, closeTo(range(tester), 0.5));
      await expectTopAfter('All News', find.text('All News'));
      await expectTopAfter(
        'a tag',
        find.descendant(
          of: find.byType(DesktopSideColumn).last,
          matching: find.text('#istio'),
        ),
      );
      await expectTopAfter('CVE Alerts', find.text('CVE Alerts'));
      await expectTopAfter('CVE Alerts again', find.text('CVE Alerts'));
      await expectTopAfter(
        'VIEW ALL',
        find.text('LATEST CVES'),
      );
      await expectTopAfter('a TOP SOURCES row', find.descendant(
        of: find.byType(DesktopSideColumn).last,
        matching: find.text('Source 01'),
      ));
    });

    testWidgets('Refresh and a new header search start at the top', (
      tester,
    ) async {
      await pumpHome(tester);
      await scrollTo(tester, 2000);
      await tester.tap(find.byTooltip('Refresh'));
      await settle(tester);
      expect(page(tester).pixels, 0);
      expectInStep(tester);

      await scrollTo(tester, 2000);
      await tester.enterText(search, 'needle');
      await settle(tester);
      expect(page(tester).pixels, 0);
      expectInStep(tester);
      await scrollTo(tester, 50);
      await tester.enterText(search, '');
      await settle(tester);
      expect(page(tester).pixels, 0, reason: 'cleared');

      await nav(tester, 'CVE Alerts');
      for (final text in ['2026', 'not a number']) {
        await scrollTo(tester, 50);
        await tester.enterText(search, text);
        await settle(tester);
        expect(page(tester).pixels, 0, reason: text);
        expectInStep(tester);
      }
    });

    testWidgets('a detail opens at its top; both Backs return to where the '
        'list and the feed were', (tester) async {
      await pumpHome(tester);
      await scrollTo(tester, 700);
      await nav(tester, 'CVE Alerts');
      for (final system in [false, true]) {
        await scrollTo(tester, 240);
        await tester.tap(find.byType(CveRecordRow).hitTestable().at(2));
        await settle(tester);
        expect(find.byType(CveDetailView).hitTestable(), findsOneWidget);
        expect(page(tester).pixels, 0);
        expectInStep(tester);
        expectThumb(tester);
        await scrollTo(tester, 90);
        if (system) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(headerBack);
        }
        await settle(tester);
        expect(page(tester).pixels, 240);
        expectInStep(tester);
        expectThumb(tester);
      }
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(page(tester).pixels, 700);
      expectInStep(tester);
      expectThumb(tester);
    });

    testWidgets('About and CVE notifications open at the top, Back returns', (
      tester,
    ) async {
      await pumpHome(tester, height: 500);
      await nav(tester, 'Settings');
      while (find.text('About').hitTestable().evaluate().isEmpty) {
        await wheel(tester, columns(1280, 500)[1], 100);
      }
      final at = page(tester).pixels;
      expect(at, greaterThan(0));
      await tester.tap(find.text('About'));
      await settle(tester);
      expect(page(tester).pixels, 0);
      expectInStep(tester);
      await tester.tap(headerBack);
      await settle(tester);
      expect(page(tester).pixels, at);
      expectInStep(tester);

      Navigator.of(tester.element(find.byType(SettingsScreen))).push(
        MaterialPageRoute<void>(builder: (_) => const CveNotificationsScreen()),
      );
      await settle(tester);
      expect(page(tester).pixels, 0);
      await wheel(tester, columns(1280, 500).first, 60);
      expect(page(tester).pixels, 60);
      expectInStep(tester);
    });
  });

  testWidgets('the wheel over the header, or with Shift, moves nothing', (
    tester,
  ) async {
    await pumpHome(tester);
    for (final x in [100.0, 640.0, 1200.0]) {
      await wheel(tester, Offset(x, 40), 100);
      expect(page(tester).pixels, 0);
    }
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    for (final at in columns(1280, 800)) {
      await wheel(tester, at, 100);
      expect(page(tester).pixels, 0);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  });

  testWidgets('with a sheet open the page does not scroll', (tester) async {
    await pumpHome(tester, width: 1000);
    await nav(tester, 'CVE Alerts');
    await scrollTo(tester, 10);
    final list = page(tester);
    await tester.tap(find.byKey(const ValueKey('cve-filters-button')));
    await settle(tester);
    expect(find.byType(BottomSheet), findsOneWidget);
    for (final at in [
      ...columns(1000, 800),
      const Offset(480, 120), // the barrier over the page
      const Offset(997, 300), // the scrollbar
    ]) {
      await wheel(tester, at, 100);
      expect(list.pixels, 10, reason: '$at');
    }
    await tester.fling(
      find.text('Source 05'),
      const Offset(0, -200),
      1500,
    );
    await settle(tester);
    expect(list.pixels, 10, reason: 'touch');
    await tester.dragFrom(
      const Offset(997, 100),
      const Offset(0, 200),
      kind: PointerDeviceKind.mouse,
    );
    await settle(tester);
    expect(list.pixels, 10, reason: 'the thumb');

    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await settle(tester);
    await wheel(tester, columns(1000, 800).first, 100);
    expect(page(tester).pixels, 110, reason: 'closed: it scrolls again');
  });

  testWidgets('scroll keys with the focus in a side column move the page', (
    tester,
  ) async {
    await pumpHome(tester, height: 500);
    for (final label in ['All News', 'LATEST CVES']) {
      page(tester).jumpTo(0);
      await tester.pump();
      final focus = Focus.of(tester.element(find.text(label)));
      focus.requestFocus();
      await tester.pump();
      expect(focus.hasPrimaryFocus, isTrue);
      final context = focus.context!;

      Future<void> press(AxisDirection d, ScrollIncrementType type) async {
        // The web's arrow and Page keys and Space all send this intent; the
        // test platform maps only some of the keys.
        Actions.invoke(context, ScrollIntent(direction: d, type: type));
        await settle(tester);
        expectInStep(tester);
      }

      await press(AxisDirection.down, ScrollIncrementType.line);
      expect(page(tester).pixels, 50);
      await press(AxisDirection.down, ScrollIncrementType.page);
      expect(
        page(tester).pixels,
        closeTo(50 + 0.8 * page(tester).viewportDimension, 0.5),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await settle(tester);
      expect(page(tester).pixels, closeTo(50, 0.5), reason: 'the real key');
      await press(AxisDirection.up, ScrollIncrementType.line);
      expect(page(tester).pixels, closeTo(0, 0.5));
    }
  });

  testWidgets('Tab to a side column item out of view scrolls the page to it', (
    tester,
  ) async {
    await pumpHome(tester, height: 500);
    Focus.of(tester.element(find.text('Settings'))).requestFocus();
    await tester.pump();
    final view = tester.getRect(find.byType(DesktopPageFrame));
    final seen = <String>{};
    for (var i = 0; i < 24; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus!;
      final inLeft =
          focused.context?.findAncestorWidgetOfExactType<DesktopSideColumn>() !=
          null;
      if (!inLeft) continue;
      seen.add('$focused');
      expect(focused.rect.top, greaterThanOrEqualTo(view.top - 0.5));
      expect(focused.rect.bottom, lessThanOrEqualTo(view.bottom + 0.5));
      expectInStep(tester, 'Tab $i');
    }
    expect(seen.length, greaterThan(5));
    expect(page(tester).pixels, greaterThan(0));

    // Far down the page, back to an item above: the page follows up.
    await scrollTo(tester, 2000);
    Focus.of(tester.element(find.text('Source 00'))).requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus!.rect.top,
      greaterThanOrEqualTo(view.top - 0.5),
    );
    expectInStep(tester);
  });

  testWidgets('a touch drag and fling on a side column move the page', (
    tester,
  ) async {
    await pumpHome(tester);
    for (final at in [const Offset(120, 600), const Offset(1140, 600)]) {
      page(tester).jumpTo(0);
      await tester.pump();
      final gesture = await tester.startGesture(at);
      await gesture.moveBy(const Offset(0, -30));
      await gesture.moveBy(const Offset(0, -60));
      await tester.pump();
      final dragged = page(tester).pixels;
      expect(dragged, greaterThan(50));
      expectInStep(tester);
      await gesture.up();
      await tester.pumpAndSettle();

      page(tester).jumpTo(0);
      await tester.flingFrom(at, const Offset(0, -200), 2000);
      await tester.pump();
      final released = page(tester).pixels;
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        expectInStep(tester, 'fling');
      }
      expect(page(tester).pixels, greaterThan(released + 50));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('one scrollbar at the window edge: right after a switch, and '
      'it drags the page', (tester) async {
    await pumpHome(tester);
    await scrollTo(tester, 2000);
    expectThumb(tester, 'the feed');
    for (final label in sections.skip(1)) {
      await nav(tester, label);
      expectThumb(tester, label);
    }
    await nav(tester, 'All News');
    final frame = tester.getRect(find.byType(DesktopPageFrame));
    final header = tester.getRect(
      find.byKey(const ValueKey('desktop-header-band')),
    );
    expect(frame.top, header.bottom);
    final rect = thumb(tester).shift(frame.topLeft);
    expect(rect.right, closeTo(1280, 4));
    await tester.dragFrom(
      rect.center,
      const Offset(0, 100),
      kind: PointerDeviceKind.mouse,
    );
    await settle(tester);
    expect(page(tester).pixels, greaterThan(100));
    expectInStep(tester);
    expectThumb(tester, 'dragged');
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets('The Daily Shift scrolls as one page and keeps its place, '
        'text scale $scale', (tester) async {
      await pumpHome(tester, textScale: scale);
      await nav(tester, 'The Daily Shift');
      expect(page(tester).pixels, 0);
      for (final at in columns(1280, 800)) {
        final before = page(tester).pixels;
        await wheel(tester, at, 100);
        expect(page(tester).pixels - before, 100);
        expectInStep(tester);
      }

      // Away and back through the menu: where the reader was, no reload.
      await scrollTo(tester, 900);
      final requests = fake.digestRequests;
      for (final other in ['Submit a Link', 'All News']) {
        await nav(tester, other);
        await nav(tester, 'The Daily Shift');
        expect(page(tester).pixels, 900, reason: 'after $other');
        expectInStep(tester, 'after $other');
        expectThumb(tester, 'after $other');
      }
      // The same after a system back to the feed.
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('ENGINEERING FEED').hitTestable(), findsOneWidget);
      await nav(tester, 'The Daily Shift');
      expect(page(tester).pixels, 900);
      expect(fake.digestRequests, requests);

      // Clicked while it is showing, and Refresh: the top.
      await nav(tester, 'The Daily Shift');
      expect(page(tester).pixels, 0);
      expect(fake.digestRequests, requests);
      await scrollTo(tester, 900);
      await tester.tap(find.byTooltip('Refresh'));
      await settle(tester);
      expect(page(tester).pixels, 0);
      expect(fake.digestRequests, requests + 1);
      expectInStep(tester);
    });
  }

  testWidgets('resizing keeps the columns in step', (tester) async {
    await pumpHome(tester);
    for (final label in ['All News', 'Submit a Link', 'CVE Alerts']) {
      await nav(tester, label);
      await scrollTo(tester, range(tester));
      for (final (w, h) in [(1280.0, 500.0), (1280.0, 800.0), (1000.0, 800.0),
        (1280.0, 1600.0), (1280.0, 800.0)]) {
        resize(tester, w, h);
        await settle(tester);
        expect(tester.takeException(), isNull, reason: '$label $w x $h');
        expectInStep(tester, '$label $w x $h');
      }
    }
    // Across the mobile breakpoint, with a detail open, and back.
    await tester.tap(find.byType(CveRecordRow).hitTestable().first);
    await settle(tester);
    resize(tester, 899, 800);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(DesktopPageFrame), findsNothing);
    expect(find.byType(BottomNavigationBar), findsOneWidget);
    resize(tester, 1280, 800);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(page(tester).pixels, isNonNegative);
    await wheel(tester, columns(1280, 800).first, 100);
    expectInStep(tester);
    expect(left(tester).pixels, greaterThan(0));
    await nav(tester, 'All News');
    await wheel(tester, columns(1280, 800).last, 100);
    expect(page(tester).pixels, 100);
    expectInStep(tester);
  });

  testWidgets('mobile registers nothing', (tester) async {
    await pumpHome(tester, width: 400);
    expect(find.byType(DesktopPageFrame), findsNothing);
    expect(find.byType(DesktopSectionScope), findsNothing);
    expect(
      find.byKey(const ValueKey('desktop-page-filler'), skipOffstage: false),
      findsNothing,
    );
  });
}
