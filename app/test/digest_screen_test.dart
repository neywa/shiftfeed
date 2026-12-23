// The briefing screen: formatted text with no stray Markdown marks, in both
// themes, and the plain-text version behind the share button.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/digest.dart';
import 'package:shiftfeed/repositories/article_repository.dart';
import 'package:shiftfeed/screens/digest_screen.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/utils/briefing_text.dart';

import 'cve_test_support.dart';
import 'painted_text.dart';

const _summary = '''
🔴 ShiftFeed Daily Briefing — Thursday, December 3 2026

**Top Stories**
- **CVE-2026-136612** (CVSS 8.8): leak via `/api/tracing/check` endpoint

**Security Watch**
⚠️ **CVE-2026-19706 (CVSS 8.3)**: Critical flaw in `installer` found

**Releases**
🚀 **Argo CD** v3.2 is out

**Community Buzz**
**Alpha** and **Beta**

---

**Key Takeaway for Ops:** Patch agent_secret_token today.

*Note: Limited article data available.*''';

class _FakeRepository extends ArticleRepository {
  @override
  Future<Digest?> fetchLatestDigest() async => Digest(
    id: '1',
    digestDate: DateTime(2026, 12, 3),
    summary: _summary,
    topArticles: const [],
    generatedAt: DateTime(2026, 12, 3),
  );
}

void main() {
  setUpAll(loadAppFonts);

  Future<BuildContext> pump(WidgetTester tester, ThemeData theme) async {
    setSurface(tester, 384, heightDp: 1600);
    await tester.pumpWidget(
      host(DigestScreen(repository: _FakeRepository()), theme: theme),
    );
    await tester.pumpAndSettle();
    return tester.element(find.byType(DigestScreen));
  }

  for (final (name, theme) in [
    ('dark', appTheme()),
    ('light', lightTheme()),
  ]) {
    group(name, () {
      late List<PaintedText> painted;
      late BuildContext context;

      Future<void> load(WidgetTester tester) async {
        context = await pump(tester, theme);
        painted = paintedTexts(tester, find.byType(DigestScreen));
      }

      /// The style of the span reading exactly [text], on the line [line].
      TextStyle styleOf(String line, String text) {
        final p = painted.singleWhere((p) => p.text == line);
        return p.spans.singleWhere((s) => s.$1 == text).$2;
      }

      testWidgets('no marks are painted', (tester) async {
        await load(tester);
        for (final p in painted) {
          for (final mark in ['**', '---', '`']) {
            expect(p.text, isNot(contains(mark)));
          }
        }
        expectNoMutedText(tester, find.byType(DigestScreen), where: name);
      });

      testWidgets('bold and code in a bullet and a plain line', (tester) async {
        await load(tester);
        const bullet =
            'CVE-2026-136612 (CVSS 8.8): leak via /api/tracing/check endpoint';
        final b = styleOf(bullet, 'CVE-2026-136612');
        expect(b.fontWeight, FontWeight.w700);
        expect(b.color, textPrimaryOf(context));
        expect(b.fontSize, 13);

        final rest = styleOf(bullet, ' endpoint');
        expect(rest.fontWeight, isNot(FontWeight.w700));
        expect(rest.color, textSecondaryOf(context));

        final c = styleOf(bullet, '/api/tracing/check');
        expect(c.fontFamily, kFontMono);
        expect(c.fontSize, 13);
        expect(c.color, textSecondaryOf(context));
        expect(c.backgroundColor, isNull);
        expect(c.background, isNull);

        final k = styleOf(
          'Key Takeaway for Ops: Patch agent_secret_token today.',
          'Key Takeaway for Ops:',
        );
        expect(k.fontWeight, FontWeight.w700);
        expect(k.color, textPrimaryOf(context));
      });

      testWidgets('bold keeps the colour of a ⚠️ and a 🚀 line', (
        tester,
      ) async {
        await load(tester);
        const warning =
            '⚠️ CVE-2026-19706 (CVSS 8.3): Critical flaw in installer found';
        final orange = accentTextOf(context, const Color(0xFFFF6600));
        final w = styleOf(warning, 'CVE-2026-19706 (CVSS 8.3)');
        expect(w.fontWeight, FontWeight.w700);
        expect(w.color, orange);
        final c = styleOf(warning, 'installer');
        expect(c.fontFamily, kFontMono);
        expect(c.color, orange);

        final r = styleOf('🚀 Argo CD v3.2 is out', 'Argo CD');
        expect(r.fontWeight, FontWeight.w700);
        expect(r.color, accentTextOf(context, const Color(0xFF00AA44)));
      });

      testWidgets('--- is one 1dp divider as wide as the text', (tester) async {
        await load(tester);
        final finder = find.byType(Divider);
        final d = tester.widget<Divider>(finder);
        expect(d.color, borderOf(context));
        expect(d.thickness, 1);
        expect(tester.getSize(finder), const Size(384 - 40, 1));
      });

      testWidgets('the closing note is italic', (tester) async {
        await load(tester);
        const note = 'Note: Limited article data available.';
        final st = styleOf(note, note);
        expect(st.fontStyle, FontStyle.italic);
        expect(st.fontWeight, isNot(FontWeight.w700));
        expect(st.color, textSecondaryOf(context));
        expect(st.fontSize, 13);
      });

      testWidgets('headings and the title look as before', (tester) async {
        await load(tester);
        for (final h in [
          'Top Stories',
          'Security Watch',
          'Releases',
          'Community Buzz',
        ]) {
          final st = styleOf(h, h);
          expect(st.color, kRed);
          expect(st.fontSize, 13);
          expect(st.fontWeight, FontWeight.w700);
          expect(st.letterSpacing, 1);
        }
        const title = '🔴 ShiftFeed Daily Briefing — Thursday, December 3 2026';
        final t = styleOf(title, title);
        expect(t.fontSize, 18);
        expect(t.fontWeight, FontWeight.w700);
        expect(t.color, textPrimaryOf(context));

        // Two bold parts are not a heading.
        final a = styleOf('Alpha and Beta', 'Alpha');
        expect(a.color, textPrimaryOf(context));
        expect(a.letterSpacing, isNot(1));
      });
    });
  }

  testWidgets('a screen reader reads each line once, without marks', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pump(tester, appTheme());
    for (final line in [
      'CVE-2026-136612 (CVSS 8.8): leak via /api/tracing/check endpoint',
      '⚠️ CVE-2026-19706 (CVSS 8.3): Critical flaw in installer found',
      'Alpha and Beta',
      'Note: Limited article data available.',
    ]) {
      // Exact labels: a line split over several nodes would not match.
      final text = find.text(line);
      expect(text, findsOneWidget);
      expect(tester.getSemantics(text).label.split('\n'), contains(line));
    }
    handle.dispose();
  });

  testWidgets('Share sends the plain-text version', (tester) async {
    const channel = MethodChannel('dev.fluttercommunity.plus/share');
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return 'ok';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await pump(tester, appTheme());
    await tester.tap(find.byTooltip('Share briefing'));
    await tester.pump();

    final sent = (calls.single.arguments as Map)['text'] as String;
    expect(sent, briefingPlainText(_summary));
    for (final mark in ['**', '---', '`', '*Note']) {
      expect(sent, isNot(contains(mark)));
    }
  });
}
