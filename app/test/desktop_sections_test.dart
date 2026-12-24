// The desktop shell's centre column: DesktopSectionStack (lazy build, kept
// alive, only the current section reachable), DesktopSectionScope (no
// section AppBar on desktop), and home_screen.dart's wiring.
//
// HomeScreen itself needs a live Supabase singleton, so its wiring is
// asserted against the source text, like nav_tabs_test.dart.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/models/digest.dart';
import 'package:shiftfeed/repositories/article_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/screens/daily_shift_screen.dart';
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
    bool excludeOcp = false,
  }) async => [];
}

class _FakeDigests extends ArticleRepository {
  @override
  Future<DigestPage> fetchDigests({int limit = 10, DateTime? before}) async =>
      const DigestPage(digests: [], hasMore: false, nextBefore: null);

  @override
  Future<DateTime?> fetchFirstDigestDate() async => null;
}

/// [section]'s counter, found even while it is hidden.
Finder _counter(DesktopSection section) => find.byWidgetPredicate(
  (w) => w is _Counter && w.section == section,
  skipOffstage: false,
);

void main() {
  late DesktopSection current;
  late StateSetter setOuter;
  var backs = 0;

  Widget stack(Widget Function(DesktopSection) builder) => StatefulBuilder(
    builder: (context, setState) {
      setOuter = setState;
      return DesktopSectionStack(
        current: current,
        builder: builder,
        onBack: () {
          backs++;
          setState(() => current = DesktopSection.feed);
        },
      );
    },
  );

  Future<void> show(WidgetTester tester, DesktopSection section) async {
    setOuter(() => current = section);
    await tester.pumpAndSettle();
  }

  setUp(() {
    current = DesktopSection.feed;
    backs = 0;
  });

  group('system back', () {
    /// Counts `SystemNavigator.pop`, i.e. the app being left.
    int Function() countExits(WidgetTester tester) {
      var exits = 0;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.pop') exits++;
        return null;
      });
      addTearDown(
        () =>
            messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      return () => exits;
    }

    testWidgets('from any other section it selects the feed, repeatedly', (
      tester,
    ) async {
      final exits = countExits(tester);
      await tester.pumpWidget(host(stack(_Counter.new)));
      final feed = tester.state(_counter(DesktopSection.feed));
      for (final s in DesktopSection.values) {
        if (s == DesktopSection.feed) continue;
        await show(tester, s);
        expect(await tester.binding.handlePopRoute(), isTrue);
        await tester.pumpAndSettle();
        expect(current, DesktopSection.feed, reason: 'back from ${s.name}');
        expect(find.text('feed 0').hitTestable(), findsOneWidget);
      }
      expect(backs, DesktopSection.values.length - 1);
      expect(exits(), 0);
      // The home route was never popped: the feed is the same State.
      expect(tester.state(_counter(DesktopSection.feed)), same(feed));
    });

    testWidgets('on the feed it is not intercepted', (tester) async {
      final exits = countExits(tester);
      await tester.pumpWidget(host(stack(_Counter.new)));
      expect(await tester.binding.handlePopRoute(), isFalse);
      expect(exits(), 1);
      expect(backs, 0);
    });

    testWidgets('a route on top pops before the section changes', (
      tester,
    ) async {
      await tester.pumpWidget(host(stack(_Counter.new)));
      await show(tester, DesktopSection.cves);
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(MaterialPageRoute<void>(builder: (_) => const Text('detail')));
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('detail'), findsNothing);
      expect(current, DesktopSection.cves);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(current, DesktopSection.feed);
    });
  });

  test('isSectionStale: older than 10 minutes, and never for null', () {
    final t = DateTime.utc(2026, 12, 14, 12);
    expect(isSectionStale(null, t), isFalse);
    expect(isSectionStale(t, t.add(kSectionStaleAfter)), isFalse);
    expect(
      isSectionStale(t, t.add(kSectionStaleAfter + const Duration(seconds: 1))),
      isTrue,
    );
  });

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

  // On desktop the shell's header band is the only bar: a screen inside the
  // stack finds DesktopSectionScope and drops its AppBar (and with it any
  // implied back arrow).
  testWidgets('a section inside the stack shows no AppBar', (tester) async {
    setSurface(tester, 1040, heightDp: 800);
    await tester.pumpWidget(
      host(
        stack(
          (s) => switch (s) {
            DesktopSection.cves => CveScreen(repository: FakeCveRepository()),
            DesktopSection.briefings => DailyShiftScreen(
              repository: _FakeDigests(),
            ),
            DesktopSection.releases => ReleasesScreen(
              repository: _FakeReleases(),
            ),
            _ => const SizedBox.shrink(),
          },
        ),
      ),
    );
    for (final (section, title) in [
      (DesktopSection.briefings, 'THE DAILY SHIFT'),
      (DesktopSection.cves, 'CVE ALERTS'),
      (DesktopSection.releases, 'RELEASES'),
    ]) {
      await show(tester, section);
      expect(find.byType(AppBar), findsNothing, reason: title);
      // The Daily Shift's title is its header line's word instead.
      expect(
        find.text(title),
        section == DesktopSection.briefings ? findsOneWidget : findsNothing,
        reason: title,
      );
      expect(find.byType(BackButton), findsNothing);
      expect(find.byType(CloseButton), findsNothing);
    }
  });

  // The same screen outside a section (mobile, or pumped alone) keeps it.
  testWidgets('outside the stack a section screen keeps its AppBar', (
    tester,
  ) async {
    setSurface(tester, 1040, heightDp: 800);
    await tester.pumpWidget(host(CveScreen(repository: FakeCveRepository())));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'CVE ALERTS'), findsOneWidget);
  });

  group('DesktopSectionScope', () {
    final nestedKey = GlobalKey<NavigatorState>();
    final rootKey = GlobalKey<NavigatorState>();

    Widget probe(String label) => Builder(
      builder: (context) => Text(
        '$label ${DesktopSectionScope.maybeOf(context) != null}',
      ),
    );

    testWidgets('reaches nested routes in a section, not root routes', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootKey,
          home: stack(
            (s) => s == DesktopSection.cves
                ? Navigator(
                    key: nestedKey,
                    pages: [MaterialPage<void>(child: probe('first'))],
                    onDidRemovePage: (_) {},
                  )
                : const SizedBox.shrink(),
          ),
        ),
      );
      await show(tester, DesktopSection.cves);
      expect(find.text('first true'), findsOneWidget);

      nestedKey.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => probe('nested')),
      );
      await tester.pumpAndSettle();
      expect(find.text('nested true'), findsOneWidget);

      rootKey.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => probe('root')),
      );
      await tester.pumpAndSettle();
      expect(find.text('root false'), findsOneWidget);
    });

    testWidgets('removes the top inset from the sections', (tester) async {
      late EdgeInsets padding;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(padding: EdgeInsets.only(top: 24)),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: stack(
              (s) => Builder(
                builder: (context) {
                  padding = MediaQuery.paddingOf(context);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      expect(padding.top, 0);
    });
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
        'DailyShiftScreen',
        'VersionsScreen',
        'CveScreen',
        'ReleasesScreen',
        'BookmarksScreen',
        'SubmitScreen',
        'SettingsScreen',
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

    test('the phone\'s openDigest is not used on desktop', () {
      expect(source, isNot(contains('openDigest(')));
    });

    test('Settings is never pushed: it is the Settings section', () {
      // Looser than the test above: any route whose builder makes one.
      expect(
        source,
        isNot(matches(RegExp(r'MaterialPageRoute[^;]*SettingsScreen\('))),
      );
      expect(source, isNot(contains('_openSettings')));
    });

    test('back returns to the feed, and every section learns isActive', () {
      expect(
        source,
        contains('onBack: _onDesktopBack'),
      );
      for (final screen in [
        'DailyShiftScreen',
        'VersionsScreen',
        'CveScreen',
        'ReleasesScreen',
        'BookmarksScreen',
        'SubmitScreen',
      ]) {
        // The Daily Shift, Versions, CVEs and Releases also take the header band's
        // refreshToken after it.
        expect(
          source,
          matches(RegExp('$screen\\(\\s*isActive: isActive[,)]')),
        );
      }
    });

    test('sections are compared by enum value, never by index', () {
      expect(source, isNot(contains('_desktopSection.index')));
      expect(source, isNot(matches(RegExp(r'_desktopSection\s*[=!]=\s*\d'))));
    });

    // Beside the stack, not inside a section: home_cve_section_test.dart
    // checks that it shows on every section.
    test('the right sidebar is built once, outside the section stack', () {
      expect('_buildRightSidebar()'.allMatches(source), hasLength(2),
          reason: 'one declaration, one call');
      final start = source.indexOf('Widget _buildDesktop(');
      final end = source.indexOf('Widget _buildDesktopSection(');
      expect(source.substring(start, end), contains('_buildRightSidebar(),'));
    });

    test('the left nav lists its items in order', () {
      final start = source.indexOf('Widget _buildLeftSidebar()');
      final nav = source.substring(start, source.indexOf("'SOURCES'", start));
      expect(
        RegExp(r"label: '([^']+)'").allMatches(nav).map((m) => m[1]),
        [
          'All News',
          'The Daily Shift',
          'OCP Versions',
          'CVE Alerts',
          'Releases',
          'Saved',
          'Submit a Link',
          'Settings',
        ],
      );
    });

    test('no nav item follows SOURCES', () {
      final start = source.indexOf(
        "'SOURCES'",
        source.indexOf('Widget _buildLeftSidebar()'),
      );
      final end = source.indexOf('Widget _sectionNavItem(', start);
      expect(
        RegExp(r"label: '([^']+)'")
            .allMatches(source.substring(start, end))
            .map((m) => m[1]),
        isEmpty,
      );
    });
  });
}
