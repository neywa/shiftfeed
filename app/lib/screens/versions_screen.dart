import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/ocp_lifecycle.dart';
import '../models/ocp_version.dart';
import '../repositories/article_repository.dart';
import '../theme/app_theme.dart';
import '../widgets/cve_record_row.dart' show cveHeaderStyle;
import '../widgets/error_state.dart';
import '../widgets/filter_pill.dart';
import '../widgets/main_app_bar.dart';
import '../widgets/ocp_version_row.dart';
import '../widgets/offline_banner.dart';
import 'desktop_page_scroll.dart';
import 'desktop_sections.dart';

class VersionsScreen extends StatefulWidget {
  /// Whether this screen is the visible tab (mobile) or centre-column
  /// section (desktop). Both keep the State alive in an `IndexedStack`, so
  /// `initState` runs only once; the parent flips this when the screen is
  /// selected so an empty, failed or stale load is redone on revisit.
  final bool isActive;

  /// True when this screen is a bottom-nav tab: it then wears the shared
  /// [MainAppBar] (wordmark + the four actions). False as a
  /// desktop section, which keeps its own descriptive title.
  final bool isTab;

  /// Bumped by the desktop shell's refresh button. A change reloads page
  /// one after the frame, unless a load is in flight. Sort and filters are
  /// kept; paging and scroll restart at the top, like a stale reload.
  final int refreshToken;

  /// Clock for the stale check ([kSectionStaleAfter]); a test seam.
  final DateTime Function() now;

  /// Opens a URL (a row's Release Status page, the footer's GitHub link).
  /// Null launches it externally with [launchUrl]; a test seam.
  final void Function(String url)? onOpenUrl;

  const VersionsScreen({
    super.key,
    this.isActive = true,
    this.refreshToken = 0,
    this.isTab = false,
    @visibleForTesting this.now = DateTime.now,
    @visibleForTesting this.onOpenUrl,
  });

  @override
  State<VersionsScreen> createState() => _VersionsScreenState();
}

class _VersionsScreenState extends State<VersionsScreen> {
  /// The 8dp rhythm of the list, as on the CVE and releases screens.
  static const double _gap = 8;

  final ArticleRepository _repository = ArticleRepository();

  /// The desktop table's scroll view, one for all its states.
  final ScrollController _scrollController = ScrollController();

  List<OcpVersion> _versions = [];
  List<OcpSupportPhase> _phases = [];
  bool _isLoading = true;
  bool _loadFailed = false;

  /// When the list last loaded successfully, for the stale check.
  DateTime? _loadedAt;

  @override
  void initState() {
    super.initState();
    _loadVersions();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(VersionsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) _reloadOnRevisit();
    if (oldWidget.refreshToken != widget.refreshToken) _refreshNow();
  }

  /// The shell's refresh button: reload page one now. After the frame, as
  /// in [_reloadOnRevisit]. Skipped while a load is in flight.
  void _refreshNow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isLoading) return;
      _loadVersions();
    });
  }

  /// The `IndexedStack` keeps this State alive, so `initState` ran only
  /// once. On a revisit, reload if the last load failed or came up empty,
  /// or if the data is older than [kSectionStaleAfter]. Skipped when the
  /// data is fresh or a load is in flight.
  ///
  /// After the frame, like the CVE and releases screens' reloads: this is
  /// called from didUpdateWidget.
  void _reloadOnRevisit() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isActive || _isLoading) return;
      if (_versions.isEmpty ||
          _loadFailed ||
          isSectionStale(_loadedAt, widget.now())) {
        _loadVersions();
      }
    });
  }

  Future<void> _loadVersions() async {
    setState(() {
      _isLoading = true;
      _loadFailed = false;
    });
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    try {
      final all = await _repository.fetchOcpVersions();
      // All post-fetch transformation lives inside the try so any throw here
      // (an unexpected row shape, a bad minor) routes to the recoverable
      // ErrorState rather than falling through to a silent grey blank.
      final active = all.where((v) => v.isActive).toList()
        ..sort((a, b) => b.compareChannelTo(a));

      // Compute each version's real Red Hat lifecycle phase from today's date,
      // then drop the ones that have reached End of Life. `unknown` (a row
      // not yet lifecycle-synced) is deliberately kept — it renders an
      // honest 'UNKNOWN' badge rather than being hidden or mislabelled.
      final now = widget.now();
      final shown = <OcpVersion>[];
      final phases = <OcpSupportPhase>[];
      for (final v in active) {
        final phase = ocpPhaseFor(v.lifecycle, now: now);
        if (phase == OcpSupportPhase.endOfLife) continue;
        shown.add(v);
        phases.add(phase);
      }

      if (!mounted) return;
      setState(() {
        _versions = shown;
        _phases = phases;
        _loadedAt = now;
        _isLoading = false;
      });
    } on RepoException {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadFailed = true;
      });
    } catch (e) {
      // Any non-repo failure (post-fetch transformation error) — surface as
      // the recoverable error state, never a silent blank or stuck spinner.
      debugPrint('VersionsScreen: load transform error: $e');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadFailed = true;
      });
    }
  }

  void _openUrl(String url) {
    final open = widget.onOpenUrl;
    if (open != null) {
      open(url);
      return;
    }
    launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final bg = bgOf(context);

    return Scaffold(
      backgroundColor: bg,
      appBar: widget.isTab
          // Nothing here responds to search, so it stays greyed out.
          ? const MainAppBar()
          : DesktopSectionScope.maybeOf(context) != null
          // In a desktop section the shell's header band is the only bar.
          ? null
          : AppBar(
              title: Text('OCP VERSIONS', style: AppTextStyles.screenTitle),
              backgroundColor: bg,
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
                final state = _buildState();
                // The table (one-line rows under a column header) or the
                // narrow rows: the rule shared with the CVE and releases
                // lists, plus 760dp of own width above text scale 1.0 for
                // the "OpenShift 10.20" cell (useOcpVersionsTable).
                if (useOcpVersionsTable(context, constraints.maxWidth)) {
                  // 12, like the CVE list.
                  return _buildDesktopList(12, state);
                }
                if (state != null && DesktopSectionScope.contains(context)) {
                  return _buildMobileList(16, state: state);
                }
                if (state != null) {
                  // The mobile tab's band is a title, not data: it stays
                  // above the loading, error and empty states too.
                  if (!widget.isTab) return state;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildMobileBand(16),
                      Expanded(child: state),
                    ],
                  );
                }
                // The narrow row's overflow tests assume 16 on a 384dp phone,
                // no more.
                return _buildMobileList(16);
              },
            ),
          ),
        ],
      ),
    );
  }

  /// The loading, error and empty states, or null when there are rows.
  Widget? _buildState() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator(color: kRed));
    }

    if (_loadFailed && _versions.isEmpty) {
      return ErrorState(
        title: "Couldn't load versions",
        body: 'Check your connection and try again.',
        onRetry: _loadVersions,
      );
    }

    if (_versions.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.info_outline, size: 48, color: textMutedOf(context)),
            const SizedBox(height: 16),
            Text(
              'No version data available',
              style: TextStyle(color: textSecondaryOf(context)),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _loadVersions,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Retry'),
              style: OutlinedButton.styleFrom(
                foregroundColor: kRed,
                side: BorderSide(color: kRed.withValues(alpha: 0.5)),
              ),
            ),
          ],
        ),
      );
    }
    return null;
  }

  /// Mobile: one scroll view of three-line rows. No column header. On the
  /// mobile tab ([VersionsScreen.isTab]) it starts with [_buildMobileBand],
  /// which scrolls with the rows; the rows' top [_gap] then puts the first
  /// card 8 below its divider. The desktop narrow fallback (isTab false)
  /// has no band.
  ///
  /// [state] (the loading, error or empty message) replaces the rows in the
  /// desktop shell, which needs its one scroll view in every state.
  Widget _buildMobileList(double hPad, {Widget? state}) => _refreshable(
    DesktopPageScrollView(
      // Only for the desktop shell; the tab keeps the primary controller.
      controller: DesktopSectionScope.contains(context)
          ? _scrollController
          : null,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (widget.isTab) SliverToBoxAdapter(child: _buildMobileBand(hPad)),
        if (state != null)
          SliverFillRemaining(hasScrollBody: false, child: state)
        else
          ..._rowSlivers(wide: false, hPad: hPad),
      ],
    ),
  );

  /// The mobile tab's band under the red rule: [_gap], one row exactly
  /// [FilterPill.heightOf] high holding the screen title as a row label,
  /// [_gap], a 1dp grey divider. The same shape as the CVE tab's FILTERS
  /// band and the feed's chip row, so the first card sits at one y on all
  /// three tabs (CLAUDE.md, the CVE 8dp rhythm). heightOf is measured in
  /// the row's own context (a Builder), never a number. MainAppBar shows
  /// only the wordmark, so this is the screen's title: a screen reader
  /// reads it once, in normal case, as a header.
  Widget _buildMobileBand(double hPad) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: EdgeInsets.fromLTRB(hPad, _gap, hPad, _gap),
        child: Builder(
          builder: (context) => SizedBox(
            height: FilterPill.heightOf(context),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Semantics(
                header: true,
                label: 'OpenShift supported versions',
                child: ExcludeSemantics(
                  child: Text(
                    'OPENSHIFT SUPPORTED VERSIONS',
                    key: const ValueKey('versions-title'),
                    style: cveHeaderStyle(context),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: hPad),
        child: Divider(
          key: const ValueKey('versions-band-divider'),
          color: borderOf(context),
          height: 1,
        ),
      ),
    ],
  );

  /// Desktop: one scroll view in every state, as on the CVE and releases
  /// screens: the column header, then the rows, or [state] (the loading,
  /// error or empty message) alone. Nothing is pinned.
  ///
  /// Above the header: [_gap] and an empty slot exactly [FilterPill.heightOf]
  /// high. Nothing goes in it. It is there so the top area has the shape
  /// of the CVE and releases screens' collapsed one (_gap, the pill-high
  /// FILTERS row, the header band), and the header divider sits at the same
  /// y on all three: switching sections must not make it jump. heightOf is
  /// measured in the slot's own context (a Builder), never a number.
  Widget _buildDesktopList(double hPad, Widget? state) => _refreshable(
    DesktopPageScrollView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (state != null)
          SliverFillRemaining(hasScrollBody: false, child: state)
        else ...[
          SliverToBoxAdapter(
            child: ColoredBox(
              key: const ValueKey('versions-top-area'),
              color: bgOf(context),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, _gap, hPad, 0),
                    child: Builder(
                      builder: (context) => SizedBox(
                        key: const ValueKey('versions-controls-slot'),
                        height: FilterPill.heightOf(context),
                      ),
                    ),
                  ),
                  _buildHeader(hPad),
                ],
              ),
            ),
          ),
          ..._rowSlivers(wide: true, hPad: hPad),
        ],
      ],
    ),
  );

  /// The desktop column header band ([OcpVersionsTableHeader]), built as
  /// the releases screen's: gap, header line, gap, divider.
  Widget _buildHeader(double hPad) {
    return ColoredBox(
      key: const ValueKey('versions-header'),
      color: bgOf(context),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: hPad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: _gap),
            const OcpVersionsTableHeader(),
            const SizedBox(height: _gap),
            Divider(color: borderOf(context), height: 1),
          ],
        ),
      ),
    );
  }

  Widget _refreshable(Widget scrollView) => RefreshIndicator(
    onRefresh: _loadVersions,
    color: kRed,
    backgroundColor: surfaceOf(context),
    child: scrollView,
  );

  List<Widget> _rowSlivers({required bool wide, required double hPad}) => [
    SliverPadding(
      padding: EdgeInsets.fromLTRB(hPad, _gap, hPad, 0),
      sliver: SliverList.separated(
        itemCount: _versions.length,
        separatorBuilder: (_, _) => const SizedBox(height: _gap),
        itemBuilder: (context, i) {
          final v = _versions[i];
          // The Release Status dashboard for the patch release, in the
          // stream of its own major (5.0.1 -> 5-stable). A malformed
          // latestStable has no page, so the row isn't tappable.
          final url = v.releaseStatusUrl;
          return OcpVersionRow(
            version: v,
            phase: _phases[i],
            wide: wide,
            onTap: url == null ? null : () => _openUrl(url),
          );
        },
      ),
    ),
    SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 0),
        child: _buildFooter(),
      ),
    ),
    const SliverToBoxAdapter(child: SizedBox(height: 20)),
  ];

  /// The source note and the GitHub link, at the CVE detail's reading size
  /// (13 w400). textSecondary, not textMuted, which fails 4.5:1; the link
  /// in [linkOf], not kRed (CLAUDE.md: links use linkOf).
  Widget _buildFooter() {
    final secondary = textSecondaryOf(context);
    final reading = TextStyle(
      fontFamily: kFontSans,
      fontSize: 13,
      fontWeight: FontWeight.w400,
      color: secondary,
    );

    return Column(
      key: const ValueKey('versions-footer'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(Icons.source, size: 12, color: secondary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Source: openshift/cincinnati-graph-data — '
                'candidate → fast → stable promotion pipeline',
                style: reading,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        InkWell(
          key: const ValueKey('versions-github-link'),
          onTap: () =>
              _openUrl('https://github.com/openshift/cincinnati-graph-data'),
          child: Text(
            'View on GitHub →',
            style: reading.copyWith(color: linkOf(context)),
          ),
        ),
      ],
    );
  }
}
