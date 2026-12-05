import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/cve_fix_status.dart';
import '../models/cve_record.dart';
import '../repositories/article_repository.dart' show RepoException;
import '../repositories/cve_repository.dart';
import '../theme/app_theme.dart';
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
    return ListView(
      padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 32),
      children: [
        _Header(record: d.record),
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
    );
  }
}

Widget _sectionLabel(BuildContext context, String text) => Text(
  text,
  style: AppTextStyles.sectionLabel.copyWith(
    color: textSecondaryOf(context),
    fontWeight: FontWeight.w700,
  ),
);

class _Header extends StatelessWidget {
  final CveRecord record;
  const _Header({required this.record});

  @override
  Widget build(BuildContext context) {
    final primary = textPrimaryOf(context);
    final muted = textMutedOf(context);
    final caption = AppTextStyles.caption.copyWith(
      color: textSecondaryOf(context),
    );
    final r = record;

    final facts = <String>[
      if (r.cwe != null) r.cwe!,
      if (r.publicDate != null) 'Published ${formatCveDate(r.publicDate!)}',
      'Last modified ${formatCveDate(r.vexModified)}',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SelectableText(
              r.cveId,
              style: AppTextStyles.technicalLabel.copyWith(
                color: primary,
                fontSize: 16,
              ),
            ),
            if (r.severity != null) CveSeverityBadge(r.severity!),
            if (r.fixStatus != null) CveFixLight(r.fixStatus!),
          ],
        ),
        if (r.cvssScore != null) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              CveBadge(
                label: 'CVSS ${r.cvssScore!.toStringAsFixed(1)}',
                color: primary,
              ),
              if (r.cvssVector != null)
                SelectableText(
                  r.cvssVector!,
                  style: AppTextStyles.technicalLabel.copyWith(
                    color: muted,
                    fontSize: 11,
                  ),
                ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        Text(facts.join(' · '), style: caption),
        const SizedBox(height: 12),
        Text(
          r.title,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: primary,
            height: 1.35,
          ),
        ),
        if (r.description != null && r.description!.trim().isNotEmpty) ...[
          const SizedBox(height: 8),
          _ExpandableText(r.description!.trim()),
        ],
      ],
    );
  }
}

/// Text clamped at [maxLines] with a Show more toggle, offered only when
/// the text really overflows at the current width.
class _ExpandableText extends StatefulWidget {
  final String text;
  static const int maxLines = 6;
  const _ExpandableText(this.text);

  @override
  State<_ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<_ExpandableText> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(
      TextStyle(fontSize: 13, height: 1.45, color: textSecondaryOf(context)),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: _ExpandableText.maxLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final overflows = painter.didExceedMaxLines;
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
                child: Text(_expanded ? 'Show less' : 'Show more'),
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
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Icon(Icons.open_in_new, size: 16, color: textSecondaryOf(context)),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(fontSize: 13, color: textPrimaryOf(context)),
            ),
          ],
        ),
      ),
    );
  }
}
