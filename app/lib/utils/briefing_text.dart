/// Parses the daily briefing (`digests.summary`), which is light Markdown
/// written by an LLM. Pure functions: the briefing screen turns the parts
/// into styled text, and sharing uses [briefingPlainText].
///
/// Marks understood: `**bold**` and `` `code` `` inside a line, a line that
/// is only `---`, and a whole line in `*single asterisks*`. Everything else,
/// an unclosed mark included, is plain text and is never dropped.
library;

enum BriefingSpanKind { plain, bold, code }

/// One part of a line, without its marks.
class BriefingSpan {
  final String text;
  final BriefingSpanKind kind;

  const BriefingSpan(this.text, this.kind);

  @override
  bool operator ==(Object other) =>
      other is BriefingSpan && other.text == text && other.kind == kind;

  @override
  int get hashCode => Object.hash(text, kind);

  @override
  String toString() => '${kind.name}("$text")';
}

final _codePattern = RegExp(r'`([^`]+)`');
final _rulePattern = RegExp(r'^-{3,}$');

/// Splits one line into plain, bold and code parts.
///
/// Code wins over bold: `**` between backticks is part of the code. Code
/// inside bold gives three parts: bold, code, bold.
List<BriefingSpan> parseBriefingSpans(String line) {
  // Code first, so the `**` marks are only looked for outside it.
  final pieces = <BriefingSpan>[];
  var end = 0;
  for (final m in _codePattern.allMatches(line)) {
    pieces.add(
      BriefingSpan(line.substring(end, m.start), BriefingSpanKind.plain),
    );
    pieces.add(BriefingSpan(m.group(1)!, BriefingSpanKind.code));
    end = m.end;
  }
  pieces.add(BriefingSpan(line.substring(end), BriefingSpanKind.plain));

  final out = <BriefingSpan>[];
  void add(String text, BriefingSpanKind kind) {
    if (text.isEmpty) return;
    if (kind != BriefingSpanKind.code &&
        out.isNotEmpty &&
        out.last.kind == kind) {
      out.last = BriefingSpan(out.last.text + text, kind);
    } else {
      out.add(BriefingSpan(text, kind));
    }
  }

  // The parts since an opening `**`, or null outside bold. They become bold
  // only once the closing `**` is found.
  List<BriefingSpan>? open;
  void flushAsWritten() {
    final parts = open;
    if (parts == null) return;
    add('**', BriefingSpanKind.plain);
    for (final p in parts) {
      add(p.text, p.kind);
    }
    open = null;
  }

  for (final piece in pieces) {
    if (piece.kind == BriefingSpanKind.code) {
      open == null ? add(piece.text, piece.kind) : open!.add(piece);
      continue;
    }
    final texts = piece.text.split('**');
    for (var i = 0; i < texts.length; i++) {
      if (i > 0) {
        final parts = open;
        if (parts == null) {
          open = [];
        } else if (parts.isEmpty) {
          // `****` holds nothing: keep it as written.
          flushAsWritten();
          add('**', BriefingSpanKind.plain);
        } else {
          for (final p in parts) {
            add(
              p.text,
              p.kind == BriefingSpanKind.code ? p.kind : BriefingSpanKind.bold,
            );
          }
          open = null;
        }
      }
      if (texts[i].isEmpty) continue;
      open == null
          ? add(texts[i], BriefingSpanKind.plain)
          : open!.add(BriefingSpan(texts[i], BriefingSpanKind.plain));
    }
  }
  flushAsWritten();
  return out;
}

/// Whether [line] is a horizontal rule: only `---`, three dashes or more.
bool isBriefingRule(String line) => _rulePattern.hasMatch(line.trim());

/// The text of a section heading, or null. A heading is a line that is one
/// single bold part, so "**A** and **B**" is not one.
String? briefingHeading(String line) {
  final spans = parseBriefingSpans(line.trim());
  return spans.length == 1 && spans.single.kind == BriefingSpanKind.bold
      ? spans.single.text
      : null;
}

/// The inside of a line written as a whole in single asterisks (the closing
/// note), or null. A cron expression ("* * * * *") and "*a* and *b*" are
/// not notes: no other single asterisk may be left outside code, and there
/// is no space just inside the marks.
String? briefingNote(String line) {
  final t = line.trim();
  if (t.length < 3 || !t.startsWith('*') || !t.endsWith('*')) return null;
  if (t.startsWith('**')) return null;
  final inner = t.substring(1, t.length - 1);
  if (inner.trim() != inner) return null;
  final hasStray = parseBriefingSpans(
    inner,
  ).any((s) => s.kind != BriefingSpanKind.code && s.text.contains('*'));
  return hasStray ? null : inner;
}

/// The whole briefing as plain text, for sharing: the marks are removed and
/// `---` lines are dropped, together with one blank line where dropping one
/// would leave two in a row. Words, emoji, bullets and line order stay.
String briefingPlainText(String summary) {
  final out = <String>[];
  var afterRule = false;
  for (final line in summary.split('\n')) {
    if (isBriefingRule(line)) {
      afterRule = true;
      continue;
    }
    final blank = line.trim().isEmpty;
    if (afterRule && blank && (out.isEmpty || out.last.trim().isEmpty)) {
      afterRule = false;
      continue;
    }
    afterRule = false;
    out.add(
      parseBriefingSpans(briefingNote(line) ?? line).map((s) => s.text).join(),
    );
  }
  // A rule that ended the briefing leaves the blank line above it behind.
  if (afterRule && out.isNotEmpty && out.last.trim().isEmpty) out.removeLast();
  return out.join('\n');
}
