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
  const CveSeverityBadge(this.severity, {super.key});

  @override
  Widget build(BuildContext context) =>
      CveBadge(label: severity.label, color: severity.color);
}

/// A small tinted label. [color] drives the border, the fill and the text.
class CveBadge extends StatelessWidget {
  final String label;
  final Color color;
  const CveBadge({super.key, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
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

/// A status dot in [color]. Used for the fix light and the stream status
/// chips.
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

/// The families shown on a row's third line: at most two labels. The
/// rest is [familyOverflow], rendered as a separate "+N" so the ellipsis
/// on a long family name can never swallow the count.
@visibleForTesting
String familyLabels(List<String> families) => families.take(2).join(', ');

/// How many families [familyLabels] leaves out.
@visibleForTesting
int familyOverflow(List<String> families) =>
    families.length > 2 ? families.length - 2 : 0;

/// The first named component; the rest is [componentOverflow] ("+N more").
/// [kWholeProductComponent] is not a name: it is skipped here and not
/// counted, so a record whose only component is the marker shows no
/// component text, just its families.
@visibleForTesting
String componentLabel(List<String> components) {
  final named = namedComponents(components);
  return named.isEmpty ? '' : named.first;
}

@visibleForTesting
int componentOverflow(List<String> components) {
  final n = namedComponents(components).length;
  return n > 1 ? n - 1 : 0;
}

/// The short component signal a narrow row falls back to when the first
/// component's name doesn't fit: "1 component", "79 components".
@visibleForTesting
String componentCountLabel(int n) => n == 1 ? '1 component' : '$n components';

/// The trailing meta text, which follows the active sort: the fix date
/// under [CveSort.fixDate], otherwise the publication date.
@visibleForTesting
String? rowMeta(CveRecord r, CveSort sort) {
  if (sort == CveSort.fixDate) {
    final d = r.lastFixDate;
    return d == null ? 'No fix yet' : 'Fixed ${formatCveDate(d)}';
  }
  final p = r.publicDate;
  return p == null ? null : 'Published ${formatCveDate(p)}';
}

/// One `cve_records` row in the CVE list.
///
/// Line 1: id, severity, CVSS, and the fix light on the right. Line 2: the
/// title, at most two lines. Line 3: families and components (plus an RHCOS
/// chip), with the sort-dependent date at the end.
class CveRecordRow extends StatelessWidget {
  final CveRecord record;
  final CveSort sort;
  final VoidCallback onTap;

  /// Highlights the row selected in the desktop master-detail pane.
  final bool selected;

  const CveRecordRow({
    super.key,
    required this.record,
    required this.onTap,
    this.sort = CveSort.published,
    this.selected = false,
  });

  static const double _radius = 6;

  @override
  Widget build(BuildContext context) {
    final textPrimary = textPrimaryOf(context);
    // Line 3 (families, components, RHCOS, date) is textSecondary, not
    // textMuted. Measured on the S22 Ultra review: muted is 2.33:1 on the
    // dark surface and 2.61:1 on the light one, too faint for the "+N"
    // and the RHCOS chip. Secondary is 4.91:1 and 6.84:1.
    final textMeta = textSecondaryOf(context);
    final severity = record.severity;
    final cvss = record.cvssScore;
    final fix = record.fixStatus;
    // Severity colour is spent on the edge stripe and the badge only, as
    // on the old article row.
    final accent = severity?.color ?? borderOf(context);
    final metaStyle = AppTextStyles.caption.copyWith(color: textMeta);

    final families = familyLabels(record.families);
    final familyRest = familyOverflow(record.families);
    final component = componentLabel(record.components);
    final componentRest = componentOverflow(record.components);
    final meta = rowMeta(record, sort);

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
        side: BorderSide(
          color: selected ? kRed : borderOf(context),
          width: selected ? 1.5 : 0.5,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        // The severity stripe is a left border rather than a sibling in an
        // IntrinsicHeight row: intrinsic sizing over the Wraps below is
        // costly per row and mis-sized at large text scales.
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: accent, width: 3)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(17, 14, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            record.cveId,
                            style: AppTextStyles.technicalLabel.copyWith(
                              color: textPrimary,
                            ),
                          ),
                          if (severity != null) CveSeverityBadge(severity),
                          if (cvss != null)
                            CveBadge(
                              label: 'CVSS ${cvss.toStringAsFixed(1)}',
                              color: textPrimary,
                            ),
                        ],
                      ),
                    ),
                    if (fix != null) ...[
                      const SizedBox(width: 8),
                      CveFixLight(fix),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  record.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: textPrimary,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          if (families.isNotEmpty || component.isNotEmpty)
                            Expanded(
                              child: CveRowSummary(
                                families: families,
                                familyRest: familyRest,
                                component: component,
                                componentRest: componentRest,
                                style: metaStyle,
                              ),
                            ),
                          if (record.nodeOsOnly) ...[
                            const SizedBox(width: 6),
                            CveBadge(label: 'RHCOS', color: textMeta),
                          ],
                        ],
                      ),
                    ),
                    if (meta != null) ...[
                      const SizedBox(width: 8),
                      Text(meta, style: metaStyle),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A row's third-line summary: `families +N · component +N more`, on one
/// line that can never overflow.
///
/// Laid out by measurement (TextPainter over the merged style at the
/// current text scale), not by flex. Two loose Flexibles split the line by
/// ratio and don't hand unused space to each other, which on the S22 Ultra
/// squeezed the component to a bare "…" beside empty space. The rules:
/// - The "+N" counts are reserved first and never ellipsised. A single
///   ellipsised string used to cut "+N" off after a long family name.
/// - Family and component names share what's left in proportion to their
///   natural widths, and only ellipsise when both can't fit.
/// - A component name narrower than [minComponentWidth] ("runc") is shown
///   whole, as long as the families keep at least that much.
/// - When a longer component name would get less than [minComponentWidth],
///   it is dropped and replaced by the short form " · N components"
///   ([componentCountLabel]), reserved like the counts, so the families
///   ellipsise first and the row never silently loses the component signal
///   (CVE-2016-2183: 2 families, 79 components, at 384dp). Only if even the
///   short form can't fit (a degenerate text scale) does it go too.
class CveRowSummary extends StatelessWidget {
  final String families;
  final int familyRest;
  final String component;
  final int componentRest;
  final TextStyle style;

  static const double minComponentWidth = 48;

  const CveRowSummary({
    super.key,
    required this.families,
    required this.familyRest,
    required this.component,
    required this.componentRest,
    required this.style,
  });

  @override
  Widget build(BuildContext context) {
    final merged = DefaultTextStyle.of(context).style.merge(style);
    final scaler = MediaQuery.textScalerOf(context);
    final dir = Directionality.of(context);
    double w(String s) => s.isEmpty
        ? 0
        : (TextPainter(
            text: TextSpan(text: s, style: merged),
            textDirection: dir,
            textScaler: scaler,
            maxLines: 1,
          )..layout()).width.ceilToDouble();
    Widget text(String s, double width) => SizedBox(
      width: width,
      child: Text(
        s,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
    );

    final famCount = familyRest > 0 ? ' +$familyRest' : '';
    final sep = families.isNotEmpty && component.isNotEmpty ? ' · ' : '';
    final compCount = componentRest > 0 ? ' +$componentRest more' : '';

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        final famCountW = w(famCount);
        final famW = w(families);
        var showComponent = component.isNotEmpty;
        var fixed = famCountW;
        double sepW = 0, compCountW = 0, compW = 0;
        if (showComponent) {
          sepW = w(sep);
          compCountW = w(compCount);
          compW = w(component);
        }

        double famAlloc = famW, compAlloc = compW;
        if (showComponent) {
          final rest = maxW - fixed - sepW - compCountW;
          if (famW + compW > rest) {
            // Proportional split, then drop the component if it's too thin.
            compAlloc = rest * compW / (famW + compW);
            // A short token ("runc", "crit") can never get a 48dp share,
            // yet it is cheaper whole than any summary of it. Give it its
            // full width while the families keep at least as much.
            if (compAlloc < compW &&
                compW < minComponentWidth &&
                rest - compW >= minComponentWidth) {
              compAlloc = compW;
            }
            if (compAlloc < minComponentWidth &&
                compAlloc < compW &&
                families.isNotEmpty) {
              showComponent = false;
            } else {
              famAlloc = rest - compAlloc;
            }
          }
        }
        var short = '';
        double shortW = 0;
        if (!showComponent) {
          if (component.isNotEmpty) {
            final candidate = '${families.isNotEmpty ? ' · ' : ''}'
                '${componentCountLabel(componentRest + 1)}';
            final cw = w(candidate);
            if (fixed + cw <= maxW) {
              short = candidate;
              shortW = cw;
              fixed += cw;
            }
          }
          famAlloc = (maxW - fixed).clamp(0, famW).toDouble();
        }
        if (famAlloc < 0) famAlloc = 0;

        final children = <Widget>[
          if (families.isNotEmpty) text(families, famAlloc),
          if (famCount.isNotEmpty && famCountW <= maxW)
            text(famCount, famCountW),
          if (showComponent) ...[
            if (sep.isNotEmpty) text(sep, sepW),
            text(component, compAlloc.clamp(0, compW).toDouble()),
            if (compCount.isNotEmpty) text(compCount, compCountW),
          ],
          if (short.isNotEmpty) text(short, shortW),
        ];
        // The allocations above already fit maxW in every normal case. The
        // non-scrolling scroll view is the last guard for degenerate ones
        // (the counts alone wider than the line at a huge text scale): it
        // clips instead of raising a RenderFlex overflow.
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        );
      },
    );
  }
}
