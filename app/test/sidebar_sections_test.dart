// The desktop right sidebar's three top blocks: LATEST OCP RELEASES,
// LATEST CVES and LATEST RELEASES, and the SidebarSectionHeader they share.
//
// Built like latest_cves_sidebar_test.dart: each block is a public widget,
// pumped on its own at the sidebar's 280dp width, without HomeScreen's
// Supabase-backed state.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/ocp_version.dart';
import 'package:shiftfeed/models/release_project.dart';
import 'package:shiftfeed/screens/home_screen.dart';
import 'package:shiftfeed/widgets/sidebar_section_header.dart';

import 'cve_test_support.dart';

final _now = DateTime.now().toUtc();

final _versions = [
  OcpVersion(
    id: '1',
    minorVersion: '4.21',
    latestStable: '4.21.3',
    updatedAt: _now.subtract(const Duration(hours: 2)),
  ),
  OcpVersion(
    id: '2',
    minorVersion: '4.20',
    latestStable: '4.20.12',
    updatedAt: _now.subtract(const Duration(days: 1)),
  ),
];

final _articles = [
  Article(
    id: 'a1',
    title: 'Istio 1.30.0',
    url: 'https://example.com/istio-1.30.0',
    source: 'Istio',
    tags: const ['release'],
    publishedAt: _now.subtract(const Duration(hours: 3)),
    createdAt: _now,
  ),
  Article(
    id: 'a2',
    title: 'Argo CD v3.4.0',
    url: 'https://example.com/argo-3.4.0',
    source: 'Argo CD',
    tags: const ['release'],
    publishedAt: _now.subtract(const Duration(days: 2)),
    createdAt: _now,
  ),
];

Widget _at280(Widget child, {double width = 280}) => Scaffold(
  body: Align(
    alignment: Alignment.topRight,
    child: SizedBox(width: width, child: child),
  ),
);

class _PushCounter extends NavigatorObserver {
  int pushes = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => pushes++;
}

void main() {
  // Real IBM Plex metrics: the test font's full-em glyphs would overflow a
  // header that fits on the device.
  setUpAll(loadAppFonts);

  group('LatestOcpReleasesSidebar', () {
    testWidgets('each row shows kOcpReleaseIcon', (tester) async {
      setSurface(tester, 1280);
      await tester.pumpWidget(
        host(
          _at280(
            LatestOcpReleasesSidebar(
              versions: _versions,
              onViewAll: () {},
              onCopy: () {},
            ),
          ),
        ),
      );
      expect(find.byIcon(kOcpReleaseIcon), findsNWidgets(_versions.length));
      expect(find.byIcon(kReleaseIcon), findsNothing);
    });

    testWidgets('the title and VIEW ALL each call onViewAll once', (
      tester,
    ) async {
      setSurface(tester, 1280);
      var opened = 0;
      await tester.pumpWidget(
        host(
          _at280(
            LatestOcpReleasesSidebar(
              versions: _versions,
              onViewAll: () => opened++,
              onCopy: () {},
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('LATEST OCP RELEASES'), findsOneWidget);
      expect(find.text('VIEW ALL'), findsOneWidget);
      await tester.tap(find.text('LATEST OCP RELEASES'));
      expect(opened, 1);
      await tester.tap(find.text('VIEW ALL'));
      expect(opened, 2);
    });

    testWidgets('rows are not interactive; COPY still calls onCopy', (
      tester,
    ) async {
      setSurface(tester, 1280);
      var opened = 0;
      var copied = 0;
      final observer = _PushCounter();
      await tester.pumpWidget(
        host(
          _at280(
            LatestOcpReleasesSidebar(
              versions: _versions,
              onViewAll: () => opened++,
              onCopy: () => copied++,
            ),
          ),
          observers: [observer],
        ),
      );
      await tester.pumpAndSettle();
      final pushesBefore = observer.pushes;

      final block = find.byType(LatestOcpReleasesSidebar);
      for (final v in _versions) {
        final text = find.textContaining(v.latestStable);
        expect(text, findsOneWidget);
        for (final type in [InkWell, GestureDetector, InkResponse]) {
          expect(
            find.ancestor(
              of: text,
              matching: find.descendant(of: block, matching: find.byType(type)),
            ),
            findsNothing,
            reason: '${v.minorVersion} row has a $type ancestor',
          );
        }
        await tester.tap(text);
        await tester.pumpAndSettle();
      }
      expect(opened, 0);
      expect(copied, 0);
      expect(observer.pushes, pushesBefore);

      await tester.tap(find.text('COPY'));
      expect(copied, 1);
      expect(opened, 0);
    });

    testWidgets('an empty list renders nothing', (tester) async {
      setSurface(tester, 1280);
      await tester.pumpWidget(
        host(
          _at280(
            LatestOcpReleasesSidebar(
              versions: const [],
              onViewAll: () {},
              onCopy: () {},
            ),
          ),
        ),
      );
      expect(
        find.descendant(
          of: find.byType(LatestOcpReleasesSidebar),
          matching: find.byType(SizedBox),
        ),
        findsOneWidget,
      );
      expect(find.text('LATEST OCP RELEASES'), findsNothing);
      expect(find.text('VIEW ALL'), findsNothing);
      expect(find.text('COPY'), findsNothing);
    });
  });

  group('LatestReleasesSidebar', () {
    testWidgets('each row shows kReleaseIcon', (tester) async {
      setSurface(tester, 1280);
      await tester.pumpWidget(
        host(
          _at280(
            LatestReleasesSidebar(
              articles: _articles,
              onViewAll: () {},
              onOpen: (_) {},
            ),
          ),
        ),
      );
      expect(find.byIcon(kReleaseIcon), findsNWidgets(_articles.length));
      expect(find.byIcon(kOcpReleaseIcon), findsNothing);
    });

    testWidgets('the header calls onViewAll; a row calls onOpen with it', (
      tester,
    ) async {
      setSurface(tester, 1280);
      var opened = 0;
      final openedArticles = <Article>[];
      await tester.pumpWidget(
        host(
          _at280(
            LatestReleasesSidebar(
              articles: _articles,
              onViewAll: () => opened++,
              onOpen: openedArticles.add,
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('LATEST RELEASES'), findsOneWidget);
      await tester.tap(find.text('LATEST RELEASES'));
      expect(opened, 1);
      await tester.tap(find.text('VIEW ALL'));
      expect(opened, 2);
      expect(openedArticles, isEmpty);

      await tester.tap(find.text(_articles[1].title));
      expect(openedArticles, [_articles[1]]);
      expect(opened, 2);
    });

    testWidgets('an empty list renders nothing', (tester) async {
      setSurface(tester, 1280);
      await tester.pumpWidget(
        host(
          _at280(
            LatestReleasesSidebar(
              articles: const [],
              onViewAll: () {},
              onOpen: (_) {},
            ),
          ),
        ),
      );
      expect(
        find.descendant(
          of: find.byType(LatestReleasesSidebar),
          matching: find.byType(SizedBox),
        ),
        findsOneWidget,
      );
      expect(find.text('LATEST RELEASES'), findsNothing);
      expect(find.text('VIEW ALL'), findsNothing);
    });
  });

  Widget allThree({double width = 280}) => _at280(
    width: width,
    SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LatestOcpReleasesSidebar(
            versions: _versions,
            onViewAll: () {},
            onCopy: () {},
          ),
          LatestCvesSidebar(
            records: [record('CVE-2026-1', fix: CveFixStatus.none)],
            onViewAll: () {},
            onOpen: (_) {},
          ),
          LatestReleasesSidebar(
            articles: _articles,
            onViewAll: () {},
            onOpen: (_) {},
          ),
        ],
      ),
    ),
  );

  const titles = ['LATEST OCP RELEASES', 'LATEST CVES', 'LATEST RELEASES'];

  testWidgets('the three headers share one height and one title style', (
    tester,
  ) async {
    setSurface(tester, 1280);
    await tester.pumpWidget(host(allThree()));
    expect(tester.takeException(), isNull);

    final headers = find.byType(SidebarSectionHeader);
    expect(headers, findsNWidgets(3));
    final heights = [
      for (var i = 0; i < 3; i++) tester.getSize(headers.at(i)).height,
    ];
    expect(heights.toSet(), hasLength(1), reason: 'heights: $heights');

    final styles = [
      for (final t in titles) tester.widget<Text>(find.text(t)).style,
    ];
    expect(styles[1], isNotNull);
    expect(styles[0], styles[1]);
    expect(styles[2], styles[1]);
    // Same widths too: the header spans the block in all three.
    final widths = [
      for (var i = 0; i < 3; i++) tester.getSize(headers.at(i)).width,
    ];
    expect(widths.toSet(), {280.0});
  });

  testWidgets('each header is one button node, "<title>, view all"', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    setSurface(tester, 1280);
    await tester.pumpWidget(host(allThree()));
    for (final t in titles) {
      final node = find.bySemanticsLabel('$t, view all');
      expect(node, findsOneWidget, reason: t);
      expect(
        tester.getSemantics(node),
        matchesSemantics(
          label: '$t, view all',
          isButton: true,
          hasTapAction: true,
        ),
      );
      // The visible words are not read a second time.
      expect(find.bySemanticsLabel(t), findsNothing, reason: t);
    }
    expect(find.bySemanticsLabel('VIEW ALL'), findsNothing);
    handle.dispose();
  });

  // The sidebar is 280dp with 20dp padding, so the blocks really get 240.
  for (final scale in [1.0, 1.3]) {
    testWidgets('all three fit the real 240dp content width at $scale', (
      tester,
    ) async {
      setSurface(tester, 1280);
      await tester.pumpWidget(host(allThree(width: 240), textScale: scale));
      expect(tester.takeException(), isNull);
      final headers = find.byType(SidebarSectionHeader);
      for (var i = 0; i < 3; i++) {
        final header = headers.at(i);
        final viewAll = find.descendant(
          of: header,
          matching: find.text('VIEW ALL'),
        );
        // VIEW ALL sits at the header's right edge, as with the old Spacer.
        expect(
          tester.getRect(viewAll).right,
          closeTo(tester.getRect(header).right, 0.5),
          reason: titles[i],
        );
        final title = find.text(titles[i]);
        final paragraph = tester.renderObject<RenderParagraph>(title);
        final arrow = find.descendant(
          of: header,
          matching: find.byIcon(Icons.arrow_forward),
        );
        // The arrow follows the title by 6dp, never pushed off by spare room.
        expect(
          tester.getRect(arrow).left - tester.getRect(title).right,
          closeTo(6, 0.5),
          reason: titles[i],
        );
        // ignore: avoid_print
        print(
          'scale $scale: ${titles[i]} '
          '${tester.getSize(title).width.toStringAsFixed(1)}dp, '
          'ellipsised: ${paragraph.didExceedMaxLines}',
        );
        // At 1.0 every title shows in full; at 1.3 only the longest may
        // ellipsise, and it must not overflow (checked above).
        if (scale == 1.0) {
          expect(paragraph.didExceedMaxLines, isFalse, reason: titles[i]);
        }
      }
    });
  }
}
