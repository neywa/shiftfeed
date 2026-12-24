// The three desktop tables (CVEs, releases, OCP versions) share one fixed
// area shape in their default state: _gap, one row exactly
// FilterPill.heightOf high (the CVE and releases FILTERS toggles, the
// versions screen's empty slot), then the same header band. So the header
// words and the band's divider sit at one y on all three, and switching
// sections doesn't make the divider jump. The Daily Shift, a section without
// a table, has the same shape (DesktopSectionTopArea).
//
// VersionsScreen has no repository seam, so Supabase runs against a fake
// HTTP client, as in versions_screen_test.dart.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/repositories/article_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/screens/daily_shift_screen.dart';
import 'package:shiftfeed/screens/desktop_sections.dart';
import 'package:shiftfeed/screens/releases_screen.dart';
import 'package:shiftfeed/screens/versions_screen.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart' show kWideTableMinWidth;
import 'package:shiftfeed/widgets/filter_pill.dart';
import 'package:shiftfeed/widgets/ocp_version_row.dart'
    show OcpVersionRow, kOcpTableMinWidthLargeText;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'cve_test_support.dart';

/// Answers with briefings for `digests`, else with an `ocp_versions` body.
class _FakeHttp extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode([
              if (request.url.pathSegments.last == 'digests')
                ...digestRows(request.url)
              else
              for (final m in ['4.22', '4.21', '4.20'])
                {
                  'id': 'row-$m',
                  'minor_version': m,
                  'latest_stable': '$m.9',
                  'updated_at': '2026-12-08T00:00:00Z',
                },
            ]),
          ),
        ),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
        request: request,
      );
}

/// Only fetchReleases, so no Supabase call is made.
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

/// Where a screen's divider, first header word and top control row sit.
typedef _Geometry = ({double divider, double word, double row, double rowH});

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadAppFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://localhost',
      anonKey: 'anon-key',
      httpClient: _FakeHttp(),
      authOptions: FlutterAuthClientOptions(
        localStorage: const EmptyLocalStorage(),
        detectSessionInUri: false,
        autoRefreshToken: false,
      ),
    );
  });

  for (final width in [760.0, kWideTableMinWidth]) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('one divider y at ${width.toInt()}dp, text scale $scale', (
        tester,
      ) async {
        // A desktop-wide window, the screen [width] wide inside it, as in
        // the shell's centre column.
        setSurface(tester, 1280, heightDp: 800);

        Future<_Geometry> measure(
          Widget screen, {
          required String band,
          required String word,
          required String row,
        }) async {
          await tester.pumpWidget(
            host(
              Align(
                alignment: Alignment.topLeft,
                child: SizedBox(width: width, child: screen),
              ),
              textScale: scale,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final divider = find.descendant(
            of: find.byKey(ValueKey(band)),
            matching: find.byType(Divider),
          );
          final rowFinder = find.byKey(ValueKey(row));
          final rowRect = tester.getRect(rowFinder);
          // The top row is exactly one pill high, measured in its context.
          expect(
            rowRect.height,
            closeTo(FilterPill.heightOf(tester.element(rowFinder)), 0.01),
            reason: '$row is pill-high',
          );
          return (
            divider: tester.getRect(divider).top,
            word: tester.getTopLeft(find.byKey(ValueKey(word))).dy,
            row: rowRect.top,
            rowH: rowRect.height,
          );
        }

        final cve = await measure(
          CveScreen(repository: FakeCveRepository()),
          band: 'cve-header',
          word: 'cve-header-id',
          row: 'cve-more-filters-toggle',
        );
        final releases = await measure(
          ReleasesScreen(repository: _FakeReleases()),
          band: 'releases-header',
          word: 'releases-header-project',
          row: 'releases-filters-toggle',
        );
        final inSection = await measure(
          const DesktopSectionScope(
            section: DesktopSection.briefings,
            child: DailyShiftScreen(),
          ),
          band: 'daily-shift-header',
          word: 'daily-shift-header-title',
          row: 'daily-shift-controls-slot',
        );
        // The three screens are pumped alone, so they have an AppBar (with
        // its red rule); a section has none.
        const appBar = kToolbarHeight + 1;
        final _Geometry shift = (
          divider: inSection.divider + appBar,
          word: inSection.word + appBar,
          row: inSection.row + appBar,
          rowH: inSection.rowH,
        );
        // Versions has no table, so no header band, at 720 / 1.3: its
        // "OpenShift 10.20" cell needs 760dp of own width above text scale
        // 1.0 (useOcpVersionsTable), and below that it uses its two-line
        // rows. That case checks the narrow rows instead of the divider.
        final versionsTable =
            scale <= 1.0 || width >= kOcpTableMinWidthLargeText;
        final _Geometry? versions;
        if (versionsTable) {
          versions = await measure(
            VersionsScreen(now: () => DateTime.utc(2026, 12, 14, 12)),
            band: 'versions-header',
            word: 'ocp-header-version',
            row: 'versions-controls-slot',
          );
        } else {
          versions = null;
          await tester.pumpWidget(
            host(
              Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: width,
                  child: VersionsScreen(
                    now: () => DateTime.utc(2026, 12, 14, 12),
                  ),
                ),
              ),
              textScale: scale,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byKey(const ValueKey('versions-header')), findsNothing);
          expect(
            find.byKey(const ValueKey('ocp-row-col-version')),
            findsNothing,
          );
          final rows = tester.widgetList<OcpVersionRow>(
            find.byType(OcpVersionRow),
          );
          expect(rows, isNotEmpty);
          expect(rows.every((r) => !r.wide), isTrue);
        }

        String f(_Geometry g) =>
            'divider ${g.divider.toStringAsFixed(1)}, '
            'word ${g.word.toStringAsFixed(1)}, '
            'row ${g.row.toStringAsFixed(1)} (h ${g.rowH.toStringAsFixed(1)})';
        // ignore: avoid_print
        print(
          '${width.toInt()} @ $scale\n'
          '  cve      ${f(cve)}\n'
          '  releases ${f(releases)}\n'
          '  shift    ${f(shift)}\n'
          '  versions ${versions == null ? 'narrow rows' : f(versions)}',
        );

        for (final (name, g) in [
          ('releases', releases),
          ('daily shift', shift),
          if (versions != null) ('versions', versions),
        ]) {
          expect(g.row, closeTo(cve.row, 0.5), reason: '$name top row y');
          expect(g.word, closeTo(cve.word, 0.5), reason: '$name header word');
          expect(g.divider, closeTo(cve.divider, 0.5), reason: '$name divider');
        }
      });
    }
  }
}
