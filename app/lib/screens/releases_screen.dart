import 'package:flutter/material.dart';

import '../models/article.dart';
import '../models/release_project.dart';
import '../repositories/article_repository.dart';
import '../theme/app_theme.dart';
import '../utils/open_article.dart';
import '../widgets/cve_record_row.dart'
    show cveHeaderStyle, formatCveDate, useWideTable;
import '../widgets/error_state.dart';
import '../widgets/filter_pill.dart';
import '../widgets/offline_banner.dart';
import 'desktop_scroll_link.dart';
import 'desktop_sections.dart';

/// The feed's release green (also a private constant in home_screen,
/// article_card and digest_screen). Used for the row icon and the selected
/// PROJECT pill. Known gap: white pill text on it measures 3.07:1, under
/// 4.5:1, the same as the feed's RELEASES pill.
const Color _kReleaseGreen = Color(0xFF00AA44);

/// How a row opens its article. [openArticle] in production; a test seam.
typedef ReleaseArticleOpener =
    void Function(BuildContext context, Article article, {bool desktop});

/// Every GitHub release and layered-operator GA, newest first, filterable
/// by project ([kReleaseProjects]). A desktop centre-column section, opened
/// from the left nav or the LATEST RELEASES VIEW ALL. Reads [ArticleRepository.fetchReleases].
class ReleasesScreen extends StatefulWidget {
  /// Test seam, like `CveScreen(repository:)`.
  final ArticleRepository? repository;

  /// Test seam: [openArticle] would launch a URL or push a WebView.
  final ReleaseArticleOpener? onOpenArticle;

  /// Whether this is the visible centre-column section. The State is kept
  /// alive in an `IndexedStack`, so `initState` runs only once; the parent
  /// flips this when the section is selected so an empty, failed or stale
  /// load is redone on revisit.
  final bool isActive;

  /// Bumped by the desktop shell's refresh button. A change reloads page
  /// one after the frame, unless a load is in flight. Sort and filters are
  /// kept; paging and scroll restart at the top, like a stale reload.
  final int refreshToken;

  /// Clock for the stale check ([kSectionStaleAfter]); a test seam.
  final DateTime Function() now;

  const ReleasesScreen({
    super.key,
    this.isActive = true,
    this.refreshToken = 0,
    this.repository,
    @visibleForTesting this.onOpenArticle,
    @visibleForTesting this.now = DateTime.now,
  });

  @override
  State<ReleasesScreen> createState() => _ReleasesScreenState();
}

class _ReleasesScreenState extends State<ReleasesScreen> {
  static const int _pageSize = 30;

  /// The 8dp rhythm of the control block, as on the CVE screen.
  static const double _gap = 8;

  /// Gap between the PROJECT label and its pills.
  static const double _labelGap = 10;

  late final ArticleRepository _repository =
      widget.repository ?? ArticleRepository();
  final ScrollController _scrollController = ScrollController();

  ReleaseProject _project = kReleaseProjects.first;

  /// Desktop only: whether the PROJECT row behind the FILTERS toggle is
  /// shown. Collapsed by default; plain State, so it lasts one session and
  /// is never persisted (as the CVE screen's).
  bool _filtersExpanded = false;
  List<Article> _articles = [];
  bool _isLoading = true;
  bool _loadFailed = false;
  bool _isLoadingMore = false;
  bool _hasMore = true;

  /// When page one last loaded successfully, for the stale check.
  DateTime? _loadedAt;

  /// Bumped by every [_load]. A response from an older generation (the
  /// project changed while it was in flight) is dropped.
  int _loadGen = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _load();
  }

  @override
  void didUpdateWidget(ReleasesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) _reloadOnRevisit();
    if (oldWidget.refreshToken != widget.refreshToken) _refreshNow();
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
  /// data is fresh or a load is in flight. The project filter is a State field, so a reload keeps it.
  ///
  /// After the frame, because this is called from didUpdateWidget and a
  /// load jumps the list to the top, which must not happen mid-build.
  void _reloadOnRevisit() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isActive || _isLoading || _isLoadingMore) return;
      if (_articles.isEmpty ||
          _loadFailed ||
          isSectionStale(_loadedAt, widget.now())) {
        _load();
      }
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 400) _loadMore();
  }

  /// Page one for the current project. Every project change comes through
  /// here, which is what resets pagination.
  Future<void> _load() async {
    final gen = ++_loadGen;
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
      final rows = await _repository.fetchReleases(
        limit: _pageSize,
        projectTag: _project.tag,
      );
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _articles = rows;
        _loadedAt = widget.now();
        _hasMore = rows.length == _pageSize;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('ReleasesScreen: load error: $e');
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
      final rows = await _repository.fetchReleases(
        limit: _pageSize,
        offset: _articles.length,
        projectTag: _project.tag,
      );
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _articles = [..._articles, ...rows];
        _hasMore = rows.length == _pageSize;
        _isLoadingMore = false;
      });
    } catch (e) {
      // A failed page 2+ keeps the rows already on screen.
      debugPrint('ReleasesScreen: loadMore error: $e');
      if (!mounted || gen != _loadGen) return;
      setState(() => _isLoadingMore = false);
    }
  }

  void _setProject(ReleaseProject project) {
    if (project == _project) return;
    setState(() => _project = project);
    _load();
  }

  void _open(Article article, {required bool desktop}) {
    final opener = widget.onOpenArticle ?? openArticle;
    opener(context, article, desktop: desktop);
  }

  @override
  Widget build(BuildContext context) {
    final bg = bgOf(context);
    return Scaffold(
      backgroundColor: bg,
      // In a desktop section the shell's header band is the only bar.
      appBar: DesktopSectionScope.maybeOf(context) != null
          ? null
          : AppBar(
              title: Text('RELEASES', style: AppTextStyles.screenTitle),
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
                // Otherwise the mobile layout: two-line rows, the PROJECT
                // row scrolling away with the list.
                final desktop = useWideTable(context, constraints.maxWidth);
                // 12 on desktop, like the CVE list; 16 on mobile.
                final hPad = desktop ? 12.0 : 16.0;
                return desktop
                    ? _buildDesktopList(hPad)
                    : _buildMobileList(hPad);
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Mobile: the PROJECT row is the list's first sliver and scrolls away
  /// with the rows. No column header.
  Widget _buildMobileList(double hPad) {
    final controls = SliverToBoxAdapter(
      child: _buildControls(desktop: false, hPad: hPad, divider: true),
    );
    if (_loadFailed && _articles.isEmpty) {
      return CustomScrollView(slivers: [controls, _errorSliver()]);
    }
    return _refreshable(
      CustomScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          controls,
          ..._bodySlivers(desktop: false, hPad: hPad),
        ],
      ),
    );
  }

  /// Desktop: the FILTERS toggle (and, expanded, the PROJECT row) and
  /// (when rows show) the column header sit in a fixed area above the rows'
  /// scroll view, so only the rows scroll. Collapsed, the area is the CVE
  /// screen's shape (_gap, one pill-high row, the header band), so the
  /// header divider sits at the same y on both. No height cap, unlike the
  /// CVE screen: expanded, the pills take two lines at most here (720dp and
  /// up).
  Widget _buildDesktopList(double hPad) {
    final showHeader = !_isLoading && _articles.isNotEmpty;
    final fixed = ColoredBox(
      key: const ValueKey('releases-fixed-area'),
      color: bgOf(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildControls(desktop: true, hPad: hPad, divider: !showHeader),
          if (showHeader) _buildHeader(hPad),
        ],
      ),
    );

    final Widget rows = _loadFailed && _articles.isEmpty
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

    // As on the CVE screen: nothing scrolls under the app bar on desktop,
    // so its scrolled-under tint would be a false cue. The notifications
    // stop here, above the app bar's observer and below the
    // RefreshIndicator and scrollbar, which still see them.
    // Inside a desktop section (no app bar) they go on up, because the
    // shell's one-scroll link (DesktopScrollLink) finds the centre and makes
    // the right panel follow it through them.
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
      title: "Couldn't load releases",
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
    else if (_articles.isEmpty)
      SliverFillRemaining(hasScrollBody: false, child: _buildEmpty())
    else
      SliverPadding(
        padding: EdgeInsets.fromLTRB(hPad, topGap ? _gap : 0, hPad, 0),
        sliver: SliverList.separated(
          itemCount: _articles.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, i) {
            final a = _articles[i];
            return ReleaseRow(
              article: a,
              wide: desktop,
              onTap: () => _open(a, desktop: desktop),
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

  /// The desktop column header ([ReleasesTableHeader]), fixed below the
  /// PROJECT row. Its divider replaces the controls' own.
  Widget _buildHeader(double hPad) {
    return ColoredBox(
      key: const ValueKey('releases-header'),
      color: bgOf(context),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: hPad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: _gap),
            const ReleasesTableHeader(),
            const SizedBox(height: _gap),
            Divider(color: borderOf(context), height: 1),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty() {
    final message = _project.tag == null
        ? 'No releases yet'
        : 'No ${_project.label} releases yet';
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.rocket_launch_outlined,
              size: 48,
              color: textMutedOf(context),
            ),
            const SizedBox(height: 16),
            Text(
              message,
              key: const ValueKey('releases-empty'),
              textAlign: TextAlign.center,
              style: TextStyle(color: textSecondaryOf(context)),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Retry'),
              style: OutlinedButton.styleFrom(
                foregroundColor: kRed,
                side: BorderSide(color: kRed.withValues(alpha: 0.5)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The control block. [divider] false (desktop with the header showing)
  /// ends at its last row: the header's own gap and divider follow.
  ///
  /// Mobile: the PROJECT row inline. Desktop: the FILTERS toggle on the
  /// left edge, alone while collapsed (no pill is built), then 2 × [_gap]
  /// and the PROJECT row when expanded, the CVE screen's spacing.
  Widget _buildControls({
    required bool desktop,
    required double hPad,
    required bool divider,
  }) {
    return Padding(
      key: const ValueKey('releases-controls'),
      padding: EdgeInsets.fromLTRB(hPad, _gap, hPad, divider ? _gap : 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (desktop) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: filtersToggle(
                context,
                key: const ValueKey('releases-filters-toggle'),
                count: _project.tag == null ? 0 : 1,
                expanded: _filtersExpanded,
                onTap: () =>
                    setState(() => _filtersExpanded = !_filtersExpanded),
              ),
            ),
            if (_filtersExpanded) ...[
              const SizedBox(height: _gap * 2),
              _projectRow(),
            ],
          ] else
            _projectRow(),
          if (divider) ...[
            const SizedBox(height: _gap),
            Divider(color: borderOf(context), height: 1),
          ],
        ],
      ),
    );
  }

  /// The PROJECT row: the label, then the pills in a Wrap, so they wrap at
  /// narrow widths and large text scales instead of overflowing.
  Widget _projectRow() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Pill-high and centred, so the label sits on the first line of
        // pills. heightOf is measured in the slot's own context, under the
        // Scaffold's Material, as on the CVE screen.
        Builder(
          builder: (context) => SizedBox(
            height: FilterPill.heightOf(context),
            child: Center(
              child: Text(
                'PROJECT',
                key: const ValueKey('releases-row-label'),
                softWrap: false,
                style: cveHeaderStyle(context),
              ),
            ),
          ),
        ),
        const SizedBox(width: _labelGap),
        Expanded(
          child: Wrap(
            key: const ValueKey('releases-project-pills'),
            spacing: 8,
            runSpacing: _gap,
            children: [
              for (final p in kReleaseProjects)
                FilterPill(
                  key: ValueKey('releases-project-${p.tag ?? 'all'}'),
                  label: p.label,
                  selected: p == _project,
                  selectedColor: _kReleaseGreen,
                  onTap: () => _setProject(p),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Lays [child] out at full size but paints nothing, takes no taps and has
/// no semantics: a fixed column's invisible width reserve. The technique of
/// `_reserve` in cve_record_row.dart, which is private there.
Widget _reserve(Widget child) => Visibility(
  visible: false,
  maintainSize: true,
  maintainAnimation: true,
  maintainState: true,
  child: child,
);

/// A column exactly as wide as the widest of [reserve], from layout alone
/// (never a TextPainter in build). [child] is stretched over the column and
/// placed by [alignment], so it can never widen it: a long source name
/// ellipsises inside instead. A null [child] still reserves the width.
class _FixedColumn extends StatelessWidget {
  final List<Widget> reserve;
  final Widget? child;
  final AlignmentGeometry alignment;

  const _FixedColumn({
    super.key,
    required this.reserve,
    required this.child,
    required this.alignment,
  });

  @override
  Widget build(BuildContext context) {
    final c = child;
    return Stack(
      children: [
        for (final r in reserve) _reserve(r),
        if (c != null)
          Positioned.fill(
            child: Align(alignment: alignment, child: c),
          ),
      ],
    );
  }
}

/// The project cell: the project's icon ([releaseIconOf]: layers for
/// OpenShift, otherwise the rocket) in release green, 12dp, then 6dp, then
/// the label in the row-label style. The label ellipsises if the cell is squeezed (the
/// source-name fallback in the fixed desktop column).
Widget _projectCell(
  BuildContext context,
  String label,
  IconData icon, {
  Key? key,
}) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    Icon(icon, size: 12, color: _kReleaseGreen),
    const SizedBox(width: 6),
    Flexible(
      child: Text(
        label,
        key: key,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: cveHeaderStyle(context),
      ),
    ),
  ],
);

/// One release in the list. `Card(margin: zero)`, 6dp radius, as
/// `CveRecordRow`.
///
/// **[wide] (see [useWideTable]):** one line through
/// [_ReleasesTableLine], shared with [ReleasesTableHeader]: project | title
/// | date. **Narrow:** line 1 the project and the date on the right, line 2
/// the title, at most two lines.
///
/// The label is [releaseProjectOf], else `article.source`. Because the
/// column reserves are real Text, `find.text` finds them too: tests look
/// the row's parts up by their `release-row-*` keys.
class ReleaseRow extends StatelessWidget {
  final Article article;
  final bool wide;
  final VoidCallback onTap;

  const ReleaseRow({
    super.key,
    required this.article,
    required this.onTap,
    this.wide = false,
  });

  /// The [wide] row's inset, as `CveRecordRow.wideContentPadding`: 24dp
  /// each side. [ReleasesTableHeader] takes its left and right from here.
  static const EdgeInsets wideContentPadding = EdgeInsets.fromLTRB(
    24,
    14,
    24,
    14,
  );

  /// The narrow row's inset, as `CveRecordRow.contentPadding`.
  static const EdgeInsets contentPadding = EdgeInsets.fromLTRB(17, 14, 14, 14);

  /// As the CVE row title: IBM Plex Sans 14 w600.
  static TextStyle titleStyle(BuildContext context) => TextStyle(
    fontFamily: kFontSans,
    fontSize: 14,
    fontWeight: FontWeight.w600,
    color: textPrimaryOf(context),
    height: 1.35,
  );

  /// The title's family, size and weight in textSecondary (textMuted fails
  /// 4.5:1 on the card).
  static TextStyle dateStyle(BuildContext context) => TextStyle(
    fontFamily: kFontSans,
    fontSize: 14,
    fontWeight: FontWeight.w600,
    color: textSecondaryOf(context),
  );

  @override
  Widget build(BuildContext context) {
    final project = releaseProjectOf(article);
    final label = project?.label ?? article.source;
    final icon = releaseIconOf(project);
    final date = Text(
      formatCveDate(article.publishedAt ?? article.createdAt),
      key: const ValueKey('release-row-date'),
      maxLines: 1,
      softWrap: false,
      style: dateStyle(context),
    );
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
        child: Padding(
          padding: wide ? wideContentPadding : contentPadding,
          child: wide
              ? _ReleasesTableLine(
                  keyPrefix: 'release-row',
                  project: _projectCell(
                    context,
                    label,
                    icon,
                    key: const ValueKey('release-row-project'),
                  ),
                  title: Text(
                    article.title,
                    key: const ValueKey('release-row-title'),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle(context),
                  ),
                  date: date,
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: _projectCell(
                              context,
                              label,
                              icon,
                              key: const ValueKey('release-row-project'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        date,
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      article.title,
                      key: const ValueKey('release-row-title'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle(context),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// The desktop table's columns, shared by the wide [ReleaseRow] and
/// [ReleasesTableHeader], so each header word sits over its column by
/// construction. project | 24 | title (Expanded) | 12 | date.
///
/// The project column reserves every project cell (each
/// [kReleaseProjects] label but ALL, with its [releaseIconOf] icon) and
/// the header word PROJECT. The date column reserves day 30 of all twelve months (Plex
/// digits are tabular, month names are not: May is widest) and the header
/// word PUBLISHED. Project is start-aligned, date end-aligned.
class _ReleasesTableLine extends StatelessWidget {
  final String keyPrefix;
  final Widget? project;
  final Widget title;
  final Widget? date;

  const _ReleasesTableLine({
    required this.keyPrefix,
    required this.title,
    this.project,
    this.date,
  });

  static const double _projectGap = 24;
  static const double _dateGap = 12;

  @override
  Widget build(BuildContext context) {
    final headerStyle = cveHeaderStyle(context);
    final dateStyle = ReleaseRow.dateStyle(context);
    Widget word(String text) =>
        Text(text, maxLines: 1, softWrap: false, style: headerStyle);
    ValueKey<String> col(String name) => ValueKey('$keyPrefix-col-$name');

    return Row(
      children: [
        _FixedColumn(
          key: col('project'),
          alignment: AlignmentDirectional.centerStart,
          reserve: [
            for (final p in kReleaseProjects)
              if (p.tag != null)
                _projectCell(context, p.label, releaseIconOf(p)),
            word('PROJECT'),
          ],
          child: project,
        ),
        const SizedBox(width: _projectGap),
        Expanded(child: title),
        const SizedBox(width: _dateGap),
        _FixedColumn(
          key: col('date'),
          alignment: AlignmentDirectional.centerEnd,
          reserve: [
            for (var m = 1; m <= 12; m++)
              Text(
                formatCveDate(
                  DateTime.utc(2026, m, 1),
                ).replaceFirst('1 ', '30 '),
                maxLines: 1,
                softWrap: false,
                style: dateStyle,
              ),
            word('PUBLISHED'),
          ],
          child: date,
        ),
      ],
    );
  }
}

/// The desktop column header: PROJECT | TITLE | PUBLISHED in the row-label
/// style. Built through [_ReleasesTableLine] and inset by
/// [ReleaseRow.wideContentPadding], so each word sits over its column.
/// Words are keyed `releases-header-<col>`, columns
/// `releases-header-col-<col>`.
class ReleasesTableHeader extends StatelessWidget {
  const ReleasesTableHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final style = cveHeaderStyle(context);
    Widget cell(String name, String text) => Text(
      text,
      key: ValueKey('releases-header-$name'),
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
        child: _ReleasesTableLine(
          keyPrefix: 'releases-header',
          project: cell('project', 'PROJECT'),
          title: Align(
            alignment: AlignmentDirectional.centerStart,
            child: cell('title', 'TITLE'),
          ),
          date: cell('date', 'PUBLISHED'),
        ),
      ),
    );
  }
}
