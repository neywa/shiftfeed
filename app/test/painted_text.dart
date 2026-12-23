// The walk over painted text, shared by the tests that check its size or
// colour. Not a test file itself (no `_test.dart` suffix).
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/theme/app_theme.dart';

/// One painted paragraph: its plain text and each non-empty span's text
/// with its resolved style.
class PaintedText {
  final String text;
  final List<(String, TextStyle)> spans;
  PaintedText(this.text, this.spans);
}

/// Every visible paragraph under [root]: RenderParagraph, and
/// RenderEditable for SelectableText.
///
/// Skipped, by widget ancestry and nothing else:
/// - invisible reserve copies and the hidden children of an IndexedStack,
///   both under `Visibility(visible: false)`;
/// - icon glyphs: an [Icon] paints its glyph as a RichText, so the walk
///   stops at any `Icon` widget and never reaches it. Font size and family
///   play no part, so a stray 16dp Text anywhere still fails the scale.
List<PaintedText> paintedTexts(WidgetTester tester, Finder root) {
  final seen = <RenderObject>{};
  final out = <PaintedText>[];
  void visit(Element e) {
    final w = e.widget;
    if (w is Visibility && !w.visible) return;
    if (w is Icon) return;
    final ro = e.renderObject;
    if (ro != null && seen.add(ro)) {
      InlineSpan? span;
      if (ro is RenderParagraph) span = ro.text;
      if (ro is RenderEditable) span = ro.text;
      if (span != null) {
        final spans = <(String, TextStyle)>[];
        void walk(InlineSpan s, TextStyle inherited) {
          final st = s.style == null ? inherited : inherited.merge(s.style);
          if (s is TextSpan) {
            if (s.text != null && s.text!.isNotEmpty) spans.add((s.text!, st));
            for (final c in s.children ?? const <InlineSpan>[]) {
              walk(c, st);
            }
          }
        }

        walk(span, const TextStyle());
        out.add(PaintedText(span.toPlainText(), spans));
      }
    }
    e.visitChildren(visit);
  }

  visit(tester.element(root));
  return out;
}

/// No text painted under [root] is in the muted grey of its theme. Icons
/// are not text, so the walk skips them: `muted_text_test.dart` covers those.
void expectNoMutedText(WidgetTester tester, Finder root, {String where = ''}) {
  final muted = textMutedOf(tester.element(root));
  for (final t in paintedTexts(tester, root)) {
    for (final (text, st) in t.spans) {
      expect(st.color, isNot(muted), reason: '$where: "$text" is muted');
    }
  }
}
