// The briefing's light Markdown: line parts, headings, rules, notes, and the
// plain-text version the share button sends.
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/utils/briefing_text.dart';

BriefingSpan plain(String t) => BriefingSpan(t, BriefingSpanKind.plain);
BriefingSpan bold(String t) => BriefingSpan(t, BriefingSpanKind.bold);
BriefingSpan code(String t) => BriefingSpan(t, BriefingSpanKind.code);

void main() {
  group('real lines', () {
    test('a bullet with bold and code', () {
      expect(
        parseBriefingSpans(
          '**CVE-2026-136612** (CVSS 8.8): Kiali ServiceAccount token '
          'disclosure vulnerability via `/api/tracing/check` endpoint',
        ),
        [
          bold('CVE-2026-136612'),
          plain(
            ' (CVSS 8.8): Kiali ServiceAccount token disclosure '
            'vulnerability via ',
          ),
          code('/api/tracing/check'),
          plain(' endpoint'),
        ],
      );
    });

    test('plain text opening with bold is not a heading', () {
      const line =
          '**Key Takeaway for Ops:** This feature addresses a long-standing '
          'friction point';
      expect(parseBriefingSpans(line), [
        bold('Key Takeaway for Ops:'),
        plain(' This feature addresses a long-standing friction point'),
      ]);
      expect(briefingHeading(line), isNull);
    });

    test('a warning line', () {
      expect(
        parseBriefingSpans(
          '⚠️ **CVE-2026-19706 (CVSS 8.3)**: Critical vulnerability in '
          'OpenShift Installer',
        ),
        [
          plain('⚠️ '),
          bold('CVE-2026-19706 (CVSS 8.3)'),
          plain(': Critical vulnerability in OpenShift Installer'),
        ],
      );
    });

    test('the closing note', () {
      const inner =
          "Note: Limited article data available for today's briefing. Check "
          'back tomorrow for expanded coverage.';
      expect(briefingNote('*$inner*'), inner);
      expect(briefingPlainText('*$inner*'), inner);
    });
  });

  group('parseBriefingSpans', () {
    void check(String name, String line, List<BriefingSpan> want) =>
        test(name, () => expect(parseBriefingSpans(line), want));

    check('two bold parts', '**A** and **B**', [
      bold('A'),
      plain(' and '),
      bold('B'),
    ]);
    check('unclosed bold', 'a **b c', [plain('a **b c')]);
    check('a closed and an unclosed bold', '**a** b **c', [
      bold('a'),
      plain(' b **c'),
    ]);
    check('unclosed backtick', 'run `oc get', [plain('run `oc get')]);
    check('unclosed backtick beside bold', '**a** `b', [
      bold('a'),
      plain(' `b'),
    ]);
    check('unclosed bold before code', '**a `b` c', [
      plain('**a '),
      code('b'),
      plain(' c'),
    ]);
    check('underscores', 'the agent_secret_token and __x__', [
      plain('the agent_secret_token and __x__'),
    ]);
    check('a cron expression', 'runs at 0 * * * * daily', [
      plain('runs at 0 * * * * daily'),
    ]);
    check('single asterisks inside a line', 'when *not* to', [
      plain('when *not* to'),
    ]);
    check('** inside code', 'glob `src/**/*.dart` and `**x**`', [
      plain('glob '),
      code('src/**/*.dart'),
      plain(' and '),
      code('**x**'),
    ]);
    check('** inside code does not close bold', '**a `**` b**', [
      bold('a '),
      code('**'),
      bold(' b'),
    ]);
    check('code inside bold', '**run `oc` now**', [
      bold('run '),
      code('oc'),
      bold(' now'),
    ]);
    check('empty marks stay', 'a **** b `` c', [plain('a **** b `` c')]);
    check('empty line', '', []);
  });

  test('a heading is one single bold part', () {
    expect(briefingHeading('**Top Stories**'), 'Top Stories');
    expect(briefingHeading('  **⚠️ Action Items:** '), '⚠️ Action Items:');
    expect(briefingHeading('**A** and **B**'), isNull);
    expect(briefingHeading('**A'), isNull);
    expect(briefingHeading('Top Stories'), isNull);
  });

  test('a rule is only dashes, three or more', () {
    for (final yes in ['---', '-----', ' --- ']) {
      expect(isBriefingRule(yes), isTrue, reason: yes);
    }
    for (final no in ['--', '- item', '--- x', '']) {
      expect(isBriefingRule(no), isFalse, reason: no);
    }
  });

  test('a note is a whole line in one pair of single asterisks', () {
    expect(briefingNote('*a `*` b*'), 'a `*` b');
    for (final no in [
      '* * * * *',
      '*a* and *b*',
      '**Heading**',
      '*a* then',
      '* bullet',
      '*',
      '**',
    ]) {
      expect(briefingNote(no), isNull, reason: no);
    }
  });

  group('briefingPlainText', () {
    test('a full briefing', () {
      expect(
        briefingPlainText('''
🔴 ShiftFeed Daily Briefing — Thursday, December 3 2026

**Top Stories**
- **OpenShift 5.0** is out, with **new** defaults
• A second bullet with agent_secret_token

**Security Watch**
⚠️ **CVE-2026-19706 (CVSS 8.3)**: Critical vulnerability
- Kiali leak via `/api/tracing/check` endpoint

**Releases**
🚀 **Argo CD** v3.2

**Community Buzz**
Cron `0 * * * *` still confuses people. Unclosed **mark.

---

**Key Takeaway for Ops:** Patch today.

*Note: Limited data.*'''),
        '''
🔴 ShiftFeed Daily Briefing — Thursday, December 3 2026

Top Stories
- OpenShift 5.0 is out, with new defaults
• A second bullet with agent_secret_token

Security Watch
⚠️ CVE-2026-19706 (CVSS 8.3): Critical vulnerability
- Kiali leak via /api/tracing/check endpoint

Releases
🚀 Argo CD v3.2

Community Buzz
Cron 0 * * * * still confuses people. Unclosed **mark.

Key Takeaway for Ops: Patch today.

Note: Limited data.''',
      );
    });

    test('a rule never leaves a double blank line', () {
      expect(briefingPlainText('a\n---\nb'), 'a\nb');
      expect(briefingPlainText('a\n\n---\nb'), 'a\n\nb');
      expect(briefingPlainText('a\n---\n\nb'), 'a\n\nb');
      expect(briefingPlainText('a\n\n---\n\n---\n\nb'), 'a\n\nb');
      expect(briefingPlainText('---\n\na'), 'a');
      expect(briefingPlainText('a\n\n---'), 'a');
    });

    test('blank lines elsewhere are unchanged', () {
      expect(briefingPlainText('a\n\n\nb\n'), 'a\n\n\nb\n');
    });
  });
}
