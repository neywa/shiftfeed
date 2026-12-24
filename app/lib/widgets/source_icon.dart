import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../utils/favicons.dart';

/// A source's icon, exactly [size] × [size].
///
/// A source with an entry in favicons.dart draws its file, clipped to
/// [radius]. A source without one (a Pro user's custom feed, a new curated
/// feed nobody gave an icon) draws a neutral [Icons.rss_feed] in
/// `textSecondaryOf`, never another company's logo. So does a file that
/// fails to load. Both fill the same box, so nothing moves.
///
/// Decorative: the source name is always drawn next to it, so the icon is
/// excluded from semantics.
///
/// Used by the left panel's SOURCES rows (16, radius 3), [ArticleCard]
/// (20, radius 4) and the phone's Settings Sources card (24, radius 4).
/// ArticleCard draws GitHub Releases as its own rocket.
class SourceIcon extends StatelessWidget {
  const SourceIcon(
    this.source, {
    super.key,
    required this.size,
    required this.radius,
  });

  final String source;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final asset = faviconAsset(source);
    final neutral = Icon(
      Icons.rss_feed,
      key: const ValueKey('source-icon-neutral'),
      size: size,
      color: textSecondaryOf(context),
    );
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: asset == null
            ? neutral
            : ClipRRect(
                borderRadius: BorderRadius.circular(radius),
                child: Image.asset(
                  asset,
                  width: size,
                  height: size,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => neutral,
                ),
              ),
      ),
    );
  }
}
