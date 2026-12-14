// The desktop shell's centre column: DesktopSectionStack (lazy build, kept
// alive, only the current section reachable), the absence of a back arrow,
// and home_screen.dart's wiring.
//
// HomeScreen itself needs a live Supabase singleton, so its wiring is
// asserted against the source text, like nav_tabs_test.dart.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/repositories/article_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/screens/desktop_sections.dart';
import 'package:shiftfeed/screens/releases_screen.dart';

import 'cve_test_support.dart';

/// A section that counts its taps in State and can hold focus.
class _Counter extends StatefulWidget {
  final DesktopSection section;
  final FocusNode? focusNode;
  const _Counter(this.section, {this.focusNode});

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int taps = 0;

  @override
  Widget build(BuildContext context) => TextButton(
    focusNode: widget.focusNode,
    onPressed: () => setState(() => taps++),
    child: Text('${widget.section.name} $taps'),
  );
}

class _FakeReleases extends ArticleRepository {
  @override
  Future<List<Article>> fetchReleases({
    int limit = 30,
    int offset = 0,
    String? projectTag,
  }) async => [];
}

/// [section]'s counter, found even while it is hidden.
Finder _counter(DesktopSection section) => find.byWidgetPredicate(
  (w) => w is _Counter && w.section == section,
  skipOffstage: false,
);

void main() {
  late DesktopSection current;
  late StateSetter setOuter;

  Widget stack(Widget Function(DesktopSection) builder) => StatefulBuilder(
    builder: (context, setState) {
      setOuter = setState;
      return DesktopSectionStack(current: current, builder: builder);
    },
  );

  Future<void> show(WidgetTester tester, DesktopSection section) async {
    setOuter(() => current = section);
    await tester.pumpAndSettle();
  }

  setUp(() => current = DesktopSection.feed);

  group('DesktopSectionStack', () {
    testWidgets('builds a section on its first visit, never before', (
      tester,
    ) async {
      final built = <DesktopSection>{};
      await tester.pumpWidget(
        host(
          stack((s) {
            built.add(s);
            return _Counter(s);
          }),
        ),
      );
      expect(built, {DesktopSection.feed});

      await show(tester, DesktopSection.saved);
      expect(built, {DesktopSection.feed, DesktopSection.saved});
      expect(_counter(DesktopSection.cves), findsNothing);
    });

    testWidgets('keeps a visited section\'s State', (tester) async {
      await tester.pumpWidget(host(stack(_Counter.new)));
      await show(tester, DesktopSection.cves);
      await tester.tap(find.text('cves 0'));
      await tester.pump();
      final before = tester.state(_counter(DesktopSection.cves));

      await show(tester, DesktopSection.feed);
      await show(tester, DesktopSection.cves);
      expect(find.text('cves 1'), findsOneWidget);
      expect(tester.state(_counter(DesktopSection.cves)), same(before));
    });

    testWidgets('keeps a section\'s scroll position', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        host(
          stack(
            (s) => s == DesktopSection.feed
                ? ListView.builder(
                    controller: controller,
                    itemCount: 200,
                    itemBuilder: (_, i) => Text('row $i'),
                  )
                : _Counter(s),
          ),
        ),
      );
      controller.jumpTo(700);
      await tester.pump();
      await show(tester, DesktopSection.cves);
      await show(tester, DesktopSection.feed);
      expect(controller.offset, 700);
    });

    testWidgets('only the current section is painted and hit-testable', (
      tester,
    ) async {
      await tester.pumpWidget(host(stack(_Counter.new)));
      for (final s in DesktopSection.values) {
        await show(tester, s);
        for (final other in DesktopSection.values) {
          expect(
            find.text('${other.name} 0').hitTestable(),
            other == s ? findsOneWidget : findsNothing,
            reason: '${other.name} while ${s.name} is current',
          );
          // The default finder skips what IndexedStack doesn't paint.
          expect(
            find.text('${other.name} 0'),
            other == s ? findsOneWidget : findsNothing,
          );
        }
      }
    });

    testWidgets('a hidden section cannot take or keep focus', (tester) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await tester.pumpWidget(
        host(
          stack(
            (s) =>
                _Counter(s, focusNode: s == DesktopSection.feed ? node : null),
          ),
        ),
      );
      node.requestFocus();
      await tester.pump();
      expect(node.hasFocus, isTrue);

      await show(tester, DesktopSection.saved);
      expect(node.hasFocus, isFalse);
      node.requestFocus();
      await tester.pump();
      expect(node.hasFocus, isFalse);
    });
  });

  // AppBar implies a back button from the ROUTE: HomeScreen is the bottom
  // one, so a section needs no opt-out flag. If HomeScreen ever gets a route
  // below it, every section grows an arrow that pops HomeScreen itself.
  testWidgets('a section shows its titled AppBar without a back arrow', (
    tester,
  ) async {
    setSurface(tester, 1040, heightDp: 800);
    await tester.pumpWidget(
      host(
        stack(
          (s) => switch (s) {
            DesktopSection.cves => CveScreen(repository: FakeCveRepository()),
            DesktopSection.releases => ReleasesScreen(
              repository: _FakeReleases(),
            ),
            _ => const SizedBox.shrink(),
          },
        ),
      ),
    );
    for (final (section, title) in [
      (DesktopSection.cves, 'CVE ALERTS'),
      (DesktopSection.releases, 'RELEASES'),
    ]) {
      await show(tester, section);
      expect(find.widgetWithText(AppBar, title), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);
      expect(find.byType(CloseButton), findsNothing);
    }
  });

  test('HomeScreen is the app\'s home route', () {
    expect(
      File('lib/main.dart').readAsStringSync(),
      contains('home: const HomeScreen()'),
      reason: 'the no-back-arrow test above relies on it',
    );
  });

  group('home_screen wiring', () {
    final source = File('lib/screens/home_screen.dart').readAsStringSync();

    test('no section screen is pushed as a route', () {
      // The whole file, not just the desktop half: mobile reaches these
      // screens through its bottom-nav IndexedStack and pushes none of them.
      for (final screen in [
        'VersionsScreen',
        'CveScreen',
        'ReleasesScreen',
        'BookmarksScreen',
        'SubmitScreen',
      ]) {
        expect(
          source,
          isNot(
            matches(
              RegExp(
                r'MaterialPageRoute\(\s*builder:\s*\(\w+\)\s*=>\s*const\s+'
                '$screen'
                r'\(\)',
              ),
            ),
          ),
          reason: '$screen is a desktop section; use _showSection',
        );
      }
    });

    test('sections are compared by enum value, never by index', () {
      expect(source, isNot(contains('_desktopSection.index')));
      expect(source, isNot(matches(RegExp(r'_desktopSection\s*[=!]=\s*\d'))));
    });

    test('the right sidebar is built only on the feed, its width kept', () {
      expect('_buildRightSidebar()'.allMatches(source), hasLength(2),
          reason: 'one declaration, one call');
      expect(
        source,
        matches(
          RegExp(
            r'if \(_desktopSection == DesktopSection\.feed\)\s*'
            r'_buildRightSidebar\(\)\s*else\s*'
            r'const SizedBox\(width: _kRightSidebarWidth\)',
          ),
        ),
        reason: 'a wider hidden feed reflows its grid and loses its scroll',
      );
    });

    test('the left nav lists its items in order', () {
      final start = source.indexOf('Widget _buildLeftSidebar()');
      final nav = source.substring(start, source.indexOf("'SOURCES'", start));
      expect(
        RegExp(r"label: '([^']+)'").allMatches(nav).map((m) => m[1]),
        [
          'All News',
          'OCP Versions',
          'CVE Alerts',
          'Releases',
          'Saved',
          'Submit a Link',
        ],
      );
    });
  });
}
