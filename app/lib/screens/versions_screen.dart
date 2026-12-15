import 'package:flutter/material.dart';
import 'package:timeago/timeago.dart' as timeago;
import 'package:url_launcher/url_launcher.dart';

import '../models/ocp_lifecycle.dart';
import '../models/ocp_version.dart';
import '../repositories/article_repository.dart';
import '../theme/app_theme.dart';
import '../widgets/error_state.dart';
import '../widgets/main_app_bar.dart';
import '../widgets/offline_banner.dart';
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

  const VersionsScreen({
    super.key,
    this.isActive = true,
    this.refreshToken = 0,
    this.isTab = false,
    @visibleForTesting this.now = DateTime.now,
  });

  @override
  State<VersionsScreen> createState() => _VersionsScreenState();
}

class _VersionsScreenState extends State<VersionsScreen> {
  final ArticleRepository _repository = ArticleRepository();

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

  @override
  Widget build(BuildContext context) {
    final bg = bgOf(context);

    return Scaffold(
      backgroundColor: bg,
      appBar: widget.isTab
          // Nothing here responds to search or the card view mode, so both
          // stay greyed out.
          ? const MainAppBar()
          : DesktopSectionScope.maybeOf(context) != null
          // In a desktop section the shell's header band is the only bar.
          ? null
          : AppBar(
              title: Text(
                'OCP VERSIONS',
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
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(
        child: CircularProgressIndicator(color: kRed),
      );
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

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 8dp rhythm, matching the feed: divider -> header -> cards -> cards.
          // The gaps live here rather than in the cards' own margins so a
          // single value governs the whole column.
          const SizedBox(height: 8),
          _buildHeaderCard(),
          for (int i = 0; i < _versions.length; i++) ...[
            const SizedBox(height: 8),
            _VersionCard(
              version: _versions[i],
              phase: _phases[i],
            ),
          ],
          const SizedBox(height: 16),
          _buildFooter(),
          const SizedBox(height: 20),
        ],
      ),
    );
  }

  Widget _buildHeaderCard() {
    final surface = surfaceOf(context);
    final border = borderOf(context);
    final textPrimary = textPrimaryOf(context);
    final textMuted = textMutedOf(context);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: surface,
        border: Border.all(color: border),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'OpenShift Supported Versions',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Updated hourly from cincinnati-graph-data',
                  style: AppTextStyles.caption.copyWith(color: textMuted),
                ),
              ],
            ),
          ),
          Icon(
            Icons.verified,
            color: OcpSupportPhase.fullSupport.color,
            size: 20,
          ),
        ],
      ),
    );
  }

  Widget _buildFooter() {
    final textMuted = textMutedOf(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.source, size: 12, color: textMuted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Source: openshift/cincinnati-graph-data — '
                  'candidate → fast → stable promotion pipeline',
                  style: TextStyle(
                    fontSize: 10,
                    color: textMuted,
                    height: 1.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          InkWell(
            onTap: () => launchUrl(
              Uri.parse(
                'https://github.com/openshift/cincinnati-graph-data',
              ),
              mode: LaunchMode.externalApplication,
            ),
            child: const Text(
              'View on GitHub →',
              style: TextStyle(fontSize: 11, color: kRed),
            ),
          ),
        ],
      ),
    );
  }
}

class _VersionCard extends StatelessWidget {
  final OcpVersion version;
  final OcpSupportPhase phase;

  const _VersionCard({
    required this.version,
    required this.phase,
  });

  @override
  Widget build(BuildContext context) {
    final surface = surfaceOf(context);
    final border = borderOf(context);
    final textPrimary = textPrimaryOf(context);
    final textMuted = textMutedOf(context);

    // The accent stripe + status badge both take the phase's colour; the badge
    // text is the phase's label. One enum owns both (see ocp_lifecycle.dart).
    final accentColor = phase.color;
    final statusLabel = phase.label;

    // Trailing badges. They live in the right-edge slot the removed
    // external-link icon used, vertically centered against the full card (via
    // the enclosing Row's CrossAxisAlignment.center). maxLines/softWrap guard
    // 'FULL SUPPORT' — the widest label — from wrapping at large text scales.
    Widget buildBadge(Color color, String label) => Container(
          padding: const EdgeInsets.symmetric(
            horizontal: 6,
            vertical: 2,
          ),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.15),
            border: Border.all(
              color: color,
              width: 0.5,
            ),
            borderRadius: BorderRadius.circular(3),
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontSize: 9,
              color: color,
              fontWeight: FontWeight.w700,
              letterSpacing: 1,
            ),
          ),
        );

    // EUS-eligibility tag, stacked under the phase badge. Driven by the
    // release's static EUS eligibility, not its current phase — but suppressed
    // when the phase badge already reads 'EUS' (a version actually *in* the EUS
    // window) so the same chip isn't shown twice.
    final showEus = (version.lifecycle?.isEus ?? false) && phase != OcpSupportPhase.eus;

    final badges = Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        buildBadge(accentColor, statusLabel),
        if (showEus) ...[
          const SizedBox(height: 6),
          buildBadge(OcpSupportPhase.eus.color, 'EUS'),
        ],
      ],
    );

    final cardContent = IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(width: 3, color: accentColor),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                // Center the trailing badge against the full padded card
                // height, matching the slot the old trailing icon held.
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              'OpenShift',
                              style: AppTextStyles.caption
                                  .copyWith(color: textMuted, fontSize: 15),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              version.minorVersion,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: textPrimary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Text(
                              'Latest stable: ',
                              style: AppTextStyles.caption
                                  .copyWith(color: textMuted, fontSize: 12),
                            ),
                            Text(
                              version.latestStable,
                              style: AppTextStyles.technicalLabel.copyWith(
                                color: textPrimary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Updated ${timeago.format(version.updatedAt)}',
                          style: AppTextStyles.caption.copyWith(color: textMuted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  badges,
                ],
              ),
            ),
          ),
        ],
      ),
    );

    final releaseUrl = version.releaseStatusUrl;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Material(
        color: surface,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: border, width: 0.5),
          borderRadius: BorderRadius.circular(6),
        ),
        // The accent stripe is a square-cornered box flush with the left edge,
        // so it (and the ripple) must clip to the rounded shape.
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          // Whole card opens the OpenShift Release Status dashboard (build
          // status + tests for the patch release) — the destination the old
          // trailing icon used, now the full tap target. The release stream
          // follows the version's own major (5.0.1 -> 5-stable); a malformed
          // latestStable has no dashboard page, so the card isn't tappable.
          onTap: releaseUrl == null
              ? null
              : () => launchUrl(
                  Uri.parse(releaseUrl),
                  mode: LaunchMode.externalApplication,
                ),
          child: cardContent,
        ),
      ),
    );
  }
}
