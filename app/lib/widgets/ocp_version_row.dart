import 'package:flutter/material.dart';

import '../models/ocp_lifecycle.dart';
import '../models/ocp_version.dart';
import '../screens/releases_screen.dart' show ReleaseRow;
import '../theme/app_theme.dart';
import 'cve_record_row.dart'
    show CveBadge, CveFixedColumn, cveHeaderStyle, formatCveDate, useWideTable;

/// Lays [child] out at full size but paints nothing, takes no taps and has
/// no semantics: an invisible strut. The technique of `_reserve` in
/// cve_record_row.dart, which is private there.
Widget _reserve(Widget child) => Visibility(
  visible: false,
  maintainSize: true,
  maintainAnimation: true,
  maintainState: true,
  child: child,
);

/// A zero-width, invisible [text] in [style]: it gives its parent a line's
/// height without taking any width.
Widget _strut(String text, TextStyle style) => SizedBox(
  width: 0,
  child: _reserve(Text(text, softWrap: false, style: style)),
);

/// The wide row's version cell, "OpenShift 5.0": one Text.rich on the
/// release/CVE title style (Plex Sans 14 w600, primary). "OpenShift "
/// overrides only the colour, to the dates' textSecondaryOf, so the number
/// stands out; family, size, weight and height are shared, and the width
/// is that of the plain title-style text. One line, never wrapped or
/// ellipsised; read once by a screen reader.
Widget _productCell(BuildContext context, String minor, {Key? key}) =>
    Text.rich(
      TextSpan(
        style: ReleaseRow.titleStyle(context),
        children: [
          TextSpan(
            text: 'OpenShift ',
            style: TextStyle(color: textSecondaryOf(context)),
          ),
          TextSpan(text: minor),
        ],
      ),
      key: key,
      maxLines: 1,
      softWrap: false,
    );

/// The own width the Versions table needs above text scale 1.0.
///
/// The "OpenShift 10.20" version column (Sans 14 w600) is 111.2dp at text
/// scale 1.0 and 143.4 at 1.3. That leaves LATEST STABLE 199.4 / 93.2dp at
/// 760 own width and 159.4 / 53.2 at 720, and "10.20.147" (same style)
/// needs 69.7 / 89.9. So only
/// 720 / 1.3 (in fact anything under 760 above 1.0) is too tight, and
/// there the screen uses its two-line rows ([useOcpVersionsTable]).
const double kOcpTableMinWidthLargeText = 760;

/// The Versions screen's table rule: [useWideTable], and, above text scale
/// 1.0, at least [kOcpTableMinWidthLargeText] of own width. The scale is
/// read the way [useWideTable] reads it. Only this screen uses it; the CVE
/// and releases lists keep [useWideTable] alone.
bool useOcpVersionsTable(BuildContext context, double ownWidth) {
  final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
  return useWideTable(context, ownWidth) &&
      (textScale <= 1.0 + 0.001 || ownWidth >= kOcpTableMinWidthLargeText);
}

/// Whether a row shows the EUS badge: the release is EUS-eligible
/// (`lifecycle.isEus`) and its phase isn't already EUS, where the phase
/// badge says it and a second EUS beside it would only repeat it. The one
/// rule for the wide and the narrow row.
bool ocpShowsEusBadge(OcpLifecycleEntry? lifecycle, OcpSupportPhase phase) =>
    (lifecycle?.isEus ?? false) && phase != OcpSupportPhase.eus;

/// The EUS-eligibility badge ([ocpShowsEusBadge]).
Widget _eusBadge({AlignmentGeometry? alignment}) => CveBadge(
  label: OcpSupportPhase.eus.label,
  color: OcpSupportPhase.eus.color,
  alignment: alignment,
);

/// The phases a shown row can have (EOL rows are hidden by the screen).
const List<OcpSupportPhase> _shownPhases = [
  OcpSupportPhase.fullSupport,
  OcpSupportPhase.maintenance,
  OcpSupportPhase.eus,
  OcpSupportPhase.unknown,
];

/// One OpenShift minor on the Versions screen. `Card(margin: zero)`, 6dp
/// radius, as `ReleaseRow`, with a 3dp [phase]-coloured left stripe painted
/// the way `CveRecordRow` paints its severity stripe.
///
/// **[wide] (see `useWideTable`):** one line through [_OcpTableLine],
/// shared with [OcpVersionsTableHeader]: version | latest stable | phase |
/// EUS | support ends | updated. The version cell reads "OpenShift 5.0"
/// ([_productCell]); the narrow row shows the bare version.
///
/// **Narrow:** line 1 is the version and the badges (a Wrap, so badges
/// move to a second run first) with "Updated …" on the right; line 2 is
/// "Latest stable …" with "Ends …" on the right (it drops to its own run
/// rather than clip at large text scales). "Ends", not "Support ends": the
/// long form measured 356.5dp at text scale 2.0, wider than the 321dp a
/// 384dp phone leaves the row's content, so it would clip from 1.8 up.
///
/// The EUS badge means "EUS-eligible" and shows by [ocpShowsEusBadge]:
/// not when the phase already reads EUS. On the wide row its column keeps
/// its width either way. On the narrow row both badges are plain
/// [CveBadge]s at their own width (no columns to line up there). Column
/// reserves are real Text, so tests find the row's parts by their
/// `ocp-row-*` keys.
class OcpVersionRow extends StatelessWidget {
  final OcpVersion version;
  final OcpSupportPhase phase;
  final bool wide;

  /// Null makes the row not tappable.
  final VoidCallback? onTap;

  const OcpVersionRow({
    super.key,
    required this.version,
    required this.phase,
    this.onTap,
    this.wide = false,
  });

  @override
  Widget build(BuildContext context) {
    final title = ReleaseRow.titleStyle(context);
    final dateStyle = ReleaseRow.dateStyle(context);
    final showEus = ocpShowsEusBadge(version.lifecycle, phase);
    final ends = ocpSupportEndsOf(version.lifecycle);
    final updated = formatCveDate(version.updatedAt);

    Widget date(String key, String text) => Text(
      text,
      key: ValueKey(key),
      maxLines: 1,
      softWrap: false,
      style: dateStyle,
    );

    // Centred in a filled column on the wide row; own width on the narrow.
    final AlignmentGeometry? badgeAlign = wide ? Alignment.center : null;
    final phaseBadge = CveBadge(
      key: const ValueKey('ocp-row-phase'),
      label: phase.label,
      color: phase.color,
      alignment: badgeAlign,
    );
    final eusBadge = showEus
        ? KeyedSubtree(
            key: const ValueKey('ocp-row-eus'),
            child: _eusBadge(alignment: badgeAlign),
          )
        : null;

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: surfaceOf(context),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: borderOf(context), width: 0.5),
      ),
      child: InkWell(
        onTap: onTap,
        // Painted, not laid out: the padding alone places the content.
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: phase.color, width: 3)),
          ),
          child: Padding(
            padding: wide
                ? ReleaseRow.wideContentPadding
                : ReleaseRow.contentPadding,
            child: wide
                ? _OcpTableLine(
                    keyPrefix: 'ocp-row',
                    fillBadges: true,
                    version: _productCell(
                      context,
                      version.minorVersion,
                      key: const ValueKey('ocp-row-version'),
                    ),
                    latest: Text(
                      version.latestStable,
                      key: const ValueKey('ocp-row-latest'),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: title,
                    ),
                    phase: phaseBadge,
                    eus: eusBadge,
                    ends: ends == null
                        ? null
                        : date('ocp-row-ends', formatCveDate(ends)),
                    updated: date('ocp-row-updated', updated),
                  )
                : _buildNarrow(
                    context,
                    title: title,
                    dateStyle: dateStyle,
                    phaseBadge: phaseBadge,
                    eusBadge: eusBadge,
                    updated: date('ocp-row-updated', 'Updated $updated'),
                    ends: ends == null
                        ? null
                        : date('ocp-row-ends', 'Ends ${formatCveDate(ends)}'),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildNarrow(
    BuildContext context, {
    required TextStyle title,
    required TextStyle dateStyle,
    required Widget phaseBadge,
    required Widget? eusBadge,
    required Widget updated,
    required Widget? ends,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          // Start, so a second badge run doesn't pull the date down off
          // the version's line.
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  // The date strut keeps the first run at least as tall as
                  // the date on the right, whatever the two styles' line
                  // heights. A Stack, not a Row, so the version never gets
                  // unbounded width.
                  Stack(
                    alignment: AlignmentDirectional.centerStart,
                    children: [
                      _strut('0', dateStyle),
                      Text(
                        version.minorVersion,
                        key: const ValueKey('ocp-row-version'),
                        style: title,
                      ),
                    ],
                  ),
                  phaseBadge,
                  ?eusBadge,
                ],
              ),
            ),
            const SizedBox(width: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // As tall as the Wrap's first run (version, date line and
                // a badge), so the date centres on the version's line.
                SizedBox(
                  width: 0,
                  child: _reserve(
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Text('0', style: title, softWrap: false),
                        Text('0', style: dateStyle, softWrap: false),
                        CveBadge(label: '0', color: textSecondaryOf(context)),
                      ],
                    ),
                  ),
                ),
                updated,
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),
        // spaceBetween: side by side when both fit, otherwise "Ends …"
        // drops to its own run rather than clip.
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: 'Latest stable ', style: dateStyle),
                  TextSpan(text: version.latestStable, style: title),
                ],
              ),
              key: const ValueKey('ocp-row-latest'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            ?ends,
          ],
        ),
      ],
    );
  }
}

/// The desktop table's columns, shared by the wide [OcpVersionRow] and
/// [OcpVersionsTableHeader], so each header word sits over its column by
/// construction:
///
/// version | 24 | latest stable (Expanded) | 24 | phase | 8 | EUS | 24 |
/// support ends | 12 | updated.
///
/// Every fixed column is a [CveFixedColumn] that reserves its widest row
/// content and its header word, so a null cell still keeps its width.
/// Version reserves `OpenShift 10.20` (5.x and 10.x are valid majors); phase every
/// shown phase label as a badge; EUS the EUS badge; both dates day 30 of
/// all twelve months (Plex digits are tabular, month names are not: May is
/// widest). Version and latest are start-aligned, the badges centred, the
/// dates end-aligned.
class _OcpTableLine extends StatelessWidget {
  final String keyPrefix;
  final bool fillBadges;

  final Widget? version;
  final Widget latest;
  final Widget? phase;
  final Widget? eus;
  final Widget? ends;
  final Widget? updated;

  const _OcpTableLine({
    required this.keyPrefix,
    required this.latest,
    this.fillBadges = false,
    this.version,
    this.phase,
    this.eus,
    this.ends,
    this.updated,
  });

  static const double _wideGap = 24;
  static const double _badgeGap = 8;
  static const double _dateGap = 12;

  /// The widest minor form the model accepts.
  static const String _widestVersion = '10.20';

  /// Every shown phase label as a badge.
  static List<Widget> phaseReserve() => [
    for (final p in _shownPhases) CveBadge(label: p.label, color: p.color),
  ];

  @override
  Widget build(BuildContext context) {
    final headerStyle = cveHeaderStyle(context);
    final dateStyle = ReleaseRow.dateStyle(context);
    Widget word(String text) =>
        Text(text, maxLines: 1, softWrap: false, style: headerStyle);
    ValueKey<String> col(String name) => ValueKey('$keyPrefix-col-$name');
    final dates = [
      for (var m = 1; m <= 12; m++)
        Text(
          formatCveDate(DateTime.utc(2026, m, 1)).replaceFirst('1 ', '30 '),
          maxLines: 1,
          softWrap: false,
          style: dateStyle,
        ),
    ];

    return Row(
      children: [
        CveFixedColumn(
          key: col('version'),
          alignment: AlignmentDirectional.centerStart,
          reserve: [_productCell(context, _widestVersion), word('VERSION')],
          child: version,
        ),
        const SizedBox(width: _wideGap),
        Expanded(key: col('latest'), child: latest),
        const SizedBox(width: _wideGap),
        CveFixedColumn(
          key: col('phase'),
          fill: fillBadges,
          reserve: [...phaseReserve(), word('PHASE')],
          child: phase,
        ),
        const SizedBox(width: _badgeGap),
        CveFixedColumn(
          key: col('eus'),
          fill: fillBadges,
          reserve: [_eusBadge(), word('EUS')],
          child: eus,
        ),
        const SizedBox(width: _wideGap),
        CveFixedColumn(
          key: col('ends'),
          alignment: AlignmentDirectional.centerEnd,
          reserve: [...dates, word('SUPPORT ENDS')],
          child: ends,
        ),
        const SizedBox(width: _dateGap),
        CveFixedColumn(
          key: col('updated'),
          alignment: AlignmentDirectional.centerEnd,
          reserve: [...dates, word('UPDATED')],
          child: updated,
        ),
      ],
    );
  }
}

/// The Versions table's column header: VERSION | LATEST STABLE | PHASE |
/// EUS | SUPPORT ENDS | UPDATED in [cveHeaderStyle]. Built through
/// [_OcpTableLine] and inset by [ReleaseRow.wideContentPadding], so each
/// word sits over its column. A header for screen readers; the reserve
/// copies have no semantics, so each word is read once. Words are keyed
/// `ocp-header-<col>`, columns `ocp-header-col-<col>`.
class OcpVersionsTableHeader extends StatelessWidget {
  const OcpVersionsTableHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final style = cveHeaderStyle(context);
    Widget cell(String name, String text) => Text(
      text,
      key: ValueKey('ocp-header-$name'),
      maxLines: 1,
      softWrap: false,
      style: style,
    );
    return Semantics(
      header: true,
      container: true,
      child: Padding(
        padding: EdgeInsets.only(
          left: ReleaseRow.wideContentPadding.left,
          right: ReleaseRow.wideContentPadding.right,
        ),
        child: _OcpTableLine(
          keyPrefix: 'ocp-header',
          version: cell('version', 'VERSION'),
          latest: Align(
            alignment: AlignmentDirectional.centerStart,
            child: cell('latest', 'LATEST STABLE'),
          ),
          phase: cell('phase', 'PHASE'),
          eus: cell('eus', 'EUS'),
          ends: cell('ends', 'SUPPORT ENDS'),
          updated: cell('updated', 'UPDATED'),
        ),
      ),
    );
  }
}
