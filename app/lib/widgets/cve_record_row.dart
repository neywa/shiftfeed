import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show BoxParentData, OverflowBoxFit, RenderShiftedBox;
import 'package:intl/intl.dart';

import '../models/cve_fix_status.dart';
import '../models/cve_record.dart';
import '../models/cve_severity.dart';
import '../repositories/cve_repository.dart' show CveSort;
import '../theme/app_theme.dart';
import 'filter_pill.dart';

/// Window width of the desktop shell. Mirrors `_desktopBreakpoint` in
/// home_screen.dart. Only the window half of [useWideTable]: never compare
/// a widget's own width to it.
const double kCveDesktopBreakpoint = 900;

/// The narrowest a list or detail may itself be and still use its table.
/// Under 900 because the shell's two sidebars take 520dp: a 1280 window
/// leaves the centre column 760.
const double kWideTableMinWidth = 720;

/// The largest text scale the tables are used at. Their fixed columns grow
/// with the text and only the title gives way: under the Fixed sort at 1.3
/// its slot is already down to 111.0dp at 760 own width and 71.0 at 720,
/// and further up the CVE row overflows its card.
const double kWideTableMaxTextScale = 1.3;

/// Whether a widget [ownWidth] wide (from its LayoutBuilder) uses its
/// desktop table layout. Shared by the CVE list, the CVE detail and the
/// releases list.
///
/// All three conditions are needed. The window check keeps a phone in
/// landscape (823dp, wider than [kWideTableMinWidth], but in the mobile
/// shell) on the two-line rows. The text-scale check
/// ([kWideTableMaxTextScale]) keeps the table from overflowing.
bool useWideTable(BuildContext context, double ownWidth) {
  // Read at 14, the row title's size: a TextScaler need not be linear. The
  // epsilon absorbs rounding, so exactly 1.3 still counts as wide.
  final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
  return MediaQuery.sizeOf(context).width >= kCveDesktopBreakpoint &&
      ownWidth >= kWideTableMinWidth &&
      textScale <= kWideTableMaxTextScale + 0.001;
}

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

/// The compact severity mark of the desktop sidebar's LATEST CVES block: a
/// square holding the first letter of [CveSeverity.label] (C, H, M, L).
/// Sidebar only; the CVE screen and the detail keep [CveSeverityBadge].
///
/// **Solid fill, max-contrast letter.** The square is filled with
/// [CveSeverity.color], and the letter is [maxContrastOn] that fill (black
/// or white, whichever contrasts more), not [onAccent]. onAccent's 0.40
/// threshold is tuned for the selected pills and gives white here at
/// 4.00 / 2.94 / 3.54:1 for critical / high / low. A lone 9px letter is the
/// whole signal, so it must clear 4.5:1. Black gives 5.25 / 7.15 / 11.00 /
/// 5.92.
///
/// **Square by layout.** The letter sits on invisible copies of every
/// severity's letter, so the box is the widest letter's box whatever the
/// severity, and [_SquareBox] makes it max(width, height) on both sides;
/// equal padding round a square keeps it square. No TextPainter and no
/// fixed number, so it holds at every text scale.
///
/// A lone letter means nothing to a screen reader: the [Semantics] label
/// reads "Severity: Critical", the letter itself is excluded, and the
/// [Tooltip] (full label) has its own semantics off, so it is read once.
class CveSeverityLetter extends StatelessWidget {
  final CveSeverity severity;

  const CveSeverityLetter(this.severity, {super.key});

  /// The text size, CveBadge's 9px.
  static const double fontSize = 9;

  /// Padding on every side of the letter's square.
  static const double padding = 2;

  /// An empty slot exactly the square's size, with no border, fill, letter
  /// or semantics, for an unrated CVE so the content after it stays aligned.
  /// It is not a [CveSeverityLetter], so it never reads as a severity.
  static Widget blank({Key? key}) => _letterSquare(key: key);

  static String _letterOf(CveSeverity s) => s.label.substring(0, 1);

  static Widget _letterSquare({Key? key, CveSeverity? severity}) {
    final s = severity;
    TextStyle style(Color? color) => TextStyle(
      fontSize: fontSize,
      color: color,
      fontWeight: FontWeight.w700,
      letterSpacing: 0,
    );
    return Padding(
      key: key,
      padding: const EdgeInsets.all(padding),
      child: _SquareBox(
        child: Stack(
          alignment: Alignment.center,
          children: [
            for (final v in CveSeverity.values)
              _reserve(Text(_letterOf(v), style: style(null))),
            if (s != null)
              Text(
                _letterOf(s),
                key: const ValueKey('cve-severity-letter-text'),
                style: style(maxContrastOn(s.color)),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final label = severity.label;
    final color = severity.color;
    return Semantics(
      container: true,
      label: 'Severity: ${label[0]}${label.substring(1).toLowerCase()}',
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: ExcludeSemantics(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(3),
            ),
            child: _letterSquare(severity: severity),
          ),
        ),
      ),
    );
  }
}

/// Sizes itself to a square of side max(child width, child height), the
/// child laid out loose and centred. Layout only: [CveSeverityLetter].
class _SquareBox extends SingleChildRenderObjectWidget {
  const _SquareBox({required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSquareBox();
}

class _RenderSquareBox extends RenderShiftedBox {
  _RenderSquareBox() : super(null);

  double _side(double w, double h) => w > h ? w : h;

  double _intrinsic() {
    final c = child;
    if (c == null) return 0;
    return _side(
      c.getMaxIntrinsicWidth(double.infinity),
      c.getMaxIntrinsicHeight(double.infinity),
    );
  }

  @override
  double computeMinIntrinsicWidth(double height) => _intrinsic();
  @override
  double computeMaxIntrinsicWidth(double height) => _intrinsic();
  @override
  double computeMinIntrinsicHeight(double width) => _intrinsic();
  @override
  double computeMaxIntrinsicHeight(double width) => _intrinsic();

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final c = child;
    if (c == null) return constraints.smallest;
    final s = c.getDryLayout(constraints.loosen());
    final side = _side(s.width, s.height);
    return constraints.constrain(Size(side, side));
  }

  @override
  void performLayout() {
    final c = child;
    if (c == null) {
      size = constraints.smallest;
      return;
    }
    c.layout(constraints.loosen(), parentUsesSize: true);
    final side = _side(c.size.width, c.size.height);
    size = constraints.constrain(Size(side, side));
    (c.parentData! as BoxParentData).offset = Offset(
      (size.width - c.size.width) / 2,
      (size.height - c.size.height) / 2,
    );
  }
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
          color: accentTextOf(context, color),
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

/// The desktop header's date column word, which follows the sort the same
/// way [rowMeta] does: FIXED under [CveSort.fixDate], else PUBLISHED.
String cveDateHeader(CveSort sort) =>
    sort == CveSort.fixDate ? 'FIXED' : 'PUBLISHED';

/// The desktop header's text: the CVE screen's row-label style
/// ([FilterPill.fontSize], w700, letterSpacing 1.5, [textSecondaryOf]).
TextStyle cveHeaderStyle(BuildContext context) => TextStyle(
  fontSize: FilterPill.fontSize,
  color: textSecondaryOf(context),
  letterSpacing: 1.5,
  fontWeight: FontWeight.w700,
);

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
class CveFixedColumn extends StatelessWidget {
  final List<Widget> reserve;
  final Widget? child;
  final AlignmentGeometry alignment;
  final bool fill;

  const CveFixedColumn({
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
/// **[wide] (see [useWideTable]): one line, a table.** Columns, in
/// order: id | severity | CVSS | title | date | [CveFixDot]. The id,
/// severity, CVSS, date and fix columns have fixed widths, so they line up
/// row to row; the title takes the rest, one line, ellipsised (the full
/// title is in the detail). The layout is [_CveTableLine], shared with
/// [CveTableHeader], so the header's cells sit in these columns.
///
/// **Narrow (the default): two lines.** At 384dp there is no room for the
/// title beside the columns. Line 1 is the id, severity and CVSS (a Wrap,
/// so badges move to a second run on a narrow row), then the date and the
/// fix dot on the right; line 2 is the title, at most two lines.
///
/// Fixed widths come from layout, never from a measurement in build: each
/// column stacks invisible copies of its widest content behind the visible
/// one ([CveFixedColumn]). The severity and CVSS badges use them on both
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

  /// The card's content inset. The severity stripe (a [DecoratedBox]
  /// border) and the card's hairline side are painted, not laid out, so
  /// this padding alone places the content. [CveTableHeader] takes its
  /// left and right from here so its cells sit in the row's columns.
  static const EdgeInsets contentPadding = EdgeInsets.fromLTRB(17, 14, 14, 14);

  /// [contentPadding] for the [wide] row: 24dp from the card's left edge
  /// to the id (the 3dp stripe is painted inside it), and the fix gutter
  /// on the right, so the dot has 24dp of clear space to the card's right
  /// edge, the same as to the date on its left ([_CveTableLine.fixGutter]).
  /// [CveTableHeader] takes its left and right from here.
  static const EdgeInsets wideContentPadding = EdgeInsets.fromLTRB(
    24,
    14,
    _CveTableLine.fixGutter,
    14,
  );

  static TextStyle _idStyle(BuildContext context) =>
      AppTextStyles.technicalLabel.copyWith(color: textPrimaryOf(context));

  static TextStyle _titleStyle(BuildContext context) => TextStyle(
    fontFamily: kFontSans,
    fontSize: 14,
    fontWeight: FontWeight.w600,
    color: textPrimaryOf(context),
    height: 1.35,
  );

  /// The title's face at the title's size, kept secondary so the title
  /// stays the primary text. textSecondary, not textMuted: measured on the
  /// S22 Ultra review, muted is 2.33:1 on the dark surface and 2.61:1 on
  /// the light one; secondary is 5.18:1 and 6.84:1.
  static TextStyle _dateStyle(BuildContext context) {
    final title = _titleStyle(context);
    return TextStyle(
      fontFamily: title.fontFamily,
      fontSize: title.fontSize,
      fontWeight: title.fontWeight,
      color: textSecondaryOf(context),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textPrimary = textPrimaryOf(context);
    final textMeta = textSecondaryOf(context);
    final severity = record.severity;
    final cvss = record.cvssScore;
    // Severity colour is spent on the edge stripe and the badge only, as
    // on the old article row.
    final accent = severity?.color ?? borderOf(context);
    final idStyle = _idStyle(context);
    final titleStyle = _titleStyle(context);
    final dateStyle = _dateStyle(context);
    final meta = rowMeta(record, sort);

    final severityBadge = severity == null
        ? null
        : CveSeverityBadge(severity, fill: true);
    final cvssBadge = cvss == null
        ? null
        : CveBadge(
            label: 'CVSS ${cvss.toStringAsFixed(1)}',
            color: textPrimary,
            alignment: Alignment.center,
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
            padding: wide ? wideContentPadding : contentPadding,
            child: wide
                ? _CveTableLine(
                    keyPrefix: 'cve-row',
                    sort: sort,
                    fillBadges: true,
                    id: Text(
                      record.cveId,
                      key: const ValueKey('cve-row-id'),
                      softWrap: false,
                      style: idStyle,
                    ),
                    severity: severityBadge,
                    cvss: cvssBadge,
                    title: Text(
                      record.title,
                      key: const ValueKey('cve-row-title'),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle,
                    ),
                    date: meta == null ? null : dateText(meta),
                    fix: CveFixDot(record.fixStatus),
                  )
                : _buildNarrow(
                    idStyle: idStyle,
                    titleStyle: titleStyle,
                    dateStyle: dateStyle,
                    severityColumn: severityBadge == null
                        ? null
                        : CveFixedColumn(
                            key: const ValueKey('cve-row-col-severity'),
                            fill: true,
                            reserve: _CveTableLine.severityReserve(),
                            child: severityBadge,
                          ),
                    cvssColumn: cvssBadge == null
                        ? null
                        : CveFixedColumn(
                            key: const ValueKey('cve-row-col-cvss'),
                            fill: true,
                            reserve: _CveTableLine.cvssReserve(textPrimary),
                            child: cvssBadge,
                          ),
                    date: meta == null ? null : dateText(meta),
                    textMeta: textMeta,
                  ),
          ),
        ),
      ),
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

/// The desktop table's column layout, shared by the wide [CveRecordRow] and
/// [CveTableHeader] so each header cell sits in exactly the column of the
/// row cell below it, by construction rather than by matching numbers.
///
/// id | severity | CVSS | title | date | fix. The gaps: 24dp after the id
/// column (so the widest id is 24dp from its badge; shorter ids show
/// more), 8dp between the severity and CVSS badges, 24dp before the
/// title, 12dp before the date and [fixGutter] (24dp) before the fix
/// column. Every column but fix is a [CveFixedColumn]
/// whose reserve set lives here, so the row and the header reserve
/// identical widths: the widest row content **and** the column's header
/// word (so `SEVERITY` never spills into a gap). A null cell still
/// reserves its column. The fix column is exactly the dot's width, so the
/// dot's gutters are exact; the header word `FIX` overflows it, centred,
/// into the gutters.
///
/// Placement inside a column: id start, severity and CVSS centred (the
/// row's badges fill the column with [fillBadges]), date end, fix centred.
class _CveTableLine extends StatelessWidget {
  final String keyPrefix;
  final CveSort sort;
  final bool fillBadges;
  final Widget? id;
  final Widget? severity;
  final Widget? cvss;
  final Widget title;
  final Widget? date;
  final Widget? fix;

  const _CveTableLine({
    required this.keyPrefix,
    required this.sort,
    required this.title,
    this.fillBadges = false,
    this.id,
    this.severity,
    this.cvss,
    this.date,
    this.fix,
  });

  /// Gap after the id column, and before the title.
  static const double _wideGap = 24;

  /// Gap between the severity and CVSS badges: they read as a pair.
  static const double _badgeGap = 8;

  /// Gap between the title and the date column.
  static const double _dateGap = 12;

  /// Clear space on each side of the fix dot: between the date column
  /// and the dot, and (as [CveRecordRow.wideContentPadding]'s right
  /// inset) between the dot and the card's right edge.
  static const double fixGutter = 24;

  /// The widest real id form: a 7-digit sequence (CVE-2017-1000117 and
  /// other older ids are in the catalogue). IBM Plex Mono, so any
  /// digits do.
  static const String _widestId = 'CVE-0000-0000000';

  static const String _widestCvss = 'CVSS 10.0';

  /// Every severity label as a badge: the severity column's row content.
  /// The mobile row reserves these alone (no header there).
  static List<Widget> severityReserve() => [
    for (final s in CveSeverity.values)
      CveBadge(label: s.label, color: s.color),
  ];

  /// `CVSS 10.0` as a badge: the CVSS column's row content.
  static List<Widget> cvssReserve(Color color) => [
    CveBadge(label: _widestCvss, color: color),
  ];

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
    final idStyle = CveRecordRow._idStyle(context);
    final dateStyle = CveRecordRow._dateStyle(context);
    final headerStyle = cveHeaderStyle(context);
    Widget word(String text) =>
        Text(text, maxLines: 1, softWrap: false, style: headerStyle);
    ValueKey<String> col(String name) => ValueKey('$keyPrefix-col-$name');

    return Row(
      children: [
        CveFixedColumn(
          key: col('id'),
          alignment: AlignmentDirectional.centerStart,
          reserve: [
            Text(_widestId, softWrap: false, style: idStyle),
            word('ID'),
          ],
          child: id,
        ),
        const SizedBox(width: _wideGap),
        CveFixedColumn(
          key: col('severity'),
          fill: fillBadges,
          reserve: [...severityReserve(), word('SEVERITY')],
          child: severity,
        ),
        const SizedBox(width: _badgeGap),
        CveFixedColumn(
          key: col('cvss'),
          fill: fillBadges,
          reserve: [...cvssReserve(textPrimaryOf(context)), word('CVSS')],
          child: cvss,
        ),
        const SizedBox(width: _wideGap),
        Expanded(child: title),
        const SizedBox(width: _dateGap),
        CveFixedColumn(
          key: col('date'),
          alignment: AlignmentDirectional.centerEnd,
          reserve: [
            for (final d in _widestDates(sort))
              Text(d, maxLines: 1, softWrap: false, style: dateStyle),
            word(cveDateHeader(sort)),
          ],
          child: date,
        ),
        const SizedBox(width: fixGutter),
        // The column is exactly the dot, so both gutters are exactly
        // [fixGutter] at every text scale. The header word FIX is wider
        // than the dot: it overflows the column, centred over the dot,
        // into the gutters (half of its excess each side, well under 24).
        SizedBox(
          key: col('fix'),
          width: CveFixDot.size,
          child: OverflowBox(
            maxWidth: double.infinity,
            fit: OverflowBoxFit.deferToChild,
            child: fix,
          ),
        ),
      ],
    );
  }
}

/// The desktop CVE list's column header: ID | SEVERITY | CVSS | TITLE |
/// PUBLISHED or FIXED | FIX, in [cveHeaderStyle].
///
/// It shares [_CveTableLine] with the wide [CveRecordRow], and takes its
/// horizontal inset from [CveRecordRow.wideContentPadding], so placed at the
/// rows' horizontal padding each cell sits over its column. The date word
/// follows [sort] ([cveDateHeader]). Marked as a header for screen
/// readers; the reserve copies have no semantics, so each word is read
/// once. Cells are keyed `cve-header-<col>`, columns `cve-header-col-<col>`.
class CveTableHeader extends StatelessWidget {
  final CveSort sort;
  const CveTableHeader({super.key, required this.sort});

  @override
  Widget build(BuildContext context) {
    final style = cveHeaderStyle(context);
    Widget cell(String name, String text) => Text(
      text,
      key: ValueKey('cve-header-$name'),
      maxLines: 1,
      softWrap: false,
      style: style,
    );
    return Semantics(
      header: true,
      container: true,
      child: Padding(
        padding: EdgeInsets.only(
          left: CveRecordRow.wideContentPadding.left,
          right: CveRecordRow.wideContentPadding.right,
        ),
        child: _CveTableLine(
          keyPrefix: 'cve-header',
          sort: sort,
          id: cell('id', 'ID'),
          severity: cell('severity', 'SEVERITY'),
          cvss: cell('cvss', 'CVSS'),
          title: Align(
            alignment: AlignmentDirectional.centerStart,
            child: cell('title', 'TITLE'),
          ),
          date: cell('date', cveDateHeader(sort)),
          fix: cell('fix', 'FIX'),
        ),
      ),
    );
  }
}
