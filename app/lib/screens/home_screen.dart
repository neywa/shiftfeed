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
import '../utils/favicons.dart';
import '../utils/open_article.dart';
import '../widgets/article_card.dart';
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
import 'bookmarks_screen.dart';
import 'cve_screen.dart';
import 'desktop_scroll_link.dart';
import 'desktop_sections.dart';
import 'nav_tabs.dart';
import 'releases_screen.dart';
import 'settings_screen.dart';
import 'submit_screen.dart';
import 'versions_screen.dart';

const double _desktopBreakpoint = 900;

/// Width of the desktop right sidebar, shown beside every section.
const double _kRightSidebarWidth = 280;

/// Font size of the desktop sidebar's wordmark. Its vertical [ProBadge] is
/// sized off this so the two stay in step.
const double _kSidebarWordmarkSize = 24;

/// Padding above and below the sidebar wordmark, inside the header band.
const double _kDesktopHeaderPadding = 24;

/// Height of the centre header band's search field.
const double _kDesktopSearchHeight = 40;

/// The desktop feed's side padding: the table sections' `hPad`, so the
/// feed's divider and cards share their left and right edges.
const double _kFeedHPad = 12;

/// The desktop feed's vertical rhythm: the table sections' `_gap`.
const double _kFeedGap = 8;

/// The least room the band leaves above and below the search field.
const double _kDesktopSearchMinGap = 8;

/// Height of the desktop header band: the sidebar's title block and the
/// centre column's top bar, which must match so their dividers share a
/// pixel row. 24 + the taller of the wordmark's line box and its PRO badge
/// + 24, or the search field plus 8 above and below if that is more.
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
              fontSize: _kSidebarWordmarkSize,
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
  final content = math.max(painter.height, kFontBox * _kSidebarWordmarkSize);
  painter.dispose();
  return math.max(
    _kDesktopHeaderPadding * 2 + content,
    _kDesktopSearchHeight + _kDesktopSearchMinGap * 2,
  );
}
const Color _kReleaseGreen = Color(0xFF00AA44);
const Color _kSecurityOrange = Color(0xFFFF6600);
const String _kOcpVersionsSource = 'OCP Versions';


/// The least room below the left panel's SOURCES heading at which the LINKS
/// block ([LeftPanelLinks]) is pinned at the bottom of the panel, with the
/// sources scrolling above it. LINKS is ~110dp tall, so 240 leaves the
/// sources ~130dp, three to four rows even at text scale 1.3. With less room
/// a pinned block would squeeze the sources to nothing, or overflow, so LINKS
/// becomes the last item of the scrolling sources list instead.
const double kLeftPanelLinksPinMinHeight = 240;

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
  int _offset = 0;
  bool _hasMore = true;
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

  /// The desktop shell's one-scroll link (see [DesktopScrollLink]): the
  /// right panel follows the centre and the wheel over the side panels moves
  /// the centre. Built with the first desktop layout; never on mobile.
  DesktopScrollLink? _scrollLink;

  DesktopScrollLink get _desktopScrollLink => _scrollLink ??= DesktopScrollLink(
        current: () => _desktopSection,
        blocked: _sidePanelsBlocked,
      );

  /// True while the current section's nested Navigator has a bottom sheet
  /// (any non-page route) on top: the wheel over the side panels then moves
  /// nothing.
  bool _sidePanelsBlocked() {
    final top = _nestedObserver(_desktopSection)?.top;
    return top != null && top is! PageRoute;
  }

  /// A program's scroll of a centre list: on desktop the right panel must
  /// not follow it (see [DesktopScrollLink.withoutFollowing]).
  T _withoutFollowing<T>(T Function() fn) =>
      _scrollLink == null ? fn() : _scrollLink!.withoutFollowing(fn);

  bool _isSearchMode = false;
  List<Article> _searchResults = [];
  bool _isSearching = false;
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
  Color get _textMuted => _isDark ? kTextMuted : kLightTextMuted;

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
    if (!mounted) return;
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
    _searchController.dispose();
    _cveSearchController.dispose();
    _searchDebounce?.cancel();
    _statusTimer?.cancel();
    _lifecycle?.dispose();
    _scrollLink?.dispose();
    EntitlementService.instance.removeListener(_onEntitlementChanged);
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - _loadMoreThreshold &&
        !_isLoading &&
        _hasMore) {
      _loadArticles();
    }
  }

  Future<void> _loadSources() async {
    final sources = await _repository.fetchSources();
    if (!mounted) return;
    setState(() => _sources = sources);
  }

  Future<void> _loadSourceCounts() async {
    final counts = await _repository.fetchSourceCounts(days: 7);
    if (!mounted) return;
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
    // user with a misleading "No articles yet" empty state.
    //
    // When the call comes from a pull-to-refresh, the `RefreshIndicator`
    // already shows its own spinning ring, so we deliberately leave
    // `_isLoading` alone — otherwise the in-body `_PollingIndicator`
    // would render at the same time, producing two overlapping spinners.
    final wasReset = reset;
    final hadArticles = _articles.isNotEmpty;
    if (reset) {
      setState(() {
        _offset = 0;
        _hasMore = true;
        if (!fromPullToRefresh) _isLoading = true;
        _loadFailed = false;
      });
    } else {
      setState(() => _isLoading = true);
    }

    final List<Article> results;
    try {
      results = await _repository.fetchArticles(
        limit: _pageSize,
        offset: _offset,
        source: _selectedSource,
        tag: _tagFilter,
        // Web has no paywall path; treat web users as unlimited so the
        // free-limit tile (which prompts a paywall that won't render)
        // does not appear.
        isPro: _isPro || kIsWeb,
      );
    } on RepoException {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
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

    if (!mounted) return;
    setState(() {
      if (wasReset) {
        _articles = List<Article>.from(results);
      } else {
        _articles.addAll(results);
      }
      _offset = _articles.length;
      _hasMore = results.length == _pageSize;
      _isLoading = false;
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

  List<Article> _applyFilter(List<Article> source) {
    var filtered = List.of(source);
    if (_tagFilter != null) {
      filtered = filtered
          .where((a) => a.tags.contains(_tagFilter!))
          .toList();
    }
    final q = _searchQuery.trim().toLowerCase();
    if (q.isNotEmpty) {
      filtered = filtered.where((a) {
        final title = a.title.toLowerCase();
        final summary = a.summary?.toLowerCase() ?? '';
        return title.contains(q) || summary.contains(q);
      }).toList();
    }
    return filtered;
  }

  void _filterArticles() {
    setState(() => _filteredArticles = _applyFilter(_articles));
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    setState(() => _searchQuery = value);

    if (value.isEmpty) {
      setState(() {
        _isSearchMode = false;
        _searchResults = [];
        _isSearching = false;
      });
      _filterArticles();
      return;
    }

    _searchDebounce = Timer(const Duration(milliseconds: 400), () {
      _performSearch(value);
    });
  }

  Future<void> _performSearch(String query) async {
    if (query.isEmpty) return;
    setState(() {
      _isSearchMode = true;
      _isSearching = true;
    });
    List<Article> results;
    try {
      results = await _repository.searchArticles(query: query);
    } on RepoException {
      results = const [];
    }
    if (!mounted) return;
    setState(() {
      _searchResults = results;
      _isSearching = false;
    });
  }

  void _onSourceSelected(String? source) {
    if (source == _selectedSource && _tagFilter == null) return;
    setState(() {
      _selectedSource = source;
      _tagFilter = null;
    });
    _loadArticles(reset: true);
  }

  void _onTagSelected(String tag) {
    if (_tagFilter == tag) return;
    setState(() {
      _tagFilter = tag;
      _selectedSource = null;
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
    if (_scrollController.hasClients) {
      _withoutFollowing(
        () => _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  Future<void> _openDigest() => openDigest(context);

  /// Switches the desktop shell's centre column. Leaving Saved re-reads the
  /// bookmark states, because articles may have been removed there. What a
  /// nested Navigator has open (a CVE detail, About) is still open on
  /// return.
  void _showSection(DesktopSection section) {
    final previous = _desktopSection;
    if (section == previous) {
      // Clicked again: from a CVE detail back to the list, from About back
      // to Settings.
      _popToFirst(section);
      return;
    }
    setState(() => _desktopSection = section);
    if (previous == DesktopSection.saved) _loadBookmarkStates();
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
    _showSection(DesktopSection.feed);
  }

  /// A LATEST CVES row: the CVE section with that CVE's detail on top, so
  /// back lands on the list. After the frame, because on a first visit the
  /// section's Navigator doesn't exist until then.
  void _openCveDetail(String cveId) {
    _showSection(DesktopSection.cves);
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
                    onRefresh: () =>
                        _loadArticles(reset: true, fromPullToRefresh: true),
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
        unselectedItemColor: _textMuted,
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
          hintStyle: TextStyle(color: _textMuted, fontSize: 15),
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
                    style: AppTextStyles.caption.copyWith(color: _textMuted),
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
      _isSearchMode = false;
      _searchResults = [];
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
                  style: AppTextStyles.caption.copyWith(color: _textMuted),
                ),
              ],
            ),
          ),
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
            onRetry: () => _loadArticles(reset: true),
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
                Icon(Icons.rss_feed, size: 56, color: _textMuted),
                const SizedBox(height: 12),
                Text(
                  'No articles yet',
                  style: TextStyle(color: _textSecondary),
                ),
                const SizedBox(height: 4),
                Text(
                  'Pull to refresh',
                  style: AppTextStyles.caption.copyWith(color: _textMuted),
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

  Widget _searchEmptyState() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.search_off, size: 48, color: _textMuted),
        const SizedBox(height: 16),
        Text(
          'No results for "$_searchQuery"',
          style: TextStyle(color: _textSecondary),
        ),
        const SizedBox(height: 8),
        Text(
          _searchQuery.startsWith('#')
              ? 'No articles found with tag $_searchQuery'
              : 'Try a different search term or use #tag to search by tag',
          style: AppTextStyles.caption.copyWith(color: _textMuted),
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

  void _clearSearch() {
    _searchController.clear();
    _onSearchChanged('');
    setState(() {
      _isSearchMode = false;
      _searchResults = [];
      _tagFilter = null;
    });
    _filterArticles();
  }

  // ================= DESKTOP =================

  Widget _buildDesktop(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          if (_showTrialExpiredBanner) _buildTrialBanner(),
          // The other sections' screens bring their own banner.
          if (_desktopSection == DesktopSection.feed) const OfflineBanner(),
          Expanded(
            child: Row(
              children: [
                _buildLeftSidebar(),
                // The header band spans the centre column on every section,
                // level with the sidebar's title block.
                Expanded(
                  child: Column(
                    children: [
                      _buildDesktopTopBar(),
                      Expanded(
                        child: DesktopSectionStack(
                          current: _desktopSection,
                          builder: _buildDesktopSection,
                          onBack: _onDesktopBack,
                          scrollLink: _desktopScrollLink,
                        ),
                      ),
                    ],
                  ),
                ),
                _buildRightSidebar(),
              ],
            ),
          ),
        ],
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  /// The header band's refresh: the feed reloads itself, Versions, CVEs and
  /// Releases reload through their refresh token. Null (disabled) on Saved,
  /// Submit and Settings, and while a CVE detail, About or CVE
  /// notifications is open over its section.
  VoidCallback? _desktopRefreshHandler() {
    final section = _desktopSection;
    if (_nestedNavigatorKey(section)?.currentState?.canPop() ?? false) {
      return null;
    }
    return switch (section) {
      DesktopSection.feed => () => _loadArticles(reset: true),
      DesktopSection.versions ||
      DesktopSection.cves ||
      DesktopSection.releases =>
        () => setState(
              () => _refreshTokens[section] =
                  (_refreshTokens[section] ?? 0) + 1,
            ),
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

  Widget _buildLeftSidebar() {
    // With a sheet open in the section, the sources don't scroll either.
    final sourcesPhysics = _sidePanelsBlocked()
        ? const NeverScrollableScrollPhysics()
        : null;
    return Container(
      width: 240,
      decoration: BoxDecoration(
        color: _surface,
        border: Border(right: BorderSide(color: _border)),
      ),
      child: Column(
        children: [
          // As tall as the centre's header band, with the same divider.
          _DesktopHeaderBox(
            key: const ValueKey('desktop-sidebar-header'),
            // The wordmark (and PRO badge) sit centred in the sidebar.
            alignment: Alignment.center,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: _kDesktopHeaderPadding,
              ),
              child: GestureDetector(
                onLongPress: kDebugMode ? _toggleDevPro : null,
                behavior: HitTestBehavior.opaque,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: WordmarkText(
                        fontSize: _kSidebarWordmarkSize,
                        color: _textPrimary,
                      ),
                    ),
                    if (_isPro) ...[
                      const SizedBox(width: 6),
                      const ProBadge.vertical(
                        height: kFontBox * _kSidebarWordmarkSize,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          // Everything below the title block: a wheel here that the sources
          // list can't use moves the centre (see DesktopScrollLink). The
          // title block, like the header band, scrolls nothing.
          Expanded(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerSignal: _desktopScrollLink.onWheel,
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
                  Divider(color: _border, height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'SOURCES',
                        style: AppTextStyles.sectionLabel.copyWith(color: _textMuted),
                      ),
                    ),
                  ),
                  Expanded(
                    // Where LINKS goes depends on the room below the SOURCES heading.
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        if (constraints.maxHeight >= kLeftPanelLinksPinMinHeight) {
                          // Pinned at the bottom; the sources scroll above it.
                          return Column(
                            children: [
                              Expanded(
                                child: ListView(
                                  padding: EdgeInsets.zero,
                                  physics: sourcesPhysics,
                                  children: [
                                    for (final s in _sources) _sourceItem(s),
                                  ],
                                ),
                              ),
                              const LeftPanelLinks(),
                            ],
                          );
                        }
                        // A short window: LINKS is the list's last item, so it never
                        // squeezes the sources or overflows.
                        return ListView(
                          padding: EdgeInsets.zero,
                          physics: sourcesPhysics,
                          children: [
                            for (final s in _sources) _sourceItem(s),
                            const LeftPanelLinks(),
                          ],
                        );
                      },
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
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: Image.asset(
                  faviconAsset(source),
                  width: 16,
                  height: 16,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => Container(
                    width: 16,
                    height: 16,
                    color: _border,
                  ),
                ),
              ),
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
  /// ([_buildDesktop]), shared by every section. The fixed area is built in
  /// every state (loading, searching, empty, error, rows), so its divider
  /// never moves; the states render below it.
  Widget _buildDesktopMain() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildDesktopFeedFixedArea(),
        Expanded(child: _buildDesktopFeedList()),
      ],
    );
  }

  /// The feed's fixed area, in the table sections' collapsed shape
  /// (CLAUDE.md, "One divider position"): [_kFeedGap], one row exactly
  /// [FilterPill.heightOf] high holding LATEST / TOP, then the header band
  /// ([_kFeedGap], the header line, [_kFeedGap], the divider). So the
  /// feed's divider sits at the same y as the CVE, releases and versions
  /// dividers. Opaque; the list below clips at it.
  Widget _buildDesktopFeedFixedArea() {
    return ColoredBox(
      key: const ValueKey('feed-fixed-area'),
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
            // heightOf is measured in the row's own context, as the tables'
            // toggle rows and the versions slot are.
            child: Builder(
              builder: (context) => SizedBox(
                height: FilterPill.heightOf(context),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  // The CVE sort pills' spacing.
                  child: Wrap(
                    spacing: 8,
                    children: [
                      FilterPill(
                        key: const ValueKey('feed-sort-latest'),
                        label: 'LATEST',
                        selected: true,
                        onTap: () {},
                      ),
                      FilterPill(
                        key: const ValueKey('feed-sort-top'),
                        label: 'TOP',
                        selected: false,
                        onTap: _comingSoon,
                      ),
                    ],
                  ),
                ),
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

  /// ENGINEERING FEED at the start, the article (or search result) count at
  /// the end, in the tables' header style and inset.
  ///
  /// **Its height is the tables' header-line height by construction.**
  /// Those lines are as tall as their tallest reserve copy: the date column
  /// (day 30 in [ReleaseRow.dateStyle], on all three tables) and the badges
  /// (CVE and versions). This line stacks invisible copies of exactly those
  /// behind the words, the same reserve technique, so it follows them at
  /// every text scale. The copies have no semantics: each word is read once.
  Widget _buildDesktopFeedHeaderLine() {
    final style = cveHeaderStyle(context);
    final count = _isSearchMode
        ? '${_searchResults.length} RESULTS'
        : '${_filteredArticles.length} ARTICLES';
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
                const SizedBox(width: 12),
                Text(
                  count,
                  key: const ValueKey('feed-header-count'),
                  maxLines: 1,
                  softWrap: false,
                  style: style,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// The centre column's header band, on every section, and the only bar on
  /// desktop: the sections drop their AppBars inside [DesktopSectionScope].
  /// Search acts on the feed and the CVE list only. Elsewhere it is
  /// disabled, not dropped, in its own [DesktopSearchMode.none] field that
  /// says so (the feed's text stays underneath); see [DesktopSearchField]
  /// for the four states. A Back arrow leads the row while the current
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
    return _DesktopHeaderBox(
      key: const ValueKey('desktop-header-band'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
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
                // Per mode: a section switch builds a new, unfocused field.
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
            const SizedBox(width: 16),
            IconButton(
              icon: Icon(Icons.refresh, color: _textSecondary),
              tooltip: 'Refresh',
              onPressed: _desktopRefreshHandler(),
            ),
            IconButton(
              icon: const Icon(Icons.auto_awesome, size: 18, color: kRed),
              onPressed: _openDigest,
              tooltip: 'AI Daily Briefing',
            ),
            const SizedBox(width: 4),
            IconButton(
              icon: Icon(Icons.notifications_none, color: _textSecondary),
              onPressed: null,
            ),
            const SizedBox(width: 8),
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
    );
  }

  Widget _buildDesktopFeedList() {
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
              style: AppTextStyles.caption.copyWith(color: _textMuted),
            ),
          ],
        ),
      );
    }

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
        onRetry: () => _loadArticles(reset: true),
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

    final showLoader = _isLoading && !_isSearchMode;
    final showFreeLimit = !_isSearchMode &&
        !_isLoading &&
        _repository.hasReachedFreeLimit &&
        _displayArticles.isNotEmpty;
    final listItemCount = _displayArticles.length +
        (showLoader ? 1 : 0) +
        (showFreeLimit ? 1 : 0);

    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(
        _kFeedHPad,
        _kFeedGap,
        _kFeedHPad,
        20,
      ),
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
    );
  }

  Widget _buildRightSidebar() {
    final sortedSources = _stableSourceCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topSources = sortedSources.take(4).toList();
    final maxCount = _stableSourceCounts.values
        .fold(0, (a, b) => a > b ? a : b);
    final link = _desktopScrollLink;

    return Container(
      key: const ValueKey('desktop-right-sidebar'),
      width: _kRightSidebarWidth,
      decoration: BoxDecoration(
        color: _surface,
        border: Border(left: BorderSide(color: _border)),
      ),
      // The panel follows the centre and the wheel over it moves the centre
      // (see DesktopScrollLink). The outer Listener catches the wheel below
      // short content; the inner one sits inside the scroll view, so it
      // registers before the panel's own Scrollable, which therefore never
      // scrolls by wheel. Touch drags still move the panel alone. No
      // scrollbar of its own: its position is the centre's.
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerSignal: link.onWheel,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: SingleChildScrollView(
            controller: link.panelController,
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerSignal: link.onWheel,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 81, 20, 20),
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
                    Text(
                      "THIS WEEK'S TOP SOURCES",
                      style: AppTextStyles.sectionLabel.copyWith(color: _textMuted),
                    ),
                    const SizedBox(height: 16),
                    if (_stableSourceCounts.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          'Loading...',
                          style: AppTextStyles.caption.copyWith(color: _textMuted),
                        ),
                      )
                    else
                      ...[
                        for (final entry in topSources) ...[
                          _topSourceRow(entry.key, entry.value, maxCount),
                          const SizedBox(height: 12),
                        ],
                      ],
                    const SizedBox(height: 12),
                    Divider(color: _border),
                    const SizedBox(height: 24),
                    Text(
                      'POPULAR TAGS',
                      style: AppTextStyles.sectionLabel.copyWith(color: _textMuted),
                    ),
                    const SizedBox(height: 16),
                    if (_topTags.isEmpty)
                      Text(
                        'Loading...',
                        style: AppTextStyles.caption.copyWith(color: _textMuted),
                      )
                    else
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
                              if (_scrollController.hasClients) {
                                _withoutFollowing(
                                  () => _scrollController.animateTo(
                                    0,
                                    duration: const Duration(milliseconds: 300),
                                    curve: Curves.easeOut,
                                  ),
                                );
                              }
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
                                    color: isSelected ? kRed : _textSecondary,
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
                    _systemStatusCard(),
                  ],
                ),
              ),
            ),
          ),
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
                  style: AppTextStyles.caption.copyWith(color: _textMuted),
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
                  color: statusColor,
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
              color: _textMuted,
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
    final muted = textMutedOf(context);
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
          style: AppTextStyles.sectionLabel.copyWith(color: muted),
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

  /// The Navigator's top route. The first `pages:` route arrives as a push.
  Route<dynamic>? top;

  _CanPopObserver(this.onChange);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    top = route;
    onChange();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (identical(route, top)) top = previousRoute;
    onChange();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (identical(route, top)) top = previousRoute;
    onChange();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (identical(oldRoute, top)) top = newRoute;
    onChange();
  }
}

/// The desktop header band's box: [desktopHeaderHeightOf] tall, its child
/// placed by [alignment] (centre-left by default), then a 1px divider. The
/// sidebar's title block (centred) and the centre column's top bar both use
/// it, so their dividers sit on one pixel row by construction.
class _DesktopHeaderBox extends StatelessWidget {
  final Widget child;
  final AlignmentGeometry alignment;

  const _DesktopHeaderBox({
    super.key,
    required this.child,
    this.alignment = Alignment.centerLeft,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: desktopHeaderHeightOf(context),
          child: Align(alignment: alignment, child: child),
        ),
        Divider(height: 1, color: borderOf(context)),
      ],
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
    final muted = textMutedOf(context);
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
                      style: AppTextStyles.caption.copyWith(color: muted),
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
                children: const [
                  Icon(Icons.copy, size: 10, color: Color(0xFF00AA44)),
                  SizedBox(width: 3),
                  Text(
                    'COPY',
                    style: TextStyle(
                      fontSize: 9,
                      color: Color(0xFF00AA44),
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
            style: AppTextStyles.caption.copyWith(color: textMutedOf(context)),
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
                  color: textMutedOf(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
