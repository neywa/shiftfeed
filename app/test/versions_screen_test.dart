// The OCP versions screen's reload on revisit. Supabase runs against a fake
// HTTP client, as in article_repository_query_test.dart.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/models/ocp_version.dart';
import 'package:shiftfeed/repositories/article_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/screens/releases_screen.dart';
import 'package:shiftfeed/screens/versions_screen.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';
import 'package:shiftfeed/widgets/filter_pill.dart';
import 'package:shiftfeed/widgets/ocp_version_row.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'cve_test_support.dart';

/// Answers every request with [status] / [body] and records it.
class _FakeHttp extends http.BaseClient {
  final List<http.BaseRequest> requests = [];
  int status = 200;
  String body = '[]';

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
  }
}

/// Only fetchReleases, so no Supabase call is made for the releases band.
class _FakeReleases extends ArticleRepository {
  @override
  Future<List<Article>> fetchReleases({
    int limit = 30,
    int offset = 0,
    String? projectTag,
    bool excludeOcp = false,
  }) async => [
    Article(
      id: 'r',
      title: 'Istio 1.28.1',
      url: 'https://example.com/r',
      source: 'GitHub Releases',
      tags: const ['release', 'istio'],
      publishedAt: DateTime.utc(2026, 5, 30, 12),
      createdAt: DateTime.utc(2026, 12, 1),
    ),
  ];
}

/// One `ocp_versions` row. [lifecycle] adds the phase-7 columns.
Map<String, Object?> _row(
  String minor,
  String latest, {
  Map<String, Object?> lifecycle = const {},
}) => {
  'id': 'row-$minor',
  'minor_version': minor,
  'latest_stable': latest,
  'updated_at': '2026-12-08T00:00:00Z',
  ...lifecycle,
};

/// Full support on 2026-12-14.
const _fullSupport = {
  'ga': '2026-06-01',
  'is_eus': false,
  'full_support_end': '2027-06-01',
  'maintenance_end': '2028-01-01',
};

/// Maintenance on 2026-12-14, EUS-eligible.
const _maintenanceEus = {
  'ga': '2025-10-01',
  'is_eus': true,
  'full_support_end': '2026-06-01',
  'maintenance_end': '2027-04-01',
  'eus_end': '2028-04-01',
};

/// Full support, maintenance + EUS, two unsynced (one with an unparseable
/// latest_stable, so it has no Release Status page) and a 5.x.
String _mixedBody() => jsonEncode([
  _row('4.22', '4.22.9', lifecycle: _fullSupport),
  _row('4.20', '4.20.31', lifecycle: _maintenanceEus),
  _row('5.0', '5.0.1'),
  _row('4.19', 'bogus'),
  _row('4.21', '4.21.45'),
]);

/// Enough rows to scroll at 800dp: 4.14-4.22 and 5.0-5.6, mostly unsynced.
String _longBody() => jsonEncode([
  _row('4.22', '4.22.9', lifecycle: _fullSupport),
  _row('4.20', '4.20.31', lifecycle: _maintenanceEus),
  for (final m in [14, 15, 16, 17, 18, 19, 21]) _row('4.$m', '4.$m.40'),
  for (var m = 0; m <= 6; m++) _row('5.$m', '5.$m.1'),
]);

/// The minor a row's version cell shows: the narrow row's bare version, or
/// the wide row's "OpenShift 4.20" with the product word stripped.
String? _minorOf(Text t) =>
    (t.data ?? t.textSpan?.toPlainText())?.replaceFirst('OpenShift ', '');

Finder _rowFor(String minor) => find.ancestor(
  of: find.byWidgetPredicate(
    (w) =>
        w is Text &&
        w.key == const ValueKey('ocp-row-version') &&
        _minorOf(w) == minor,
  ),
  matching: find.byType(OcpVersionRow),
);

void main() {
  final fake = _FakeHttp();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // Real IBM Plex metrics: the layout tests measure widths.
    await loadAppFonts();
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
  });

  late DateTime clock;

  setUp(() {
    clock = DateTime.utc(2026, 12, 14, 12);
    fake.requests.clear();
    fake.status = 200;
    fake.body = jsonEncode([
      {
        'id': 'row-4.21',
        'minor_version': '4.21',
        'latest_stable': '4.21.45',
        'updated_at': '2026-12-08T00:00:00Z',
      },
    ]);
  });

  Future<void> show(WidgetTester tester, {required bool active}) async {
    await tester.pumpWidget(
      host(VersionsScreen(isActive: active, now: () => clock)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> revisit(WidgetTester tester, Duration away) async {
    await show(tester, active: false);
    clock = clock.add(away);
    await show(tester, active: true);
  }

  testWidgets('a revisit after 11 min reloads', (tester) async {
    await show(tester, active: true);
    expect(fake.requests, hasLength(1));
    fake.body = fake.body.replaceAll('4.21.45', '4.21.46');
    await revisit(tester, const Duration(minutes: 11));
    expect(fake.requests, hasLength(2));
    expect(find.textContaining('4.21.46', findRichText: true), findsWidgets);
  });

  testWidgets('a revisit after 5 min does not', (tester) async {
    await show(tester, active: true);
    await revisit(tester, const Duration(minutes: 5));
    expect(fake.requests, hasLength(1));
  });

  testWidgets('an empty load is retried on any revisit', (tester) async {
    fake.body = '[]';
    await show(tester, active: true);
    await revisit(tester, Duration.zero);
    expect(fake.requests, hasLength(2));
  });

  group('layout', () {
    Future<void> pump(
      WidgetTester tester, {
      required double width,
      double height = 800,
      double textScale = 1.0,
      void Function(String url)? onOpenUrl,
    }) async {
      setSurface(tester, width, heightDp: height);
      await tester.pumpWidget(
        host(
          VersionsScreen(now: () => clock, onOpenUrl: onOpenUrl),
          textScale: textScale,
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final width in [760.0, kWideTableMinWidth]) {
      testWidgets('desktop ${width.toInt()}: the header scrolls with the rows', (
        tester,
      ) async {
        fake.body = _longBody();
        // The window must be desktop-wide for useWideTable; the screen
        // itself is [width] wide inside it.
        setSurface(tester, 1280, heightDp: 800);
        await tester.pumpWidget(
          host(
            Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: VersionsScreen(now: () => clock),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final band = find.byKey(const ValueKey('versions-header'));
        final word = find.byKey(const ValueKey('ocp-header-version'));
        expect(band, findsOneWidget);
        expect(find.byKey(const ValueKey('versions-top-area')), findsOne);
        expect(find.byKey(const ValueKey('ocp-row-col-version')), findsWidgets);
        expect(find.text('OpenShift Supported Versions'), findsNothing);
        // isTab false: no mobile-tab title.
        expect(find.byKey(const ValueKey('versions-title')), findsNothing);
        expect(tester.takeException(), isNull);

        final bandTop = tester.getTopLeft(band).dy;
        final wordY = tester.getTopLeft(word).dy;
        final rowTop = tester.getTopLeft(find.byType(OcpVersionRow).first).dy;
        final rows = theVerticalScrollable(
          tester,
          find.byType(VersionsScreen),
        ).position;
        expect(rows.pixels, 0);

        // Short of the top area's height, so the header is still built.
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -60));
        await tester.pumpAndSettle();
        final scrolled = rows.pixels;
        expect(scrolled, greaterThan(0));
        expect(
          tester.getTopLeft(band).dy,
          moreOrLessEquals(bandTop - scrolled),
        );
        expect(tester.getTopLeft(word).dy, moreOrLessEquals(wordY - scrolled));
        expect(
          tester.getTopLeft(find.byType(OcpVersionRow).first).dy,
          moreOrLessEquals(rowTop - scrolled),
        );

        final bandH = tester.getSize(band).height;
        final lineH = tester
            .getSize(find.byType(OcpVersionsTableHeader))
            .height;
        debugPrint(
          'versions band @ ${width.toInt()}: $bandH = 8 + $lineH + 8 + 1',
        );
        expect(bandH, closeTo(8 + lineH + 8 + 1, 0.01));
      });
    }

    testWidgets('desktop: one scroll view through every state; a reload '
        'starts at the top', (tester) async {
      fake.body = _longBody();
      setSurface(tester, 1280, heightDp: 500);
      Widget app(int token) =>
          host(VersionsScreen(now: () => clock, refreshToken: token));
      await tester.pumpWidget(app(0));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      final position = theVerticalScrollable(
        tester,
        find.byType(VersionsScreen),
      ).position;
      void check(String state) {
        expect(
          theVerticalScrollable(tester, find.byType(VersionsScreen)).position,
          same(position),
          reason: state,
        );
        expect(position.pixels, 0, reason: state);
      }

      await tester.pumpAndSettle();
      expect(find.byType(OcpVersionRow), findsWidgets);
      check('rows');
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));

      fake.body = '[]';
      await tester.pumpWidget(app(1));
      await tester.pumpAndSettle();
      expect(find.text('No version data available'), findsOneWidget);
      expect(find.byKey(const ValueKey('versions-header')), findsNothing);
      check('empty');

      fake.body = '{"not": "a list"}';
      await tester.pumpWidget(app(2));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't load versions"), findsOneWidget);
      check('error');

      fake.body = _longBody();
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.byType(OcpVersionRow), findsWidgets);
      check('rows again');
    });

    testWidgets('band and rows match releases and CVEs at 760 / 1.0', (
      tester,
    ) async {
      fake.body = _mixedBody();
      setSurface(tester, 1280, heightDp: 800);
      Widget at760(Widget child) => host(
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 760, child: child),
        ),
      );

      await tester.pumpWidget(at760(VersionsScreen(now: () => clock)));
      await tester.pumpAndSettle();
      final versions = tester
          .getSize(find.byKey(const ValueKey('versions-header')))
          .height;
      final ocpRow = tester.getSize(find.byType(OcpVersionRow).first).height;

      await tester.pumpWidget(
        at760(ReleasesScreen(repository: _FakeReleases())),
      );
      await tester.pumpAndSettle();
      final releases = tester
          .getSize(find.byKey(const ValueKey('releases-header')))
          .height;
      final releaseRow = tester.getSize(find.byType(ReleaseRow).first).height;

      await tester.pumpWidget(
        at760(CveScreen(repository: FakeCveRepository())),
      );
      await tester.pumpAndSettle();
      final cve = tester
          .getSize(find.byKey(const ValueKey('cve-header')))
          .height;
      final cveRow = tester.getSize(find.byType(CveRecordRow).first).height;

      debugPrint(
        'bands @ 760 / 1.0: versions $versions, releases $releases, '
        'cve $cve',
      );
      debugPrint(
        'rows @ 760 / 1.0: versions $ocpRow, releases $releaseRow, '
        'cve $cveRow',
      );
      expect(versions, closeTo(releases, 0.5));
      expect(versions, closeTo(cve, 0.5));
      expect(ocpRow, closeTo(releaseRow, 0.5));
      expect(ocpRow, closeTo(cveRow, 0.5));
    });

    // useOcpVersionsTable: above text scale 1.0 the "OpenShift 10.20"
    // cell needs 760dp of own width, so 720 / 1.3 gets the two-line rows.
    for (final (width, scale, table) in [
      (760.0, 1.0, true),
      (760.0, 1.3, true),
      (kWideTableMinWidth, 1.0, true),
      (kWideTableMinWidth, 1.3, false),
    ]) {
      testWidgets(
        '${width.toInt()} / $scale: ${table ? 'table' : 'narrow rows'}',
        (tester) async {
          fake.body = _mixedBody();
          setSurface(tester, 1280, heightDp: 800);
          await tester.pumpWidget(
            host(
              Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: width,
                  child: VersionsScreen(now: () => clock),
                ),
              ),
              textScale: scale,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final rows = tester.widgetList<OcpVersionRow>(
            find.byType(OcpVersionRow),
          );
          expect(rows, isNotEmpty);
          expect(rows.every((r) => r.wide == table), isTrue);
          final m = table ? findsOneWidget : findsNothing;
          expect(find.byKey(const ValueKey('versions-header')), m);
          // Desktop, the narrow fallback included: no mobile-tab title.
          expect(find.byKey(const ValueKey('versions-title')), findsNothing);
          expect(
            find.byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith('ocp-row-col-'),
            ),
            table ? findsWidgets : findsNothing,
          );
        },
      );
    }

    for (final scale in [1.0, 2.0]) {
      testWidgets('mobile 384 @ $scale: narrow rows, no header', (
        tester,
      ) async {
        fake.body = _mixedBody();
        await pump(tester, width: 384, textScale: scale);
        expect(tester.takeException(), isNull);
        expect(find.byType(OcpVersionRow), findsWidgets);
        expect(find.byKey(const ValueKey('versions-header')), findsNothing);
        expect(find.byKey(const ValueKey('ocp-row-col-version')), findsNothing);
        expect(find.text('OpenShift Supported Versions'), findsNothing);
        // isTab false: no mobile-tab title.
        expect(find.byKey(const ValueKey('versions-title')), findsNothing);
        // Scroll to the footer: still no overflow.
        await tester.drag(
          find.byType(CustomScrollView),
          const Offset(0, -3000),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('versions-footer')), findsOneWidget);
      });
    }

    /// The mobile tab: isTab true, so MainAppBar, which needs the layout
    /// and theme notifiers.
    Future<void> pumpTab(
      WidgetTester tester, {
      double textScale = 1.0,
      bool settle = true,
    }) async {
      setSurface(tester, 384, heightDp: 800);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (_) => ThemeNotifier(initial: ThemeMode.dark),
            ),
          ],
          child: host(
            VersionsScreen(isTab: true, now: () => clock),
            textScale: textScale,
          ),
        ),
      );
      if (settle) await tester.pumpAndSettle();
    }

    const title = ValueKey('versions-title');
    const divider = ValueKey('versions-band-divider');

    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('mobile tab 384 @ $scale: the band above the rows', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        fake.body = _mixedBody();
        await pumpTab(tester, textScale: scale);
        expect(tester.takeException(), isNull);
        expect(find.byKey(title), findsOneWidget);
        final text = tester.widget<Text>(find.byKey(title));
        expect(text.data, 'OPENSHIFT SUPPORTED VERSIONS');
        expect(text.maxLines, 1);
        expect(text.softWrap, isFalse);

        // One line, in a row exactly as high as a FilterPill.
        final paragraph = tester.renderObject<RenderParagraph>(
          find.byKey(title),
        );
        final lines = paragraph.getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 28),
        );
        expect(lines.map((b) => b.top).toSet(), hasLength(1));
        final ctx = tester.element(find.byKey(title));
        final pill = FilterPill.heightOf(ctx);
        final row = tester.getRect(
          find.ancestor(of: find.byKey(title), matching: find.byType(SizedBox))
              .first,
        );
        expect(row.height, closeTo(pill, 0.01));
        // ignore: avoid_print
        print('versions band @ $scale: label width '
            '${paragraph.size.width.toStringAsFixed(1)}, '
            'ellipsised ${paragraph.didExceedMaxLines}');

        // _gap → row → _gap → divider → _gap → first card.
        final rule = tester.getRect(find.byKey(divider));
        final first = tester.getRect(find.byType(OcpVersionRow).first);
        expect(rule.top, closeTo(row.bottom + 8, 0.5));
        expect(rule.height, closeTo(1, 0.01));
        expect(first.top, closeTo(rule.bottom + 8, 0.5));

        expect(
          tester.getSemantics(find.byKey(title)),
          matchesSemantics(
            isHeader: true,
            label: 'OpenShift supported versions',
          ),
        );
        handle.dispose();
      });
    }

    testWidgets('mobile tab: the band shows while loading', (tester) async {
      fake.body = _mixedBody();
      await pumpTab(tester, settle: false);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(title), findsOneWidget);
      expect(
        tester.getRect(find.byKey(divider)).bottom,
        lessThanOrEqualTo(
          tester.getRect(find.byType(CircularProgressIndicator)).top,
        ),
      );
      await tester.pumpAndSettle();
    });

    testWidgets('mobile tab: the band shows in the error state', (
      tester,
    ) async {
      fake.status = 500;
      fake.body = '{"message":"boom"}';
      await pumpTab(tester);
      expect(find.byType(OcpVersionRow), findsNothing);
      expect(find.text("Couldn't load versions"), findsOneWidget);
      expect(find.byKey(title), findsOneWidget);
      expect(
        tester.getRect(find.byKey(divider)).bottom,
        lessThanOrEqualTo(
          tester.getRect(find.text("Couldn't load versions")).top,
        ),
      );
    });

    testWidgets('mobile tab: the band shows in the empty state', (
      tester,
    ) async {
      fake.body = '[]';
      await pumpTab(tester);
      expect(find.text('No version data available'), findsOneWidget);
      expect(find.byKey(title), findsOneWidget);
      expect(
        tester.getRect(find.byKey(divider)).bottom,
        lessThanOrEqualTo(
          tester.getRect(find.text('No version data available')).top,
        ),
      );
    });

    testWidgets('a tap opens the Release Status page of its own major', (
      tester,
    ) async {
      fake.body = _mixedBody();
      final opened = <String>[];
      await pump(tester, width: 1280, onOpenUrl: opened.add);

      await tester.tap(_rowFor('4.20'));
      await tester.tap(_rowFor('5.0'));
      expect(opened, [
        ocpReleaseStatusUrl('4', '4.20.31'),
        ocpReleaseStatusUrl('5', '5.0.1'),
      ]);
      expect(opened.last, contains('/5-stable/'));

      // An unparseable latest_stable has no page: not tappable.
      final ink = tester.widget<InkWell>(
        find.descendant(of: _rowFor('4.19'), matching: find.byType(InkWell)),
      );
      expect(ink.onTap, isNull);
    });

    testWidgets('the phases and EUS come from the lifecycle columns', (
      tester,
    ) async {
      fake.body = _mixedBody();
      await pump(tester, width: 1280);
      String phaseOf(String minor) => tester
          .widget<CveBadge>(
            find.descendant(
              of: _rowFor(minor),
              matching: find.byKey(const ValueKey('ocp-row-phase')),
            ),
          )
          .label;
      expect(phaseOf('4.22'), 'FULL SUPPORT');
      expect(phaseOf('4.20'), 'MAINTENANCE');
      expect(phaseOf('5.0'), 'UNKNOWN');
      expect(
        find.descendant(
          of: _rowFor('4.20'),
          matching: find.byKey(const ValueKey('ocp-row-eus')),
        ),
        findsOneWidget,
      );
      // Channels sort by (major, minor), newest first.
      final versions = tester
          .widgetList<Text>(find.byKey(const ValueKey('ocp-row-version')))
          .map(_minorOf)
          .toList();
      expect(versions, ['5.0', '4.22', '4.21', '4.20', '4.19']);
    });
  });
}
