import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// The desktop right sidebar's block header: the title, an arrow, and a
/// right-aligned VIEW ALL. The whole row is one tap target that calls
/// [onViewAll].
///
/// Shared by LATEST OCP RELEASES, LATEST CVES and LATEST RELEASES so the
/// three headers can't drift apart. A screen reader reads it once, as one
/// button labelled "`<title>`, view all": the visible words are excluded
/// and the [Semantics] node carries the tap action itself.
class SidebarSectionHeader extends StatelessWidget {
  final String title;
  final VoidCallback onViewAll;

  const SidebarSectionHeader({
    super.key,
    required this.title,
    required this.onViewAll,
  });

  @override
  Widget build(BuildContext context) {
    final secondary = textSecondaryOf(context);
    return Semantics(
      button: true,
      label: '$title, view all',
      onTap: onViewAll,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onViewAll,
          child: Row(
            children: [
              // Title + arrow take all the space VIEW ALL leaves, like the
              // old Spacer. The title is the inner row's only flexible
              // child, so it keeps its natural width when it fits and
              // ellipsises instead of overflowing when it doesn't
              // (LATEST OCP RELEASES needs 253.6dp at text scale 1.3
              // against the sidebar's 240).
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.sectionLabel.copyWith(
                          color: secondary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(Icons.arrow_forward, size: 11, color: secondary),
                  ],
                ),
              ),
              const Text(
                'VIEW ALL',
                style: TextStyle(
                  fontSize: 9,
                  color: kRed,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
