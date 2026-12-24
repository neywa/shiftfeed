// One briefing: formatted text with no stray Markdown marks, in both themes,
// its date, its links, its two layouts, and the plain-text version behind the
// share button.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/digest.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/utils/briefing_text.dart';
import 'package:shiftfeed/widgets/briefing_entry.dart';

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

const _title = '🔴 ShiftFeed Daily Briefing — Thursday, December 3 2026';

Digest _digest({
  String summary = _summary,
  DateTime? date,
  List<Map<String, String>> links = const [],
}) => Digest(
  id: '1',
  digestDate: date ?? DateTime(2026, 12, 3),
  summary: summary,
  topArticles: links,
  generatedAt: DateTime(2026, 12, 3),
);

final _root = find.byType(BriefingEntry);
Finder _key(String name) => find.byKey(ValueKey('briefing-$name'));

void main() {
  setUpAll(loadAppFonts);

  Future<BuildContext> pump(
    WidgetTester tester,
    ThemeData theme, {
    Digest? digest,
    double width = 384,
    bool wide = false,
    double textScale = 1.0,
    BriefingLinkOpener? onOpen,
  }) async {
    setSurface(tester, width, heightDp: 1600);
    await tester.pumpWidget(
      host(
        Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: BriefingEntry(
              digest: digest ?? _digest(),
              wide: wide,
              onOpenArticle: onOpen,
            ),
          ),
        ),
        theme: theme,
        textScale: textScale,
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(_root);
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
        painted = paintedTexts(tester, _root);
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
        expectNoMutedText(tester, _root, where: name);
      });

      testWidgets('bold and code in a bullet and a plain line', (tester) async {
        await load(tester);
        const bullet =
            'CVE-2026-136612 (CVSS 8.8): leak via /api/tracing/check endpoint';
        final b = styleOf(bullet, 'CVE-2026-136612');
        expect(b.fontWeight, FontWeight.w700);
        expect(b.color, textPrimaryOf(context));
        expect(b.fontSize, 15);

        final rest = styleOf(bullet, ' endpoint');
        expect(rest.fontWeight, isNot(FontWeight.w700));
        expect(rest.color, textSecondaryOf(context));

        final c = styleOf(bullet, '/api/tracing/check');
        expect(c.fontFamily, kFontMono);
        expect(c.fontSize, 15);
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

      testWidgets('--- shows nothing and leaves one blank gap', (tester) async {
        await load(tester);
        expect(find.byType(Divider), findsNothing);
        final above = tester.getRect(find.text('Alpha and Beta'));
        final below = tester.getRect(
          find.text('Key Takeaway for Ops: Patch agent_secret_token today.'),
        );
        // One line's own 4dp, then one blank line (12 + 4).
        expect(below.top - above.bottom, closeTo(20, 0.01));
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

      testWidgets('headings, and the 🔴 title is not shown', (tester) async {
        await load(tester);
        for (final h in [
          'Top Stories',
          'Security Watch',
          'Releases',
          'Community Buzz',
        ]) {
          final st = styleOf(h, h);
          expect(st.color, accentTextOf(context, kRed));
          expect(contrast(st.color!, bgOf(context)), greaterThanOrEqualTo(4.5));
          expect(st.fontSize, 13);
          expect(st.fontWeight, FontWeight.w700);
          expect(st.letterSpacing, 1);
        }
        // The entry has its own date. Sharing still sends the title.
        expect(painted.where((p) => p.text.contains('🔴')), isEmpty);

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
    expect(sent, startsWith(_title));
    for (final mark in ['**', '---', '`', '*Note']) {
      expect(sent, isNot(contains(mark)));
    }
  });

  group('text is never dropped', () {
    testWidgets('every other line is shown, a later 🔴 one too', (
      tester,
    ) async {
      const summary =
          '$_title\n\n🔴 Outage today\n1. **First.** Do it\n- [ ] a task\n'
          '🚨 **Alert**: look\n**unclosed\n---';
      await pump(tester, appTheme(), digest: _digest(summary: summary));
      expect(paintedTexts(tester, _key('body')).map((p) => p.text), [
        '🔴 Outage today',
        '1. First. Do it',
        '[ ] a task',
        '🚨 Alert: look',
        '**unclosed',
      ]);
    });

    testWidgets('a first line without 🔴 stays', (tester) async {
      await pump(tester, appTheme(), digest: _digest(summary: 'Hello\nthere'));
      expect(paintedTexts(tester, _key('body')).map((p) => p.text), [
        'Hello',
        'there',
      ]);
    });
  });

  group('date and share', () {
    for (final wide in [false, true]) {
      testWidgets('one header node, and share names its date '
          '(${wide ? 'wide' : 'narrow'})', (tester) async {
        final handle = tester.ensureSemantics();
        final context = await pump(
          tester,
          appTheme(),
          digest: _digest(date: DateTime(2026, 12, 24)),
          width: wide ? 1000 : 384,
          wide: wide,
        );
        final day = tester.widget<Text>(_key('day'));
        expect(day.data, '24 Dec');
        expect(day.style!.fontSize, 20);
        expect(day.style!.fontWeight, FontWeight.w600);
        expect(day.style!.color, textPrimaryOf(context));
        final weekday = tester.widget<Text>(_key('weekday'));
        expect(weekday.data, 'Thursday');
        expect(weekday.style!.fontSize, 13);
        expect(weekday.style!.color, textSecondaryOf(context));

        const full = 'Thursday, 24 December 2026';
        expect(find.bySemanticsLabel(full), findsOneWidget);
        expect(
          tester.getSemantics(find.bySemanticsLabel(full)),
          matchesSemantics(label: full, isHeader: true),
        );
        expect(find.bySemanticsLabel(RegExp('24 Dec\$')), findsNothing);
        expect(find.byTooltip('Share briefing'), findsOneWidget);
        expect(find.bySemanticsLabel('Share briefing, $full'), findsOneWidget);
        handle.dispose();
      });
    }
  });

  group('links', () {
    const long =
        'A very long headline about OpenShift that can never fit on a single '
        'line of a phone, however small its text may be';
    const links = [
      {'title': long, 'url': 'https://example.com/1', 'source': 'A'},
      {'title': 'Second', 'url': 'https://example.com/2', 'source': 'B'},
    ];

    testWidgets('one ellipsised line each, and a tap opens it', (tester) async {
      final opened = <(String, String?, bool)>[];
      await pump(
        tester,
        appTheme(),
        digest: _digest(links: links),
        onOpen: (_, {required url, title, desktop = false}) =>
            opened.add((url, title, desktop)),
      );
      final divider = tester.widget<Divider>(_key('links-divider'));
      expect(divider.color, borderOf(tester.element(_root)));
      expect(tester.getSize(_key('links-divider')), const Size(384 - 32, 1));
      expect(find.text('READ MORE'), findsOneWidget);
      expect(
        tester.getSize(find.text(long)).height,
        tester.getSize(find.text('Second')).height,
      );
      await tester.tap(find.text(long));
      await tester.tap(find.text('Second'));
      expect(opened, [
        ('https://example.com/1', long, false),
        ('https://example.com/2', 'Second', false),
      ]);
    });

    testWidgets('none: no divider and no label', (tester) async {
      await pump(tester, appTheme());
      expect(find.text('READ MORE'), findsNothing);
      expect(find.byType(Divider), findsNothing);
      expect(_key('link'), findsNothing);
    });
  });

  group('layout', () {
    testWidgets('narrow: date and share on one line, the text under it', (
      tester,
    ) async {
      await pump(tester, appTheme());
      final day = tester.getRect(_key('day'));
      final weekday = tester.getRect(_key('weekday'));
      final share = tester.getRect(_key('share'));
      final body = tester.getRect(_key('body'));
      expect(weekday.left, greaterThan(day.right));
      expect(share.right, 384 - 16);
      expect(share.top, lessThan(day.top));
      expect(share.bottom, greaterThan(day.bottom));
      expect(body.top, greaterThanOrEqualTo(share.bottom));
      expect(body.left, day.left);
    });

    testWidgets('wide: date, text, share, on the same columns every day', (
      tester,
    ) async {
      final lefts = <double>{};
      // The narrowest and the widest date.
      for (final date in [DateTime(2026, 7, 3), DateTime(2026, 9, 30)]) {
        await pump(
          tester,
          appTheme(),
          digest: _digest(date: date),
          width: 1280,
          wide: true,
        );
        final body = tester.getRect(_key('body'));
        lefts.add(body.left);
        expect(tester.getRect(_key('day')).right, lessThan(body.left));
        expect(tester.getRect(_key('weekday')).right, lessThan(body.left));
        expect(tester.getRect(_key('share')).left, body.right + 12);
        expect(body.width, kBriefingMaxTextWidth);
      }
      expect(lefts, hasLength(1));
    });

    testWidgets('narrow text is at most 680 wide too', (tester) async {
      await pump(tester, appTheme(), width: 880);
      expect(tester.getSize(_key('body')).width, kBriefingMaxTextWidth);
      expect(tester.getRect(_key('share')).right, 16 + kBriefingMaxTextWidth);
    });

    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('every weekday fits beside the widest day at 384dp, '
          'text scale $scale', (tester) async {
        for (var d = 0; d < 7; d++) {
          await pump(
            tester,
            appTheme(),
            digest: _digest(date: DateTime(2026, 5, 24 + d)),
            textScale: scale,
          );
          expect(tester.takeException(), isNull);
          final p = tester.renderObject<RenderParagraph>(
            find.descendant(of: _key('weekday'), matching: find.byType(RichText)),
          );
          expect(
            p.size.width,
            greaterThanOrEqualTo(p.getMaxIntrinsicWidth(double.infinity) - 0.01),
          );
        }
      });
    }

    testWidgets('a bullet dot centres on its first line at any scale', (
      tester,
    ) async {
      for (final scale in [1.0, 2.0]) {
        await pump(
          tester,
          appTheme(),
          digest: _digest(summary: '- one'),
          textScale: scale,
        );
        final dot = find.byWidgetPredicate(
          (w) => w is Container && w.constraints?.maxHeight == 4,
        );
        expect(
          tester.getCenter(dot).dy,
          closeTo(tester.getCenter(find.text('one')).dy, 0.5),
        );
      }
    });
  });
}
