import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../screens/daily_shift_screen.dart';
import '../services/entitlement_service.dart';
import '../theme/app_theme.dart';
import '../theme/theme_notifier.dart';
import 'brand_title.dart';
import 'paywall_sheet.dart';

/// The app bar shared by all the bottom-nav tabs: the ShiftFeed wordmark,
/// the same three actions in the same order (search, The Daily Shift, theme),
/// and the red rule underneath.
///
/// An action that has nothing to act on for a given screen is greyed out
/// rather than dropped, so the bar's shape never shifts between tabs:
/// [onSearch] is null everywhere except the feed and the CVE tab.
/// Leading inset of the wordmark. Chosen so the wordmark's left glyph axis
/// lines up with the "ALL" chip's *text* in the feed filter bar below it —
/// the chip row's 12px pad plus the [FilterPill]'s border and 14px inset,
/// net of the two glyphs' differing side bearings, lands here (measured on
/// device, not the nominal 16). Shared across every tab so the wordmark
/// keeps one x position when switching tabs.
const double _kTitleSpacing = 25.7;

class MainAppBar extends StatelessWidget implements PreferredSizeWidget {
  /// Opens the screen's search UI. Null greys the search icon out.
  final VoidCallback? onSearch;

  /// Long-press on the wordmark — the feed passes its debug-only dev-Pro
  /// toggle here.
  final VoidCallback? onBrandLongPress;

  /// Screen-specific actions placed ahead of the shared three (the Saved
  /// screen's sync indicator).
  final List<Widget> leadingActions;

  /// Extra row under the red rule — the feed's filter chips.
  final Widget? bottom;

  /// Height of [bottom], including its own padding. Must be supplied by the
  /// caller: preferredSize is read before [bottom] is ever laid out.
  final double bottomHeight;

  const MainAppBar({
    super.key,
    this.onSearch,
    this.onBrandLongPress,
    this.leadingActions = const [],
    this.bottom,
    this.bottomHeight = 0,
  });

  @override
  Size get preferredSize =>
      Size.fromHeight(kToolbarHeight + 1 + bottomHeight); // +1 = the red rule

  @override
  Widget build(BuildContext context) {
    return AppBar(
      automaticallyImplyLeading: false,
      titleSpacing: _kTitleSpacing,
      title: BrandTitle(onLongPress: onBrandLongPress),
      actions: [
        ...leadingActions,
        _action(
          context,
          icon: Icons.search,
          tooltip: 'Search',
          onPressed: onSearch,
        ),
        IconButton(
          icon: Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(
                Icons.auto_awesome,
                size: 20,
                color: textSecondaryOf(context),
              ),
              Positioned(
                top: 0,
                right: 0,
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: kRed,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ],
          ),
          onPressed: () => openDigest(context),
          tooltip: 'The Daily Shift',
        ),
        Consumer<ThemeNotifier>(
          builder: (context, notifier, _) => IconButton(
            icon: Icon(
              notifier.isDark ? Icons.light_mode : Icons.dark_mode,
              size: 20,
              color: textSecondaryOf(context),
            ),
            onPressed: notifier.toggle,
          ),
        ),
        const SizedBox(width: 8),
      ],
      bottom: PreferredSize(
        preferredSize: Size.fromHeight(1 + bottomHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(height: 1, color: kRed),
            if (bottom != null) bottom!,
          ],
        ),
      ),
    );
  }

  /// A shared action whose disabled state is drawn explicitly: IconButton
  /// only falls back to the theme's disabled colour when the Icon carries no
  /// colour of its own, and it does.
  Widget _action(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) {
    final enabled = onPressed != null;
    return IconButton(
      icon: Icon(
        icon,
        size: 20,
        color: enabled
            ? textSecondaryOf(context)
            : textMutedOf(context).withValues(alpha: 0.4),
      ),
      onPressed: onPressed,
      tooltip: tooltip,
    );
  }
}

/// [kIsWeb] for [checkDigestAccess]; a test seam.
@visibleForTesting
bool digestIsWeb = kIsWeb;

/// Whether the user may read The Daily Shift. Shows the paywall if not. The
/// one copy of this check: [openDigest] and the desktop menu item use it.
///
/// Web is exempt: there is no functional paywall there and Pro is
/// unattainable, and the curated briefing is otherwise free content.
Future<bool> checkDigestAccess(BuildContext context) async {
  if (digestIsWeb) return true;
  if (await EntitlementService.instance.isPro()) return true;
  if (context.mounted) {
    await PaywallSheet.show(context, reason: PaywallReason.briefing);
  }
  return false;
}

/// Opens The Daily Shift (the daily AI briefings) as a full-screen route, or
/// the paywall ([checkDigestAccess]). For the phone: on desktop it is a
/// section (`DesktopSection.briefings`).
Future<void> openDigest(BuildContext context) async {
  if (!await checkDigestAccess(context)) return;
  if (!context.mounted) return;
  Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => const DailyShiftScreen()),
  );
}
