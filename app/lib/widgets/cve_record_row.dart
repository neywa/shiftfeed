import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/cve_fix_status.dart';
import '../models/cve_record.dart';
import '../models/cve_severity.dart';
import '../repositories/cve_repository.dart' show CveSort;
import '../theme/app_theme.dart';

/// `3 Dec 2026`. Formats the UTC calendar day, never a local conversion:
/// `cve_records` dates are calendar dates (see `_parseCalendarDate` in
/// cve_record.dart), and `public_date` is a timestamptz whose day is the
/// one Red Hat published on.
String formatCveDate(DateTime d) =>
    DateFormat('d MMM yyyy').format(d.isUtc ? d : d.toUtc());

/// The tinted severity badge: the bucket's colour as a 15% fill, a hairline
/// border and the label. Shared by [CveRecordRow] and the detail view.
class CveSeverityBadge extends StatelessWidget {
  final CveSeverity severity;

  /// Fill the incoming width and centre the label, for a fixed-width
  /// column (the list row). False keeps the badge at its label's width.
  final bool fill;

  const CveSeverityBadge(this.severity, {super.key, this.fill = false});

  @override
  Widget build(BuildContext context) => CveBadge(
    label: severity.label,
    color: severity.color,
    alignment: fill ? Alignment.center : null,
  );
}

/// A small tinted label. [color] drives the border, the fill and the text.
class CveBadge extends StatelessWidget {
  final String label;
  final Color color;

  /// Null (the default) sizes the badge to its label. Set it to fill a
  /// fixed-width column and place the label inside it.
  final AlignmentGeometry? alignment;

  const CveBadge({
    super.key,
    required this.label,
    required this.color,
    this.alignment,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        border: Border.all(color: color, width: 0.5),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9,
          color: color,
          fontWeight: FontWeight.w700,
          letterSpacing: 1,
        ),
      ),
    );
  }
}

/// A status dot in [color]. Used by [CveFixDot], [CveFixLight] and the
/// stream status chips.
class CveDot extends StatelessWidget {
  final Color color;
  final double size;

  /// Optional ring, for a dot sitting on a solid fill (a selected pill).
  final Color? ring;

  const CveDot(this.color, {super.key, this.size = 8, this.ring});

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: ring == null ? null : Border.all(color: ring!, width: 1),
    ),
  );
}

/// The fix light: a dot in [CveFixStatus.colorOf] plus the status label.
///
/// **The label never takes the light's colour.** The colours are tuned for
/// 3:1 as a non-text mark, not 4.5:1 as text, and the meaning must not rest
/// on colour alone. The label uses [textSecondaryOf].
class CveFixLight extends StatelessWidget {
  final CveFixStatus status;
  const CveFixLight(this.status, {super.key});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CveDot(status.colorOf(context)),
        const SizedBox(width: 6),
        Text(
          status.label,
          style: AppTextStyles.caption.copyWith(
            color: textSecondaryOf(context),
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

/// The row's fix light: the dot alone, without [CveFixLight]'s label.
///
/// Meaning still never rests on colour alone: the [Tooltip] spells the
/// status out on hover or long press, and the [Semantics] label
/// ("Fix status: Partially fixed") is what a screen reader reads. The inner
/// mark is excluded from semantics so the label is read once, and the
/// Tooltip's own semantics are off for the same reason.
///
/// An unknown status ([status] null) is a hollow [textMutedOf] ring, the
/// same mark as the desktop sidebar's LATEST CVES block, never a guessed
/// colour.
class CveFixDot extends StatelessWidget {
  final CveFixStatus? status;
  const CveFixDot(this.status, {super.key});

  static const double size = 8;

  @override
  Widget build(BuildContext context) {
    final s = status;
    final Widget mark = s == null
        ? Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: textMutedOf(context), width: 1),
            ),
          )
        : CveDot(s.colorOf(context), size: size);
    return Semantics(
      container: true,
      label: 'Fix status: ${s?.label ?? 'unknown'}',
      child: Tooltip(
        message: s?.label ?? 'Fix status unknown',
        excludeFromSemantics: true,
        child: ExcludeSemantics(child: mark),
      ),
    );
  }
}

/// The row's date, which follows the active sort: the fix date under
/// [CveSort.fixDate] ("Fixed 3 Dec 2026" / "No fix yet"), otherwise the bare
/// publication date ("3 Dec 2026"), or null when there is none.
@visibleForTesting
String? rowMeta(CveRecord r, CveSort sort) {
  if (sort == CveSort.fixDate) {
    final d = r.lastFixDate;
    return d == null ? 'No fix yet' : 'Fixed ${formatCveDate(d)}';
  }
  final p = r.publicDate;
  return p == null ? null : formatCveDate(p);
}

/// Wraps [child] so it takes its full size in layout but paints nothing,
/// takes no taps and has no semantics. The row's fixed-width columns stack
/// these behind the visible content (CLAUDE.md, the `_rowLabel` technique).
Widget _reserve(Widget child) => Visibility(
  visible: false,
  maintainSize: true,
  maintainAnimation: true,
  maintainState: true,
  child: child,
);

/// A column as wide as the widest of [reserve], from layout alone: the
/// reserve copies are stacked invisibly behind [child]. With [fill], [child]
/// is stretched over the whole column (a badge with its label centred);
/// otherwise it is placed by [alignment]. A null [child] still reserves the
/// width, so an empty cell never shifts the columns after it.
class _FixedColumn extends StatelessWidget {
  final List<Widget> reserve;
  final Widget? child;
  final AlignmentGeometry alignment;
  final bool fill;

  const _FixedColumn({
    super.key,
    required this.reserve,
    required this.child,
    this.alignment = Alignment.center,
    this.fill = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = child;
    return Stack(
      alignment: alignment,
      children: [
        for (final r in reserve) _reserve(r),
        if (c != null) fill ? Positioned.fill(child: c) : c,
      ],
    );
  }
}

/// One `cve_records` row in the CVE list.
///
/// **[wide] (the CVE screen at >= 900dp): one line, a table.** Columns, in
/// order: id | severity | CVSS | title | date | [CveFixDot]. The id,
/// severity, CVSS and date columns have fixed widths, so they line up row
/// to row; the title takes the rest, one line, ellipsised, with the full
/// title in a Tooltip.
///
/// **Narrow (the default): two lines.** At 384dp there is no room for the
/// title beside the columns. Line 1 is the id, severity and CVSS (a Wrap,
/// so badges move to a second run on a narrow row), then the date and the
/// fix dot on the right; line 2 is the title, at most two lines.
///
/// Fixed widths come from layout, never from a measurement in build: each
/// column stacks invisible copies of its widest content behind the visible
/// one ([_FixedColumn]). The severity and CVSS badges use them on both
/// layouts, so every severity badge is the widest bucket label's width and
/// every CVSS badge is `CVSS 10.0`'s. Because the copies are real Text,
/// `find.text` also finds them: tests look up the row's parts by their
/// `cve-row-*` keys.
///
/// The date uses the title's family, size and weight in [textSecondaryOf],
/// and never ellipsises. Families, components and the RHCOS flag are not
/// on the row; the detail view has them, and the Hide RHCOS-only filter
/// still works off [CveRecord.nodeOsOnly].
class CveRecordRow extends StatelessWidget {
  final CveRecord record;
  final CveSort sort;
  final VoidCallback onTap;

  /// One line with table columns (desktop). See the class comment.
  final bool wide;

  const CveRecordRow({
    super.key,
    required this.record,
    required this.onTap,
    this.sort = CveSort.published,
    this.wide = false,
  });

  static const double _radius = 6;

  /// Gap between the desktop columns.
  static const double _columnGap = 12;

  /// The widest real id form: a 7-digit sequence (CVE-2017-1000117 and
  /// other older ids are in the catalogue). IBM Plex Mono, so any
  /// digits do.
  static const String _widestId = 'CVE-0000-0000000';

  static const String _widestCvss = 'CVSS 10.0';

  /// The widest dates [rowMeta] can produce under [sort]: day 30 in every
  /// month (Plex digits are tabular, but month names are not, and the
  /// widest one is May, not the Sep you might guess), plus `No fix yet`
  /// under the fix-date sort.
  static List<String> _widestDates(CveSort sort) {
    final dates = [
      for (var m = 1; m <= 12; m++)
        formatCveDate(DateTime.utc(2026, m, 1)).replaceFirst('1 ', '30 '),
    ];
    if (sort != CveSort.fixDate) return dates;
    return [for (final d in dates) 'Fixed $d', 'No fix yet'];
  }

  @override
  Widget build(BuildContext context) {
    final textPrimary = textPrimaryOf(context);
    // The date is textSecondary, not textMuted. Measured on the S22 Ultra
    // review: muted is 2.33:1 on the dark surface and 2.61:1 on the light
    // one. Secondary is 4.91:1 and 6.84:1.
    final textMeta = textSecondaryOf(context);
    final severity = record.severity;
    final cvss = record.cvssScore;
    // Severity colour is spent on the edge stripe and the badge only, as
    // on the old article row.
    final accent = severity?.color ?? borderOf(context);
    final idStyle = AppTextStyles.technicalLabel.copyWith(color: textPrimary);
    final titleStyle = TextStyle(
      fontFamily: kFontSans,
      fontSize: 14,
      fontWeight: FontWeight.w600,
      color: textPrimary,
      height: 1.35,
    );
    // The title's face at the title's size, kept secondary so the title
    // stays the primary text.
    final dateStyle = TextStyle(
      fontFamily: titleStyle.fontFamily,
      fontSize: titleStyle.fontSize,
      fontWeight: titleStyle.fontWeight,
      color: textMeta,
    );
    final meta = rowMeta(record, sort);

    final severityColumn = _FixedColumn(
      key: const ValueKey('cve-row-col-severity'),
      fill: true,
      reserve: [
        for (final s in CveSeverity.values)
          CveBadge(label: s.label, color: s.color),
      ],
      child: severity == null ? null : CveSeverityBadge(severity, fill: true),
    );
    final cvssColumn = _FixedColumn(
      key: const ValueKey('cve-row-col-cvss'),
      fill: true,
      reserve: [CveBadge(label: _widestCvss, color: textPrimary)],
      child: cvss == null
          ? null
          : CveBadge(
              label: 'CVSS ${cvss.toStringAsFixed(1)}',
              color: textPrimary,
              alignment: Alignment.center,
            ),
    );
    Widget dateText(String text) => Text(
      text,
      key: const ValueKey('cve-row-date'),
      maxLines: 1,
      softWrap: false,
      style: dateStyle,
    );

    return Card(
      // Material's Card defaults to a 4dp margin on every side. The list's
      // 8dp separators are the only intended gap (CLAUDE.md, "Spacing is
      // optical").
      margin: EdgeInsets.zero,
      elevation: 0,
      color: surfaceOf(context),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(_radius),
        side: BorderSide(color: borderOf(context), width: 0.5),
      ),
      child: InkWell(
        onTap: onTap,
        // The severity stripe is a left border rather than a sibling in an
        // IntrinsicHeight row: intrinsic sizing over the Wrap below is
        // costly per row and mis-sized at large text scales.
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: accent, width: 3)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(17, 14, 14, 14),
            child: wide
                ? _buildWide(
                    idStyle: idStyle,
                    titleStyle: titleStyle,
                    severityColumn: severityColumn,
                    cvssColumn: cvssColumn,
                    dateColumn: _FixedColumn(
                      key: const ValueKey('cve-row-col-date'),
                      alignment: AlignmentDirectional.centerEnd,
                      reserve: [
                        for (final d in _widestDates(sort))
                          Text(
                            d,
                            maxLines: 1,
                            softWrap: false,
                            style: dateStyle,
                          ),
                      ],
                      child: meta == null ? null : dateText(meta),
                    ),
                  )
                : _buildNarrow(
                    idStyle: idStyle,
                    titleStyle: titleStyle,
                    dateStyle: dateStyle,
                    severityColumn: severity == null ? null : severityColumn,
                    cvssColumn: cvss == null ? null : cvssColumn,
                    date: meta == null ? null : dateText(meta),
                    textMeta: textMeta,
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildWide({
    required TextStyle idStyle,
    required TextStyle titleStyle,
    required Widget severityColumn,
    required Widget cvssColumn,
    required Widget dateColumn,
  }) {
    return Row(
      children: [
        _FixedColumn(
          key: const ValueKey('cve-row-col-id'),
          alignment: AlignmentDirectional.centerStart,
          reserve: [Text(_widestId, softWrap: false, style: idStyle)],
          child: Text(
            record.cveId,
            key: const ValueKey('cve-row-id'),
            softWrap: false,
            style: idStyle,
          ),
        ),
        const SizedBox(width: _columnGap),
        severityColumn,
        const SizedBox(width: _columnGap),
        cvssColumn,
        const SizedBox(width: _columnGap),
        Expanded(
          // The full title on hover or long press. Its semantics are off:
          // the Text below is already read.
          child: Tooltip(
            message: record.title,
            excludeFromSemantics: true,
            child: Text(
              record.title,
              key: const ValueKey('cve-row-title'),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: titleStyle,
            ),
          ),
        ),
        const SizedBox(width: _columnGap),
        dateColumn,
        const SizedBox(width: 8),
        CveFixDot(record.fixStatus),
      ],
    );
  }

  Widget _buildNarrow({
    required TextStyle idStyle,
    required TextStyle titleStyle,
    required TextStyle dateStyle,
    required Widget? severityColumn,
    required Widget? cvssColumn,
    required Widget? date,
    required Color textMeta,
  }) {
    final hasBadge = severityColumn != null || cvssColumn != null;
    // A zero-width, invisible strut in [style]: it adds a line's height to
    // its parent without taking any width.
    Widget strut(String text, TextStyle style) => SizedBox(
      width: 0,
      child: _reserve(Text(text, softWrap: false, style: style)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          // Start, so a second badge run doesn't pull the date and dot
          // down off the id's line.
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  // The date strut makes the Wrap's first run as tall as
                  // the right-hand group, which holds the date: the date
                  // (14px sans) is taller than the id (12px mono). A Stack,
                  // not a Row: a Row would give the id unbounded width, so
                  // a long id would overflow instead of wrapping.
                  Stack(
                    alignment: AlignmentDirectional.centerStart,
                    children: [
                      strut('0', dateStyle),
                      Text(
                        record.cveId,
                        key: const ValueKey('cve-row-id'),
                        style: idStyle,
                      ),
                    ],
                  ),
                  ?severityColumn,
                  ?cvssColumn,
                ],
              ),
            ),
            const SizedBox(width: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // A zero-width, invisible strut as tall as the Wrap's first
                // run (the id, the date's line, plus a badge when line 1
                // has one), so the date and dot centre on the id's line.
                // Layout, not a build-time measurement (CLAUDE.md: fonts
                // load after the first build).
                SizedBox(
                  width: 0,
                  child: _reserve(
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Text('0', style: idStyle, softWrap: false),
                        Text('0', style: dateStyle, softWrap: false),
                        if (hasBadge) CveBadge(label: '0', color: textMeta),
                      ],
                    ),
                  ),
                ),
                if (date != null) ...[date, const SizedBox(width: 8)],
                CveFixDot(record.fixStatus),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          record.title,
          key: const ValueKey('cve-row-title'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: titleStyle,
        ),
      ],
    );
  }
}
