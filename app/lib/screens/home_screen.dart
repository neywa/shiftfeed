import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timeago/timeago.dart' as timeago;

import '../models/article.dart';
import '../models/cve_record.dart';
import '../models/ocp_version.dart';
import '../models/release_project.dart';
import '../models/scraper_health.dart';
import '../repositories/article_repository.dart';
import '../repositories/cve_repository.dart';
import '../services/bookmark_service.dart';
import '../services/entitlement_service.dart';
import '../theme/app_theme.dart';
import '../theme/text_metrics.dart';
import '../theme/theme_notifier.dart';
import '../utils/open_article.dart';
import '../widgets/article_card.dart';
import '../widgets/back_to_top_button.dart';
import '../widgets/brand_title.dart';
import '../widgets/cve_record_row.dart'
    show CveBadge, CveSeverityLetter, cveHeaderStyle;
import '../widgets/desktop_search_field.dart';
import '../widgets/error_state.dart';
import '../widgets/filter_pill.dart';
import '../widgets/left_panel_links.dart';
import '../widgets/main_app_bar.dart';
import '../widgets/offline_banner.dart';
import '../widgets/paywall_sheet.dart';
import '../widgets/sidebar_section_header.dart';
import '../widgets/source_icon.dart';
import 'bookmarks_screen.dart';
import 'cve_screen.dart';
import 'desktop_page_scroll.dart';
import 'desktop_sections.dart';
import 'nav_tabs.dart';
import 'releases_screen.dart';
import 'settings_screen.dart';
import 'submit_screen.dart';
import 'versions_screen.dart';

const double _desktopBreakpoint = 900;

/// Width of the desktop left sidebar, and of the header band's wordmark
/// slot above it.
const double _kLeftSidebarWidth = 240;

/// Width of the desktop right sidebar, shown beside every section, and of
/// the header band's actions slot above it.
const double _kRightSidebarWidth = 280;

/// Font size of the header band's wordmark. Its vertical [ProBadge] is
/// sized off this so the two stay in step.
const double _kDesktopWordmarkSize = 24;

/// Padding above and below the wordmark, inside the header band.
const double _kDesktopHeaderPadding = 24;

/// Height of the header band's search field.
const double _kDesktopSearchHeight = 40;

/// The desktop feed's side padding: the table sections' `hPad`, so the
/// feed's divider and cards share their left and right edges.
const double _kFeedHPad = 12;

/// The desktop feed's vertical rhythm: the table sections' `_gap`.
const double _kFeedGap = 8;

/// The least room the band leaves above and below the search field.
const double _kDesktopSearchMinGap = 8;

/// Height of the desktop header band, without its divider: 24 + the taller
/// of the wordmark's line box and its PRO badge + 24, or the search field
/// plus 8 above and below if that is more.
///
/// Measured, not computed: the wordmark's line box depends on the font's
/// metrics, the ambient [DefaultTextStyle] and the text scale, the way
/// [FilterPill.heightOf] measures a pill. Call it from a context under the
/// Scaffold, where the wordmark itself resolves its style.
double desktopHeaderHeightOf(BuildContext context) {
  // Mirrors WordmarkText: "Shift" upright, "FEED" italic, Plex Sans Bold.
  final painter = TextPainter(
    text: TextSpan(
      style: DefaultTextStyle.of(context).style.merge(
            const TextStyle(
              fontFamily: kFontSans,
              fontSize: _kDesktopWordmarkSize,
              fontWeight: FontWeight.w700,
            ),
          ),
      children: const [
        TextSpan(text: 'Shift'),
        TextSpan(text: 'FEED', style: TextStyle(fontStyle: FontStyle.italic)),
      ],
    ),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final content = math.max(painter.height, kFontBox * _kDesktopWordmarkSize);
  painter.dispose();
  return math.max(
    _kDesktopHeaderPadding * 2 + content,
    _kDesktopSearchHeight + _kDesktopSearchMinGap * 2,
  );
}
const Color _kReleaseGreen = Color(0xFF00AA44);
const Color _kSecurityOrange = Color(0xFFFF6600);
const String _kOcpVersionsSource = 'OCP Versions';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const int _pageSize = 30;
  static const double _loadMoreThreshold = 200;

  final ArticleRepository _repository = ArticleRepository();
  final ScrollController _scrollController = ScrollController();

  /// Desktop: everything below the header scrolls as one page. No page
  /// registers with it on mobile.
  late final DesktopPageScroll _pageScroll = DesktopPageScroll(
    section: () => _desktopSection,
    topRoute: (section) => _nestedObserver(section)?.top,
    topPageRoute: (section) => _nestedObserver(section)?.topPage,
  );
  final TextEditingController _searchController = TextEditingController();

  /// The desktop header band's text on the CVE section: a CVE number search
  /// (see CveScreen.searchQuery), independent of the feed's text.
  final TextEditingController _cveSearchController = TextEditingController();
  String _cveSearchQuery = '';

  List<Article> _articles = [];
  List<Article> _filteredArticles = [];
  List<String> _sources = [];
  Map<String, int> _stableSourceCounts = {};
  List<OcpVersion> _ocpVersions = [];
  List<CveRecord> _latestCves = [];
  List<Article> _latestReleases = [];
  final CveRepository _cveRepository = CveRepository();
  List<String> _topTags = [];
  Map<String, bool> _bookmarkStates = {};
  /// Last-known scrape run plus fetch throttling. Health is derived from
  /// it at render time (see scraper_health.dart), never stored.
  late final ScraperStatusPoller _statusPoller =
      ScraperStatusPoller(fetch: _repository.fetchLastScrapedAt);
  Timer? _statusTimer;
  AppLifecycleListener? _lifecycle;

  /// False while the app is paused / hidden (a background browser tab on
  /// web). The status tick does nothing then.
  bool _appActive = true;
  String? _selectedSource;
  String? _tagFilter;
  String _searchQuery = '';
  bool _isLoading = true;
  bool _loadFailed = false;
  bool _hasMore = true;

  /// Raised by every restart of the feed (launch, a source or tag, a
  /// refresh). An answer from an older generation, next pages included, is
  /// dropped, as [_searchGeneration] does for searches.
  int _feedGeneration = 0;

  /// A restart is waiting for its answer: no next page may start. Not
  /// [_isLoading], which stays false during a pull to refresh.
  bool _isRestarting = false;
  int _bottomNavIndex = 0;

  /// What the desktop shell's centre column shows. Not persisted.
  DesktopSection _desktopSection = DesktopSection.feed;

  /// The CVE section's own Navigator: the list, with a detail on top.
  final GlobalKey<NavigatorState> _cveNavigatorKey =
      GlobalKey<NavigatorState>();

  /// The Settings section's own Navigator: Settings, with About or CVE
  /// notifications on top.
  final GlobalKey<NavigatorState> _settingsNavigatorKey =
      GlobalKey<NavigatorState>();

  /// Per section, bumped by the header band's refresh button; the section's
  /// screen reloads when its token changes. Versions, CVEs and Releases.
  final Map<DesktopSection, int> _refreshTokens = {};

  /// Rebuild the header band when a nested Navigator's stack changes, so
  /// refresh greys out and the Back arrow shows while a CVE detail, About
  /// or CVE notifications is open. One observer per Navigator: an observer attaches to only one.
  late final _CanPopObserver _cveObserver = _CanPopObserver(
    _onNestedStackChanged,
  );
  late final _CanPopObserver _settingsObserver = _CanPopObserver(
    _onNestedStackChanged,
  );

  bool _isSearchMode = false;
  List<Article> _searchResults = [];
  bool _isSearching = false;

  /// The last search failed: neither results nor "no results" are known.
  bool _searchFailed = false;

  /// What [_searchResults], [_isSearching] and [_searchFailed] belong to.
  /// [_searchQuery] is the text in the field, ahead of it while typing.
  String _searchedQuery = '';

  /// Raised by every search and every change of the text. An answer from an
  /// older generation is dropped.
  int _searchGeneration = 0;
  Timer? _searchDebounce;
  bool _showSearchBar = false;

  bool _isPro = false;
  bool _showTrialExpiredBanner = false;

  static const String _kTrialBannerDismissedPref = 'trial_banner_dismissed';

  List<Article> get _displayArticles =>
      _isSearchMode ? _searchResults : _filteredArticles;

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;
  Color get _surface => _isDark ? kSurface : kLightSurface;
  Color get _surface2 => _isDark ? kSurface2 : kLightSurface2;
  Color get _border => _isDark ? kBorder : kLightBorder;
  Color get _textPrimary => _isDark ? kTextPrimary : kLightTextPrimary;
  Color get _textSecondary =>
      _isDark ? kTextSecondary : kLightTextSecondary;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadSources();
    _loadSourceCounts();
    _loadOcpVersions();
    _loadLatestCves();
    _loadLatestReleases();
    _loadTopTags();
    _loadScraperStatus();
    _startStatusRefresh();
    _bootstrapEntitlement();
    _loadBookmarkStates();
    EntitlementService.instance.addListener(_onEntitlementChanged);
  }

  /// Fired by [EntitlementService] when entitlement may have changed
  /// (sign-in / sign-out, purchase, restore). Pro now requires an
  /// authenticated session, so a sign-out re-locks gated UI and a sign-in
  /// unlocks it — without restarting the app.
  void _onEntitlementChanged() {
    if (mounted) _refreshProAndReload();
  }

  /// Re-reads entitlement and reloads the feed so history pagination and any
  /// Pro-gated rows reflect the new state.
  Future<void> _refreshProAndReload() async {
    final isPro = await EntitlementService.instance.isPro();
    if (!mounted) return;
    if (isPro != _isPro) setState(() => _isPro = isPro);
    await _loadArticles(reset: true);
  }

  Future<void> _bootstrapEntitlement() async {
    final isPro = await EntitlementService.instance.isPro();
    if (!mounted) return;
    setState(() => _isPro = isPro);
    await _loadArticles(reset: true);
    if (!isPro) {
      final expired = await EntitlementService.instance.hasExpiredTrial();
      if (!mounted || !expired) return;
      final prefs = await SharedPreferences.getInstance();
      final dismissed = prefs.getBool(_kTrialBannerDismissedPref) ?? false;
      if (dismissed || !mounted) return;
      setState(() => _showTrialExpiredBanner = true);
    }
  }

  Future<void> _dismissTrialBanner() async {
    setState(() => _showTrialExpiredBanner = false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kTrialBannerDismissedPref, true);
  }

  /// Long-press handler on the app title — flips the debug-only PRO
  /// override and re-reads `isPro` so paywall-gated UI lights up
  /// immediately. Wired only when [kDebugMode] is true; release builds
  /// pass `null` to the GestureDetector so the gesture is a no-op.
  Future<void> _toggleDevPro() async {
    if (!kDebugMode) return;
    final messenger = ScaffoldMessenger.of(context);
    final newValue =
        await EntitlementService.instance.toggleDevProOverride();
    await _refreshProAfterPaywall();
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text('Dev PRO mode: ${newValue ? "ON" : "OFF"}'),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  Future<void> _refreshProAfterPaywall() async {
    final isPro = await EntitlementService.instance.isPro();
    if (!mounted || isPro == _isPro) return;
    setState(() => _isPro = isPro);
    if (isPro) {
      _loadArticles(reset: true);
    }
  }

  Future<void> _loadTopTags() async {
    final tags = await _repository.fetchTopTags(limit: 10, days: 30);
    if (!mounted || tags.isEmpty) return;
    setState(() => _topTags = tags);
  }

  /// Throttled by [ScraperStatusPoller.refresh] (60 s), so pagination
  /// calling this once per page costs at most one GitHub call a minute.
  Future<void> _loadScraperStatus() async {
    final fetched = await _statusPoller.refresh();
    if (fetched && mounted) setState(() {});
  }

  /// Keeps the System Status card honest while the app stays open: a
  /// one-minute tick re-renders it (so age and bucket advance) and refetches
  /// every 10 min; returning to the app refetches right away.
  void _startStatusRefresh() {
    final initial = WidgetsBinding.instance.lifecycleState;
    // Web can report null before the first lifecycle event.
    _appActive = initial == null || initial == AppLifecycleState.resumed;
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChange);
    _statusTimer = Timer.periodic(kScraperStatusTick, (_) => _onStatusTick());
  }

  void _onLifecycleChange(AppLifecycleState state) {
    final wasActive = _appActive;
    _appActive = state == AppLifecycleState.resumed;
    if (!mounted || wasActive || !_appActive) return;
    setState(() {});
    _loadScraperStatus();
  }

  void _onStatusTick() {
    if (!mounted || !_appActive) return;
    // The card only exists in the desktop shell; skip the work on mobile.
    if (MediaQuery.sizeOf(context).width < _desktopBreakpoint) return;
    setState(() {});
    if (_statusPoller.refetchDue) _loadScraperStatus();
  }

  Color _scraperStatusColor(ScraperHealth health) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    switch (health) {
      case ScraperHealth.ok:
        return isDark
            ? const Color(0xFF00FF88)
            : const Color(0xFF007A3D);
      case ScraperHealth.delayed:
        return const Color(0xFFFFAA00);
      case ScraperHealth.issue:
        return const Color(0xFFFF0000);
      case ScraperHealth.unknown:
        return const Color(0xFF888888);
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _pageScroll.dispose();
    _searchController.dispose();
    _cveSearchController.dispose();
    _searchDebounce?.cancel();
    _statusTimer?.cancel();
    _lifecycle?.dispose();
    EntitlementService.instance.removeListener(_onEntitlementChanged);
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    // The desktop scroll view is there in the message states too (searching,
    // empty, error): nothing to page.
    if (_isSearching || _displayArticles.isEmpty) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - _loadMoreThreshold &&
        !_isLoading &&
        !_isRestarting &&
        _hasMore) {
      _loadArticles();
    }
  }

  /// Refresh, the feed's Retry and pull to refresh: loads again what is
  /// still missing from the side panels. They load once, at launch, so a
  /// failure there would otherwise last until a restart. Blocks with data
  /// are not requested again. Not called by [_loadArticles], which also runs
  /// at launch and on every source or tag click.
  ///
  /// The source counts are not here: [_loadArticles] always reloads them.
  void _reloadEmptyBlocks() {
    if (_sources.isEmpty) _loadSources();
    if (_topTags.isEmpty) _loadTopTags();
    if (_ocpVersions.isEmpty) _loadOcpVersions();
    if (_latestCves.isEmpty) _loadLatestCves();
    if (_latestReleases.isEmpty) _loadLatestReleases();
  }

  /// The feed's reload when the user asks for one. With a search showing,
  /// a failed one too, that search runs again as well, because it is the
  /// list the user sees; the future is then the search's, so a pull's ring
  /// stays until the search has answered.
  Future<void> _refreshFeed({bool fromPullToRefresh = false}) {
    _reloadEmptyBlocks();
    final feed = _loadArticles(
      reset: true,
      fromPullToRefresh: fromPullToRefresh,
    );
    if (!_isSearchMode) return feed;
    return _performSearch(
      _searchedQuery,
      fromPullToRefresh: fromPullToRefresh,
    );
  }

  // fetchSources, fetchSourceCounts and fetchTopTags return an empty result
  // when they fail, so an empty one never replaces data we have.

  Future<void> _loadSources() async {
    final sources = await _repository.fetchSources();
    if (!mounted || sources.isEmpty) return;
    setState(() => _sources = sources);
  }

  Future<void> _loadSourceCounts() async {
    final counts = await _repository.fetchSourceCounts(days: 7);
    if (!mounted || counts.isEmpty) return;
    setState(() => _stableSourceCounts = counts);
  }

  Future<void> _loadOcpVersions() async {
    // Mirror the Versions screen's error handling: a failed fetch must not
    // become an uncaught throw in this fire-and-forget future. On failure the
    // sidebar keeps whatever it had (empty at launch) and logs, rather than
    // silently swallowing an exception or disagreeing unpredictably.
    try {
      final versions = await _repository.fetchOcpVersions();
      if (!mounted) return;
      setState(() => _ocpVersions = versions);
    } on RepoException catch (e) {
      debugPrint('HomeScreen: OCP versions load failed: $e');
    }
  }

  Future<void> _loadLatestCves() async {
    // fetchLatestCveRecords throws (unlike the old cve_alerts read, which
    // swallowed errors). A failure keeps the list empty, which hides the
    // sidebar block, as an empty catalogue does.
    try {
      final records = await _cveRepository.fetchLatestCveRecords(limit: 4);
      if (!mounted) return;
      setState(() => _latestCves = records);
    } on RepoException catch (e) {
      debugPrint('HomeScreen: latest CVEs load failed: $e');
    }
  }

  Future<void> _loadLatestReleases() async {
    // The releases screen's ALL list minus OpenShift promotions
    // (excludeOcp): LATEST OCP RELEASES sits right above this block, and
    // Red Hat promotes in batches that would fill all three rows. So the
    // rows are a subset of its VIEW ALL, not necessarily its top 3.
    // Independent of the feed's source/tag filters. A failure keeps the
    // list empty, which hides the sidebar block.
    try {
      final releases = await _repository.fetchReleases(
        limit: 3,
        excludeOcp: true,
      );
      if (!mounted) return;
      setState(() => _latestReleases = releases);
    } on RepoException catch (e) {
      debugPrint('HomeScreen: latest releases load failed: $e');
    }
  }

  Future<void> _loadBookmarkStates() async {
    final urls = await BookmarkService.instance.getBookmarks();
    if (!mounted) return;
    setState(() {
      _bookmarkStates = {for (final url in urls) url: true};
    });
  }

  Future<void> _toggleBookmark(Article article) async {
    final messenger = ScaffoldMessenger.of(context);
    await BookmarkService.instance.toggleBookmark(article.url);
    final bookmarked = await BookmarkService.instance.isBookmarked(article.url);
    if (!mounted) return;
    setState(() => _bookmarkStates[article.url] = bookmarked);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          bookmarked ? 'Article saved' : 'Bookmark removed',
          style: TextStyle(
            fontSize: 13,
            color: textPrimaryOf(context),
          ),
        ),
        backgroundColor: surfaceOf(context),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: BorderSide(color: borderOf(context)),
        ),
      ),
    );
  }

  List<OcpVersion> get _displayedOcpVersions {
    final active = _ocpVersions.where((v) => v.isActive).toList()
      ..sort((a, b) => b.compareChannelTo(a));
    return active.take(4).toList();
  }

  String _buildVersionSummary() {
    final versions = _displayedOcpVersions;
    if (versions.isEmpty) return '';
    final versionStrings = versions.map((v) => v.latestStable).toList();
    if (versionStrings.length == 1) {
      return 'Latest stable version is ${versionStrings[0]}';
    }
    final allButLast = versionStrings.sublist(0, versionStrings.length - 1);
    final last = versionStrings.last;
    return 'Latest stable versions are ${allButLast.join(', ')} and $last';
  }

  Future<void> _loadArticles({
    bool reset = false,
    bool fromPullToRefresh = false,
  }) async {
    // On reset we do NOT wipe `_articles` up-front anymore — if the
    // fetch fails (e.g. offline), keeping the previously loaded list
    // visible is far better than blanking the screen and leaving the
    // user with a misleading "No articles yet" empty state. A new source
    // or tag is different: `_selectFeed` empties the list, because the old
    // one belongs to another selection.
    //
    // When the call comes from a pull-to-refresh, the `RefreshIndicator`
    // already shows its own spinning ring, so we deliberately leave
    // `_isLoading` alone — otherwise the in-body `_PollingIndicator`
    // would render at the same time, producing two overlapping spinners.
    final wasReset = reset;
    final hadArticles = _articles.isNotEmpty;
    if (reset) _feedGeneration++;
    final generation = _feedGeneration;
    if (reset) {
      setState(() {
        _isRestarting = true;
        _hasMore = true;
        // A pull keeps the error too, until the answer: without it the
        // empty list would claim "No articles yet" while it loads.
        if (!fromPullToRefresh) {
          _isLoading = true;
          _loadFailed = false;
        }
      });
      // Desktop: a restarted list starts at its top. No page is registered
      // on mobile.
      _pageScroll.sectionToTop(DesktopSection.feed);
    } else {
      setState(() => _isLoading = true);
    }

    final List<Article> results;
    try {
      results = await _repository.fetchArticles(
        limit: _pageSize,
        offset: reset ? 0 : _articles.length,
        source: _selectedSource,
        tag: _tagFilter,
        // Web has no paywall path; treat web users as unlimited so the
        // free-limit tile (which prompts a paywall that won't render)
        // does not appear.
        isPro: _isPro || kIsWeb,
      );
    } on RepoException {
      if (!mounted || generation != _feedGeneration) return;
      setState(() {
        _isLoading = false;
        _isRestarting = false;
        _loadFailed = true;
      });
      if (wasReset && hadArticles) {
        _showRefreshFailedSnack();
      }
      // Still refresh the auxiliary widgets — they fail independently
      // and have their own catch-and-return-empty fallbacks.
      _loadSourceCounts();
      _loadScraperStatus();
      return;
    }

    if (!mounted || generation != _feedGeneration) return;
    setState(() {
      if (wasReset) {
        _articles = List<Article>.from(results);
      } else {
        _articles.addAll(results);
      }
      _hasMore = results.length == _pageSize;
      _isLoading = false;
      _isRestarting = false;
      _loadFailed = false;
    });
    _filterArticles();
    _loadSourceCounts();
    _loadScraperStatus();
  }

  void _showRefreshFailedSnack() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          "Couldn't refresh — you may be offline",
          style: TextStyle(fontSize: 13, color: textPrimaryOf(context)),
        ),
        backgroundColor: surfaceOf(context),
        duration: const Duration(seconds: 3),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: BorderSide(color: borderOf(context)),
        ),
      ),
    );
  }

  /// Never by the search text: searching is the server's job
  /// ([_performSearch]). Filtering here too made a feed that loaded within
  /// the search debounce claim that it has no articles.
  List<Article> _applyFilter(List<Article> source) {
    if (_tagFilter == null) return List.of(source);
    return source.where((a) => a.tags.contains(_tagFilter!)).toList();
  }

  void _filterArticles() {
    setState(() => _filteredArticles = _applyFilter(_articles));
  }

  /// Leaves search mode, and drops a search that is waiting or running.
  /// Call it inside setState.
  void _resetSearch() {
    _searchDebounce?.cancel();
    _searchGeneration++;
    _isSearchMode = false;
    _isSearching = false;
    _searchFailed = false;
    _searchResults = [];
    _searchedQuery = '';
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    // A running search is for the old text. Its spinner stays until the new
    // one, which the debounce below always starts.
    _searchGeneration++;
    setState(() => _searchQuery = value);

    if (value.isEmpty) {
      _pageScroll.sectionToTop(DesktopSection.feed);
      setState(_resetSearch);
      _filterArticles();
      return;
    }

    _searchDebounce = Timer(const Duration(milliseconds: 400), () {
      _performSearch(value);
    });
  }

  /// A pull keeps what is showing until the answer: its ring is the
  /// spinner already.
  Future<void> _performSearch(
    String query, {
    bool fromPullToRefresh = false,
  }) async {
    if (query.isEmpty) return;
    _pageScroll.sectionToTop(DesktopSection.feed);
    final generation = ++_searchGeneration;
    setState(() {
      _isSearchMode = true;
      if (!fromPullToRefresh) {
        _isSearching = true;
        _searchFailed = false;
      }
      _searchedQuery = query;
    });
    var results = const <Article>[];
    var failed = false;
    try {
      results = await _repository.searchArticles(query: query);
    } on RepoException {
      failed = true;
    }
    if (!mounted || generation != _searchGeneration) return;
    setState(() {
      _searchResults = results;
      _searchFailed = failed;
      _isSearching = false;
    });
  }

  void _onSourceSelected(String? source) {
    final changed = source != _selectedSource || _tagFilter != null;
    // A search covers every source, so it can't stay under a picked one.
    // All News with nothing picked keeps it: that is the way back to it
    // from another section.
    if ((changed || source != null) &&
        (_isSearchMode || _searchQuery.isNotEmpty)) {
      _exitSearch();
    }
    if (changed) _selectFeed(source: source);
  }

  void _onTagSelected(String tag) {
    if (_tagFilter == tag) return;
    _selectFeed(tag: tag);
  }

  /// Shows another source or tag. The list is emptied at once, so the old
  /// selection's articles never show under the new highlight: not while
  /// loading, and not after a failure.
  void _selectFeed({String? source, String? tag}) {
    setState(() {
      _selectedSource = source;
      _tagFilter = tag;
      _articles = [];
      _filteredArticles = [];
    });
    _loadArticles(reset: true);
  }

  void _onArticleTap(Article article, {required bool desktop}) {
    openArticle(context, article, desktop: desktop);
  }

  /// Filter the feed by tapping a tag pill on an article card.
  ///
  /// Reuses the search box as the single filter surface (same mechanism as
  /// the desktop "Popular tags" sidebar) so the active filter is visible and
  /// clearable in one place. On mobile the search bar isn't shown by
  /// default — opening it here makes the applied `#tag` discoverable.
  void _onArticleTagTap(String tag) {
    final tagQuery = '#$tag';
    if (!_showSearchBar) {
      setState(() => _showSearchBar = true);
    }
    _searchController.text = tagQuery;
    _searchController.selection = TextSelection.collapsed(
      offset: tagQuery.length,
    );
    _onSearchChanged(tagQuery);
    // Desktop: at once, like every other start of the page.
    if (_pageScroll.sectionToTop(DesktopSection.feed)) return;
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  Future<void> _openDigest() => openDigest(context);

  /// Switches the desktop shell's centre column. Leaving Saved re-reads the
  /// bookmark states, because articles may have been removed there. What a
  /// nested Navigator has open (a CVE detail, About) is still open on
  /// return.
  ///
  /// The page starts at its top, also when the section was already showing.
  /// Going back passes [toTop] false: it returns to where the user was.
  void _showSection(DesktopSection section, {bool toTop = true}) {
    final previous = _desktopSection;
    if (section == previous) {
      // Clicked again: from a CVE detail back to the list, from About back
      // to Settings.
      _popToFirst(section);
    } else {
      setState(() => _desktopSection = section);
      if (previous == DesktopSection.saved) _loadBookmarkStates();
    }
    _pageScroll.refresh();
    if (toTop) _pageScroll.toTop();
  }

  /// The sections with their own Navigator, so a screen they push opens in
  /// the centre column. Null for the rest.
  GlobalKey<NavigatorState>? _nestedNavigatorKey(DesktopSection section) =>
      switch (section) {
        DesktopSection.cves => _cveNavigatorKey,
        DesktopSection.settings => _settingsNavigatorKey,
        _ => null,
      };

  /// The observer on [section]'s nested Navigator, if it has one.
  _CanPopObserver? _nestedObserver(DesktopSection section) =>
      switch (section) {
        DesktopSection.cves => _cveObserver,
        DesktopSection.settings => _settingsObserver,
        _ => null,
      };

  /// The current section's nested Navigator when it has a page (a CVE
  /// detail, About, CVE notifications) open over its first route; null
  /// otherwise. A bottom sheet on top doesn't count: the header shows no
  /// Back arrow over a sheet.
  NavigatorState? _desktopBackTarget() {
    final nested = _nestedNavigatorKey(_desktopSection)?.currentState;
    if (nested == null || !nested.canPop()) return null;
    return _nestedObserver(_desktopSection)?.top is PageRoute ? nested : null;
  }

  void _popToFirst(DesktopSection section) => _nestedNavigatorKey(
    section,
  )?.currentState?.popUntil((route) => route.isFirst);

  /// System back on any section but the feed: what the section's nested
  /// Navigator has open (a CVE detail, About, a sheet) first, then the feed.
  /// Only the current section counts, because a hidden section keeps its
  /// stack as it was.
  void _onDesktopBack() {
    final nested = _nestedNavigatorKey(_desktopSection)?.currentState;
    if (nested != null && nested.canPop()) {
      nested.maybePop();
      return;
    }
    _showSection(DesktopSection.feed, toTop: false);
  }

  /// A LATEST CVES row: the CVE section with that CVE's detail on top, so
  /// back lands on the list. After the frame, because on a first visit the
  /// section's Navigator doesn't exist until then. The list under the
  /// detail stays where it was.
  void _openCveDetail(String cveId) {
    _showSection(DesktopSection.cves, toTop: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final cves = _cveNavigatorKey.currentState;
      if (!mounted || cves == null) return;
      _popToFirst(DesktopSection.cves);
      cves.push(cveDetailRoute(cveId, repository: _cveRepository));
    });
  }

  /// A left-nav feed entry (All News or a source) or a TOP SOURCES row:
  /// back to the feed, then the filter. Two steps because [_onSourceSelected] returns early when
  /// the source is already the selected one.
  void _showFeedFor(String? source) {
    _showSection(DesktopSection.feed);
    _onSourceSelected(source);
  }

  void _comingSoon() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Coming soon'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= _desktopBreakpoint) {
          return _buildDesktop(context);
        }
        return _buildMobile(context);
      },
    );
  }

  // ================= MOBILE =================

  Widget _buildMobile(BuildContext context) {
    final isFeed = _bottomNavIndex == NavTab.feed.index;
    // The feed's search holds back only on the feed tab. A feed search left
    // open there must neither block a back on another tab nor be closed by
    // one (the CVE tab's own search bar has its own PopScope, and every
    // PopScope on the route hears a blocked back).
    final feedSearchOpen = isFeed && (_showSearchBar || _isSearchMode);
    return PopScope(
      canPop: !feedSearchOpen,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop &&
            _bottomNavIndex == NavTab.feed.index &&
            (_showSearchBar || _isSearchMode)) {
          _exitSearch();
        }
      },
      child: Scaffold(
        appBar: isFeed ? _buildMobileAppBar() : null,
        body: Column(
          children: [
            if (isFeed && _showTrialExpiredBanner) _buildTrialBanner(),
            const OfflineBanner(),
            Expanded(
              child: IndexedStack(
                index: _bottomNavIndex,
                children: [
                  RefreshIndicator(
                    onRefresh: () => _refreshFeed(fromPullToRefresh: true),
                    color: kRed,
                    backgroundColor: _surface,
                    child: _buildMobileList(),
                  ),
                  // Order MUST match NavTab.values — this list is indexed
                  // by _bottomNavIndex. Pinned by nav_tabs_test.dart.
                  VersionsScreen(
                    isActive: _bottomNavIndex == NavTab.versions.index,
                    isTab: true,
                  ),
                  CveScreen(
                    isActive: _bottomNavIndex == NavTab.cves.index,
                    isTab: true,
                  ),
                  BookmarksScreen(
                    isActive: _bottomNavIndex == NavTab.saved.index,
                    isTab: true,
                  ),
                  const SettingsScreen(isTab: true),
                ],
              ),
            ),
          ],
        ),
        bottomNavigationBar: BottomNavigationBar(
        backgroundColor: _surface,
        type: BottomNavigationBarType.fixed,
        selectedItemColor: kRed,
        unselectedItemColor: _textSecondary,
        showUnselectedLabels: true,
        currentIndex: _bottomNavIndex,
        selectedLabelStyle: const TextStyle(fontSize: 10, letterSpacing: 1.0),
        unselectedLabelStyle: const TextStyle(fontSize: 10, letterSpacing: 1.0),
        onTap: (i) {
          // Derived from NavTab, never a literal: a hardcoded bound left
          // stale by a tab insert routes a real tab to "Coming soon".
          if (!NavTab.isValidIndex(i)) {
            _comingSoon();
            return;
          }
          setState(() => _bottomNavIndex = i);
          if (i == NavTab.feed.index) {
            _loadBookmarkStates();
          }
        },
        // Built from NavTab, so this can't drift out of alignment with
        // the IndexedStack children above.
        items: bottomNavItems,
      ),
      ),
    );
  }

  PreferredSizeWidget _buildMobileAppBar() {
    if (_showSearchBar) return _buildMobileSearchAppBar();
    return MainAppBar(
      onSearch: () => setState(() => _showSearchBar = true),
      onBrandLongPress: kDebugMode ? _toggleDevPro : null,
      bottom: _buildMobileFilterChips(),
      // The chip row's 8px top/bottom padding, the chips themselves and the
      // 1dp grey divider under them (CLAUDE.md, the CVE 8dp rhythm: Feed,
      // Versions and CVEs share one band, so the first card never moves).
      bottomHeight: 16 + _mobileChipHeight + 1,
    );
  }

  /// Must stay >= the chips' natural height or the AppBar bottom overflows.
  /// Delegated to [FilterPill], which owns the type size and padding this
  /// depends on — re-deriving it here is how it goes stale.
  double get _mobileChipHeight => FilterPill.heightOf(context);

  PreferredSizeWidget _buildMobileSearchAppBar() {
    return AppBar(
      leading: IconButton(
        icon: Icon(Icons.arrow_back, color: _textSecondary),
        onPressed: _exitSearch,
      ),
      titleSpacing: 0,
      title: TextField(
        controller: _searchController,
        autofocus: true,
        onChanged: _onSearchChanged,
        style: TextStyle(color: _textPrimary, fontSize: 15),
        cursorColor: kRed,
        decoration: InputDecoration(
          hintText: 'Search articles or #tag...',
          hintStyle: TextStyle(color: _textSecondary, fontSize: 15),
          border: InputBorder.none,
          isDense: true,
        ),
      ),
      actions: [
        if (_searchQuery.isNotEmpty)
          IconButton(
            icon: Icon(Icons.clear, color: _textSecondary, size: 20),
            onPressed: () {
              _searchController.clear();
              _onSearchChanged('');
            },
            tooltip: 'Clear',
          ),
        const SizedBox(width: 4),
      ],
      bottom: PreferredSize(
        preferredSize: Size.fromHeight(
          _isSearchMode && !_isSearching && _searchResults.isNotEmpty
              ? 25
              : 1,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_isSearchMode && !_isSearching && _searchResults.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '${_searchResults.length} results',
                    style: AppTextStyles.caption.copyWith(color: _textSecondary),
                  ),
                ),
              ),
            Container(height: 1, color: kRed),
          ],
        ),
      ),
    );
  }

  void _exitSearch() {
    setState(() {
      _showSearchBar = false;
      _searchController.clear();
      _resetSearch();
      _searchQuery = '';
    });
    _filterArticles();
  }

  Widget _buildMobileFilterChips() {
    final chips = <Widget>[
      FilterPill(
        label: 'ALL',
        selected: _selectedSource == null && _tagFilter == null,
        onTap: () => _onSourceSelected(null),
      ),
      FilterPill(
        label: 'RELEASES',
        selected: _tagFilter == 'release',
        onTap: () => _onTagSelected('release'),
        selectedColor: _kReleaseGreen,
      ),
      FilterPill(
        label: 'SECURITY',
        selected: _tagFilter == 'security',
        onTap: () => _onTagSelected('security'),
        selectedColor: _kSecurityOrange,
      ),
      FilterPill(
        label: 'OCP',
        selected: _selectedSource == _kOcpVersionsSource,
        onTap: () => _onSourceSelected(_kOcpVersionsSource),
        selectedColor: _kReleaseGreen,
      ),
      for (final s in _sources)
        FilterPill(
          label: s.toUpperCase(),
          selected: _selectedSource == s,
          onTap: () => _onSourceSelected(s),
        ),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              for (int i = 0; i < chips.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                chips[i],
              ],
            ],
          ),
        ),
        // The CVE screen's divider, inset to the feed cards' edges.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: _kFeedHPad),
          child: Divider(color: borderOf(context), height: 1),
        ),
      ],
    );
  }

  Widget _buildMobileList() {
    if (_isSearchMode && _isSearching) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: _kFeedGap),
        children: [
          const SizedBox(height: 160),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    color: kRed,
                    strokeWidth: 2,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Searching...',
                  style: AppTextStyles.caption.copyWith(color: _textSecondary),
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (_isSearchMode && _searchFailed) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: _kFeedGap),
        children: [
          const SizedBox(height: 80),
          _searchErrorState(),
        ],
      );
    }

    if (_isSearchMode && !_isSearching && _searchResults.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: _kFeedGap),
        children: [
          const SizedBox(height: 120),
          Center(child: _searchEmptyState()),
        ],
      );
    }

    if (!_isSearchMode &&
        _filteredArticles.isEmpty &&
        !_isLoading &&
        _loadFailed) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: _kFeedGap),
        children: [
          const SizedBox(height: 80),
          ErrorState(
            title: "Couldn't reach the server",
            body: 'Pull to retry, or check your connection.',
            onRetry: _refreshFeed,
          ),
        ],
      );
    }

    if (!_isSearchMode && _filteredArticles.isEmpty && !_isLoading) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: _kFeedGap),
        children: [
          const SizedBox(height: 120),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.rss_feed, size: 56, color: textMutedOf(context)),
                const SizedBox(height: 12),
                Text(
                  'No articles yet',
                  style: TextStyle(color: _textSecondary),
                ),
                const SizedBox(height: 4),
                Text(
                  'Pull to refresh',
                  style: AppTextStyles.caption.copyWith(color: _textSecondary),
                ),
              ],
            ),
          ),
        ],
      );
    }

    final showLoader = _isLoading && !_isSearchMode;
    final showFreeLimit = !_isSearchMode &&
        !_isLoading &&
        _repository.hasReachedFreeLimit &&
        _displayArticles.isNotEmpty;
    final itemCount = _displayArticles.length +
        (showLoader ? 1 : 0) +
        (showFreeLimit ? 1 : 0);

    return ListView.separated(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      // _kFeedGap below the chip row's divider, as on the CVE and Versions
      // tabs.
      padding: const EdgeInsets.only(top: _kFeedGap, bottom: 12),
      itemCount: itemCount,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        if (index >= _displayArticles.length) {
          if (showFreeLimit && index == _displayArticles.length) {
            return _buildFreeLimitTile();
          }
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: _PollingIndicator(),
          );
        }
        final article = _displayArticles[index];
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: ArticleCard(
            article: article,
            onTap: () => _onArticleTap(article, desktop: false),
            showBookmarkButton: true,
            isBookmarked: _bookmarkStates[article.url] ?? false,
            onBookmarkToggle: () => _toggleBookmark(article),
            onTagTap: _onArticleTagTap,
          ),
        );
      },
    );
  }

  /// A search that failed. Its Retry runs the same search again.
  Widget _searchErrorState() {
    return ErrorState(
      title: "Couldn't reach the server",
      body: 'Check your connection and try again.',
      onRetry: () => _performSearch(_searchedQuery),
    );
  }

  Widget _searchEmptyState() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.search_off, size: 48, color: textMutedOf(context)),
        const SizedBox(height: 16),
        Text(
          'No results for "$_searchedQuery"',
          style: TextStyle(color: _textSecondary),
        ),
        const SizedBox(height: 8),
        Text(
          _searchedQuery.startsWith('#')
              ? 'No articles found with tag $_searchedQuery'
              : 'Try a different search term or use #tag to search by tag',
          style: AppTextStyles.caption.copyWith(color: _textSecondary),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        TextButton(
          onPressed: _clearSearch,
          child: const Text('Clear search'),
        ),
      ],
    );
  }

  /// Clears the CVE section's search: the header field and the query the
  /// CVE list is driven by. Also the list's own "Clear search" button.
  void _clearCveSearch() {
    _cveSearchController.clear();
    setState(() => _cveSearchQuery = '');
  }

  /// The selected source or tag stays: the feed underneath is still its.
  void _clearSearch() {
    _searchController.clear();
    _onSearchChanged('');
  }

  // ================= DESKTOP =================

  Widget _buildDesktop(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          if (_showTrialExpiredBanner) _buildTrialBanner(),
          // The other sections' screens bring their own banner.
          if (_desktopSection == DesktopSection.feed) const OfflineBanner(),
          // One band over all three columns, on every section.
          _buildDesktopTopBar(),
          Expanded(
            // All three columns scroll as one page.
            child: DesktopPageFrame(
              scroll: _pageScroll,
              child: Row(
                // The side columns shrink-wrap: without this a short one
                // would float in the middle of a tall window.
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildLeftSidebar(),
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        DesktopSectionStack(
                          current: _desktopSection,
                          builder: _buildDesktopSection,
                          onBack: _onDesktopBack,
                          scroll: _pageScroll,
                        ),
                        Positioned(
                          right: BackToTopButton.inset,
                          bottom: BackToTopButton.inset,
                          child: _buildBackToTop(),
                        ),
                      ],
                    ),
                  ),
                  _buildRightSidebar(),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Floats over the centre column, on every section and sub-page.
  Widget _buildBackToTop() {
    return Actions(
      actions: _pageScroll.scrollActions,
      child: ValueListenableBuilder<bool>(
        valueListenable: _pageScroll.showBackToTop,
        builder: (context, visible, _) => BackToTopButton(
          visible: visible,
          onPressed: () => _pageScroll.backToTop(
            animate: !MediaQuery.disableAnimationsOf(context),
          ),
        ),
      ),
    );
  }

  /// One centre-column section. The screens keep `isTab: false`, and inside
  /// [DesktopSectionStack]'s [DesktopSectionScope] they show no AppBar: the
  /// header band above is the only bar, with the Back arrow for a page on a
  /// nested Navigator.
  Widget _buildDesktopSection(DesktopSection section) {
    final isActive = _desktopSection == section;
    return switch (section) {
      DesktopSection.feed => _buildDesktopMain(),
      DesktopSection.versions => VersionsScreen(
          isActive: isActive,
          refreshToken: _refreshTokens[section] ?? 0,
        ),
      // Its own Navigator, so a detail opens in the centre column. The list
      // is a `pages:` entry because that updates on every rebuild; a route
      // builder would keep the first `isActive` forever. The listener keeps
      // this Navigator's "nothing left to pop" from reaching the app: it
      // would tell Android that back is unhandled while the list is showing.
      // DesktopSectionStack's PopScope alone reports that.
      DesktopSection.cves => NotificationListener<NavigationNotification>(
          onNotification: (_) => true,
          child: Navigator(
            key: _cveNavigatorKey,
            observers: [_cveObserver],
            pages: [
              MaterialPage<void>(
                child: CveScreen(
                  isActive: isActive,
                  refreshToken: _refreshTokens[section] ?? 0,
                  searchQuery: _cveSearchQuery,
                  onClearSearch: _clearCveSearch,
                ),
              ),
            ],
            onDidRemovePage: (_) {},
          ),
        ),
      DesktopSection.releases => ReleasesScreen(
          isActive: isActive,
          refreshToken: _refreshTokens[section] ?? 0,
        ),
      DesktopSection.saved => BookmarksScreen(isActive: isActive),
      DesktopSection.submit => SubmitScreen(isActive: isActive),
      // Its own Navigator, as the CVE section's above and for the same
      // reasons, so About and CVE notifications (pushed by Settings on the
      // nearest Navigator) open in the centre column, with the header band's
      // Back arrow leading back to Settings. The listener is the same one, for the same "nothing left
      // to pop".
      DesktopSection.settings => NotificationListener<NavigationNotification>(
          onNotification: (_) => true,
          child: Navigator(
            key: _settingsNavigatorKey,
            observers: [_settingsObserver],
            pages: [
              MaterialPage<void>(
                child: SettingsScreen(
                  onSubmitLink: () => _showSection(DesktopSection.submit),
                ),
              ),
            ],
            onDidRemovePage: (_) {},
          ),
        ),
    };
  }

  /// A nested Navigator pushed, popped, removed or replaced a route.
  /// After the frame, because that can happen during a build.
  void _onNestedStackChanged() {
    _pageScroll.refresh();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  /// The header band's refresh: the feed reloads itself, Versions, CVEs and
  /// Releases reload through their refresh token, and all of them bring back
  /// side panel blocks that are still empty ([_reloadEmptyBlocks]). Null (disabled) on Saved,
  /// Submit and Settings, and while a CVE detail, About or CVE
  /// notifications is open over its section.
  VoidCallback? _desktopRefreshHandler() {
    final section = _desktopSection;
    if (_nestedNavigatorKey(section)?.currentState?.canPop() ?? false) {
      return null;
    }
    return switch (section) {
      DesktopSection.feed => _refreshFeed,
      DesktopSection.versions ||
      DesktopSection.cves ||
      DesktopSection.releases =>
        () {
          _pageScroll.toTop();
          _reloadEmptyBlocks();
          // The feed isn't reloaded here, so nothing else brings these back.
          if (_stableSourceCounts.isEmpty) _loadSourceCounts();
          setState(
            () => _refreshTokens[section] =
                (_refreshTokens[section] ?? 0) + 1,
          );
        },
      DesktopSection.saved ||
      DesktopSection.submit ||
      DesktopSection.settings =>
        null,
    };
  }

  Widget _buildTrialBanner() {
    return Material(
      color: kRed.withValues(alpha: _isDark ? 0.18 : 0.10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: kRed.withValues(alpha: 0.5))),
        ),
        child: Row(
          children: [
            const Icon(Icons.lock_clock, size: 18, color: kRed),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Your trial has ended — subscribe to keep Pro features',
                style: TextStyle(
                  color: _textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton(
              onPressed: () async {
                await PaywallSheet.show(context, reason: PaywallReason.briefing);
                await _refreshProAfterPaywall();
                if (!mounted) return;
                if (_isPro) await _dismissTrialBanner();
              },
              style: TextButton.styleFrom(
                foregroundColor: kRed,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                'Subscribe',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              onPressed: _dismissTrialBanner,
              icon: Icon(Icons.close, size: 18, color: _textSecondary),
              tooltip: 'Dismiss',
              splashRadius: 18,
              padding: const EdgeInsets.all(4),
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFreeLimitTile() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _surface2,
          border: Border.all(color: _border),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Icon(Icons.lock_outline, size: 22, color: kRed),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "You've reached the free limit",
                    style: TextStyle(
                      color: _textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Subscribe to Pro to load the full feed',
                    style: TextStyle(color: _textSecondary, fontSize: 11),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: () async {
                await PaywallSheet.show(
                  context,
                  reason: PaywallReason.briefing,
                );
                await _refreshProAfterPaywall();
              },
              style: OutlinedButton.styleFrom(
                foregroundColor: kRed,
                side: const BorderSide(color: kRed),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.5,
                ),
              ),
              child: const Text('Upgrade'),
            ),
          ],
        ),
      ),
    );
  }

  /// The menu, SOURCES and LINKS, one column in its natural height. Without
  /// sources there is no SOURCES heading and no divider above it: LINKS
  /// brings its own.
  Widget _buildLeftSidebar() {
    return Container(
      width: _kLeftSidebarWidth,
      decoration: BoxDecoration(
        color: _surface,
        border: Border(right: BorderSide(color: _border)),
      ),
      child: DesktopSideColumn(
        scroll: _pageScroll,
        controller: _pageScroll.left,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Column(
                children: [
                  _navItem(
                    icon: Icons.grid_view_rounded,
                    label: 'All News',
                    selected: _desktopSection == DesktopSection.feed &&
                        _selectedSource == null,
                    onTap: () => _showFeedFor(null),
                  ),
                  _sectionNavItem(
                    icon: Icons.verified_outlined,
                    label: 'OCP Versions',
                    section: DesktopSection.versions,
                  ),
                  _sectionNavItem(
                    icon: Icons.shield_outlined,
                    label: 'CVE Alerts',
                    section: DesktopSection.cves,
                  ),
                  _sectionNavItem(
                    icon: Icons.new_releases_outlined,
                    label: 'Releases',
                    section: DesktopSection.releases,
                  ),
                  _sectionNavItem(
                    icon: Icons.bookmark_outline,
                    label: 'Saved',
                    section: DesktopSection.saved,
                  ),
                  _sectionNavItem(
                    icon: Icons.add_link_outlined,
                    label: 'Submit a Link',
                    section: DesktopSection.submit,
                  ),
                  _sectionNavItem(
                    icon: Icons.settings_outlined,
                    label: 'Settings',
                    section: DesktopSection.settings,
                  ),
                ],
              ),
            ),
            if (_sources.isNotEmpty) ...[
              Divider(color: _border, height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'SOURCES',
                    style: AppTextStyles.sectionLabel.copyWith(color: _textSecondary),
                  ),
                ),
              ),
              for (final s in _sources) _sourceItem(s),
            ],
            const LeftPanelLinks(),
          ],
        ),
      ),
    );
  }

  Widget _sectionNavItem({
    required IconData icon,
    required String label,
    required DesktopSection section,
  }) {
    return _navItem(
      icon: icon,
      label: label,
      selected: _desktopSection == section,
      onTap: () => _showSection(section),
    );
  }

  Widget _navItem({
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: selected ? kRed : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Row(
            children: [
              Icon(icon, size: 16, color: selected ? kRed : _textSecondary),
              const SizedBox(width: 10),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  color: selected ? _textPrimary : _textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sourceItem(String source) {
    final selected = _desktopSection == DesktopSection.feed &&
        _selectedSource == source;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _showFeedFor(source),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? _surface2 : Colors.transparent,
            border: Border(
              left: BorderSide(
                color: selected ? kRed : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Row(
            children: [
              SourceIcon(source, size: 16, radius: 3),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  source,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: selected ? _textPrimary : _textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The feed section. The header band above it belongs to the shell
  /// ([_buildDesktop]), shared by every section.
  ///
  /// One scroll view in every state: the top area, then the cards or the
  /// loading, searching, empty or error message. The top area is built in
  /// all of them, so its divider never moves at the top of the page.
  Widget _buildDesktopMain() {
    return DesktopPageScrollView(
      controller: _scrollController,
      slivers: [
        SliverToBoxAdapter(child: _buildDesktopFeedTopArea()),
        _buildDesktopFeedBody(),
      ],
    );
  }

  /// The feed's top area, in the table sections' collapsed shape
  /// (CLAUDE.md, "One divider position"): [_kFeedGap], one row exactly
  /// [FilterPill.heightOf] high, then the header band ([_kFeedGap], the
  /// header line, [_kFeedGap], the divider). So the feed's divider sits at
  /// the same y as the CVE, releases and versions dividers. It scrolls away
  /// with the cards.
  ///
  /// The pill-high row is empty on purpose, as on the Versions screen: the
  /// feed has no controls of its own on desktop.
  Widget _buildDesktopFeedTopArea() {
    return ColoredBox(
      key: const ValueKey('feed-top-area'),
      color: bgOf(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              _kFeedHPad,
              _kFeedGap,
              _kFeedHPad,
              0,
            ),
            // heightOf is measured in the slot's own context, as the tables'
            // toggle rows and the versions slot are.
            child: Builder(
              builder: (context) => SizedBox(
                key: const ValueKey('feed-controls-slot'),
                height: FilterPill.heightOf(context),
              ),
            ),
          ),
          ColoredBox(
            key: const ValueKey('feed-header'),
            color: bgOf(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _kFeedHPad),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: _kFeedGap),
                  _buildDesktopFeedHeaderLine(),
                  const SizedBox(height: _kFeedGap),
                  Divider(color: borderOf(context), height: 1),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The header line's count, or null while there is no true one: a search
  /// that is running or failed, and a feed without rows that is loading or
  /// failed to load. Zero means that the server really returned nothing.
  String? get _feedCount {
    if (_isSearchMode) {
      if (_isSearching || _searchFailed) return null;
      return '${_searchResults.length} RESULTS';
    }
    if (_filteredArticles.isEmpty && (_isLoading || _loadFailed)) return null;
    return '${_filteredArticles.length} ARTICLES';
  }

  /// ENGINEERING FEED at the start, the article (or search result) count at
  /// the end, in the tables' header style and inset.
  ///
  /// **Its height is the tables' header-line height by construction.**
  /// Those lines are as tall as their tallest reserve copy: the date column
  /// (day 30 in [ReleaseRow.dateStyle], on all three tables) and the badges
  /// (CVE and versions). This line stacks invisible copies of exactly those
  /// behind the words, the same reserve technique, so it follows them at
  /// every text scale. The copies have no semantics: each word is read once.
  ///
  /// So the line doesn't move when the count is missing: see [_feedCount].
  Widget _buildDesktopFeedHeaderLine() {
    final style = cveHeaderStyle(context);
    final count = _feedCount;
    return Semantics(
      header: true,
      container: true,
      child: Padding(
        padding: EdgeInsets.only(
          left: ReleaseRow.wideContentPadding.left,
          right: ReleaseRow.wideContentPadding.right,
        ),
        child: Stack(
          fit: StackFit.passthrough,
          alignment: AlignmentDirectional.centerStart,
          children: [
            Visibility(
              visible: false,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: Stack(
                alignment: AlignmentDirectional.centerStart,
                children: [
                  Text(
                    '30 May 2026',
                    maxLines: 1,
                    softWrap: false,
                    style: ReleaseRow.dateStyle(context),
                  ),
                  const CveBadge(label: 'CRITICAL', color: kRed),
                ],
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'ENGINEERING FEED',
                    key: const ValueKey('feed-header-title'),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
                if (count != null) ...[
                  const SizedBox(width: 12),
                  Text(
                    count,
                    key: const ValueKey('feed-header-count'),
                    maxLines: 1,
                    softWrap: false,
                    style: style,
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// The header band across the whole window, on every section, and the
  /// only bar on desktop: the sections drop their AppBars inside
  /// [DesktopSectionScope]. Three slots, as wide as the columns below them:
  /// the wordmark, Back and search, and the actions.
  ///
  /// Search acts on the feed and the CVE list only. Elsewhere it is
  /// disabled, not dropped, in its own [DesktopSearchMode.none] field that
  /// says so (the feed's text stays underneath); see [DesktopSearchField]
  /// for the four states. A Back arrow leads its slot while the current
  /// section's nested Navigator has a page open.
  Widget _buildDesktopTopBar() {
    final onFeed = _desktopSection == DesktopSection.feed;
    final onCves = _desktopSection == DesktopSection.cves;
    // Search acts on the feed and on the CVE list. On CVEs only while the
    // list is showing: not over a detail or a sheet (the refresh rule).
    final cveNestedOpen =
        _nestedNavigatorKey(DesktopSection.cves)?.currentState?.canPop() ??
        false;
    final searchEnabled = onFeed || (onCves && !cveNestedOpen);
    final searchMode = onFeed
        ? DesktopSearchMode.feed
        : onCves
        ? DesktopSearchMode.cves
        : DesktopSearchMode.none;
    final backTarget = _desktopBackTarget();
    final onRefresh = _desktopRefreshHandler();
    return _DesktopHeaderBox(
      key: const ValueKey('desktop-header-band'),
      child: Row(
        children: [
          SizedBox(
            key: const ValueKey('desktop-header-wordmark'),
            width: _kLeftSidebarWidth,
            child: Center(child: _buildDesktopWordmark()),
          ),
          Expanded(
            key: const ValueKey('desktop-header-centre'),
            child: Padding(
              // The sections' own side padding, so the field starts at
              // their content's left edge.
              padding: const EdgeInsets.symmetric(horizontal: _kFeedHPad),
              child: Row(
                children: [
                  // The sections have no AppBars on desktop, so a sub-page's
                  // Back is here. No arrow, and no gap, without one.
                  if (backTarget != null) ...[
                    IconButton(
                      key: const ValueKey('desktop-header-back'),
                      icon: Icon(Icons.arrow_back, color: _textSecondary),
                      tooltip: 'Back',
                      onPressed: () => backTarget.maybePop(),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: DesktopSearchField(
                      // Per mode: a switch builds a new, unfocused field.
                      key: ValueKey('desktop-search-field-${searchMode.name}'),
                      mode: searchMode,
                      enabled: searchEnabled,
                      height: _kDesktopSearchHeight,
                      controller: switch (searchMode) {
                        DesktopSearchMode.feed => _searchController,
                        DesktopSearchMode.cves => _cveSearchController,
                        DesktopSearchMode.none => null,
                      },
                      onChanged: switch (searchMode) {
                        DesktopSearchMode.feed => _onSearchChanged,
                        DesktopSearchMode.cves =>
                          (v) => setState(() => _cveSearchQuery = v),
                        DesktopSearchMode.none => null,
                      },
                      onClear: switch (searchMode) {
                        DesktopSearchMode.feed => _clearSearch,
                        DesktopSearchMode.cves => _clearCveSearch,
                        DesktopSearchMode.none => null,
                      },
                      hint: switch (searchMode) {
                        DesktopSearchMode.feed => 'Search articles or #tag...',
                        DesktopSearchMode.cves =>
                          searchEnabled
                              ? 'Search CVE number, e.g. 2026-1234'
                              : 'Go back to the list to search',
                        DesktopSearchMode.none => 'No search on this screen',
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(
            key: const ValueKey('desktop-header-actions'),
            width: _kRightSidebarWidth,
            child: Padding(
              padding: const EdgeInsets.only(right: 20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  IconButton(
                    // The icon has its own colour, so IconButton's disabled
                    // colour never applies: it is chosen here.
                    icon: Icon(
                      Icons.refresh,
                      color: onRefresh == null
                          ? textMutedOf(context)
                          : _textSecondary,
                    ),
                    tooltip: 'Refresh',
                    onPressed: onRefresh,
                  ),
                  IconButton(
                    icon: const Icon(Icons.auto_awesome, size: 18, color: kRed),
                    onPressed: _openDigest,
                    tooltip: 'AI Daily Briefing',
                  ),
                  const SizedBox(width: 4),
                  Consumer<ThemeNotifier>(
                    builder: (context, notifier, _) => IconButton(
                      icon: Icon(
                        notifier.isDark ? Icons.light_mode : Icons.dark_mode,
                        size: 18,
                        color: _textSecondary,
                      ),
                      onPressed: notifier.toggle,
                      tooltip: notifier.isDark ? 'Light mode' : 'Dark mode',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The header band's wordmark and PRO badge. The long press is the
  /// debug-only Pro override.
  Widget _buildDesktopWordmark() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _kDesktopHeaderPadding),
      child: GestureDetector(
        onLongPress: kDebugMode ? _toggleDevPro : null,
        behavior: HitTestBehavior.opaque,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: WordmarkText(
                fontSize: _kDesktopWordmarkSize,
                color: _textPrimary,
              ),
            ),
            if (_isPro) ...[
              const SizedBox(width: 6),
              const ProBadge.vertical(
                height: kFontBox * _kDesktopWordmarkSize,
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The state shown in place of the cards, or null when there are cards.
  Widget? _buildDesktopFeedMessage() {
    if (_isSearchMode && _isSearching) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                color: kRed,
                strokeWidth: 2,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Searching...',
              style: AppTextStyles.caption.copyWith(color: _textSecondary),
            ),
          ],
        ),
      );
    }

    if (_isSearchMode && _searchFailed) return _searchErrorState();

    if (_isSearchMode && !_isSearching && _searchResults.isEmpty) {
      return Center(child: _searchEmptyState());
    }

    if (!_isSearchMode && _filteredArticles.isEmpty && _isLoading) {
      return const Center(child: _PollingIndicator());
    }

    if (!_isSearchMode && _filteredArticles.isEmpty && _loadFailed) {
      return ErrorState(
        title: "Couldn't reach the server",
        body: 'Check your connection and try again.',
        onRetry: _refreshFeed,
      );
    }

    if (!_isSearchMode && _filteredArticles.isEmpty) {
      return Center(
        child: Text(
          'No articles yet',
          style: TextStyle(color: _textSecondary),
        ),
      );
    }

    return null;
  }

  /// The feed below its top area, as one sliver: the cards, or the
  /// state's message filling the rest of the viewport.
  Widget _buildDesktopFeedBody() {
    final message = _buildDesktopFeedMessage();
    if (message != null) {
      return SliverFillRemaining(hasScrollBody: false, child: message);
    }

    final showLoader = _isLoading && !_isSearchMode;
    final showFreeLimit = !_isSearchMode &&
        !_isLoading &&
        _repository.hasReachedFreeLimit &&
        _displayArticles.isNotEmpty;
    final listItemCount = _displayArticles.length +
        (showLoader ? 1 : 0) +
        (showFreeLimit ? 1 : 0);

    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(
        _kFeedHPad,
        _kFeedGap,
        _kFeedHPad,
        20,
      ),
      sliver: SliverList.builder(
        itemCount: listItemCount,
        itemBuilder: (context, index) {
          if (index >= _displayArticles.length) {
            if (showFreeLimit && index == _displayArticles.length) {
              return _buildFreeLimitTile();
            }
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: _PollingIndicator()),
            );
          }
          final article = _displayArticles[index];
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: ArticleCard(
              article: article,
              onTap: () => _onArticleTap(article, desktop: true),
              showBookmarkButton: true,
              isBookmarked: _bookmarkStates[article.url] ?? false,
              onBookmarkToggle: () => _toggleBookmark(article),
              onTagTap: _onArticleTagTap,
            ),
          );
        },
      ),
    );
  }

  Widget _buildRightSidebar() {
    final sortedSources = _stableSourceCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topSources = sortedSources.take(4).toList();
    final maxCount = _stableSourceCounts.values
        .fold(0, (a, b) => a > b ? a : b);

    return Container(
      key: const ValueKey('desktop-right-sidebar'),
      width: _kRightSidebarWidth,
      decoration: BoxDecoration(
        color: _surface,
        border: Border(left: BorderSide(color: _border)),
      ),
      child: DesktopSideColumn(
        scroll: _pageScroll,
        controller: _pageScroll.right,
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LatestOcpReleasesSidebar(
              versions: _displayedOcpVersions,
              onViewAll: () => _showSection(DesktopSection.versions),
              onCopy: _copyVersionSummary,
            ),
            // The desktop/web entry point to the CVE catalogue: the
            // counterpart of the mobile bottom-nav tab. Hidden when empty.
            LatestCvesSidebar(
              records: _latestCves,
              onViewAll: () => _showSection(DesktopSection.cves),
              onOpen: _openCveDetail,
            ),
            LatestReleasesSidebar(
              articles: _latestReleases,
              onViewAll: () => _showSection(DesktopSection.releases),
              onOpen: (article) => _onArticleTap(article, desktop: true),
            ),
            // Each block goes with its heading, spacing and divider while it
            // has no data, like the three above.
            if (topSources.isNotEmpty) ...[
              Text(
                "THIS WEEK'S TOP SOURCES",
                style: AppTextStyles.sectionLabel.copyWith(color: _textSecondary),
              ),
              const SizedBox(height: 16),
              for (final entry in topSources) ...[
                _topSourceRow(entry.key, entry.value, maxCount),
                const SizedBox(height: 12),
              ],
              const SizedBox(height: 12),
              Divider(color: _border),
              const SizedBox(height: 24),
            ],
            if (_topTags.isNotEmpty) ...[
              Text(
                'POPULAR TAGS',
                style: AppTextStyles.sectionLabel.copyWith(color: _textSecondary),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _topTags.map((tag) {
                  final isSelected = _searchQuery == '#$tag';
                  return GestureDetector(
                    onTap: () {
                      _showSection(DesktopSection.feed);
                      final tagQuery = '#$tag';
                      _searchController.text = tagQuery;
                      _onSearchChanged(tagQuery);
                    },
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? kRed.withValues(alpha: 0.15)
                              : _surface2,
                          border: Border.all(
                            color: isSelected ? kRed : _border,
                            width: isSelected ? 1 : 0.5,
                          ),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '#$tag',
                          style: TextStyle(
                            fontSize: 11,
                            color: isSelected
                                ? accentTextOf(context, kRed)
                                : _textSecondary,
                            letterSpacing: 0.5,
                            fontWeight: isSelected
                                ? FontWeight.w600
                                : FontWeight.normal,
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 24),
              Divider(color: _border),
              const SizedBox(height: 24),
            ],
            _systemStatusCard(),
          ],
        ),
      ),
    );
  }

  void _copyVersionSummary() {
    final summary = _buildVersionSummary();
    if (summary.isEmpty) return;
    Clipboard.setData(ClipboardData(text: summary));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(
              Icons.check_circle,
              color: Color(0xFF00AA44),
              size: 16,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                summary,
                style: TextStyle(
                  fontSize: 12,
                  color: textPrimaryOf(context),
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        backgroundColor: surfaceOf(context),
        duration: const Duration(seconds: 3),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: BorderSide(color: borderOf(context)),
        ),
      ),
    );
  }

  Widget _topSourceRow(String source, int count, int maxCount) {
    final barFraction = maxCount > 0 ? count / maxCount : 0.0;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => _showFeedFor(source),
        behavior: HitTestBehavior.opaque,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    source,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: _textPrimary),
                  ),
                ),
                Text(
                  '$count posts',
                  style: AppTextStyles.caption.copyWith(color: _textSecondary),
                ),
              ],
            ),
            const SizedBox(height: 6),
            LayoutBuilder(
              builder: (context, constraints) {
                return Stack(
                  children: [
                    Container(
                      height: 2,
                      width: constraints.maxWidth,
                      color: _border,
                    ),
                    Container(
                      height: 2,
                      width: constraints.maxWidth * barFraction,
                      color: kRed,
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _systemStatusCard() {
    // One `now` for dot, label and detail, so they can't disagree.
    final now = DateTime.now();
    final lastRun = _statusPoller.lastRun;
    final health = scraperHealthFor(lastRun, now);
    final statusColor = _scraperStatusColor(health);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _surface2,
        border: Border.all(color: _border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'System Status',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: _textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                scraperHealthLabel(health),
                style: TextStyle(
                  fontSize: 10,
                  letterSpacing: 1.5,
                  color: accentTextOf(context, statusColor),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            scraperStatusDetail(lastRun, now),
            style: TextStyle(
              fontSize: 11,
              color: _textSecondary,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _PollingIndicator extends StatelessWidget {
  const _PollingIndicator();

  @override
  Widget build(BuildContext context) {
    final secondary = textSecondaryOf(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(color: kRed, strokeWidth: 2),
        ),
        const SizedBox(height: 12),
        Text(
          'POLLING SOURCES...',
          style: AppTextStyles.sectionLabel.copyWith(color: secondary),
        ),
        const SizedBox(height: 20),
      ],
    );
  }
}

/// Tells HomeScreen that a nested Navigator's stack changed, and tracks
/// that Navigator's top route, so the header band can tell a page (a CVE
/// detail, About) from a bottom sheet, which also makes `canPop()` true.
class _CanPopObserver extends NavigatorObserver {
  final VoidCallback onChange;

  /// The Navigator's routes, bottom first. The first `pages:` route arrives
  /// as a push.
  final List<Route<dynamic>> _routes = [];

  _CanPopObserver(this.onChange);

  /// The top route, a sheet included.
  Route<dynamic>? get top => _routes.lastOrNull;

  /// The topmost page: what is showing, under a sheet too.
  Route<dynamic>? get topPage => _routes.whereType<PageRoute>().lastOrNull;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    // A Navigator built anew (the window crossed 900dp) starts over.
    if (previousRoute == null) _routes.clear();
    _routes.add(route);
    onChange();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    onChange();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    onChange();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final i = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (newRoute != null && i >= 0) _routes[i] = newRoute;
    onChange();
  }
}

/// The desktop header band's box: [desktopHeaderHeightOf] tall on [bgOf],
/// then a 1px divider, both as wide as the window.
class _DesktopHeaderBox extends StatelessWidget {
  final Widget child;

  const _DesktopHeaderBox({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    // A Material, not a ColoredBox, which would paint over the icon
    // buttons' hover and splash.
    return Material(
      color: bgOf(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(height: desktopHeaderHeightOf(context), child: child),
          Divider(height: 1, color: borderOf(context)),
        ],
      ),
    );
  }
}

/// The desktop right sidebar's "LATEST CVES" block: the four newest
/// `cve_records` by publication date, from
/// [CveRepository.fetchLatestCveRecords].
///
/// The header (and VIEW ALL) calls [onViewAll], which shows the CVE section.
/// A row calls [onOpen] with its CVE id, which shows that section with the
/// CVE's detail on top. Renders nothing when [records] is empty.
///
/// Its own widget, not a HomeScreen method, so it can be tested without
/// HomeScreen's Supabase-backed state.
class LatestCvesSidebar extends StatelessWidget {
  final List<CveRecord> records;
  final VoidCallback onViewAll;

  final void Function(String cveId) onOpen;

  const LatestCvesSidebar({
    super.key,
    required this.records,
    required this.onViewAll,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    if (records.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SidebarSectionHeader(title: 'LATEST CVES', onViewAll: onViewAll),
        const SizedBox(height: 12),
        for (final r in records) ...[
          _row(context, r),
          const SizedBox(height: 10),
        ],
        const SizedBox(height: 12),
        Divider(color: borderOf(context)),
        const SizedBox(height: 24),
      ],
    );
  }

  /// The publication date as `30 May`: day and month, no year, in UTC like
  /// `formatCveDate`. The block only shows the four newest CVEs, so the year
  /// is the current one. "20 hours ago" (66.2dp at 11px) and `30 May 2026`
  /// (65.8dp) both left a 6-digit id beside CRITICAL 4dp short at 240dp;
  /// `30 May` is 36.8dp.
  @visibleForTesting
  static String formatDate(DateTime d) =>
      DateFormat('d MMM').format(d.isUtc ? d : d.toUtc());

  /// Exactly two lines. Line 1: the severity square ([CveSeverityLetter]),
  /// 8dp, the CVE id and the right-aligned publication date ([formatDate]).
  /// Line 2: the start of the title, one line, ellipsised.
  ///
  /// An unrated CVE gets [CveSeverityLetter.blank], an empty slot of the
  /// square's size, never a guessed severity, so every id starts at the
  /// same x. On line 1 the id is the only flexible part: it is Expanded, so
  /// it takes all the free space (ellipsising only as a last resort) and
  /// its slack pushes the date to the right edge.
  Widget _row(BuildContext context, CveRecord r) {
    final primary = textPrimaryOf(context);
    final secondary = textSecondaryOf(context);
    final severity = r.severity;
    final published = r.publicDate;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onOpen(r.cveId),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (severity != null)
                    CveSeverityLetter(severity)
                  else
                    CveSeverityLetter.blank(),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      r.cveId,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: primary,
                      ),
                    ),
                  ),
                  if (published != null) ...[
                    const SizedBox(width: 6),
                    Text(
                      formatDate(published),
                      maxLines: 1,
                      softWrap: false,
                      style: AppTextStyles.caption.copyWith(color: secondary),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 3),
              Text(
                r.title,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, height: 1.35, color: primary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The desktop right sidebar's "LATEST OCP RELEASES" block: the newest
/// active OCP minors with their latest stable z-stream, then a COPY chip.
///
/// Only the header is interactive: it (and VIEW ALL) calls [onViewAll],
/// which opens the Versions screen. The rows are plain display, with no
/// ink, cursor, tap handler or button semantics. COPY calls [onCopy].
/// Renders nothing when [versions] is empty.
///
/// Its own widget, not a HomeScreen method, so it can be tested without
/// HomeScreen's Supabase-backed state.
class LatestOcpReleasesSidebar extends StatelessWidget {
  final List<OcpVersion> versions;
  final VoidCallback onViewAll;
  final VoidCallback onCopy;

  const LatestOcpReleasesSidebar({
    super.key,
    required this.versions,
    required this.onViewAll,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    if (versions.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SidebarSectionHeader(
          title: 'LATEST OCP RELEASES',
          onViewAll: onViewAll,
        ),
        const SizedBox(height: 12),
        for (int i = 0; i < versions.length; i++) ...[
          _row(context, versions[i], _accent(context, i)),
          const SizedBox(height: 10),
        ],
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: GestureDetector(
            onTap: onCopy,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 6,
                vertical: 3,
              ),
              decoration: BoxDecoration(
                color: const Color(0xFF00AA44).withValues(alpha: 0.1),
                border: Border.all(
                  color: const Color(0xFF00AA44).withValues(alpha: 0.4),
                  width: 0.5,
                ),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.copy,
                    size: 10,
                    color: accentTextOf(context, _kReleaseGreen),
                  ),
                  const SizedBox(width: 3),
                  Text(
                    'COPY',
                    style: TextStyle(
                      fontSize: 9,
                      color: accentTextOf(context, _kReleaseGreen),
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.0,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Divider(color: borderOf(context)),
        const SizedBox(height: 24),
      ],
    );
  }

  Color _accent(BuildContext context, int index) {
    if (index <= 1) return _kReleaseGreen;
    if (index <= 3) return const Color(0xFFFFAA00);
    return textMutedOf(context);
  }

  Widget _row(BuildContext context, OcpVersion version, Color accent) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Icon(kOcpReleaseIcon, size: 12, color: accent),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: version.minorVersion,
                    style: TextStyle(
                      color: textPrimaryOf(context),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  TextSpan(
                    text: '  →  ${version.latestStable}',
                    style: TextStyle(color: textSecondaryOf(context)),
                  ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11),
            ),
          ),
          const SizedBox(width: 4),
          Text(
            timeago.format(version.updatedAt),
            style: AppTextStyles.caption.copyWith(color: textSecondaryOf(context)),
          ),
        ],
      ),
    );
  }
}

/// The desktop right sidebar's "LATEST RELEASES" block: the newest three
/// non-OpenShift releases, from [ArticleRepository.fetchReleases] with
/// `excludeOcp: true` (loaded by `HomeScreen._loadLatestReleases`).
/// OpenShift promotions stay out because LATEST OCP RELEASES sits right
/// above, and Red Hat promotes in batches. So the rows are a subset of the
/// releases screen's ALL list, not necessarily its top 3. That is its own
/// query, so the block doesn't follow the feed's source or tag filters.
///
/// The header (and VIEW ALL) calls [onViewAll]; a row calls [onOpen] with
/// its article. Renders nothing when [articles] is empty.
class LatestReleasesSidebar extends StatelessWidget {
  final List<Article> articles;
  final VoidCallback onViewAll;
  final ValueChanged<Article> onOpen;

  const LatestReleasesSidebar({
    super.key,
    required this.articles,
    required this.onViewAll,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    if (articles.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SidebarSectionHeader(title: 'LATEST RELEASES', onViewAll: onViewAll),
        const SizedBox(height: 12),
        for (final article in articles) ...[
          _row(context, article),
          const SizedBox(height: 10),
        ],
        const SizedBox(height: 12),
        Divider(color: borderOf(context)),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _row(BuildContext context, Article article) {
    final when = article.publishedAt ?? article.createdAt;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onOpen(article),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            children: [
              const Icon(
                kReleaseIcon,
                size: 12,
                color: _kReleaseGreen,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  article.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: textPrimaryOf(context)),
                ),
              ),
              const SizedBox(width: 4),
              Text(
                timeago.format(when),
                style: AppTextStyles.caption.copyWith(
                  color: textSecondaryOf(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
