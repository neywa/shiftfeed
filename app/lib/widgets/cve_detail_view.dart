import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/cve_fix_status.dart';
import '../models/cve_record.dart';
import '../repositories/article_repository.dart' show RepoException;
import '../repositories/cve_repository.dart';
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

/// Groups stream rows by family, then product, keeping the order the rows
/// arrived in for families and products and sorting versions numerically.
List<CveFamilyGroup> groupStreams(List<CveStreamStatus> streams) {
  final families = <String, Map<String, List<CveStreamStatus>>>{};
  for (final s in streams) {
    families
        .putIfAbsent(s.family, () => {})
        .putIfAbsent(s.product, () => [])
        .add(s);
  }
  return [
    for (final f in families.entries)
      CveFamilyGroup(f.key, [
        for (final p in f.value.entries)
          CveProductGroup(p.key, [...p.value]..sort(_compareStreams)),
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
  /// so "Fixed" here and "Fixed" on the row are the same green.
  Color colorOf(BuildContext context) => switch (this) {
    CveStreamState.fixed => CveFixStatus.full.colorOf(context),
    CveStreamState.affected => CveFixStatus.none.colorOf(context),
    CveStreamState.investigating => CveFixStatus.partial.colorOf(context),
    CveStreamState.willNotFix => textMutedOf(context),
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

  @override
  Widget build(BuildContext context) {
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
    final d = _detail;
    if (d == null) {
      return Center(
        child: Text(
          '${widget.cveId} is not in the catalogue',
          style: TextStyle(color: textSecondaryOf(context)),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) =>
          _buildLoaded(context, d, _hPadFor(constraints.maxWidth)),
    );
  }

  double _hPadFor(double width) {
    final cap = widget.maxContentWidth;
    if (cap == null || !width.isFinite) return 16;
    return math.max(16.0, (width - cap) / 2);
  }

  Widget _buildLoaded(BuildContext context, CveDetail d, double hPad) {
    final description = d.record.description?.trim();
    return ListView(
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
        const SizedBox(height: 8),
        if (d.streams.isEmpty)
          Text(
            'No product status recorded.',
            style: AppTextStyles.caption.copyWith(color: textMutedOf(context)),
          )
        else
          for (final family in groupStreams(d.streams))
            _FamilySection(group: family, advisories: d.advisories),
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

class _FamilySection extends StatelessWidget {
  final CveFamilyGroup group;
  final Map<String, RhAdvisory> advisories;
  const _FamilySection({required this.group, required this.advisories});

  @override
  Widget build(BuildContext context) {
    final primary = textPrimaryOf(context);
    final showProduct = group.products.length > 1;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: surfaceOf(context),
        border: Border.all(color: borderOf(context), width: 0.5),
        borderRadius: BorderRadius.circular(6),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            group.family,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: primary,
            ),
          ),
          for (final p in group.products) ...[
            if (showProduct ||
                (p.streams.first.productLabel != group.family &&
                    p.streams.any((s) => s.stream.isNotEmpty))) ...[
              const SizedBox(height: 8),
              Text(
                p.streams.first.productLabel,
                style: AppTextStyles.caption.copyWith(
                  color: textSecondaryOf(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            for (final s in p.streams)
              CveStreamLine(
                stream: s,
                siblings: p.streams,
                advisories: advisories,
              ),
          ],
        ],
      ),
    );
  }
}

/// How [kWholeProductComponent] reads in a stream's component list.
const String kEntireProductLabel = 'Entire product';

/// One stream: version label, status chip, fixed versions, advisories and
/// components.
class CveStreamLine extends StatefulWidget {
  final CveStreamStatus stream;
  final List<CveStreamStatus> siblings;
  final Map<String, RhAdvisory> advisories;

  /// Above this many components the list collapses behind a toggle.
  static const int componentCollapseThreshold = 5;

  const CveStreamLine({
    super.key,
    required this.stream,
    required this.siblings,
    required this.advisories,
  });

  @override
  State<CveStreamLine> createState() => _CveStreamLineState();
}

class _CveStreamLineState extends State<CveStreamLine> {
  bool _showComponents = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.stream;
    final primary = textPrimaryOf(context);
    final muted = textMutedOf(context);
    final caption = AppTextStyles.caption.copyWith(
      color: textSecondaryOf(context),
    );
    // kWholeProductComponent is the scraper's "whole product" marker, never
    // shown raw: it renders as "Entire product", muted italic, last.
    final named = namedComponents(s.components);
    final wholeProduct = s.components.contains(kWholeProductComponent);
    final entryCount = named.length + (wholeProduct ? 1 : 0);
    final collapse = entryCount > CveStreamLine.componentCollapseThreshold;
    final componentStyle = AppTextStyles.technicalLabel.copyWith(
      color: muted,
      fontSize: 11,
      fontWeight: FontWeight.w400,
    );

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                streamDisplayLabel(s, widget.siblings),
                style: AppTextStyles.technicalLabel.copyWith(color: primary),
              ),
              _StatusChip(s.status),
              if (s.fixedIn.isNotEmpty)
                Text('Fixed in ${s.fixedIn.join(', ')}', style: caption),
            ],
          ),
          if (s.advisories.isNotEmpty)
            Wrap(
              spacing: 12,
              children: [
                for (final id in s.advisories)
                  InkWell(
                    onTap: () => _open(advisoryUrl(id)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        advisoryText(id, widget.advisories[id]),
                        style: AppTextStyles.technicalLabel.copyWith(
                          color: linkOf(context),
                          fontSize: 11,
                          decoration: TextDecoration.underline,
                          decorationColor: linkOf(context),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          if (entryCount > 0) ...[
            if (collapse)
              InkWell(
                onTap: () => setState(() => _showComponents = !_showComponents),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Flexible: the "+ entire product" label is long
                      // enough to overflow a narrow pane unconstrained.
                      Flexible(
                        child: Text(
                          wholeProduct
                              ? '${named.length} components + entire product'
                              : '${named.length} components',
                          style: caption,
                        ),
                      ),
                      Icon(
                        _showComponents ? Icons.expand_less : Icons.expand_more,
                        size: 16,
                        color: muted,
                      ),
                    ],
                  ),
                ),
              ),
            if (!collapse || _showComponents)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text.rich(
                  TextSpan(
                    style: componentStyle,
                    children: [
                      TextSpan(text: named.join(', ')),
                      if (wholeProduct) ...[
                        if (named.isNotEmpty) const TextSpan(text: ', '),
                        TextSpan(
                          text: kEntireProductLabel,
                          style: const TextStyle(fontStyle: FontStyle.italic),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// A non-interactive status chip: a tinted fill, a dot, and the label in
/// the theme's primary text colour (never the status colour, which is
/// tuned as a 3:1 mark and not as text).
class _StatusChip extends StatelessWidget {
  final CveStreamState state;
  const _StatusChip(this.state);

  @override
  Widget build(BuildContext context) {
    final color = state.colorOf(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        border: Border.all(color: color, width: 0.5),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CveDot(color, size: 6),
          const SizedBox(width: 4),
          Text(
            state.label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: textPrimaryOf(context),
            ),
          ),
        ],
      ),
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
