import 'package:flutter/material.dart';
import 'package:timeago/timeago.dart' as timeago;

import '../models/article.dart';
import '../theme/app_theme.dart';
import '../theme/text_metrics.dart';
import 'source_icon.dart';

const _kReleaseGreen = Color(0xFF00AA44);
const _kSecurityOrange = Color(0xFFFF6600);
const _kGitHubGreen = Color(0xFF238636);
const _kCriticalRed = Color(0xFFFF0000);
const _kModerateAmber = Color(0xFFFFAA00);

const _kTitleSize = 15.0;
const _kTagSize = 11.0;

// The header's source icon and the gap to its right, reused both to lay out the
// header and to indent the body text under the source *name*.
const _kSourceIconSize = 20.0;
const _kSourceIconGap = 8.0;

// The body text (title and footer) aligns under the source *name*, not the
// source icon: the name's left edge sits icon width + header gap to the right
// of the icon's left edge.
const _kSourceNameIndent = _kSourceIconSize + _kSourceIconGap;

// The title's line box is 20dp, tall enough to hold the whole glyph. It has to
// be: a title that doesn't fit ends in "…", and Flutter clips an ellipsised
// paragraph to its line box, so a shorter box cuts off the bottoms of g, y, p
// and q and the ring of an Å. (A title that fits is not clipped.)
//
// It is a whole number of dp because line boxes are rounded to one: the font's
// natural 1.3em is 19.5dp, renders as 20, and makes every card 0.5dp taller
// than the gaps below account for. The gaps subtract the box's blank strips,
// so the box's height doesn't change the card's.
const _kTitleHeight = 20 / _kTitleSize;

// The card spaces its contents optically: the gap is measured to the glyphs,
// not to the line boxes. A line box carries a blank strip above the glyphs and
// another below the baseline, so each gap subtracts the strips of its
// neighbours.
const _kGap = 8.0;

// Exception to the 8dp rhythm: the gap between the title and the footer (tags)
// is opened to 16dp so the tags read as a distinct block rather than crowding
// the title. Every other gap stays at _kGap.
const _kTitleToFooterGap = 16.0;

// The ink strips inside a line box — see theme/text_metrics.dart, which the
// Settings screen shares.

// The tag pill sets no `height`, so Flutter uses the font's own line metrics
// (which carry a leading the multiplier would otherwise replace) and
// inkTop/inkBottom do not apply. Measured directly instead.
const _kTagInkTop = 3.60;
const _kTagInkBottom = 3.56;

class ArticleCard extends StatelessWidget {
  final Article article;
  final VoidCallback onTap;
  final bool showBookmarkButton;
  final bool isBookmarked;
  final VoidCallback? onBookmarkToggle;
  final ValueChanged<String>? onTagTap;

  const ArticleCard({
    super.key,
    required this.article,
    required this.onTap,
    this.showBookmarkButton = false,
    this.isBookmarked = false,
    this.onBookmarkToggle,
    this.onTagTap,
  });

  bool get _isRelease => article.tags.contains('release');
  bool get _isSecurity =>
      article.tags.contains('security') || article.tags.contains('cve');

  String? get _severity {
    if (article.tags.contains('critical')) return 'CRITICAL';
    if (article.tags.contains('important')) return 'IMPORTANT';
    if (article.tags.contains('moderate')) return 'MODERATE';
    return null;
  }

  Color _severityColor(String severity) {
    switch (severity) {
      case 'CRITICAL':
        return _kCriticalRed;
      case 'IMPORTANT':
        return _kSecurityOrange;
      case 'MODERATE':
        return _kModerateAmber;
    }
    return _kSecurityOrange;
  }

  /// Brand-aligned accent for the left stripe when no severity / security
  /// / release tag has overridden it. Falls back to [kRed] for unknown
  /// sources (incl. user-defined custom RSS feeds), matching the rest of
  /// the app's accent. Sources that always carry semantic tags
  /// (`GitHub Releases`, `Red Hat Security`, `OCP Versions`) never reach
  /// this method and so don't need entries here.
  Color _sourceAccentColor(String source) {
    switch (source) {
      case 'Red Hat Blog':
      case 'Red Hat Developer':
        return kRed; // Red Hat brand red (matches kRed)
      case 'Kubernetes Blog':
        return const Color(0xFF326CE5); // Kubernetes brand blue
      case 'CNCF Blog':
        return const Color(0xFF1976D2); // CNCF brand blue
      case 'Istio Blog':
        return const Color(0xFF466BB0); // Istio brand blue
      case 'Last Week in Kubernetes Development':
        return const Color(0xFF326CE5); // Kubernetes brand blue (k8s community project)
      case 'Azure Red Hat OpenShift':
        return const Color(0xFF0078D4); // Microsoft Azure brand blue
      case 'Hacker News':
        return const Color(0xFFFF6600); // HN/Y-Combinator orange
      case 'HackerNoon':
        return const Color(0xFF00CC00); // HackerNoon green
      default:
        return kRed;
    }
  }

  Color _accentColor() {
    final severity = _severity;
    if (severity != null) return _severityColor(severity);
    if (_isSecurity) return _kSecurityOrange;
    if (_isRelease) return _kReleaseGreen;
    return _sourceAccentColor(article.source);
  }

  Color _tagColor(String tag) {
    final t = tag.toLowerCase();

    // Security / CVE tags — orange
    if (t == 'cve' || t == 'security' || t == 'advisory' ||
        t.startsWith('cve-')) {
      return const Color(0xFFFF6600);
    }

    // Severity tags — color coded
    if (t == 'critical') return const Color(0xFFFF0000);
    if (t == 'important') return const Color(0xFFFF6600);
    if (t == 'moderate') return const Color(0xFFFFAA00);

    // Release tags — green
    if (t == 'release' || t == 'stable-channel') {
      return const Color(0xFF00AA44);
    }

    // HackerNoon brand tag
    if (t == 'hackernoon') return const Color(0xFF00CC00);

    // Everything else — muted gray
    return const Color(0xFF888888);
  }

  Widget _buildSourceIcon() {
    if (article.source == 'GitHub Releases') {
      return Container(
        width: _kSourceIconSize,
        height: _kSourceIconSize,
        decoration: BoxDecoration(
          color: _kGitHubGreen,
          borderRadius: BorderRadius.circular(4),
        ),
        alignment: Alignment.center,
        child: const Icon(
          Icons.rocket_launch,
          size: 12,
          color: Colors.white,
        ),
      );
    }
    return SourceIcon(article.source, size: _kSourceIconSize, radius: 4);
  }

  Widget? _buildBadge(BuildContext context) {
    final severity = _severity;
    if (severity != null) {
      return _badge(
        context,
        label: severity,
        color: _severityColor(severity),
      );
    }
    if (_isSecurity) {
      return _badge(context, label: 'SECURITY', color: _kSecurityOrange);
    }
    if (_isRelease) {
      return _badge(context, label: 'RELEASE', color: _kReleaseGreen);
    }
    return null;
  }

  Widget _badge(
    BuildContext context, {
    required String label,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        border: Border.all(color: color, width: 0.5),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9,
          color: accentTextOf(context, color),
          fontWeight: FontWeight.w700,
          letterSpacing: 1.0,
        ),
      ),
    );
  }

  // The save button. Lives in the footer row, right-aligned. Capped to the
  // 20dp source-icon height: `constraints` alone isn't enough because
  // IconButton's ButtonStyle enforces a 48dp tap target, so shrinkWrap it too.
  Widget _buildBookmarkButton(Color secondary,
      {AlignmentGeometry alignment = Alignment.center}) {
    return IconButton(
      onPressed: onBookmarkToggle,
      icon: Icon(
        isBookmarked ? Icons.bookmark : Icons.bookmark_outline,
        color: isBookmarked ? kRed : secondary,
      ),
      iconSize: 20,
      padding: EdgeInsets.zero,
      // The 40dp tap box is wider than the 20dp glyph. In the footer we align
      // it right so the icon shares the timestamp's right axis (both flush to
      // the content padding edge).
      alignment: alignment,
      constraints: const BoxConstraints(
        minWidth: 40,
        minHeight: 20,
      ),
      style: IconButton.styleFrom(
        minimumSize: const Size(40, 20),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      tooltip: isBookmarked ? 'Remove bookmark' : 'Save article',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final secondary = textSecondaryOf(context);
    final border = theme.dividerColor;
    final titleColor = theme.colorScheme.onSurface;

    final when = article.publishedAt ?? article.createdAt;
    final visibleTags = article.tags.take(2).toList();
    final badge = _buildBadge(context);
    final hasTags = visibleTags.isNotEmpty;
    // The badge, tags and bookmark sit in a single footer row below the
    // title. The header keeps only icon · name · time.
    final hasFooter = badge != null || hasTags || showBookmarkButton;

    // Every gap below is visible space: the nominal value minus the blank
    // strips inside the line boxes on either side of it. The source icon and
    // the card edges are real boxes, so they contribute no strip.
    final titleInkTop = inkTop(_kTitleSize, _kTitleHeight);
    final titleInkBottom = inkBottom(_kTitleSize, _kTitleHeight);

    final headerToTitle = _kGap - titleInkTop;
    final titleToFooter = _kTitleToFooterGap - titleInkBottom - _kTagInkTop;
    // Whatever ends the card sets the bottom padding. With tags, the tag's ink
    // strip is the bottom edge. A footer of only the badge/bookmark box has no
    // ink strip, so the full nominal gap applies, as with the header icon box
    // at the top. Without a footer the title ends the card.
    final bottomPad = hasTags
        ? _kGap - _kTagInkBottom
        : hasFooter
            ? _kGap
            : _kGap - titleInkBottom;

    return Material(
      color: theme.cardColor,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: border, width: 0.5),
        borderRadius: BorderRadius.circular(8),
      ),
      // The accent stripe below is a square-cornered box flush with the card's
      // left edge, so it has to be clipped to the rounded shape or its corners
      // poke out past the card's.
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 3, color: _accentColor()),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(16, _kGap, 16, bottomPad),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          _buildSourceIcon(),
                          const SizedBox(width: _kSourceIconGap),
                          Expanded(
                            child: Text(
                              article.source.toUpperCase(),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: secondary,
                                fontSize: 11,
                                letterSpacing: 1.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          // The first line is icon · name · time; the badge,
                          // tags and bookmark drop to the footer row below.
                          const SizedBox(width: 8),
                          Text(
                            timeago.format(when),
                            style: AppTextStyles.caption.copyWith(color: secondary),
                          ),
                        ],
                      ),
                      SizedBox(height: headerToTitle),
                      Padding(
                        padding: const EdgeInsets.only(
                          left: _kSourceNameIndent,
                        ),
                        child: Text(
                          article.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: titleColor,
                            fontSize: _kTitleSize,
                            fontWeight: FontWeight.w700,
                            height: _kTitleHeight,
                            leadingDistribution: TextLeadingDistribution.even,
                          ),
                        ),
                      ),
                      // Footer row — badge + tags on the body text axis (left),
                      // save button pinned to the card's right edge.
                      if (hasFooter) ...[
                        SizedBox(height: titleToFooter),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(
                                  left: _kSourceNameIndent,
                                ),
                                child: Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    if (badge != null) badge,
                                    for (final tag in visibleTags)
                                      _TagPill(
                                        tag: tag,
                                        color: _tagColor(tag),
                                        onTap: onTagTap,
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            if (showBookmarkButton)
                              _buildBookmarkButton(
                                secondary,
                                alignment: Alignment.centerRight,
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TagPill extends StatelessWidget {
  final String tag;
  final Color color;
  final ValueChanged<String>? onTap;

  const _TagPill({
    required this.tag,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // The pill has no visible box, so any padding would just read as space
    // around the glyphs, and horizontally it would shove the '#' off the
    // card's text axis, which the title sits on. So the pill's box *is* its
    // text: the Wrap owns the gap between tags, and the card owns the vertical
    // gaps (measured to the glyphs).
    final label = Text(
      '#$tag',
      style: TextStyle(
        color: accentTextOf(context, color),
        fontSize: _kTagSize,
        fontWeight: FontWeight.w600,
      ),
    );
    if (onTap == null) return label;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onTap!(tag),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: label,
      ),
    );
  }
}
