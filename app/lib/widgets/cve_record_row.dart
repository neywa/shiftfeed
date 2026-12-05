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

/// One `cve_records` row in the CVE list, two lines.
///
/// Line 1: id, severity, CVSS and the RHCOS chip on the left (a Wrap, so
/// badges move to a second run on a narrow row), then the sort-dependent
/// date and the [CveFixDot] on the right. The date never ellipsises; the
/// badges wrap instead. Line 2: the title, at most two lines.
///
/// Families and components are not on the row; the detail view has them.
class CveRecordRow extends StatelessWidget {
  final CveRecord record;
  final CveSort sort;
  final VoidCallback onTap;

  const CveRecordRow({
    super.key,
    required this.record,
    required this.onTap,
    this.sort = CveSort.published,
  });

  static const double _radius = 6;

  @override
  Widget build(BuildContext context) {
    final textPrimary = textPrimaryOf(context);
    // The date and the RHCOS chip are textSecondary, not textMuted.
    // Measured on the S22 Ultra review: muted is 2.33:1 on the dark surface
    // and 2.61:1 on the light one. Secondary is 4.91:1 and 6.84:1.
    final textMeta = textSecondaryOf(context);
    final severity = record.severity;
    final cvss = record.cvssScore;
    // Severity colour is spent on the edge stripe and the badge only, as
    // on the old article row.
    final accent = severity?.color ?? borderOf(context);
    final idStyle = AppTextStyles.technicalLabel.copyWith(color: textPrimary);
    final meta = rowMeta(record, sort);
    final hasBadge = severity != null || cvss != null || record.nodeOsOnly;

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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  // Start, so a second badge run doesn't pull the date and
                  // dot down off the id's line.
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(record.cveId, style: idStyle),
                          if (severity != null) CveSeverityBadge(severity),
                          if (cvss != null)
                            CveBadge(
                              label: 'CVSS ${cvss.toStringAsFixed(1)}',
                              color: textPrimary,
                            ),
                          if (record.nodeOsOnly)
                            CveBadge(label: 'RHCOS', color: textMeta),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // A zero-width, invisible strut as tall as the
                        // Wrap's first run (the id, plus a badge when line
                        // 1 has one), so the date and dot centre on the
                        // id's line. Layout, not a build-time measurement
                        // (CLAUDE.md: fonts load after the first build).
                        SizedBox(
                          width: 0,
                          child: Visibility(
                            visible: false,
                            maintainSize: true,
                            maintainAnimation: true,
                            maintainState: true,
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                Text('0', style: idStyle, softWrap: false),
                                if (hasBadge)
                                  CveBadge(label: '0', color: textMeta),
                              ],
                            ),
                          ),
                        ),
                        if (meta != null) ...[
                          Text(
                            meta,
                            maxLines: 1,
                            softWrap: false,
                            style: AppTextStyles.caption.copyWith(
                              color: textMeta,
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        CveFixDot(record.fixStatus),
                      ],
                    ),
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
              ],
            ),
          ),
        ),
      ),
    );
  }
}
