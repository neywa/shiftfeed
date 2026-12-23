// Small text in an accent colour. Badges, #tags and chips drew their label
// in the raw accent, as low as 1.60:1 on its own 15% tint; small text needs
// 4.5:1. accentTextOf darkens or lightens the accent for the label only:
// borders, tints, stripes and dots keep the raw one.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/models/ocp_lifecycle.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/widgets/article_card.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';

import 'cve_test_support.dart';

const _green = Color(0xFF00AA44);
const _orange = Color(0xFFFF6600);

final _badgeAccents = <String, Color>{
  for (final s in CveSeverity.values) 'severity ${s.name}': s.color,
  for (final p in OcpSupportPhase.values) 'phase ${p.name}': p.color,
  'release green': _green,
};

final _accents = <String, Color>{
  ..._badgeAccents,
  'kRed': kRed,
  'HackerNoon green': const Color(0xFF00CC00),
  // The article page's source chip: a hue from the source name's hash.
  for (var hue = 0; hue < 360; hue += 5)
    'source hue $hue': HSLColor.fromAHSL(1, hue.toDouble(), 0.6, 0.4).toColor(),
};

/// Expected label colours; null means the accent comes back unchanged.
final _expected = <Brightness, Map<Color, int?>>{
  Brightness.light: {
    CveSeverity.critical.color: 0xFFBF0000,
    CveSeverity.high.color: 0xFFA64200,
    CveSeverity.medium.color: 0xFF8C5E00,
    CveSeverity.low.color: 0xFF666666,
    _green: 0xFF006F2C,
    OcpSupportPhase.eus.color: 0xFF2C62B9,
  },
  Brightness.dark: {
    CveSeverity.critical.color: 0xFFFF4D4D,
    CveSeverity.high.color: null,
    CveSeverity.medium.color: null,
    CveSeverity.low.color: 0xFF949494,
    _green: null,
    OcpSupportPhase.eus.color: 0xFF4F8FF7,
  },
};

String _hex(Color c) =>
    '#${c.toARGB32().toRadixString(16).substring(2).toUpperCase()}';

Color _tint(BuildContext context, Color accent) =>
    Color.alphaBlend(accent.withValues(alpha: 0.15), surfaceOf(context));

/// The lowest contrast of [text] on the three backgrounds a label in
/// [accent] sits on.
double _worst(BuildContext context, Color text, Color accent) => [
  _tint(context, accent),
  surfaceOf(context),
  surface2Of(context),
].map((bg) => contrast(text, bg)).reduce((a, b) => a < b ? a : b);

/// The label [text] inside [within] is readable on its background and is
/// what accentTextOf gives for [accent].
void _expectLabel(
  WidgetTester tester,
  Finder within,
  String text,
  Color accent, {
  required bool tinted,
}) {
  final finder = find.descendant(of: within, matching: find.text(text));
  final context = tester.element(finder);
  final color = tester.widget<Text>(finder).style!.color!;
  final bg = tinted ? _tint(context, accent) : surfaceOf(context);
  expect(
    contrast(color, bg),
    greaterThanOrEqualTo(4.5),
    reason: '"$text" is ${_hex(color)} on ${_hex(bg)}',
  );
  expect(color, accentTextOf(context, accent), reason: text);
  if (!tinted) return;
  // The box around the label still draws the raw accent.
  final box = tester.widget<Container>(
    find.ancestor(of: finder, matching: find.byType(Container)).first,
  );
  final deco = box.decoration! as BoxDecoration;
  expect(deco.color, accent.withValues(alpha: 0.15), reason: '$text tint');
  expect((deco.border! as Border).top.color, accent, reason: '$text border');
}

void main() {
  setUpAll(loadAppFonts);

  for (final theme in [appTheme(), lightTheme()]) {
    final name = theme.brightness.name;

    testWidgets('accentTextOf is at least 4.5:1 ($name)', (tester) async {
      await tester.pumpWidget(host(const Scaffold(), theme: theme));
      final context = tester.element(find.byType(Scaffold));

      for (final MapEntry(key: label, value: accent) in _accents.entries) {
        final text = accentTextOf(context, accent);
        final before = _worst(context, accent, accent);
        final after = _worst(context, text, accent);
        if (_badgeAccents.containsKey(label)) {
          // ignore: avoid_print
          print(
            '${name.padRight(5)} ${label.padRight(20)} '
            '${_hex(accent)} ${before.toStringAsFixed(2)} -> '
            '${_hex(text)} ${after.toStringAsFixed(2)}',
          );
        }
        expect(after, greaterThanOrEqualTo(4.5), reason: label);
        if (before >= 4.5) expect(text, accent, reason: '$label passes');
      }

      // The CVSS badge's colour.
      final primary = textPrimaryOf(context);
      expect(accentTextOf(context, primary), primary);

      for (final MapEntry(key: accent, value: argb)
          in _expected[theme.brightness]!.entries) {
        expect(
          _hex(accentTextOf(context, accent)),
          _hex(argb == null ? accent : Color(argb)),
          reason: _hex(accent),
        );
      }
    });

    testWidgets('rendered severity and phase badge labels ($name)', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          Scaffold(
            body: Column(
              children: [
                for (final s in CveSeverity.values)
                  CveSeverityBadge(s, key: ValueKey(s)),
                for (final p in OcpSupportPhase.values)
                  CveBadge(key: ValueKey(p), label: p.label, color: p.color),
              ],
            ),
          ),
          theme: theme,
        ),
      );
      for (final s in CveSeverity.values) {
        _expectLabel(
          tester,
          find.byKey(ValueKey(s)),
          s.label,
          s.color,
          tinted: true,
        );
      }
      for (final p in OcpSupportPhase.values) {
        _expectLabel(
          tester,
          find.byKey(ValueKey(p)),
          p.label,
          p.color,
          tinted: true,
        );
      }
    });

    testWidgets('rendered article card badge and tags ($name)', (tester) async {
      setSurface(tester, 384);
      await tester.pumpWidget(
        host(
          Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: ArticleCard(
                article: Article(
                  id: 'a',
                  title: 'A moderate advisory',
                  url: 'https://example.com/a',
                  source: 'Istio Blog',
                  tags: const ['security', 'moderate'],
                  createdAt: DateTime.utc(2026, 12),
                ),
                onTap: () {},
              ),
            ),
          ),
          theme: theme,
        ),
      );
      final card = find.byType(ArticleCard);
      final amber = CveSeverity.medium.color;
      _expectLabel(tester, card, 'MODERATE', amber, tinted: true);
      _expectLabel(tester, card, '#security', _orange, tinted: false);
      _expectLabel(tester, card, '#moderate', amber, tinted: false);
    });
  }
}
