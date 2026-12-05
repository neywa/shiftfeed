import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../models/cve_fix_status.dart';
import '../repositories/cve_repository.dart' show CveFacet;
import '../theme/app_theme.dart';
import 'cve_record_row.dart' show CveDot;
import 'filter_pill.dart';

/// The CVE filters that live in the sheet on mobile and inline on desktop:
/// everything except severity, which keeps its own row of pills.
@immutable
class CveFilterSelection {
  final Set<CveFixStatus> fixStatuses;
  final Set<String> families;
  final Set<String> components;

  /// Default false: RHCOS-only CVEs are shown unless the user hides them.
  final bool hideNodeOsOnly;

  const CveFilterSelection({
    this.fixStatuses = const {},
    this.families = const {},
    this.components = const {},
    this.hideNodeOsOnly = false,
  });

  /// How many filters are active, for the Filters button's count.
  /// Each selected value counts once, and the RHCOS switch counts as one.
  int get activeCount =>
      fixStatuses.length +
      families.length +
      components.length +
      (hideNodeOsOnly ? 1 : 0);

  bool get isEmpty => activeCount == 0;

  /// The filters behind desktop's "More filters" toggle. That is the same set
  /// the mobile sheet holds (fix status, family, component, RHCOS), so it is
  /// [activeCount]: one definition, so the two counts can't drift and nothing
  /// is counted twice.
  int get moreCount => activeCount;

  CveFilterSelection copyWith({
    Set<CveFixStatus>? fixStatuses,
    Set<String>? families,
    Set<String>? components,
    bool? hideNodeOsOnly,
  }) => CveFilterSelection(
    fixStatuses: fixStatuses ?? this.fixStatuses,
    families: families ?? this.families,
    components: components ?? this.components,
    hideNodeOsOnly: hideNodeOsOnly ?? this.hideNodeOsOnly,
  );

  @override
  bool operator ==(Object other) =>
      other is CveFilterSelection &&
      setEquals(other.fixStatuses, fixStatuses) &&
      setEquals(other.families, families) &&
      setEquals(other.components, components) &&
      other.hideNodeOsOnly == hideNodeOsOnly;

  @override
  int get hashCode => Object.hash(
    Object.hashAllUnordered(fixStatuses),
    Object.hashAllUnordered(families),
    Object.hashAllUnordered(components),
    hideNodeOsOnly,
  );
}

/// Returns a copy of [set] with [value] toggled.
Set<T> _toggled<T>(Set<T> set, T value) {
  final next = {...set};
  if (!next.remove(value)) next.add(value);
  return next;
}

/// The fix-status pills, one per [CveFixStatus], with no heading. Used only
/// by [CveFilterPanel]: under its FIX STATUS heading in the mobile sheet, and
/// as the first labelled row of desktop's MORE FILTERS panel. Each pill sits
/// in a [CveRowAnchor], like the family pills, so a labelled row centres its
/// label on the first line of pills.
///
/// Selected, a pill fills with the status's OWN colour
/// ([CveFixStatus.selectedFillOf]; never the default red, which made
/// "Fixed" read as an alarm), and the label and dot take [onAccent] of
/// that fill, >= 4.5:1 in both themes. The dot keeps a ring so it still
/// reads as a mark on the solid fill. Unselected, the dot is
/// [CveFixStatus.colorOf], tuned for 3:1 against the surface.
class CveFixStatusPills extends StatelessWidget {
  final CveFilterSelection selection;
  final ValueChanged<CveFilterSelection> onChanged;

  const CveFixStatusPills({
    super.key,
    required this.selection,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [for (final s in CveFixStatus.values) _pill(context, s)],
    );
  }

  Widget _pill(BuildContext context, CveFixStatus s) {
    final sel = selection;
    final selected = sel.fixStatuses.contains(s);
    final fill = s.selectedFillOf(context);
    final fg = onAccent(fill);
    return CveRowAnchor(
      child: FilterPill(
        label: s.label.toUpperCase(),
        selected: selected,
        selectedColor: fill,
        leading: CveDot(
          selected ? fg : s.colorOf(context),
          ring: selected ? fg : null,
        ),
        onTap: () =>
            onChanged(sel.copyWith(fixStatuses: _toggled(sel.fixStatuses, s))),
      ),
    );
  }
}

/// Lays out one [CveFilterPanel] section: [label] beside [child]. A null
/// [label] means the section has no label of its own and sits on the pill
/// axis, after a blank label slot.
///
/// [announceLabel] false keeps the visible label out of the semantics tree,
/// for a control that carries its own Semantics label (the RHCOS switch):
/// otherwise a screen reader reads the row's label and then the control's.
/// Implementations default it to true.
typedef CveSectionBuilder =
    Widget Function(String? label, Widget child, {bool announceLabel});

/// Reports its child's vertical centre as its alphabetic baseline.
///
/// A labelled row whose control is taller than a pill (the 40-48dp
/// component search field) can't centre its pill-high label with start
/// alignment, and plain baseline alignment is ~1dp off, because the label
/// (11px) and the field's text (13px) differ in size. Wrapping both the
/// label slot and each first-line control in an anchor, inside a
/// baseline-aligned Row, centres the label on the control's first line by
/// layout alone: [Wrap] reports its highest child baseline and a [Column]
/// its first, so the anchor of the first line wins, and nothing below it
/// (suggestions, a second run of pills) moves the label.
///
/// Harmless where no parent aligns on baselines, as in the mobile sheet.
class CveRowAnchor extends SingleChildRenderObjectWidget {
  const CveRowAnchor({super.key, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRowAnchor();
}

class _RenderRowAnchor extends RenderProxyBox {
  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      hasSize ? size.height / 2 : null;

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final c = child;
    if (c == null) return null;
    return c.getDryLayout(constraints).height / 2;
  }
}

/// Fix status, product family, component search and the RHCOS switch.
///
/// Stateless about the selection: every change goes to [onChanged] and the
/// owner passes the new [selection] back. Its own state is only the search
/// field, the debounce timer and the current suggestions.
class CveFilterPanel extends StatefulWidget {
  final CveFilterSelection selection;
  final ValueChanged<CveFilterSelection> onChanged;

  /// Null while loading; an empty list after a failed load.
  final List<CveFacet>? familyFacets;
  final bool familyFacetsFailed;

  final Future<List<CveFacet>> Function(String query) searchComponents;

  /// Which sections to show: fix status first, then the rest. Both the
  /// mobile sheet and desktop's MORE FILTERS panel show both (the defaults).
  final bool showFixStatus;
  final bool showRest;

  /// How the sections are laid out. Null (the mobile sheet): a 9px heading
  /// above each section. The desktop control block passes a builder that
  /// puts FIX STATUS, PRODUCT FAMILY, COMPONENT and HIDE RHCOS-ONLY, in that
  /// order, in its shared label column, as labelled rows like SORT / FILTER.
  /// The sections' first-line controls are wrapped in [CveRowAnchor] so
  /// such a row can centre its label on them.
  ///
  /// With a builder, the rows are also compact: the component search field
  /// and the RHCOS switch are exactly [FilterPill.heightOf] tall, and the
  /// switch drops the tile's title and subtitle (its label is the row's,
  /// the explanation a Tooltip). Without one (the mobile sheet) the field
  /// keeps its 40-48dp touch target and the switch stays a two-line tile.
  final CveSectionBuilder? sectionBuilder;

  /// How long typing must pause before a component search is sent.
  static const Duration debounce = Duration(milliseconds: 300);

  const CveFilterPanel({
    super.key,
    required this.selection,
    required this.onChanged,
    required this.familyFacets,
    required this.searchComponents,
    this.familyFacetsFailed = false,
    this.showFixStatus = true,
    this.showRest = true,
    this.sectionBuilder,
  });

  @override
  State<CveFilterPanel> createState() => _CveFilterPanelState();
}

class _CveFilterPanelState extends State<CveFilterPanel> {
  final TextEditingController _search = TextEditingController();
  Timer? _debounce;
  List<CveFacet> _suggestions = const [];
  int _requestId = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onQueryChanged(String q) {
    _debounce?.cancel();
    if (q.trim().isEmpty) {
      _requestId++;
      setState(() => _suggestions = const []);
      return;
    }
    _debounce = Timer(CveFilterPanel.debounce, () => _runSearch(q));
  }

  Future<void> _runSearch(String q) async {
    final id = ++_requestId;
    try {
      final results = await widget.searchComponents(q);
      // A slower, older response must not overwrite a newer one.
      if (!mounted || id != _requestId) return;
      setState(() => _suggestions = results.take(8).toList());
    } catch (e) {
      debugPrint('CveFilterPanel: component search failed: $e');
      if (!mounted || id != _requestId) return;
      setState(() => _suggestions = const []);
    }
  }

  void _addComponent(String c) {
    _debounce?.cancel();
    _requestId++;
    _search.clear();
    setState(() => _suggestions = const []);
    widget.onChanged(
      widget.selection.copyWith(
        components: {...widget.selection.components, c},
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sel = widget.selection;
    final headingStyle = AppTextStyles.sectionLabel.copyWith(
      color: textSecondaryOf(context),
      fontSize: 9,
      fontWeight: FontWeight.w700,
      letterSpacing: 1.5,
    );

    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(text, style: headingStyle),
    );

    final fixStatus = CveFixStatusPills(
      selection: sel,
      onChanged: widget.onChanged,
    );
    final section = widget.sectionBuilder;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.showFixStatus)
          // Desktop: the panel's first labelled row. Mobile: a heading above.
          if (section != null)
            section('FIX STATUS', fixStatus)
          else ...[
            heading('FIX STATUS'),
            fixStatus,
          ],
        if (widget.showFixStatus && widget.showRest) const SizedBox(height: 16),
        if (widget.showRest) ..._buildRest(sel, heading),
      ],
    );
  }

  List<Widget> _buildRest(
    CveFilterSelection sel,
    Widget Function(String) heading,
  ) {
    final section = widget.sectionBuilder;
    final families = _buildFamilies(sel);
    final component = _buildComponentSearch(sel, compact: section != null);
    if (section != null) {
      return [
        section('PRODUCT FAMILY', families),
        const SizedBox(height: 16),
        section('COMPONENT', component),
        const SizedBox(height: 8),
        // The switch carries its own Semantics label, so the visible row
        // label stays out of the tree: read once, not twice.
        section(
          'HIDE RHCOS-ONLY',
          _buildRhcosSwitch(sel),
          announceLabel: false,
        ),
      ];
    }
    final rhcos = SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(
        'Hide RHCOS-only',
        style: TextStyle(color: textPrimaryOf(context), fontSize: 13),
      ),
      subtitle: Text(
        'CVEs whose only exposure is the node OS',
        style: AppTextStyles.caption.copyWith(color: textMutedOf(context)),
      ),
      value: sel.hideNodeOsOnly,
      activeTrackColor: kRed,
      onChanged: (v) => widget.onChanged(sel.copyWith(hideNodeOsOnly: v)),
    );
    return [
      heading('PRODUCT FAMILY'),
      families,
      const SizedBox(height: 16),
      heading('COMPONENT'),
      component,
      const SizedBox(height: 8),
      rhcos,
    ];
  }

  Widget _buildFamilies(CveFilterSelection sel) {
    final facets = widget.familyFacets;
    if (facets == null) {
      // One placeholder row exactly one pill high, so the controls below
      // don't jump by the spinner/pill difference when the facets land.
      return CveRowAnchor(
        child: SizedBox(
          key: const ValueKey('cve-family-placeholder'),
          height: FilterPill.heightOf(context),
          child: const Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: kRed),
            ),
          ),
        ),
      );
    }
    if (facets.isEmpty) {
      return CveRowAnchor(
        child: Text(
          widget.familyFacetsFailed
              ? "Couldn't load product families"
              : 'No product families yet',
          style: AppTextStyles.caption.copyWith(color: textMutedOf(context)),
        ),
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        // The name only, upper-cased like every other pill's label. Display
        // only: the selection keeps the stored value, because the filter
        // matches cve_records.families by exact string. No CVE count: the
        // pill names a family, it doesn't rank it.
        for (final f in facets)
          CveRowAnchor(
            child: FilterPill(
              label: f.value.toUpperCase(),
              selected: sel.families.contains(f.value),
              onTap: () => widget.onChanged(
                sel.copyWith(families: _toggled(sel.families, f.value)),
              ),
            ),
          ),
      ],
    );
  }

  /// Desktop's one-line RHCOS switch, for the HIDE RHCOS-ONLY row. The box
  /// is exactly [FilterPill.heightOf], measured in its own context (as the
  /// row labels are), and a switch taller than that is scaled down to it,
  /// so the row is pill height like every other. The tile's subtitle lives
  /// on as a Tooltip; the Semantics label stands in for the row label,
  /// which the row keeps out of the tree.
  Widget _buildRhcosSwitch(CveFilterSelection sel) {
    return CveRowAnchor(
      // One merged node: the label, the toggled state and the Tooltip's
      // explanation, so a screen reader gets all three on the switch.
      child: MergeSemantics(
        child: Tooltip(
          message: 'Hide CVEs whose only exposure is the node OS (RHCOS)',
          child: Semantics(
            label: 'Hide RHCOS-only CVEs',
            child: Builder(
              builder: (context) => SizedBox(
                height: FilterPill.heightOf(context),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Switch.adaptive(
                    value: sel.hideNodeOsOnly,
                    activeTrackColor: kRed,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onChanged: (v) =>
                        widget.onChanged(sel.copyWith(hideNodeOsOnly: v)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The search field itself. A non-null [compactHeight] (desktop's
  /// [FilterPill.heightOf]) boxes it at exactly that height.
  ///
  /// The SizedBox alone isn't enough: unless it expands, InputDecorator
  /// sizes its container to its content, so the box would be pill-high but
  /// the border painted at the content's shorter height. Zero vertical
  /// padding plus a prefix icon box of [compactHeight] makes the content,
  /// and so the decorated field, exactly that tall, and centred text puts
  /// the text, hint and cursor on the icon's line at any text scale.
  Widget _searchField({double? compactHeight}) {
    final muted = textMutedOf(context);
    final h = compactHeight;
    OutlineInputBorder outline(Color color) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(6),
      borderSide: BorderSide(color: color),
    );
    final field = TextField(
      controller: _search,
      onChanged: _onQueryChanged,
      style: TextStyle(color: textPrimaryOf(context), fontSize: 13),
      textAlignVertical: h == null ? null : TextAlignVertical.center,
      decoration: InputDecoration(
        isDense: true,
        contentPadding: h == null ? null : EdgeInsets.zero,
        hintText: 'Search components, e.g. kube-apiserver',
        hintStyle: TextStyle(color: muted, fontSize: 13),
        prefixIcon: Icon(Icons.search, size: 18, color: muted),
        prefixIconConstraints: h == null
            ? null
            : BoxConstraints.tightFor(width: h, height: h),
        filled: true,
        fillColor: surface2Of(context),
        border: outline(borderOf(context)),
        enabledBorder: outline(borderOf(context)),
        focusedBorder: outline(kRed),
      ),
    );
    if (h == null) return field;
    return SizedBox(height: h, child: field);
  }

  /// The component search. [compact] (desktop) makes the field exactly
  /// [FilterPill.heightOf] tall; the mobile sheet keeps its taller field,
  /// a touch target a 28dp box would be too small for.
  Widget _buildComponentSearch(
    CveFilterSelection sel, {
    required bool compact,
  }) {
    final muted = textMutedOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (sel.components.isNotEmpty) ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final c in sel.components.toList()..sort())
                // A removal chip, not a selection control: tapping the
                // cross drops the component from the filter.
                CveRowAnchor(
                  child: InputChip(
                    label: Text(
                      c,
                      style: AppTextStyles.technicalLabel.copyWith(
                        color: textPrimaryOf(context),
                        fontSize: 11,
                      ),
                    ),
                    backgroundColor: surface2Of(context),
                    side: BorderSide(color: borderOf(context)),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                    deleteIconColor: textSecondaryOf(context),
                    onDeleted: () => widget.onChanged(
                      sel.copyWith(components: {...sel.components}..remove(c)),
                    ),
                    deleteButtonTooltipMessage: 'Remove $c',
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        CveRowAnchor(
          child: compact
              ? Builder(
                  builder: (context) =>
                      _searchField(compactHeight: FilterPill.heightOf(context)),
                )
              : _searchField(),
        ),
        for (final s in _suggestions)
          ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            title: Text(
              s.value,
              style: AppTextStyles.technicalLabel.copyWith(
                color: textPrimaryOf(context),
              ),
            ),
            trailing: Text(
              '${s.count}',
              style: AppTextStyles.caption.copyWith(color: muted),
            ),
            onTap: () => _addComponent(s.value),
          ),
      ],
    );
  }
}

/// The mobile filter sheet: a [CveFilterPanel] over a local draft.
///
/// Changes apply on close, whichever way it closes (Done, a drag down, or a
/// tap on the barrier), so the list reloads once per visit and never while
/// the user is still choosing.
class CveFilterSheet {
  CveFilterSheet._();

  static Future<CveFilterSelection> show(
    BuildContext context, {
    required CveFilterSelection initial,
    required Future<List<CveFacet>> Function() loadFamilyFacets,
    required Future<List<CveFacet>> Function(String) searchComponents,
  }) async {
    // Held outside the route so a barrier or drag dismissal, which returns
    // null, still hands back the draft.
    var draft = initial;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: surfaceOf(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      // The keyboard inset pads the sheet, not the list inside it. Padding
      // the list left its viewport running behind the keyboard, so a
      // focused component search counted as on screen and was never
      // scrolled into view (seen on the S22 Ultra). With the sheet itself
      // ending above the keyboard, EditableText's showOnScreen scrolls it.
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: _SheetBody(
          initial: initial,
          loadFamilyFacets: loadFamilyFacets,
          searchComponents: searchComponents,
          onChanged: (s) => draft = s,
        ),
      ),
    );
    return draft;
  }
}

class _SheetBody extends StatefulWidget {
  final CveFilterSelection initial;
  final Future<List<CveFacet>> Function() loadFamilyFacets;
  final Future<List<CveFacet>> Function(String) searchComponents;
  final ValueChanged<CveFilterSelection> onChanged;

  const _SheetBody({
    required this.initial,
    required this.loadFamilyFacets,
    required this.searchComponents,
    required this.onChanged,
  });

  @override
  State<_SheetBody> createState() => _SheetBodyState();
}

class _SheetBodyState extends State<_SheetBody> {
  late CveFilterSelection _draft = widget.initial;
  List<CveFacet>? _facets;
  bool _facetsFailed = false;

  @override
  void initState() {
    super.initState();
    widget
        .loadFamilyFacets()
        .then((f) {
          if (mounted) setState(() => _facets = f);
        })
        .catchError((Object e) {
          debugPrint('CveFilterSheet: family facets failed: $e');
          if (mounted) {
            setState(() {
              _facets = const [];
              _facetsFailed = true;
            });
          }
        });
  }

  void _set(CveFilterSelection s) {
    setState(() => _draft = s);
    widget.onChanged(s);
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (context, controller) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
            child: Row(
              children: [
                Text(
                  'FILTERS',
                  style: AppTextStyles.screenTitle.copyWith(
                    color: textPrimaryOf(context),
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _draft.isEmpty
                      ? null
                      : () => _set(const CveFilterSelection()),
                  child: const Text('Clear'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  style: TextButton.styleFrom(foregroundColor: kRed),
                  child: const Text('Done'),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: borderOf(context)),
          Expanded(
            child: ListView(
              controller: controller,
              padding: const EdgeInsets.all(16),
              children: [
                CveFilterPanel(
                  selection: _draft,
                  onChanged: _set,
                  familyFacets: _facets,
                  familyFacetsFailed: _facetsFailed,
                  searchComponents: widget.searchComponents,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
