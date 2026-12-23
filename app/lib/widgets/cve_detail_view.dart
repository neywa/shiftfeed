import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mergeSort;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/cve_fix_status.dart';
import '../models/cve_record.dart';
import '../repositories/article_repository.dart' show RepoException;
import '../repositories/cve_repository.dart';
import '../screens/desktop_page_scroll.dart';
import '../theme/app_theme.dart';
import 'cve_filter_panel.dart' show CveRowAnchor;
import 'cve_record_row.dart';
import 'error_state.dart';

/// Red Hat's CVE page for [cveId].
String redHatCveUrl(String cveId) =>
    'https://access.redhat.com/security/cve/${cveId.toUpperCase()}';

/// The CSAF VEX document for [cveId], the file the catalogue is built from.
/// The year comes from the id itself; [year] overrides it when known.
String vexDataUrl(String cveId, {int? year}) {
  final y = year ?? int.tryParse(cveId.split('-').elementAtOrNull(1) ?? '');
  return 'https://security.access.redhat.com/data/csaf/v2/vex/'
      '$y/${cveId.toLowerCase()}.json';
}

/// The errata page for an RHSA/RHBA/RHEA id.
String advisoryUrl(String advisoryId) =>
    'https://access.redhat.com/errata/$advisoryId';

/// The streams of one product, in display order.
class CveProductGroup {
  /// The product's label ([CveStreamStatus.productLabel]), not a CPE token:
  /// the streams can come from two tokens.
  final String product;
  final List<CveStreamStatus> streams;
  const CveProductGroup(this.product, this.streams);
}

/// The products of one family, in first-seen order.
class CveFamilyGroup {
  final String family;
  final List<CveProductGroup> products;
  const CveFamilyGroup(this.family, this.products);
}

/// Splits a stream into numeric parts: "4.16" → [4, 16], "4" → [4].
List<int> _parts(String stream) =>
    stream.split('.').map((p) => int.tryParse(p) ?? 0).toList();

/// Version order within a product: unversioned first, then ascending by
/// major. Within a major the minors come first (ascending), followed by the
/// major-only aggregate, which stands for "the other versions" of that
/// major. The repository orders by `stream` as text, which puts "4" before
/// "4.22" and "4.9" after "4.16", so the order is rebuilt here.
int _compareStreams(CveStreamStatus a, CveStreamStatus b) {
  if (a.stream.isEmpty != b.stream.isEmpty) return a.stream.isEmpty ? -1 : 1;
  final pa = _parts(a.stream);
  final pb = _parts(b.stream);
  if (pa.first != pb.first) return pa.first.compareTo(pb.first);
  if (a.majorOnly != b.majorOnly) return a.majorOnly ? 1 : -1;
  for (var i = 1; i < pa.length && i < pb.length; i++) {
    if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
  }
  return pa.length.compareTo(pb.length);
}

/// [streams] in version order. The sort is stable (`List.sort` is not), so
/// the same version under two tokens keeps its arrival order.
List<CveStreamStatus> _sorted(List<CveStreamStatus> streams) {
  final out = [...streams];
  mergeSort(out, compare: _compareStreams);
  return out;
}

/// Groups stream rows by family, then product, keeping the order the rows
/// arrived in for families and products and sorting versions numerically.
///
/// A product is its label, not its CPE token: Red Hat uses two tokens for
/// some products (`serverless` and `openshift_serverless`), and grouping by
/// token would show the same heading twice.
List<CveFamilyGroup> groupStreams(List<CveStreamStatus> streams) {
  final families = <String, Map<String, List<CveStreamStatus>>>{};
  for (final s in streams) {
    families
        .putIfAbsent(s.family, () => {})
        .putIfAbsent(s.productLabel, () => [])
        .add(s);
  }
  return [
    for (final f in families.entries)
      CveFamilyGroup(f.key, [
        for (final p in f.value.entries)
          CveProductGroup(p.key, _sorted(p.value)),
      ]),
  ];
}

/// Display label for a stream row: its version label, or the product name
/// for an unversioned stream.
String streamDisplayLabel(
  CveStreamStatus s,
  Iterable<CveStreamStatus> siblings,
) {
  final label = streamLabel(s, siblings);
  return label.isEmpty ? s.productLabel : label;
}

/// The advisory's link text: the id, plus its release date when the
/// advisory carries no per-version data (there is no "Fixed in" to anchor
/// it, so the date is the useful part).
String advisoryText(String id, RhAdvisory? advisory) {
  final date = advisory?.releaseDate;
  if (advisory != null &&
      !advisory.isError &&
      advisory.versions.isEmpty &&
      date != null) {
    return '$id · ${formatCveDate(date)}';
  }
  return id;
}

extension CveStreamStateDisplay on CveStreamState {
  String get label => switch (this) {
    CveStreamState.fixed => 'Fixed',
    CveStreamState.affected => 'Affected',
    CveStreamState.investigating => 'Under investigation',
    CveStreamState.willNotFix => "Won't fix",
  };

  /// Reuses the fix-light palette (each ≥3:1 on the surface in its theme),
  /// so "Fixed" here and "Fixed" on the row are the same green. "Won't fix"
  /// is a neutral grey, [textSecondaryOf]: muted measured 2.61:1 on the
  /// dark page, under the 3:1 a non-text mark needs.
  /// `cve_detail_view_test.dart` measures all four against [bgOf].
  Color colorOf(BuildContext context) => switch (this) {
    CveStreamState.fixed => CveFixStatus.full.colorOf(context),
    CveStreamState.affected => CveFixStatus.none.colorOf(context),
    CveStreamState.investigating => CveFixStatus.partial.colorOf(context),
    CveStreamState.willNotFix => textSecondaryOf(context),
  };
}

/// Opens [url] outside the app, as the rest of the app does for links.
Future<void> _open(String url) async {
  await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
}

/// The CVE detail: header, affected products grouped by family, and links.
///
/// The body of the detail route the CVE screen pushes, at every width.
class CveDetailView extends StatefulWidget {
  final String cveId;
  final CveRepository repository;

  /// Caps the content's width, centred, while the scroll view stays full
  /// width (so the scrollbar sits at the window edge). Null means no cap.
  /// Below the cap plus 16dp each side the padding is the usual 16dp.
  final double? maxContentWidth;

  const CveDetailView({
    super.key,
    required this.cveId,
    required this.repository,
    this.maxContentWidth,
  });

  @override
  State<CveDetailView> createState() => _CveDetailViewState();
}

class _CveDetailViewState extends State<CveDetailView> {
  CveDetail? _detail;
  bool _loading = true;
  bool _failed = false;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CveDetailView old) {
    super.didUpdateWidget(old);
    if (old.cveId != widget.cveId) _load();
  }

  Future<void> _load() async {
    final gen = ++_gen;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final d = await widget.repository.fetchCveDetail(widget.cveId);
      if (!mounted || gen != _gen) return;
      setState(() {
        _detail = d;
        _loading = false;
      });
    } catch (e) {
      if (e is! RepoException) debugPrint('CveDetailView: $e');
      if (!mounted || gen != _gen) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  /// The same scroll view in every state, so in the desktop shell the
  /// page keeps its position object while it loads.
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final d = _detail;
        if (_loading || _failed || d == null) {
          return DesktopPageScrollView.message(child: _buildMessage(context));
        }
        return _buildLoaded(
          context,
          d,
          _hPadFor(constraints.maxWidth),
          wide: useWideTable(context, constraints.maxWidth),
        );
      },
    );
  }

  /// The loading, failed and not-found states.
  Widget _buildMessage(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: kRed));
    }
    if (_failed) {
      return ErrorState(
        title: "Couldn't load ${widget.cveId}",
        body: 'Check your connection and try again.',
        onRetry: _load,
      );
    }
    return Center(
      child: Text(
        '${widget.cveId} is not in the catalogue',
        style: TextStyle(color: textSecondaryOf(context)),
      ),
    );
  }

  double _hPadFor(double width) {
    final cap = widget.maxContentWidth;
    if (cap == null || !width.isFinite) return 16;
    return math.max(16.0, (width - cap) / 2);
  }

  /// [wide] ([useWideTable]): AFFECTED PRODUCTS is a table; otherwise,
  /// two-line rows.
  Widget _buildLoaded(
    BuildContext context,
    CveDetail d,
    double hPad, {
    required bool wide,
  }) {
    final description = d.record.description?.trim();
    return DesktopPageScrollView.list(
      padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 32),
      children: [
        _Header(key: const ValueKey('cve-detail-header'), record: d.record),
        const SizedBox(height: 24),
        _Facts(key: const ValueKey('cve-detail-facts'), record: d.record),
        if (description != null && description.isNotEmpty) ...[
          const SizedBox(height: 24),
          _ExpandableText(
            description,
            key: const ValueKey('cve-detail-description'),
          ),
        ],
        const SizedBox(height: 24),
        _sectionLabel(context, 'AFFECTED PRODUCTS'),
        if (d.streams.isEmpty) ...[
          const SizedBox(height: 8),
          Text(
            'No product status recorded.',
            style: _reading(textSecondaryOf(context)),
          ),
        ] else
          for (final family in groupStreams(d.streams))
            _FamilySection(group: family, advisories: d.advisories, wide: wide),
        Column(
          key: const ValueKey('cve-detail-links'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 24),
            _sectionLabel(context, 'LINKS'),
            const SizedBox(height: 4),
            _LinkRow(
              label: 'Red Hat CVE page',
              onTap: () => _open(redHatCveUrl(d.record.cveId)),
            ),
            _LinkRow(
              label: 'VEX data',
              onTap: () =>
                  _open(vexDataUrl(d.record.cveId, year: d.record.cveYear)),
            ),
          ],
        ),
      ],
    );
  }
}

/// The detail page's one label style: AFFECTED PRODUCTS, LINKS and every
/// facts label. Callers pass the text already upper-cased.
///
/// The page runs on three sizes: 16 for the title only, 13 for all reading
/// text, 11 for labels only; weights are w400 and w600, nothing else.
TextStyle cveDetailLabelStyle(BuildContext context) => TextStyle(
  fontFamily: kFontSans,
  fontSize: 11,
  fontWeight: FontWeight.w600,
  letterSpacing: 1.5,
  color: textSecondaryOf(context),
);

/// Reading text: sans 13 w400.
TextStyle _reading(Color color) => TextStyle(
  fontFamily: kFontSans,
  fontSize: 13,
  fontWeight: FontWeight.w400,
  color: color,
);

/// Identifiers (the CVE id, the CVSS vector): mono 13 w400.
TextStyle _mono(Color color) => TextStyle(
  fontFamily: kFontMono,
  fontSize: 13,
  fontWeight: FontWeight.w400,
  color: color,
);

Widget _sectionLabel(BuildContext context, String text) =>
    Text(text, style: cveDetailLabelStyle(context));

class _Header extends StatelessWidget {
  final CveRecord record;
  const _Header({super.key, required this.record});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectableText(
          record.cveId,
          key: const ValueKey('cve-detail-id'),
          style: _mono(textSecondaryOf(context)),
        ),
        const SizedBox(height: 8),
        Text(
          record.title,
          key: const ValueKey('cve-detail-title'),
          style: TextStyle(
            fontFamily: kFontSans,
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: textPrimaryOf(context),
            height: 1.35,
          ),
        ),
      ],
    );
  }
}

/// The facts labels, in display order. Every label slot reserves all of
/// them, so the label column is the widest label's width by layout.
const List<String> kCveFactLabels = [
  'SEVERITY',
  'CVSS',
  'FIX STATUS',
  'CWE',
  'PUBLISHED',
  'MODIFIED',
];

/// "High" from [CveSeverity.high]: the bucket name in title case.
String _titleCase(String word) =>
    word.isEmpty ? word : word[0].toUpperCase() + word.substring(1);

/// One row per fact: a label column, then the value.
///
/// A fact whose data is null is omitted, except SEVERITY, which reads
/// "Not rated" (never a guessed severity). Severity and status colours
/// appear only as a [CveDot]; the words are in theme text colours.
class _Facts extends StatelessWidget {
  final CveRecord record;
  const _Facts({super.key, required this.record});

  @override
  Widget build(BuildContext context) {
    final r = record;
    final primary = textPrimaryOf(context);
    final secondary = textSecondaryOf(context);
    final rows = <Widget>[
      _FactRow(
        label: 'SEVERITY',
        value: _severity(context, primary, secondary),
      ),
      if (r.cvssScore != null)
        _FactRow(
          label: 'CVSS',
          value: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              CveRowAnchor(
                child: Text(
                  r.cvssScore!.toStringAsFixed(1),
                  key: const ValueKey('cve-fact-cvss-score'),
                  style: _reading(primary),
                ),
              ),
              if (r.cvssVector != null)
                CveRowAnchor(
                  child: SelectableText(
                    r.cvssVector!,
                    key: const ValueKey('cve-fact-cvss-vector'),
                    style: _mono(secondary),
                  ),
                ),
            ],
          ),
        ),
      if (r.fixStatus != null)
        _FactRow(
          label: 'FIX STATUS',
          value: CveRowAnchor(
            child: Row(
              children: [
                CveDot(r.fixStatus!.colorOf(context)),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    r.fixStatus!.label,
                    key: const ValueKey('cve-fact-fix-text'),
                    style: _reading(primary),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (r.cwe != null) _textFact('CWE', r.cwe!, primary),
      if (r.publicDate != null)
        _textFact('PUBLISHED', formatCveDate(r.publicDate!), primary),
      _textFact('MODIFIED', formatCveDate(r.vexModified), primary),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          rows[i],
        ],
      ],
    );
  }

  Widget _textFact(String label, String text, Color color) => _FactRow(
    label: label,
    value: CveRowAnchor(child: Text(text, style: _reading(color))),
  );

  Widget _severity(BuildContext context, Color primary, Color secondary) {
    final sev = record.severity;
    if (sev == null) {
      return CveRowAnchor(
        child: Text(
          'Not rated',
          key: const ValueKey('cve-fact-severity-text'),
          style: _reading(secondary),
        ),
      );
    }
    final bucket = _titleCase(sev.name);
    final word = record.severityWord?.trim().toLowerCase();
    // Red Hat's own word, when it differs from the bucket's name:
    // important → High, moderate → Medium.
    final own = (word != null && word.isNotEmpty && word != sev.name)
        ? _titleCase(word)
        : null;
    return CveRowAnchor(
      child: Row(
        children: [
          CveDot(sev.color),
          const SizedBox(width: 8),
          Flexible(
            child: Text.rich(
              key: const ValueKey('cve-fact-severity-text'),
              TextSpan(
                style: _reading(primary),
                children: [
                  TextSpan(text: bucket),
                  if (own != null)
                    TextSpan(
                      text: ' · $own',
                      style: TextStyle(color: secondary),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A label, then its value. The label is centred on the value's first
/// line by layout alone: both sides wrap their first-line widgets in
/// [CveRowAnchor], which reports a box's centre as its baseline, and the
/// row aligns on baselines.
class _FactRow extends StatelessWidget {
  final String label;
  final Widget value;
  const _FactRow({required this.label, required this.value});

  /// Space between the label column and the value.
  static const double gap = 16;

  @override
  Widget build(BuildContext context) {
    final style = cveDetailLabelStyle(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        CveRowAnchor(
          child: Stack(
            key: ValueKey('cve-fact-labelcol-$label'),
            alignment: Alignment.centerLeft,
            children: [
              for (final other in kCveFactLabels)
                if (other != label)
                  Visibility(
                    visible: false,
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    child: Text(other, style: style, softWrap: false),
                  ),
              Text(
                label,
                key: ValueKey('cve-fact-label-$label'),
                style: style,
                softWrap: false,
              ),
            ],
          ),
        ),
        const SizedBox(width: gap),
        Expanded(
          child: KeyedSubtree(
            key: ValueKey('cve-fact-value-$label'),
            child: value,
          ),
        ),
      ],
    );
  }
}

/// Text clamped at [maxLines] with a Show more toggle, offered only when
/// the text really overflows at the current width.
class _ExpandableText extends StatefulWidget {
  final String text;
  static const int maxLines = 6;
  const _ExpandableText(this.text, {super.key});

  @override
  State<_ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<_ExpandableText> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    // One merged style, used by both the overflow measurement and the
    // rendered Text, so the two can never disagree about line breaks.
    final style = DefaultTextStyle.of(
      context,
    ).style.merge(_reading(textSecondaryOf(context)).copyWith(height: 1.5));
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: _ExpandableText.maxLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final overflows = painter.didExceedMaxLines;
        painter.dispose();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.text,
              style: style,
              maxLines: _expanded ? null : _ExpandableText.maxLines,
              overflow: _expanded ? null : TextOverflow.ellipsis,
            ),
            if (overflows)
              TextButton(
                onPressed: () => setState(() => _expanded = !_expanded),
                style: TextButton.styleFrom(
                  foregroundColor: linkOf(context),
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 32),
                ),
                // An explicit style: the button's own labelLarge (14 w500,
                // no Plex) would otherwise set the size and family.
                child: Text(
                  _expanded ? 'Show less' : 'Show more',
                  style: TextStyle(
                    fontFamily: kFontSans,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: linkOf(context),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// One family, flat: 16dp, the family name, 8dp, a divider, then (wide)
/// the column header and the rows. A product sub-heading shows above a
/// product's rows when the family has several products, or when the one
/// product is named differently from the family and has versions.
class _FamilySection extends StatelessWidget {
  final CveFamilyGroup group;
  final Map<String, RhAdvisory> advisories;
  final bool wide;
  const _FamilySection({
    required this.group,
    required this.advisories,
    required this.wide,
  });

  @override
  Widget build(BuildContext context) {
    final showProduct = group.products.length > 1;
    // Every version label in the family: the VERSION column reserves them
    // all, so every row and the header share one column width.
    final versions = [
      for (final p in group.products)
        for (final s in p.streams) streamDisplayLabel(s, p.streams),
    ];
    final lastStream = group.products.last.streams.last;
    final heading = TextStyle(
      fontFamily: kFontSans,
      fontSize: 13,
      fontWeight: FontWeight.w600,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        Text(
          group.family,
          style: heading.copyWith(color: textPrimaryOf(context)),
        ),
        const SizedBox(height: 8),
        Container(height: 1, color: borderOf(context)),
        if (wide)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: _StreamTableLine.header(versionReserve: versions),
          ),
        for (final p in group.products) ...[
          if (showProduct ||
              (p.product != group.family &&
                  p.streams.any((s) => s.stream.isNotEmpty)))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                p.product,
                style: heading.copyWith(color: textSecondaryOf(context)),
              ),
            ),
          for (final s in p.streams)
            CveStreamRow(
              stream: s,
              siblings: p.streams,
              advisories: advisories,
              wide: wide,
              versionReserve: versions,
              last: identical(s, lastStream),
            ),
        ],
      ],
    );
  }
}

/// The desktop table's one layout, shared by the header and the rows (the
/// way `_CveTableLine` serves the CVE list), so the header words sit in the
/// row columns by construction:
///
/// VERSION | 24 | STATUS | 24 | FIXED IN | 24 | ADVISORY
///
/// VERSION and STATUS are [CveFixedColumn]s, as wide as their widest
/// reserve (the header word, every version label in the family, every
/// status cell). FIXED IN and ADVISORY share what is left, flex 1 each,
/// and wrap. Cells align on their first line: every first-line widget is
/// a [CveRowAnchor] and the row aligns on baselines.
class _StreamTableLine extends StatelessWidget {
  final List<String> versionReserve;
  final Widget? version;
  final Widget? status;
  final Widget? fixedIn;
  final Widget? advisory;

  /// Span mode: an empty VERSION column, then [span] across the rest, so
  /// it starts at the STATUS column's left edge.
  final Widget? span;

  /// 'cve-detail-col' (rows) or 'cve-detail-header' (the header).
  final String keyPrefix;

  static const double gap = 24;

  /// The VERSION column is as wide as its widest reserve, but never wider
  /// than this fraction of the line. An unversioned stream shows its
  /// product name, up to 70 characters (~550dp in mono 13), which would
  /// otherwise squeeze FIXED IN and ADVISORY to nothing or overflow. Every
  /// line of a family gets the same width, so the cap keeps the columns
  /// aligned; a longer label wraps inside the column.
  static const double versionMaxFraction = 0.3;

  const _StreamTableLine({
    required this.versionReserve,
    required this.version,
    required this.status,
    required this.fixedIn,
    required this.advisory,
  }) : span = null,
       keyPrefix = 'cve-detail-col';

  const _StreamTableLine.span({
    required this.versionReserve,
    required Widget child,
  }) : span = child,
       version = null,
       status = null,
       fixedIn = null,
       advisory = null,
       keyPrefix = 'cve-detail-span';

  const _StreamTableLine.header({required this.versionReserve})
    : span = null,
      version = const CveRowAnchor(child: _HeaderWord('VERSION')),
      status = const CveRowAnchor(child: _HeaderWord('STATUS')),
      fixedIn = const CveRowAnchor(child: _HeaderWord('FIXED IN')),
      advisory = const CveRowAnchor(child: _HeaderWord('ADVISORY')),
      keyPrefix = 'cve-detail-header';

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) =>
          _line(context, constraints.maxWidth * versionMaxFraction),
    );
  }

  Widget _line(BuildContext context, double versionCap) {
    final label = cveDetailLabelStyle(context);
    final mono = _mono(textPrimaryOf(context));
    // The reserves hide their baselines, so each fixed column's baseline
    // is its visible cell's anchor alone.
    final versionCol = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: versionCap),
      child: CveFixedColumn(
        key: ValueKey('$keyPrefix-version'),
        alignment: AlignmentDirectional.topStart,
        reserve: [
          _NoBaseline(child: Text('VERSION', style: label, softWrap: false)),
          for (final v in versionReserve)
            _NoBaseline(child: Text(v, style: mono, softWrap: false)),
        ],
        child: version,
      ),
    );
    final sp = span;
    if (sp != null) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          versionCol,
          const SizedBox(width: gap),
          Expanded(
            child: KeyedSubtree(key: ValueKey('$keyPrefix-rest'), child: sp),
          ),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        versionCol,
        const SizedBox(width: gap),
        CveFixedColumn(
          key: ValueKey('$keyPrefix-status'),
          alignment: AlignmentDirectional.topStart,
          reserve: [
            _NoBaseline(child: Text('STATUS', style: label, softWrap: false)),
            for (final st in CveStreamState.values)
              _NoBaseline(child: _StatusCell(st)),
          ],
          child: status,
        ),
        const SizedBox(width: gap),
        Expanded(
          child: SizedBox(
            key: ValueKey('$keyPrefix-fixedin'),
            child: fixedIn ?? const SizedBox.shrink(),
          ),
        ),
        const SizedBox(width: gap),
        Expanded(
          child: SizedBox(
            key: ValueKey('$keyPrefix-advisory'),
            child: advisory ?? const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }
}

/// Reports no baseline, so a reserve copy in a [CveFixedColumn] never
/// decides where the column sits in a baseline-aligned row.
class _NoBaseline extends SingleChildRenderObjectWidget {
  const _NoBaseline({super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderNoBaseline();
}

class _RenderNoBaseline extends RenderProxyBox {
  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => null;

  @override
  double? computeDryBaseline(BoxConstraints constraints, TextBaseline b) =>
      null;
}

/// Like [CveRowAnchor], but for a [Text] that may wrap: reports the centre
/// of the text's first line as its baseline (from the paragraph's own
/// caret metrics), so a wrapped version label still centres the row's
/// other cells on its first line. Falls back to the box's centre.
class _FirstLineAnchor extends SingleChildRenderObjectWidget {
  const _FirstLineAnchor({super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFirstLineAnchor();
}

class _RenderFirstLineAnchor extends RenderProxyBox {
  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    if (!hasSize) return null;
    final c = child;
    if (c is RenderParagraph) {
      const start = TextPosition(offset: 0);
      final top = c.getOffsetForCaret(start, Rect.zero).dy;
      final height = c.getFullHeightForCaret(start);
      return top + height / 2;
    }
    return size.height / 2;
  }

  @override
  double? computeDryBaseline(BoxConstraints constraints, TextBaseline b) {
    final c = child;
    if (c == null) return null;
    return c.getDryLayout(constraints).height / 2;
  }
}

class _HeaderWord extends StatelessWidget {
  final String text;
  const _HeaderWord(this.text);

  @override
  Widget build(BuildContext context) =>
      Text(text, style: cveDetailLabelStyle(context), softWrap: false);
}

/// A stream's status: a [CveDot] in the state's colour, 6dp, then the
/// label in the theme's primary text colour (the colour is a 3:1 mark,
/// never text). One semantics node, "Status: Fixed"; the dot and the
/// visible label are excluded so it is read once.
class _StatusCell extends StatelessWidget {
  final CveStreamState state;
  const _StatusCell(this.state);

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: 'Status: ${state.label}',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CveDot(state.colorOf(context), size: 8),
          const SizedBox(width: 6),
          Text(
            state.label,
            style: _reading(textPrimaryOf(context)),
            softWrap: false,
          ),
        ],
      ),
    );
  }
}

/// One advisory id, its own tap target (at least 32dp tall), opening the
/// errata page. Mono 13 in [linkOf], no underline.
class _AdvisoryLink extends StatelessWidget {
  final String id;
  final RhAdvisory? advisory;
  const _AdvisoryLink(this.id, this.advisory);

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: ValueKey('cve-detail-advisory-$id'),
      onTap: () => _open(advisoryUrl(id)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 32),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            widthFactor: 1,
            child: Text(
              advisoryText(id, advisory),
              style: _mono(linkOf(context)),
            ),
          ),
        ),
      ),
    );
  }
}

/// How [kWholeProductComponent] reads in a stream's component list.
const String kEntireProductLabel = 'Entire product';

/// Whether [component] is fixed in stream [s]. Exactly two outcomes.
///
/// The scraper (`_to_stream_status` in scraper/sources/vex/parser.py) sets
/// `components = fixed ∪ unfixed` and `fixed_components = fixed − unfixed`:
/// a component with one unfixed build in the stream is not fixed. A stream
/// is `fixed` exactly when nothing is unfixed, so then every component is.
/// Otherwise a component is fixed only if [CveStreamStatus.fixedComponents]
/// lists it. Won't fix and Under investigation are stream-level states and
/// are never attributed to a single component.
bool componentIsFixed(CveStreamStatus s, String component) {
  if (s.status == CveStreamState.fixed) return true;
  return s.fixedComponents.contains(component);
}

/// A stream's components in display order, each with [componentIsFixed]:
/// not fixed first, then fixed, alphabetical within each group, then
/// [kWholeProductComponent] last whatever its status. Only
/// [CveStreamStatus.components] is iterated, so a `fixedComponents` entry
/// that is not a component is ignored.
List<(String, bool)> orderedComponents(CveStreamStatus s) {
  final named = namedComponents(s.components);
  final notFixed = [
    for (final c in named)
      if (!componentIsFixed(s, c)) c,
  ]..sort();
  final fixed = [
    for (final c in named)
      if (componentIsFixed(s, c)) c,
  ]..sort();
  return [
    for (final c in notFixed) (c, false),
    for (final c in fixed) (c, true),
    if (s.components.contains(kWholeProductComponent))
      (kWholeProductComponent, componentIsFixed(s, kWholeProductComponent)),
  ];
}

/// The collapsed components toggle: "12 components · 3 not fixed",
/// "12 components + entire product · all fixed". The not-fixed count
/// includes the whole-product row.
String componentToggleText(CveStreamStatus s) {
  final entries = orderedComponents(s);
  final wholeProduct = s.components.contains(kWholeProductComponent);
  final named = entries.length - (wholeProduct ? 1 : 0);
  final notFixed = entries.where((e) => !e.$2).length;
  return '$named components'
      '${wholeProduct ? ' + entire product' : ''}'
      ' · ${notFixed == 0 ? 'all fixed' : '$notFixed not fixed'}';
}

String _componentStatusLabel(bool fixed) => fixed ? 'Fixed' : 'Not fixed';

/// A component's status: a [CveDot] in the fix-light green or red, 6dp,
/// then "Fixed" / "Not fixed" in the primary text colour.
class _ComponentStatus extends StatelessWidget {
  final bool fixed;
  const _ComponentStatus(this.fixed);

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CveDot(
          (fixed ? CveFixStatus.full : CveFixStatus.none).colorOf(context),
          size: 8,
        ),
        const SizedBox(width: 6),
        Text(
          _componentStatusLabel(fixed),
          style: _reading(textPrimaryOf(context)),
          softWrap: false,
        ),
      ],
    );
  }
}

/// One component row: the name (mono 13, secondary, wrapping, never
/// ellipsised; the whole-product marker is "Entire product" in sans
/// italic), 12dp, then its status in a [CveFixedColumn] reserving both
/// labels, at the line's right edge, so every status shares a left edge.
/// The status centres on the name's first line. One semantics node,
/// "`name`: Fixed" (or "Entire product: Not fixed").
class _ComponentRow extends StatelessWidget {
  final String component;
  final bool fixed;
  const _ComponentRow(this.component, this.fixed);

  @override
  Widget build(BuildContext context) {
    final secondary = textSecondaryOf(context);
    final whole = component == kWholeProductComponent;
    final name = whole ? kEntireProductLabel : component;
    return Semantics(
      container: true,
      label: '$name: ${_componentStatusLabel(fixed)}',
      excludeSemantics: true,
      child: Padding(
        key: const ValueKey('cve-detail-component'),
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: _FirstLineAnchor(
                child: Text(
                  name,
                  key: const ValueKey('cve-detail-component-name'),
                  style: whole
                      ? _reading(
                          secondary,
                        ).copyWith(fontStyle: FontStyle.italic)
                      : _mono(secondary),
                ),
              ),
            ),
            const SizedBox(width: 12),
            CveFixedColumn(
              key: const ValueKey('cve-detail-component-status'),
              alignment: AlignmentDirectional.topStart,
              reserve: const [
                _NoBaseline(child: _ComponentStatus(true)),
                _NoBaseline(child: _ComponentStatus(false)),
              ],
              child: CveRowAnchor(child: _ComponentStatus(fixed)),
            ),
          ],
        ),
      ),
    );
  }
}

/// One stream of the AFFECTED PRODUCTS section.
///
/// **[wide]:** one table line (version | status | fixed in | advisory)
/// through [_StreamTableLine], components below it from the STATUS column.
///
/// **Narrow:** line 1 is the version, 12dp, then the status; line 2, only
/// when there is content, is "Fixed in" plus the versions, " · ", then the
/// advisory links, and it wraps. Components follow at the row's left edge.
///
/// Components are one [_ComponentRow] each (name, then Fixed / Not fixed
/// from [componentIsFixed]); wide, they span from the STATUS column to the
/// line's right edge, narrow, the whole row.
///
/// Either way: 8dp above and below, and a 0.5dp hairline under the row
/// unless it is the family's [last].
class CveStreamRow extends StatefulWidget {
  final CveStreamStatus stream;
  final List<CveStreamStatus> siblings;
  final Map<String, RhAdvisory> advisories;
  final bool wide;

  /// Every version label in the family, for the VERSION column (wide only).
  final List<String> versionReserve;
  final bool last;

  /// Above this many components the list collapses behind a toggle.
  static const int componentCollapseThreshold = 5;

  const CveStreamRow({
    super.key,
    required this.stream,
    required this.siblings,
    required this.advisories,
    this.wide = false,
    this.versionReserve = const [],
    this.last = false,
  });

  @override
  State<CveStreamRow> createState() => _CveStreamRowState();
}

class _CveStreamRowState extends State<CveStreamRow> {
  bool _showComponents = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.stream;
    final primary = textPrimaryOf(context);
    final secondary = textSecondaryOf(context);
    final version = Text(
      streamDisplayLabel(s, widget.siblings),
      style: _mono(primary),
    );
    final links = [
      for (final id in s.advisories) _AdvisoryLink(id, widget.advisories[id]),
    ];
    final components = _components(context);

    final Widget body;
    if (widget.wide) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _StreamTableLine(
            versionReserve: widget.versionReserve,
            version: _FirstLineAnchor(child: version),
            status: CveRowAnchor(child: _StatusCell(s.status)),
            fixedIn: s.fixedIn.isEmpty
                ? null
                : Wrap(
                    spacing: 8,
                    children: [
                      for (var i = 0; i < s.fixedIn.length; i++)
                        CveRowAnchor(
                          child: Text(
                            i < s.fixedIn.length - 1
                                ? '${s.fixedIn[i]},'
                                : s.fixedIn[i],
                            style: _mono(primary),
                          ),
                        ),
                    ],
                  ),
            advisory: links.isEmpty
                ? null
                : Wrap(
                    spacing: 12,
                    children: [for (final l in links) CveRowAnchor(child: l)],
                  ),
          ),
          if (components != null) ...[
            const SizedBox(height: 4),
            _StreamTableLine.span(
              versionReserve: widget.versionReserve,
              child: components,
            ),
          ],
        ],
      );
    } else {
      final hasLine2 = s.fixedIn.isNotEmpty || links.isNotEmpty;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            key: const ValueKey('cve-detail-line1'),
            children: [
              Flexible(child: version),
              const SizedBox(width: 12),
              _StatusCell(s.status),
            ],
          ),
          if (hasLine2) ...[
            const SizedBox(height: 4),
            Wrap(
              key: const ValueKey('cve-detail-line2'),
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (s.fixedIn.isNotEmpty)
                  Text.rich(
                    TextSpan(
                      style: _reading(secondary),
                      children: [
                        const TextSpan(text: 'Fixed in '),
                        TextSpan(
                          text: s.fixedIn.join(', '),
                          style: _mono(primary),
                        ),
                      ],
                    ),
                  ),
                if (s.fixedIn.isNotEmpty && links.isNotEmpty)
                  Text(' · ', style: _reading(secondary)),
                for (var i = 0; i < links.length; i++)
                  Padding(
                    padding: EdgeInsetsDirectional.only(
                      end: i < links.length - 1 ? 12 : 0,
                    ),
                    child: links[i],
                  ),
              ],
            ),
          ],
          if (components != null) ...[const SizedBox(height: 4), components],
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: widget.last
          ? null
          : BoxDecoration(
              border: Border(
                bottom: BorderSide(color: borderOf(context), width: 0.5),
              ),
            ),
      child: body,
    );
  }

  /// The components under the row, one [_ComponentRow] each in
  /// [orderedComponents] order, or null when there are none.
  /// [kWholeProductComponent] is the scraper's "whole product" marker,
  /// never shown raw: it renders as "Entire product", italic, last. Above
  /// [CveStreamRow.componentCollapseThreshold] entries (the marker counts)
  /// the rows sit behind a [componentToggleText] toggle.
  Widget? _components(BuildContext context) {
    final s = widget.stream;
    final secondary = textSecondaryOf(context);
    final entries = orderedComponents(s);
    if (entries.isEmpty) return null;
    final collapse = entries.length > CveStreamRow.componentCollapseThreshold;
    return Column(
      key: const ValueKey('cve-detail-components'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (collapse)
          InkWell(
            key: const ValueKey('cve-detail-components-toggle'),
            onTap: () => setState(() => _showComponents = !_showComponents),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Flexible: the label is long enough to overflow a
                  // narrow pane unconstrained, so it wraps.
                  Flexible(
                    child: Text(
                      componentToggleText(s),
                      style: _reading(secondary),
                    ),
                  ),
                  Icon(
                    _showComponents ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: secondary,
                  ),
                ],
              ),
            ),
          ),
        if (!collapse || _showComponents)
          for (final (c, fixed) in entries) _ComponentRow(c, fixed),
      ],
    );
  }
}

class _LinkRow extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _LinkRow({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      key: ValueKey('cve-detail-link-$label'),
      constraints: const BoxConstraints(minHeight: 40),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Icon(
                Icons.open_in_new,
                size: 16,
                color: textSecondaryOf(context),
              ),
              const SizedBox(width: 8),
              Flexible(child: Text(label, style: _reading(linkOf(context)))),
            ],
          ),
        ),
      ),
    );
  }
}
