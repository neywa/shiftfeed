import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/digest.dart';
import '../repositories/article_repository.dart';
import '../theme/app_theme.dart';
import '../widgets/briefing_entry.dart';
import '../widgets/cve_record_row.dart' show useWideTable;
import '../widgets/error_state.dart';
import '../widgets/filter_pill.dart';
import '../widgets/offline_banner.dart';
import 'desktop_page_scroll.dart';
import 'desktop_sections.dart';

/// The Daily Shift: every daily AI briefing in full, the newest on top, one
/// scroll all the way back to the first. A pill above the list starts it at
/// a month instead. On desktop a centre-column section, on the phone a route
/// (`openDigest`); both behind `checkDigestAccess` (main_app_bar.dart). Reads
/// [ArticleRepository.fetchDigests].
class DailyShiftScreen extends StatefulWidget {
  /// Test seam, like `ReleasesScreen(repository:)`.
  final ArticleRepository? repository;

  /// Test seam for the READ MORE links.
  final BriefingLinkOpener? onOpenArticle;

  /// Whether this is the visible centre-column section; see
  /// `ReleasesScreen.isActive`. Always true for the pushed route.
  final bool isActive;

  /// Bumped by the desktop shell's refresh button; see
  /// `ReleasesScreen.refreshToken`.
  final int refreshToken;

  /// Clock for the new-day check on a revisit; a test seam.
  final DateTime Function() now;

  const DailyShiftScreen({
    super.key,
    this.isActive = true,
    this.refreshToken = 0,
    this.repository,
    @visibleForTesting this.onOpenArticle,
    @visibleForTesting this.now = DateTime.now,
  });

  @override
  State<DailyShiftScreen> createState() => _DailyShiftScreenState();
}

class _DailyShiftScreenState extends State<DailyShiftScreen> {
  static const int _pageSize = 10;

  /// The 8dp rhythm of the control band, as on the other tabs.
  static const double _gap = 8;

  static final DateFormat _monthFormat = DateFormat('MMMM yyyy');

  late final ArticleRepository _repository =
      widget.repository ?? ArticleRepository();
  final ScrollController _scrollController = ScrollController();
  final MenuController _menuController = MenuController();

  /// The 1st of the month the list starts at; null is LATEST.
  DateTime? _month;

  List<Digest> _digests = [];

  /// The `before` of the next page ([DigestPage.nextBefore]).
  DateTime? _nextBefore;
  bool _hasMore = true;
  bool _isLoading = true;
  bool _loadFailed = false;
  bool _isLoadingMore = false;

  /// The last next page failed. Scrolling doesn't try again by itself; the
  /// Retry under the rows does.
  bool _moreFailed = false;

  /// The ends of the month menu. The newest comes from the last LATEST
  /// load, the oldest from its own request; without both there is no pill.
  DateTime? _newestDate;
  DateTime? _firstDate;
  bool _isLoadingFirstDate = false;

  /// When page one last loaded successfully, for the new-day check.
  DateTime? _loadedAt;

  /// Bumped by every [_load]. An answer from an older generation (the month
  /// changed while it was in flight) is dropped.
  int _loadGen = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_loadMoreNearEnd);
    _load();
  }

  @override
  void didUpdateWidget(DailyShiftScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) _reloadOnRevisit();
    if (oldWidget.refreshToken != widget.refreshToken) _refreshNow();
  }

  /// After the frame, as in [_reloadOnRevisit]. Skipped while a load is in
  /// flight.
  void _refreshNow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isLoading || _isLoadingMore) return;
      _load();
    });
  }

  /// On a revisit, reload only if the last load failed or came up empty, or
  /// if the list starts at LATEST and was loaded on an earlier UTC day: there
  /// is one briefing a day, and a reload would lose the reader's place. So
  /// not the other sections' `kSectionStaleAfter`. After the frame, because
  /// a load jumps the list to the top, which must not happen mid-build.
  void _reloadOnRevisit() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isActive || _isLoading || _isLoadingMore) return;
      if (_digests.isEmpty ||
          _loadFailed ||
          (_month == null && _loadedOnEarlierDay())) {
        _load();
      }
    });
  }

  bool _loadedOnEarlierDay() {
    final loaded = _loadedAt?.toUtc();
    if (loaded == null) return false;
    final now = widget.now().toUtc();
    return DateTime.utc(
      loaded.year,
      loaded.month,
      loaded.day,
    ).isBefore(DateTime.utc(now.year, now.month, now.day));
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _loadMoreNearEnd() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (!position.hasContentDimensions) return;
    if (position.pixels >= position.maxScrollExtent - 400) _loadMore();
  }

  /// A short page can leave the list too short to scroll, and then no
  /// scroll would ever ask for the next one.
  void _loadMoreIfShort() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadMoreNearEnd();
    });
  }

  /// The next page with a briefing in it. A page whose rows were all
  /// skipped is no reason to stop.
  Future<DigestPage> _fetchPage(DateTime? before) async {
    var page = await _repository.fetchDigests(limit: _pageSize, before: before);
    while (page.digests.isEmpty && page.hasMore) {
      page = await _repository.fetchDigests(
        limit: _pageSize,
        before: page.nextBefore,
      );
    }
    return page;
  }

  /// Page one for the current month. The list restarts at the top, except
  /// on desktop with [keepOffset], as on the releases screen.
  Future<void> _load({bool keepOffset = false}) async {
    final gen = ++_loadGen;
    final month = _month;
    setState(() {
      _isLoading = true;
      _loadFailed = false;
      _isLoadingMore = false;
      _moreFailed = false;
    });
    if (!(keepOffset && DesktopSectionScope.contains(context)) &&
        _scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    _loadFirstDate();
    try {
      final page = await _fetchPage(
        // Everything before the next month starts, so the month's last
        // briefing comes first. Month 13 is January.
        month == null ? null : DateTime(month.year, month.month + 1),
      );
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _digests = page.digests;
        _nextBefore = page.nextBefore;
        _hasMore = page.hasMore;
        if (month == null) _newestDate = page.digests.firstOrNull?.digestDate;
        _loadedAt = widget.now();
        _isLoading = false;
      });
      _loadMoreIfShort();
    } catch (e) {
      debugPrint('DailyShiftScreen: load error: $e');
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _isLoading = false;
        _loadFailed = true;
      });
    }
  }

  /// Where the month menu ends. On its own, so it never holds up or fails
  /// the list; while it is missing, every [_load] tries again.
  Future<void> _loadFirstDate() async {
    if (_firstDate != null || _isLoadingFirstDate) return;
    _isLoadingFirstDate = true;
    try {
      final date = await _repository.fetchFirstDigestDate();
      if (mounted) setState(() => _firstDate = date);
    } catch (e) {
      debugPrint('DailyShiftScreen: first date error: $e');
    } finally {
      _isLoadingFirstDate = false;
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore || _isLoading || _moreFailed) return;
    final gen = _loadGen;
    setState(() => _isLoadingMore = true);
    try {
      final page = await _fetchPage(_nextBefore);
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _digests = [..._digests, ...page.digests];
        _nextBefore = page.nextBefore;
        _hasMore = page.hasMore;
        _isLoadingMore = false;
      });
      _loadMoreIfShort();
    } catch (e) {
      debugPrint('DailyShiftScreen: loadMore error: $e');
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _isLoadingMore = false;
        _moreFailed = true;
      });
    }
  }

  void _retryMore() {
    setState(() => _moreFailed = false);
    _loadMore();
  }

  /// The old rows go at once: if the load fails, another month's rows must
  /// not stand under the new choice.
  void _setMonth(DateTime? month) {
    if (month == _month) return;
    setState(() {
      _month = month;
      _digests = [];
    });
    _load(keepOffset: true);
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
              leading: IconButton(
                icon: Icon(
                  Icons.arrow_back,
                  size: 20,
                  color: textSecondaryOf(context),
                ),
                tooltip: 'Back',
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              title: const Text(
                'THE DAILY SHIFT',
                style: AppTextStyles.screenTitle,
              ),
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
              builder: (context, constraints) => _buildList(
                context,
                wide: useWideTable(context, constraints.maxWidth),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// One scroll view in every state: the top area (desktop section) or the
  /// control band (phone), then the entries or the state's message.
  Widget _buildList(BuildContext context, {required bool wide}) {
    final inSection = DesktopSectionScope.maybeOf(context) != null;
    final hPad = inSection || wide ? DesktopSectionTopArea.hPad : 16.0;
    return RefreshIndicator(
      onRefresh: _load,
      color: kRed,
      backgroundColor: surfaceOf(context),
      child: DesktopPageScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: inSection
                // No word inset: the entries have no cards around them.
                ? DesktopSectionTopArea(
                    keyPrefix: 'daily-shift',
                    control: _buildMonthPill(context),
                    title: 'THE DAILY SHIFT',
                    end: 'WRITTEN BY AI',
                    endKey: const ValueKey('daily-shift-header-end'),
                  )
                : _buildBand(hPad),
          ),
          if (_isLoading)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CircularProgressIndicator(color: kRed)),
            )
          else if (_digests.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _loadFailed
                  ? ErrorState(
                      title: "Couldn't load briefings",
                      body: 'Check your connection and try again.',
                      onRetry: _load,
                    )
                  : _buildEmpty(context),
            )
          else ...[
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: hPad),
              sliver: SliverList.builder(
                itemCount: _digests.length,
                itemBuilder: (context, i) => _buildItem(context, i, wide: wide),
              ),
            ),
            SliverToBoxAdapter(child: _buildEnd(context)),
          ],
        ],
      ),
    );
  }

  /// The phone tabs' band: [_gap], a pill-high row, [_gap], a 1dp divider.
  Widget _buildBand(double hPad) {
    return Padding(
      key: const ValueKey('daily-shift-band'),
      padding: EdgeInsets.fromLTRB(hPad, _gap, hPad, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Pill-high also without the pill, so nothing moves when it
          // comes. heightOf is measured in the slot's own context.
          Builder(
            builder: (context) => SizedBox(
              height: FilterPill.heightOf(context),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: _buildMonthPill(context),
              ),
            ),
          ),
          const SizedBox(height: _gap),
          Divider(
            key: const ValueKey('daily-shift-band-divider'),
            color: borderOf(context),
            height: 1,
          ),
        ],
      ),
    );
  }

  static String _monthLabel(DateTime? month) =>
      month == null ? 'LATEST' : _monthFormat.format(month).toUpperCase();

  /// Null while either end of the month menu is unknown.
  Widget? _buildMonthPill(BuildContext context) {
    final newest = _newestDate;
    final first = _firstDate;
    if (newest == null || first == null) return null;
    final active = _month != null;
    final firstMonth = DateTime(first.year, first.month);
    return MenuAnchor(
      controller: _menuController,
      alignmentOffset: const Offset(0, 4),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(surfaceOf(context)),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        side: WidgetStatePropertyAll(BorderSide(color: borderOf(context))),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
      ),
      menuChildren: [
        _menuItem(context, null),
        for (
          var m = DateTime(newest.year, newest.month);
          !m.isBefore(firstMonth);
          m = DateTime(m.year, m.month - 1)
        )
          _menuItem(context, m),
      ],
      child: Semantics(
        button: true,
        child: FilterPill(
          key: const ValueKey('daily-shift-month-pill'),
          label: _monthLabel(_month),
          selected: active,
          leading: Icon(
            Icons.expand_more,
            size: 14,
            color: active ? onAccent(kRed) : textSecondaryOf(context),
          ),
          onTap: () => _menuController.isOpen
              ? _menuController.close()
              : _menuController.open(),
        ),
      ),
    );
  }

  Widget _menuItem(BuildContext context, DateTime? month) {
    final selected = month == _month;
    return Semantics(
      selected: selected,
      child: MenuItemButton(
        key: ValueKey('daily-shift-month-${_monthLabel(month)}'),
        onPressed: () => _setMonth(month),
        child: Text(
          _monthLabel(month),
          style: TextStyle(
            fontFamily: kFontSans,
            fontSize: 13,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            color: selected ? textPrimaryOf(context) : textSecondaryOf(context),
          ),
        ),
      ),
    );
  }

  /// Entry [i], with the divider that separates it from the one before and
  /// its month's heading if it is the first of that month in the list.
  Widget _buildItem(BuildContext context, int i, {required bool wide}) {
    final digest = _digests[i];
    final date = digest.digestDate;
    final previous = i == 0 ? null : _digests[i - 1].digestDate;
    final newMonth =
        previous == null ||
        previous.year != date.year ||
        previous.month != date.month;
    return Column(
      key: ValueKey('daily-shift-${digest.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (i > 0) Divider(color: borderOf(context), height: 1, thickness: 1),
        if (newMonth)
          Padding(
            padding: const EdgeInsets.only(top: 20),
            child: Semantics(
              header: true,
              container: true,
              label: _monthFormat.format(date),
              child: ExcludeSemantics(
                child: Text(
                  _monthLabel(date),
                  key: const ValueKey('daily-shift-month-heading'),
                  style: AppTextStyles.sectionLabel.copyWith(
                    color: textSecondaryOf(context),
                  ),
                ),
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.symmetric(vertical: wide ? 24 : 12),
          child: BriefingEntry(
            digest: digest,
            wide: wide,
            onOpenArticle: widget.onOpenArticle,
          ),
        ),
      ],
    );
  }

  /// Under the last entry: the next page's spinner, or its Retry. Clears
  /// the system's bottom bar.
  Widget _buildEnd(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        top: 12,
        bottom: 20 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Center(
        child: _isLoadingMore
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(color: kRed, strokeWidth: 2),
              )
            : _moreFailed
            ? TextButton.icon(
                key: const ValueKey('daily-shift-retry-more'),
                onPressed: _retryMore,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text("Couldn't load more. Retry"),
                style: TextButton.styleFrom(foregroundColor: linkOf(context)),
              )
            : const SizedBox.shrink(),
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.article_outlined, size: 48, color: textMutedOf(context)),
            const SizedBox(height: 16),
            Text(
              'No briefings yet',
              key: const ValueKey('daily-shift-empty'),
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
}
