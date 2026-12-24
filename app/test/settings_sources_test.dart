// The phone's Settings Sources card: every curated source once, with its
// icon, and no overflow. That the names are the scraper's is checked in
// scraper/tests/test_source_list.py. That desktop Settings has no such card
// is checked in home_cve_section_test.dart.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/screens/settings_screen.dart';
import 'package:shiftfeed/theme/theme_notifier.dart';
import 'package:shiftfeed/utils/curated_sources.dart';
import 'package:shiftfeed/widgets/source_icon.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'cve_test_support.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://localhost',
      anonKey: 'anon-key',
      authOptions: FlutterAuthClientOptions(
        localStorage: const EmptyLocalStorage(),
        detectSessionInUri: false,
        autoRefreshToken: false,
      ),
    );
    await loadAppFonts();
  });

  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('lists every source once at 384dp, text scale $scale', (
      tester,
    ) async {
      // Tall enough to build and lay out the whole list at once.
      setSurface(tester, 384, heightDp: 6000);
      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => ThemeNotifier(initial: ThemeMode.dark),
          child: host(const SettingsScreen(isTab: true), textScale: scale),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('Sources'), findsOneWidget);
      // Inside the card: 'Red Hat Blog' is a reading link too.
      final card = find.byKey(const ValueKey('settings-sources-card'));
      Finder inCard(Finder f) => find.descendant(of: card, matching: f);
      final bounds = tester.getRect(card);
      expect(
        inCard(find.byType(ListTile)),
        findsNWidgets(kCuratedSources.length),
      );
      for (final source in kCuratedSources) {
        final row = find.ancestor(
          of: inCard(find.text(source.name)),
          matching: find.byType(ListTile),
        );
        expect(row, findsOneWidget, reason: source.name);
        final icon = find.descendant(
          of: row,
          matching: find.byType(SourceIcon),
        );
        expect(tester.widget<SourceIcon>(icon).source, source.name);
        final subtitle = tester.widget<ListTile>(row).subtitle;
        expect((subtitle as Text?)?.data, source.subtitle, reason: source.name);

        for (final text in [source.name, ?source.subtitle]) {
          final rect = tester.getRect(
            find.descendant(of: row, matching: find.text(text)),
          );
          expect(rect.left, greaterThan(tester.getRect(icon).right));
          expect(rect.right, lessThanOrEqualTo(bounds.right), reason: text);
        }
      }
    });
  }
}
