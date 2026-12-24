// App bars keep their own background while content scrolls under them.
// Material 3 would tint them with the primary colour (red); both appBarThemes
// in app_theme.dart turn that off.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shiftfeed/models/digest.dart';
import 'package:shiftfeed/repositories/article_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/screens/daily_shift_screen.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/widgets/main_app_bar.dart';

import 'cve_test_support.dart';

/// Ten briefings, enough to scroll a phone. Only the two digest reads are
/// overridden, so no Supabase client is touched.
class _FakeDigests extends ArticleRepository {
  @override
  Future<DigestPage> fetchDigests({int limit = 10, DateTime? before}) async =>
      DigestPage(
        digests: [
          for (var day = 24; day > 14; day--)
            Digest(
              id: '$day',
              digestDate: DateTime(2026, 12, day),
              summary: '**Top Stories**\n- One\n- Two\n- Three',
              topArticles: const [],
              generatedAt: DateTime(2026, 12, day),
            ),
        ],
        hasMore: false,
        nextBefore: null,
      );

  @override
  Future<DateTime?> fetchFirstDigestDate() async => DateTime(2026, 12, 15);
}

/// The colour the app bar really paints, tint included. The Material
/// widget's own `color` never holds the tint, so it can't be used here.
Color _paintedColor(WidgetTester tester, Finder bar) {
  final box = find.descendant(
    of: bar,
    matching: find.byWidgetPredicate((w) => w is PhysicalModel),
  );
  return tester.renderObject<RenderPhysicalModel>(box.first).color;
}

void main() {
  setUpAll(loadAppFonts);

  for (final (name, theme, mode) in [
    ('dark', appTheme(), ThemeMode.dark),
    ('light', lightTheme(), ThemeMode.light),
  ]) {
    Future<void> expectSameColorAfterScroll(
      WidgetTester tester,
      Finder screen,
      Finder bar,
    ) async {
      expect(bar, findsOneWidget);
      final bg = bgOf(tester.element(bar));
      expect(_paintedColor(tester, bar), bg, reason: 'before scrolling');
      final position = theVerticalScrollable(tester, screen).position;
      await tester.drag(
        find.descendant(of: screen, matching: find.byType(CustomScrollView)),
        const Offset(0, -400),
      );
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
      expect(_paintedColor(tester, bar), bg, reason: 'after scrolling');
    }

    testWidgets('$name: The Daily Shift as a phone route', (tester) async {
      setSurface(tester, 384);
      await tester.pumpWidget(host(const Scaffold(), theme: theme));
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            MaterialPageRoute<void>(
              builder: (_) => DailyShiftScreen(repository: _FakeDigests()),
            ),
          );
      await tester.pumpAndSettle();
      final screen = find.byType(DailyShiftScreen);
      await expectSameColorAfterScroll(
        tester,
        screen,
        find.descendant(of: screen, matching: find.byType(AppBar)),
      );
    });

    testWidgets('$name: a tab with MainAppBar (CVEs)', (tester) async {
      setSurface(tester, 384);
      await tester.pumpWidget(
        ChangeNotifierProvider<ThemeNotifier>(
          create: (_) => ThemeNotifier(initial: mode),
          child: host(
            CveScreen(
              isTab: true,
              repository: FakeCveRepository(
                pageFor: (_) => [
                  for (var i = 0; i < 40; i++) record('CVE-2026-${1000 + i}'),
                ],
              ),
            ),
            theme: theme,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectSameColorAfterScroll(
        tester,
        find.byType(CveScreen),
        find.byType(MainAppBar),
      );
    });
  }
}
