import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/digest.dart';
import '../services/export_service.dart';
import '../theme/app_theme.dart';
import '../utils/briefing_text.dart';
import '../utils/open_article.dart';
import 'cve_record_row.dart' show CveFixedColumn;

const Color _kSecurityOrange = Color(0xFFFF6600);
const Color _kReleaseGreen = Color(0xFF00AA44);

/// The widest a briefing's text gets, so its lines stay readable.
const double kBriefingMaxTextWidth = 680;

/// How an entry opens a READ MORE link. [openArticleUrl] in production; a
/// test seam.
typedef BriefingLinkOpener =
    void Function(
      BuildContext context, {
      required String url,
      String? title,
      bool desktop,
    });

/// One daily briefing in full: its date, its text, the READ MORE links and
/// a share button.
///
/// **[wide] (see `useWideTable`):** the date in a left column, then the
/// text, then the share button. The date column's width comes from layout
/// ([CveFixedColumn]), so every entry's text starts at the same x.
/// **Narrow:** date, weekday and share on one line, the text under it.
///
/// Because the column reserves are real Text, `find.text` finds them too:
/// tests look the parts up by their `briefing-*` keys.
class BriefingEntry extends StatelessWidget {
  final Digest digest;
  final bool wide;
  final BriefingLinkOpener? onOpenArticle;

  const BriefingEntry({
    super.key,
    required this.digest,
    this.wide = false,
    this.onOpenArticle,
  });

  static const double _textSize = 15;
  static const double _lineHeight = 1.6;

  /// Between two lines of the text, and the height of a blank one.
  static const double _lineGap = 4;
  static const double _blankGap = 12;

  static final DateFormat _dayFormat = DateFormat('d MMM');
  static final DateFormat _weekdayFormat = DateFormat('EEEE');
  static final DateFormat _fullFormat = DateFormat('EEEE, d MMMM yyyy');

  @override
  Widget build(BuildContext context) {
    final body = _buildBody(context);
    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildDateColumn(context),
          const SizedBox(width: 24),
          Flexible(child: _capped(body)),
          const SizedBox(width: 12),
          _buildShare(context),
        ],
      );
    }
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: _capped(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: _buildDateLine(context)),
                const SizedBox(width: 8),
                _buildShare(context),
              ],
            ),
            const SizedBox(height: 4),
            body,
          ],
        ),
      ),
    );
  }

  /// As wide as there is room for, up to [kBriefingMaxTextWidth].
  Widget _capped(Widget child) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: kBriefingMaxTextWidth),
    child: SizedBox(width: double.infinity, child: child),
  );

  Widget _day(BuildContext context, String text, {Key? key}) => Text(
    text,
    key: key,
    maxLines: 1,
    softWrap: false,
    style: TextStyle(
      fontSize: 20,
      fontWeight: FontWeight.w600,
      color: textPrimaryOf(context),
    ),
  );

  Widget _weekday(BuildContext context, String text, {Key? key}) => Text(
    text,
    key: key,
    maxLines: 1,
    softWrap: false,
    style: TextStyle(fontSize: 13, color: textSecondaryOf(context)),
  );

  Widget _visibleDay(BuildContext context) => _day(
    context,
    _dayFormat.format(digest.digestDate),
    key: const ValueKey('briefing-day'),
  );

  Widget _visibleWeekday(BuildContext context) => _weekday(
    context,
    _weekdayFormat.format(digest.digestDate),
    key: const ValueKey('briefing-weekday'),
  );

  /// The date is one header for a screen reader, with the year.
  Widget _dateHeader(Widget child) => Semantics(
    header: true,
    container: true,
    label: _fullFormat.format(digest.digestDate),
    child: ExcludeSemantics(child: child),
  );

  Widget _buildDateLine(BuildContext context) => _dateHeader(
    Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        _visibleDay(context),
        const SizedBox(width: 8),
        Flexible(child: _visibleWeekday(context)),
      ],
    ),
  );

  /// Reserves day 30 of all twelve months (Plex digits are tabular, month
  /// names are not) and all seven weekdays.
  Widget _buildDateColumn(BuildContext context) => _dateHeader(
    CveFixedColumn(
      key: const ValueKey('briefing-date-column'),
      alignment: AlignmentDirectional.topStart,
      reserve: [
        for (var m = 1; m <= 12; m++)
          _day(context, '30 ${DateFormat('MMM').format(DateTime(2026, m))}'),
        for (var d = 1; d <= 7; d++)
          _weekday(context, _weekdayFormat.format(DateTime(2026, 1, d))),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _visibleDay(context),
          const SizedBox(height: 2),
          _visibleWeekday(context),
        ],
      ),
    ),
  );

  /// The tooltip's own semantics are off, so a screen reader hears "Share
  /// briefing" once, and which one.
  Widget _buildShare(BuildContext context) => Tooltip(
    message: 'Share briefing',
    excludeFromSemantics: true,
    child: IconButton(
      key: const ValueKey('briefing-share'),
      icon: Icon(
        Icons.ios_share,
        size: 20,
        color: textSecondaryOf(context),
        semanticLabel:
            'Share briefing, ${_fullFormat.format(digest.digestDate)}',
      ),
      onPressed: () => ExportService.instance.shareDigest(
        briefingPlainText(digest.summary),
      ),
    ),
  );

  Widget _buildBody(BuildContext context) => Column(
    key: const ValueKey('briefing-body'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final line in _shownLines(digest.summary))
        if (line.isEmpty)
          const SizedBox(height: _blankGap + _lineGap)
        else
          Padding(
            padding: const EdgeInsets.only(bottom: _lineGap),
            child: _renderLine(context, line),
          ),
      ..._buildLinks(context),
    ],
  );

  /// The lines to show. Left out: a first line that starts with 🔴 (the
  /// entry has its own date) and every `---` line. Blank lines are empty
  /// strings, never two in a row and none at either end, so what was left
  /// out leaves no hole. No other text is ever dropped.
  static List<String> _shownLines(String summary) {
    final out = <String>[];
    var first = true;
    for (final raw in summary.split('\n')) {
      final line = raw.trimRight();
      if (line.isEmpty) {
        if (out.isNotEmpty && out.last.isNotEmpty) out.add('');
        continue;
      }
      final isTitle = first && line.trimLeft().startsWith('🔴');
      first = false;
      if (isTitle || isBriefingRule(line)) continue;
      out.add(line);
    }
    if (out.isNotEmpty && out.last.isEmpty) out.removeLast();
    return out;
  }

  /// One line's [text] without its marks, as a single [Text], so a screen
  /// reader reads it as one. Bold parts are w700 in [boldColor], or in
  /// [style]'s own colour without one; code keeps [style]'s size and colour.
  Widget _formatted(String text, TextStyle style, {Color? boldColor}) {
    return Text.rich(
      TextSpan(
        children: [
          for (final span in parseBriefingSpans(text))
            TextSpan(
              text: span.text,
              style: switch (span.kind) {
                BriefingSpanKind.plain => null,
                BriefingSpanKind.bold => TextStyle(
                  fontWeight: FontWeight.w700,
                  color: boldColor,
                ),
                BriefingSpanKind.code => const TextStyle(
                  fontFamily: kFontMono,
                ),
              },
            ),
        ],
      ),
      style: style,
    );
  }

  Widget _renderLine(BuildContext context, String line) {
    final textPrimary = textPrimaryOf(context);
    final textSecondary = textSecondaryOf(context);
    TextStyle textStyle(Color color) =>
        TextStyle(fontSize: _textSize, color: color, height: _lineHeight);

    final heading = briefingHeading(line);
    if (heading != null) {
      return Text(
        heading,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: accentTextOf(context, kRed),
          letterSpacing: 1,
        ),
      );
    }

    final note = briefingNote(line);
    if (note != null) {
      return _formatted(
        note,
        TextStyle(
          fontSize: 13,
          fontStyle: FontStyle.italic,
          color: textSecondary,
          height: _lineHeight,
        ),
        boldColor: textPrimary,
      );
    }

    final bulletMatch = RegExp(r'^\s*([•\-])\s+(.*)$').firstMatch(line);
    if (bulletMatch != null) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // As high as the text's first line, so the dot centres on it.
          SizedBox(
            height:
                MediaQuery.textScalerOf(context).scale(_textSize) * _lineHeight,
            child: Center(
              child: Container(
                width: 4,
                height: 4,
                decoration: const BoxDecoration(
                  color: kRed,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _formatted(
              bulletMatch.group(2) ?? '',
              textStyle(textSecondary),
              boldColor: textPrimary,
            ),
          ),
        ],
      );
    }

    if (line.startsWith('⚠️')) {
      return _formatted(line, textStyle(accentTextOf(context, _kSecurityOrange)));
    }
    if (line.startsWith('🚀')) {
      return _formatted(line, textStyle(accentTextOf(context, _kReleaseGreen)));
    }
    return _formatted(line, textStyle(textSecondary), boldColor: textPrimary);
  }

  List<Widget> _buildLinks(BuildContext context) {
    final links = [
      for (final a in digest.topArticles)
        if ((a['url'] ?? '').isNotEmpty) a,
    ];
    if (links.isEmpty) return const [];
    return [
      const SizedBox(height: 12),
      Divider(
        key: const ValueKey('briefing-links-divider'),
        color: borderOf(context),
        height: 1,
        thickness: 1,
      ),
      const SizedBox(height: 16),
      Text(
        'READ MORE',
        style: AppTextStyles.sectionLabel.copyWith(
          color: textSecondaryOf(context),
        ),
      ),
      const SizedBox(height: 4),
      for (final link in links) _buildLink(context, link),
    ];
  }

  Widget _buildLink(BuildContext context, Map<String, String> link) {
    final url = link['url']!;
    final title = link['title'];
    return Semantics(
      link: true,
      child: InkWell(
        key: const ValueKey('briefing-link'),
        onTap: () => (onOpenArticle ?? openArticleUrl)(
          context,
          url: url,
          title: title,
          desktop: wide,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title == null || title.isEmpty ? url : title,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: textPrimaryOf(context)),
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.open_in_new,
                size: 14,
                color: textSecondaryOf(context),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
