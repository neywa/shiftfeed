import 'dart:async';

import 'package:flutter/material.dart';

import '../models/cve_id_query.dart';
import '../models/cve_record.dart';
import '../models/cve_severity.dart';
import '../repositories/cve_repository.dart';
import '../theme/app_theme.dart';
import '../widgets/cve_detail_view.dart';
import '../widgets/cve_filter_panel.dart';
import '../widgets/cve_record_row.dart';
import '../widgets/error_state.dart';
import '../widgets/filter_pill.dart';
import '../widgets/main_app_bar.dart';
import '../widgets/offline_banner.dart';
import 'desktop_scroll_link.dart';
import 'desktop_sections.dart';

/// The widest the pushed detail page's content is drawn, in dp. Advisory
/// and description text stretched across a 1920 window runs far past a
/// readable line length. Phones are far narrower, so mobile is unaffected.
const double kCveDetailMaxWidth = 860;

/// The route that shows one CVE's detail. Pushed on whichever Navigator
/// should hold it: the root one on mobile (a full-screen page with its own
/// AppBar and back arrow), the CVE section's nested one on desktop, so the
/// detail stays in the centre column with no AppBar of its own: the shell's
/// header band carries its Back arrow (see `HomeScreen`). The CVE need
/// not be on the list: the detail view fetches by id.
Route<void> cveDetailRoute(String cveId, {CveRepository? repository}) {
  // Created once here, not in the builder, which runs on every rebuild.
  final repo = repository ?? CveRepository();
  return MaterialPageRoute<void>(
    builder: (context) => Scaffold(
      backgroundColor: bgOf(context),
      // In the desktop CVE section the shell's header band is the only bar,
      // and it carries the Back arrow.
      appBar: DesktopSectionScope.maybeOf(context) != null
          ? null
          : AppBar(
              title: Text(cveId, style: AppTextStyles.screenTitle),
              backgroundColor: bgOf(context),
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(1),
                child: Container(height: 1, color: kRed),
              ),
            ),
      body: CveDetailView(
        cveId: cveId,
        repository: repo,
        maxContentWidth: kCveDetailMaxWidth,
      ),
    ),
  );
}

/// The CVE catalogue: `cve_records` from the phase9 VEX tables, with
/// server-side sorting and filtering through [CveRepository].
///
/// Free for everyone; there is no Pro gate on viewing. See the seam
/// marked "PRO SEAM" in [_CveScreenState._buildAppBarActions].
///
/// At every width it's a list, and a tap pushes the detail as a route.
/// Without [useWideTable] the non-severity filters sit in a bottom sheet.
/// With it every sort and filter control sits behind one FILTERS toggle,
/// collapsed by default, so the list comes first.
class CveScreen extends StatefulWidget {
  /// Whether this screen is the visible tab (mobile) or centre-column
  /// section (desktop). Both keep the State alive in an `IndexedStack`, so
  /// `initState` runs only once; the parent flips this when the screen is
  /// selected so an empty, failed or stale load is redone on revisit.
  final bool isActive;

  /// True when this screen is a bottom-nav tab: it then wears the shared
  /// [MainAppBar]. False as a desktop section, which keeps its own
  /// descriptive title.
  final bool isTab;

  /// Production passes nothing and gets a [CveRepository]. Tests inject a
  /// fake.
  final CveRepository? repository;

  /// Bumped by the desktop shell's refresh button. A change reloads page
  /// one after the frame, unless a load is in flight. Sort and filters are
  /// kept; paging and scroll restart at the top, like a stale reload.
  final int refreshToken;

  /// Clock for the stale check ([kSectionStaleAfter]); a test seam.
  final DateTime Function() now;

  /// A CVE number search driven from outside (the desktop shell's search
  /// field). Changes are parsed and debounced like the screen's own field.
  /// When non-null the screen shows no search UI of its own: no search
  /// app bar, and no "Clear search" button, since it doesn't own the text.
  /// Mobile leaves it null and searches through its own app bar.
  final String? searchQuery;

  /// Clears an outside-driven [searchQuery] at its source (the desktop
  /// header band's field). Non-null shows the no-match state's "Clear
  /// search" button for an outside query; null hides it, since the screen
  /// can't clear text it doesn't own. Mobile leaves it null.
  final VoidCallback? onClearSearch;

  const CveScreen({
    super.key,
    this.isActive = true,
    this.refreshToken = 0,
    this.isTab = false,
    this.repository,
    this.searchQuery,
    this.onClearSearch,
    @visibleForTesting this.now = DateTime.now,
  });

  @override
  State<CveScreen> createState() => _CveScreenState();
}

class _CveScreenState extends State<CveScreen> {
  static const int _pageSize = 50;

  late final CveRepository _repository = widget.repository ?? CveRepository();
  final ScrollController _scrollController = ScrollController();

  /// The desktop controls' own scroll view, used only when the fixed area
  /// hits its cap ([_kFixedAreaMaxFraction]).
  final ScrollController _controlsScrollController = ScrollController();

  List<CveRecord> _records = [];
  bool _isLoading = true;
  bool _loadFailed = false;
  bool _isLoadingMore = false;
  bool _hasMore = true;

  /// When page one last loaded successfully, for the stale check.
  DateTime? _loadedAt;

  /// Bumped by every [_load]. A response from an older generation (the user
  /// changed a filter while it was in flight) is dropped, so a slow page
  /// can't overwrite the list for the current filters.
  int _loadGen = 0;

  CveSort _sort = CveSort.published;
  Set<CveSeverity> _severities = {};
  CveFilterSelection _selection = const CveFilterSelection();

  List<CveFacet>? _familyFacets;
  bool _familyFacetsFailed = false;
  bool _familyFacetsRequested = false;

  /// Desktop's FILTERS panel, which holds every sort and filter control.
  /// Session-only state: never persisted, collapsed again on the next
  /// launch.
  bool _filtersExpanded = false;

  /// The same delay as the component search's.
  static const Duration _searchDebounceDelay = Duration(milliseconds: 300);

  /// Mobile's search app bar: open or not, and its text. The State is kept
  /// alive in the IndexedStack, so a search left open on another tab is
  /// still there on return.
  bool _searchOpen = false;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  Timer? _searchDebounce;

  /// The search [_load] applies. It changes only after the debounce (or at
  /// once for an explicit clear), never per keystroke. Not a filter:
  /// [_hasAnyFilter] and the FILTERS count ignore it.
  CveIdQuery _query = const CveIdQuery.empty();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    // Driven from outside: the first load already carries the search.
    _query = CveIdQuery.parse(widget.searchQuery ?? '');
    _load();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _searchFocus.dispose();
    _scrollController.dispose();
    _controlsScrollController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(CveScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) _reloadOnRevisit();
    // A hidden tab keeps its State and its focus: drop the keyboard rather
    // than leave it up over another tab. The text stays.
    if (oldWidget.isActive && !widget.isActive) _searchFocus.unfocus();
    if (oldWidget.refreshToken != widget.refreshToken) _refreshNow();
    if (oldWidget.searchQuery != widget.searchQuery) {
      _onSearchChanged(widget.searchQuery ?? '');
    }
  }

  /// Every search text change comes through here. After
  /// [_searchDebounceDelay] (at once when [immediate]: the Clear buttons
  /// and closing the bar) the text is parsed, and [_load] runs only if the
  /// parsed query differs from the applied one, so a trailing space or a
  /// burst of keystrokes costs no extra request.
  void _onSearchChanged(String raw, {bool immediate = false}) {
    _searchDebounce?.cancel();
    void apply() {
      if (!mounted) return;
      final next = CveIdQuery.parse(raw);
      if (next == _query) return;
      setState(() => _query = next);
      _load();
    }

    if (immediate) {
      apply();
    } else {
      _searchDebounce = Timer(_searchDebounceDelay, apply);
    }
  }

  void _openSearch() => setState(() => _searchOpen = true);

  /// Back arrow or system back: clear the text and reload without it.
  void _closeSearch() {
    _searchController.clear();
    setState(() => _searchOpen = false);
    _onSearchChanged('', immediate: true);
  }

  /// The empty state's "Clear search": empties the field, keeps the bar.
  void _clearSearch() {
    _searchController.clear();
    setState(() {});
    _onSearchChanged('', immediate: true);
  }

  /// The shell's refresh button: reload page one now. After the frame, as
  /// in [_reloadOnRevisit]. Skipped while a load is in flight.
  void _refreshNow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isLoading || _isLoadingMore) return;
      _load();
    });
  }

  /// The `IndexedStack` keeps this State alive, so `initState` ran only
  /// once. On a revisit, reload if the last load failed or came up empty,
  /// or if the data is older than [kSectionStaleAfter]. Skipped when the
  /// data is fresh or a load is in flight. The sort and filters are State fields, so a reload keeps them.
  ///
  /// After the frame, because this is called from didUpdateWidget and a
  /// load jumps the list to the top, which must not happen mid-build.
  void _reloadOnRevisit() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isActive) return;
      _retryFamilyFacets();
      if (_isLoading || _isLoadingMore) return;
      if (_records.isEmpty ||
          _loadFailed ||
          isSectionStale(_loadedAt, widget.now())) {
        _load();
      }
    });
  }

  CveFilters get _filters => CveFilters(
    severities: _severities,
    families: _selection.families,
    components: _selection.components,
    fixStatuses: _selection.fixStatuses,
    hideNodeOsOnly: _selection.hideNodeOsOnly,
    idTerm: _query.isValid ? _query.term : null,
  );

  bool get _hasAnyFilter => _severities.isNotEmpty || !_selection.isEmpty;

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 400) {
      _loadMore();
    }
  }

  /// Loads page one for the current sort and filters. Every sort or filter
  /// change comes through here, which is what resets pagination.
  Future<void> _load() async {
    final gen = ++_loadGen;
    if (_query.isInvalid) {
      // Not a CVE number: no request, the hint state instead of rows. The
      // bumped generation drops any request still in flight.
      setState(() {
        _records = [];
        _isLoading = false;
        _loadFailed = false;
        _isLoadingMore = false;
        _hasMore = false;
      });
      return;
    }
    setState(() {
      _isLoading = true;
      _loadFailed = false;
      _isLoadingMore = false;
    });
    // A program's scroll: on desktop the right panel must not follow it.
    if (_scrollController.hasClients) {
      DesktopScrollLink.runWithoutFollowing(
        context,
        () => _scrollController.jumpTo(0),
      );
    }
    try {
      final rows = await _repository.fetchCveRecords(
        filters: _filters,
        sort: _sort,
        limit: _pageSize,
      );
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _records = rows;
        _loadedAt = widget.now();
        _hasMore = rows.length == _pageSize;
        _isLoading = false;
      });
    } catch (e) {
      // RepoException or anything else: show the recoverable error state
      // rather than a silent blank or a stuck spinner.
      debugPrint('CveScreen: load error: $e');
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _isLoading = false;
        _loadFailed = true;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore || _isLoading) return;
    final gen = _loadGen;
    setState(() => _isLoadingMore = true);
    try {
      final rows = await _repository.fetchCveRecords(
        filters: _filters,
        sort: _sort,
        limit: _pageSize,
        offset: _records.length,
      );
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _records = [..._records, ...rows];
        _hasMore = rows.length == _pageSize;
        _isLoadingMore = false;
      });
    } catch (e) {
      // A failed page 2+ keeps the rows already on screen. Dropping to the
      // full-screen ErrorState here would throw away good data.
      debugPrint('CveScreen: loadMore error: $e');
      if (!mounted || gen != _loadGen) return;
      setState(() => _isLoadingMore = false);
    }
  }

  /// Family facets, fetched once on first need (the sheet opening, or the
  /// desktop panel being built).
  Future<List<CveFacet>> _loadFamilyFacets() async {
    final cached = _familyFacets;
    if (cached != null && !_familyFacetsFailed) return cached;
    try {
      final facets = await _repository.fetchFamilyFacets();
      if (mounted) {
        setState(() {
          _familyFacets = facets;
          _familyFacetsFailed = false;
        });
      }
      return facets;
    } catch (e) {
      debugPrint('CveScreen: family facets error: $e');
      if (mounted) {
        setState(() {
          _familyFacets = const [];
          _familyFacetsFailed = true;
        });
      }
      rethrow;
    }
  }

  void _ensureFamilyFacets() {
    if (_familyFacetsRequested) return;
    _familyFacetsRequested = true;
    // Errors are already reflected in state; nothing else to do here.
    _loadFamilyFacets().catchError((_) => const <CveFacet>[]);
  }

  /// On a revisit, fetches the desktop facets again if they failed or came
  /// back empty. Back to null (loading) first: that shows the placeholder
  /// and keeps a second revisit from doubling the request. Mobile never
  /// sets [_familyFacetsRequested]; its sheet loads them on opening.
  void _retryFamilyFacets() {
    if (!_familyFacetsRequested) return;
    final loaded = _familyFacets;
    if (loaded == null || (loaded.isNotEmpty && !_familyFacetsFailed)) return;
    setState(() {
      _familyFacets = null;
      _familyFacetsFailed = false;
      _familyFacetsRequested = false;
    });
    _ensureFamilyFacets();
  }

  void _setSort(CveSort sort) {
    if (sort == _sort) return;
    setState(() => _sort = sort);
    _load();
  }

  void _toggleSeverity(CveSeverity s) {
    setState(() {
      // Multi-select: an empty set means "all", so toggle, don't replace.
      final next = {..._severities};
      if (!next.remove(s)) next.add(s);
      _severities = next;
    });
    _load();
  }

  void _applySelection(CveFilterSelection next) {
    if (next == _selection) return;
    setState(() => _selection = next);
    _load();
  }

  void _clearFilters() {
    setState(() {
      _severities = {};
      _selection = const CveFilterSelection();
    });
    _load();
  }

  /// Mobile: sort, severities and the panel's filters all live in the
  /// sheet, as one draft.
  Future<void> _openFilterSheet() async {
    final current = CveFilterSheetResult(
      sort: _sort,
      severities: _severities,
      selection: _selection,
    );
    final result = await CveFilterSheet.show(
      context,
      sort: _sort,
      severities: _severities,
      initial: _selection,
      loadFamilyFacets: _loadFamilyFacets,
      searchComponents: _repository.searchComponentFacets,
    );
    if (!mounted) return;
    // Applied on close, and only if something changed: one reload per
    // visit to the sheet at most, whatever changed.
    if (result == current) return;
    setState(() {
      _sort = result.sort;
      _severities = result.severities;
      _selection = result.selection;
    });
    _load();
  }

  void _pushDetail(String cveId) {
    Navigator.push(context, cveDetailRoute(cveId, repository: _repository));
  }

  @override
  Widget build(BuildContext context) {
    final bg = bgOf(context);

    final scaffold = Scaffold(
      backgroundColor: bg,
      appBar: widget.isTab && _searchOpen
          ? _buildSearchAppBar()
          : widget.isTab
          // Search opens the CVE number search bar. The control block is in
          // the scrolling body, not in MainAppBar.bottom, so bottomHeight
          // stays 0. Moving it into the app bar would need a measured
          // bottomHeight (see FilterPill.heightOf); cve_controls_layout_test
          // pins this.
          ? MainAppBar(
              onSearch: widget.searchQuery == null ? _openSearch : null,
              leadingActions: _buildAppBarActions(),
            )
          : DesktopSectionScope.maybeOf(context) != null
          // In a desktop section the shell's header band is the only bar.
          ? null
          : AppBar(
              title: Text('CVE ALERTS', style: AppTextStyles.screenTitle),
              backgroundColor: bg,
              actions: _buildAppBarActions(),
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(1),
                child: Container(height: 1, color: kRed),
              ),
            ),
      body: Column(
        children: [
          const OfflineBanner(),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final desktop = useWideTable(context, width);
                if (desktop) _ensureFamilyFacets();
                final hPad = _hPadFor(desktop: desktop);
                return desktop
                    ? _buildDesktopList(
                        hPad: hPad,
                        maxHeight: constraints.maxHeight,
                      )
                    : _buildMobileList(hPad: hPad);
              },
            ),
          ),
        ],
      ),
    );
    if (!widget.isTab) return scaffold;
    // System back closes an open search first. Only while this tab is the
    // visible one: the IndexedStack keeps this State mounted on other
    // tabs, and a hidden tab must never block back.
    return PopScope(
      canPop: !(_searchOpen && widget.isActive),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _searchOpen) _closeSearch();
      },
      child: scaffold,
    );
  }

  /// Mobile's CVE number search bar, in place of [MainAppBar] while open.
  /// Modelled on the feed's. Its bottom is exactly the 1dp red rule, so its
  /// height is MainAppBar's for this tab (kToolbarHeight + 1, no
  /// bottomHeight) and the list below doesn't move when it opens.
  PreferredSizeWidget _buildSearchAppBar() {
    final secondary = textSecondaryOf(context);
    return AppBar(
      automaticallyImplyLeading: false,
      backgroundColor: bgOf(context),
      leading: IconButton(
        icon: Icon(Icons.arrow_back, color: secondary),
        onPressed: _closeSearch,
        tooltip: 'Close search',
      ),
      titleSpacing: 0,
      title: TextField(
        key: const ValueKey('cve-search-field'),
        controller: _searchController,
        focusNode: _searchFocus,
        autofocus: true,
        onChanged: (raw) {
          // Rebuild for the Clear button; the query waits for the debounce.
          setState(() {});
          _onSearchChanged(raw);
        },
        textInputAction: TextInputAction.search,
        style: TextStyle(color: textPrimaryOf(context), fontSize: 15),
        cursorColor: kRed,
        decoration: InputDecoration(
          hintText: 'Search CVE number, e.g. 2026-1234',
          hintStyle: TextStyle(color: textMutedOf(context), fontSize: 15),
          border: InputBorder.none,
          isDense: true,
        ),
      ),
      actions: [
        if (_searchController.text.isNotEmpty)
          IconButton(
            icon: Icon(Icons.clear, color: secondary, size: 20),
            onPressed: _clearSearch,
            tooltip: 'Clear',
          ),
        const SizedBox(width: 4),
      ],
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Container(height: 1, color: kRed),
      ),
    );
  }

  List<Widget> _buildAppBarActions() {
    // PRO SEAM: the "CVE alerts (Pro)" entry point lands here: a bell
    // IconButton that opens the alert-subscription sheet, gated on
    // `EntitlementService.instance.isPro()` with a PaywallSheet fallback
    // (PaywallReason.notifications). Nothing is gated today; viewing this
    // screen stays free regardless of what gets added here.
    // These actions reach the mobile MainAppBar only: on desktop the section
    // has no AppBar (DesktopSectionScope), so a future action here would
    // need a home in HomeScreen's shared header band too.
    return const [];
  }

  /// Horizontal padding for the list's controls and rows, which share it
  /// so they share a left edge: 16 on mobile, 12 on desktop.
  static double _hPadFor({required bool desktop}) => desktop ? 12 : 16;

  /// Mobile: the controls are the list's first sliver, so they scroll away
  /// with the rows. No column header.
  Widget _buildMobileList({required double hPad}) {
    final controls = SliverToBoxAdapter(
      child: _buildControls(desktop: false, hPad: hPad, divider: true),
    );
    if (_loadFailed && _records.isEmpty) {
      return CustomScrollView(slivers: [controls, _errorSliver()]);
    }
    return _refreshable(
      CustomScrollView(
        controller: _scrollController,
        // Always scrollable so pull-to-refresh works even when the list is
        // empty or short.
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          controls,
          ..._bodySlivers(desktop: false, hPad: hPad),
        ],
      ),
    );
  }

  /// The most of the body's height the desktop fixed area (controls plus
  /// column header) may take. Past it the controls scroll on their own
  /// inside the cap and the header stays below them, so a tall open panel
  /// never swallows the list.
  static const double _kFixedAreaMaxFraction = 0.5;

  /// Desktop: the controls and (when rows show) the column header sit in a
  /// fixed area above the rows' scroll view, so only the rows scroll. The
  /// scrollbar, pull-to-refresh and paging all belong to the rows alone.
  ///
  /// The fixed area is capped at [_kFixedAreaMaxFraction] of [maxHeight]
  /// (the body's height, from the LayoutBuilder). Its column is
  /// mainAxisSize.min with the controls in a loose [Flexible]: the header is
  /// laid out first, the controls get what is left of the cap, take their
  /// natural height when they fit, and scroll in their own view when they
  /// don't.
  Widget _buildDesktopList({required double hPad, required double maxHeight}) {
    // The column header shows only when rows do: not while page one loads,
    // not in the empty or error states.
    final showHeader = !_isLoading && _records.isNotEmpty;
    final fixed = ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: maxHeight * _kFixedAreaMaxFraction,
      ),
      child: ColoredBox(
        key: const ValueKey('cve-fixed-area'),
        color: bgOf(context),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: Scrollbar(
                controller: _controlsScrollController,
                thumbVisibility: true,
                child: ScrollConfiguration(
                  // The Scrollbar above is the one bar; the platform's
                  // default desktop bar would draw a second.
                  behavior: ScrollConfiguration.of(
                    context,
                  ).copyWith(scrollbars: false),
                  child: SingleChildScrollView(
                    key: const ValueKey('cve-controls-scroll'),
                    controller: _controlsScrollController,
                    child: _buildControls(
                      desktop: true,
                      hPad: hPad,
                      divider: !showHeader,
                    ),
                  ),
                ),
              ),
            ),
            if (showHeader) _buildHeader(hPad),
          ],
        ),
      ),
    );

    final Widget rows = _loadFailed && _records.isEmpty
        ? CustomScrollView(slivers: [_errorSliver()])
        : _refreshable(
            CustomScrollView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: _bodySlivers(
                desktop: true,
                hPad: hPad,
                topGap: showHeader,
              ),
            ),
          );

    // Nothing scrolls under the app bar on desktop, so its scrolled-under
    // tint would be a false cue. The app bar learns of scrolling from the
    // Scaffold's ScrollNotificationObserver, which reads ScrollNotifications
    // and turns ScrollMetricsNotifications into them; both stop here. The
    // RefreshIndicator and the Scrollbars sit below, so they still get them,
    // and paging reads _scrollController, not notifications. Mobile lets
    // them through: its controls do scroll under the app bar.
    // Only outside the desktop shell: a CveScreen outside a section at a
    // desktop width (standalone, as cve_screen_layout_test pumps it) still
    // wears its AppBar. Inside a section (DesktopSectionScope) there is no
    // app bar, and the notifications go on up, because the shell's
    // one-scroll link (DesktopScrollLink) finds the centre and makes the
    // right panel follow it through them.
    final swallow = DesktopSectionScope.maybeOf(context) == null;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (_) => swallow,
      child: NotificationListener<ScrollNotification>(
        onNotification: (_) => swallow,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            fixed,
            Expanded(child: rows),
          ],
        ),
      ),
    );
  }

  Widget _errorSliver() => SliverFillRemaining(
    hasScrollBody: false,
    child: ErrorState(
      title: "Couldn't load CVEs",
      body: 'Check your connection and try again.',
      onRetry: _load,
    ),
  );

  Widget _refreshable(Widget scrollView) => RefreshIndicator(
    onRefresh: _load,
    color: kRed,
    backgroundColor: surfaceOf(context),
    child: scrollView,
  );

  /// The rows, or the loading / empty state in their place. [topGap] puts
  /// the divider -> first card [_gap] at the top of the rows' scroll view,
  /// under the desktop header, so it scrolls away with the rows.
  List<Widget> _bodySlivers({
    required bool desktop,
    required double hPad,
    bool topGap = false,
  }) => [
    if (_isLoading)
      const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: CircularProgressIndicator(color: kRed)),
      )
    else if (_records.isEmpty)
      SliverFillRemaining(hasScrollBody: false, child: _buildEmpty())
    else
      SliverPadding(
        padding: EdgeInsets.fromLTRB(hPad, topGap ? _gap : 0, hPad, 0),
        sliver: SliverList.separated(
          itemCount: _records.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (context, i) {
            final r = _records[i];
            return CveRecordRow(
              record: r,
              sort: _sort,
              wide: desktop,
              onTap: () => _pushDetail(r.cveId),
            );
          },
        ),
      ),
    if (_isLoadingMore)
      const SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(color: kRed, strokeWidth: 2),
            ),
          ),
        ),
      ),
    const SliverToBoxAdapter(child: SizedBox(height: 20)),
  ];

  /// The desktop column header ([CveTableHeader]), in the fixed area right
  /// below the controls: it never scrolls, the rows scroll below it. The
  /// fill is the scaffold background, and the grey divider is its bottom
  /// edge (it replaces the controls' own divider).
  Widget _buildHeader(double hPad) {
    return ColoredBox(
      key: const ValueKey('cve-header'),
      color: bgOf(context),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: hPad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: _gap),
            CveTableHeader(sort: _sort),
            const SizedBox(height: _gap),
            Divider(color: borderOf(context), height: 1),
          ],
        ),
      ),
    );
  }

  /// The empty state, or the search hint in its place. In order: a query
  /// that is not a CVE number (no request was made), a search with no
  /// match, then the unchanged no-search states.
  Widget _buildEmpty() {
    final filtered = _hasAnyFilter;
    final buttonStyle = OutlinedButton.styleFrom(
      foregroundColor: kRed,
      side: BorderSide(color: kRed.withValues(alpha: 0.5)),
    );
    final clearFilters = OutlinedButton.icon(
      onPressed: _clearFilters,
      icon: const Icon(Icons.clear, size: 16),
      label: const Text('Clear filters'),
      style: buttonStyle,
    );

    final IconData icon;
    final String message;
    final List<Widget> buttons;
    if (_query.isInvalid) {
      icon = Icons.search;
      message = 'Search by CVE number, e.g. 2026-1234';
      buttons = const [];
    } else if (_query.isValid) {
      icon = Icons.search;
      message =
          'No CVEs match "${_query.term}"${filtered ? ' with these filters' : ''}';
      final onClearOutside = widget.onClearSearch;
      buttons = [
        // Driven from outside, the screen doesn't own the text: it clears
        // through onClearSearch, or offers no button without one.
        if (widget.searchQuery == null || onClearOutside != null)
          OutlinedButton.icon(
            onPressed: widget.searchQuery == null
                ? _clearSearch
                : () {
                    onClearOutside!();
                    // At once, like the mobile Clear, not after the
                    // debounce the searchQuery change would take.
                    _onSearchChanged('', immediate: true);
                  },
            icon: const Icon(Icons.clear, size: 16),
            label: const Text('Clear search'),
            style: buttonStyle,
          ),
        if (filtered) clearFilters,
      ];
    } else if (filtered) {
      icon = Icons.filter_alt_off;
      message = 'No CVEs match these filters';
      buttons = [clearFilters];
    } else {
      icon = Icons.shield_outlined;
      message = 'No CVEs tracked yet';
      buttons = [
        OutlinedButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh, size: 16),
          label: const Text('Retry'),
          style: buttonStyle,
        ),
      ];
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: textMutedOf(context)),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: textSecondaryOf(context)),
            ),
            const SizedBox(height: 16),
            if (buttons.isNotEmpty)
              // A Wrap, so two buttons stack rather than overflow on a
              // phone at large text scales.
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: buttons,
              ),
          ],
        ),
      ),
    );
  }

  /// The 8dp rhythm governing the whole control block. One constant so the
  /// gaps can't drift apart.
  ///
  /// Mobile: red rule → [_gap] → FILTERS pill (on the left edge) → [_gap]
  /// → grey divider → first CVE card. Sort and every filter are in the
  /// sheet the pill opens.
  ///
  /// Desktop, collapsed: red rule → [_gap] → FILTERS toggle row (on the
  /// left edge) → [_gap] → column header → [_gap] → its divider → [_gap] →
  /// first card. Expanded, after the toggle row: 2 × [_gap] → SORT →
  /// [_gap] → SEVERITY → 2 × [_gap] → FIX STATUS → 2 × [_gap] → PRODUCT
  /// FAMILY → 2 × [_gap] → COMPONENT → [_gap] → HIDE RHCOS-ONLY → [_gap] →
  /// column header. Without rows (loading, empty, error) there is no
  /// header, and the controls end in their own [_gap] → divider. (The gaps
  /// inside the panel are [CveFilterPanel]'s own 16 / 16 / 8, shared with
  /// the mobile sheet.) On desktop everything down to that divider is the
  /// fixed area; only the cards scroll. On mobile the whole block scrolls
  /// with the list.
  static const double _gap = 8;

  /// Gap between a row's label and its controls.
  static const double _labelGap = 10;

  // textSecondary, not textMuted: muted is #555555, which against the
  // #0D0D0D dark background is 2.61:1. Secondary clears 5:1. The size is
  // the pills' own, so a label and its pills read as one line of text.
  TextStyle _labelStyle() => TextStyle(
    fontSize: FilterPill.fontSize,
    color: textSecondaryOf(context),
    letterSpacing: 1.5,
    fontWeight: FontWeight.w700,
  );

  /// [divider] false (desktop with the column header showing) ends the
  /// block at its last row: the header's own top [_gap] and divider follow,
  /// so there is one line under the controls, not two.
  Widget _buildControls({
    required bool desktop,
    required double hPad,
    required bool divider,
  }) {
    return Padding(
      key: const ValueKey('cve-controls'),
      padding: EdgeInsets.fromLTRB(hPad, _gap, hPad, divider ? _gap : 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...(desktop ? _desktopControls() : _mobileControls()),
          if (divider) ...[
            const SizedBox(height: _gap),
            Divider(color: borderOf(context), height: 1),
          ],
        ],
      ),
    );
  }

  /// Mobile: one row, the FILTERS pill alone on the controls' left edge.
  /// Sort, severity and the panel's filters are all in the bottom sheet it
  /// opens. Its count is the same as desktop's toggle (see
  /// [_filtersToggle]).
  List<Widget> _mobileControls() {
    final count = _selection.moreCount + _severities.length;
    return [
      Align(
        alignment: Alignment.centerLeft,
        child: FilterPill(
          key: const ValueKey('cve-filters-button'),
          label: count == 0 ? 'FILTERS' : 'FILTERS · $count',
          selected: count > 0,
          leading: Icon(
            Icons.tune,
            size: 12,
            color: count > 0 ? onAccent(kRed) : textSecondaryOf(context),
          ),
          onTap: _openFilterSheet,
        ),
      ),
    ];
  }

  /// Desktop: the list comes first. Collapsed, the controls are one row
  /// holding only the FILTERS toggle, on the controls' left edge (the label
  /// column's). Every
  /// sort and filter control sits behind it and is not built while
  /// collapsed.
  List<Widget> _desktopControls() {
    if (!_filtersExpanded) {
      return [Align(alignment: Alignment.centerLeft, child: _filtersToggle())];
    }
    final labelStyle = _labelStyle();
    const labels = _desktopRowLabels;
    Widget row(String? label, Widget child, {bool announceLabel = true}) =>
        _labelledRow(
          label,
          child,
          labelStyle,
          labels,
          announceLabel: announceLabel,
        );
    // Each pill in its own anchor, as in CveFixStatusPills: a Wrap reports
    // its highest child baseline, so the label centres on the first line
    // even when the pills wrap.
    Widget pills(List<Widget> children) => Wrap(
      spacing: 8,
      runSpacing: _gap,
      children: [for (final c in children) CveRowAnchor(child: c)],
    );
    return [
      Align(alignment: Alignment.centerLeft, child: _filtersToggle()),
      const SizedBox(height: _gap * 2),
      Column(
        key: const ValueKey('cve-desktop-filters'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          row('SORT', pills(cveSortPills(selected: _sort, onSelect: _setSort))),
          const SizedBox(height: _gap),
          // SEVERITY, not FILTER, so it can't be confused with the
          // FILTERS toggle above it.
          row(
            'SEVERITY',
            pills([
              for (final s in CveSeverity.values)
                cveSeverityPill(
                  s,
                  selected: _severities.contains(s),
                  onTap: () => _toggleSeverity(s),
                ),
            ]),
          ),
          const SizedBox(height: _gap * 2),
          // FIX STATUS, PRODUCT FAMILY, COMPONENT and HIDE RHCOS-ONLY are
          // labelled rows in the same column, each pill height.
          CveFilterPanel(
            key: const ValueKey('cve-more-filters'),
            selection: _selection,
            onChanged: _applySelection,
            familyFacets: _familyFacets,
            familyFacetsFailed: _familyFacetsFailed,
            searchComponents: _repository.searchComponentFacets,
            sectionBuilder: (label, child, {announceLabel = true}) =>
                row(label, child, announceLabel: announceLabel),
          ),
        ],
      ),
    ];
  }

  /// Desktop's single toggle. Its count is every active filter behind it:
  /// the panel's set ([CveFilterSelection.moreCount]) plus the severities,
  /// which are screen state, not part of the selection. Sort always has a
  /// value and is not counted. Mobile's FILTERS pill counts the same way.
  Widget _filtersToggle() {
    return filtersToggle(
      context,
      key: const ValueKey('cve-more-filters-toggle'),
      count: _selection.moreCount + _severities.length,
      expanded: _filtersExpanded,
      onTap: () => setState(() => _filtersExpanded = !_filtersExpanded),
    );
  }

  /// Desktop's labelled rows. The label column is as wide as the widest of
  /// them. Mobile has no labelled rows at all (everything is in its sheet).
  ///
  /// The set is all six labels, always: the column is only built while
  /// expanded, and a fixed set keeps its width the same on every expand.
  static const _desktopRowLabels = [
    'SORT',
    'SEVERITY',
    'FIX STATUS',
    'PRODUCT FAMILY',
    'COMPONENT',
    'HIDE RHCOS-ONLY',
  ];

  /// A desktop control row as a labelled row: [label] in the shared label
  /// column, [child] on the pill axis after [_labelGap]. A null [label]
  /// gives a blank slot, so the indent comes from the same layout as the
  /// labelled rows, never a number. [announceLabel] false keeps the
  /// visible label out of the semantics tree, for a control that carries
  /// its own Semantics label (the RHCOS switch), so it is read once.
  ///
  /// Baseline-aligned through [CveRowAnchor]: the label slot and the
  /// panel's first-line controls each report their centre as baseline, so
  /// the label centres on the first line of a control taller than a pill
  /// (the component search field) as exactly as on a pill.
  Widget _labelledRow(
    String? label,
    Widget child,
    TextStyle style,
    List<String> labels, {
    bool announceLabel = true,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        CveRowAnchor(
          child: ExcludeSemantics(
            excluding: !announceLabel,
            child: _rowLabel(label, style, labels),
          ),
        ),
        const SizedBox(width: _labelGap),
        Expanded(
          child: Align(alignment: Alignment.topLeft, child: child),
        ),
      ],
    );
  }

  /// A row label whose slot is as wide as the widest of [labels], so every
  /// row's first control starts on one vertical axis. A null [label] gives
  /// a blank slot of the same width, for the rows that have no label.
  ///
  /// The width comes from layout, not from a TextPainter in build: each
  /// slot stacks invisible copies of the other labels. A build-time
  /// measurement froze the width before IBM Plex had loaded on web, so it
  /// measured the fallback font, and once Plex arrived 'FILTER' rendered
  /// wider than its slot and lost the leg of its R (and, before
  /// softWrap: false, wrapped to 'FILTE / R'). Layout re-runs when the font
  /// lands, so the slot always fits the font actually drawn, at any text
  /// scale.
  Widget _rowLabel(String? label, TextStyle style, List<String> labels) {
    // heightOf must measure in a context under the Scaffold's Material, as
    // the pills do: the State's own context sits above it, resolves a
    // different DefaultTextStyle, and gave a 23dp slot beside 28dp pills,
    // so every label sat 2.5dp above its pills' centre.
    return Builder(
      builder: (context) => SizedBox(
        height: FilterPill.heightOf(context),
        child: _rowLabelStack(label, style, labels),
      ),
    );
  }

  Widget _rowLabelStack(String? label, TextStyle style, List<String> labels) {
    return Stack(
      alignment: Alignment.centerLeft,
      children: [
        for (final other in labels)
          if (other != label)
            Visibility(
              visible: false,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: Text(other, style: style, softWrap: false),
            ),
        if (label != null)
          Text(
            label,
            key: ValueKey('cve-row-label-$label'),
            style: style,
            softWrap: false,
          ),
      ],
    );
  }
}
