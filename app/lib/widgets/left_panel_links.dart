import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/app_theme.dart';
import '../utils/reading_links.dart';

/// The desktop left panel's LINKS block: a divider, a LINKS heading in the
/// SOURCES heading's padding and style, one row per [links] entry, then 8dp.
///
/// A row has a source row's box (padding, 2dp left border, 12px text), so
/// its icon and label line up with SOURCES. It is never selected. The
/// trailing open-in-new arrow, and the absence of a favicon, are what tell
/// it from a source row: the "Red Hat Blog" source filters the feed, while
/// the "Red Hat Blog" link opens a website. A tap only opens the url; it
/// changes no section, filter or search.
class LeftPanelLinks extends StatelessWidget {
  const LeftPanelLinks({
    super.key,
    this.links = kReadingLinks,
    @visibleForTesting this.onOpenUrl,
  });

  final List<ReadingLink> links;

  /// Test seam: called instead of [launchUrl] when set.
  final void Function(String url)? onOpenUrl;

  Future<void> _open(String url) async {
    final open = onOpenUrl;
    if (open != null) {
      open(url);
      return;
    }
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final secondary = textSecondaryOf(context);
    return Column(
      key: const ValueKey('left-panel-links'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(color: borderOf(context), height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'LINKS',
              style: AppTextStyles.sectionLabel.copyWith(
                color: textMutedOf(context),
              ),
            ),
          ),
        ),
        for (final (i, link) in links.indexed)
          Semantics(
            key: ValueKey('left-panel-link-$i'),
            link: true,
            label: '${link.label}, opens in a new tab',
            // The visible icon, label and arrow are excluded, so the tap
            // action has to sit on this node for a screen reader to use it.
            excludeSemantics: true,
            onTap: () => _open(link.url),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => _open(link.url),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: const BoxDecoration(
                    border: Border(
                      left: BorderSide(color: Colors.transparent, width: 2),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(link.icon, size: 16, color: secondary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          link.label,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: secondary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(Icons.open_in_new, size: 12, color: secondary),
                    ],
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}
