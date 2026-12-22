import 'package:flutter/material.dart';

import 'desktop_scroll_link.dart';

/// What the desktop shell's centre column can show. Picked from the left
/// nav and from the right sidebar's VIEW ALL headers.
///
/// Never compare a section to an integer literal; compare to the enum value
/// (the same rule as `NavTab` in nav_tabs.dart, for the same reason).
enum DesktopSection { feed, versions, cves, releases, saved, submit, settings }

/// How old a section's last successful load may be before a revisit reloads
/// it. Sections are kept alive, so without this a tab left open would show
/// its first load forever. The scraper runs hourly.
const Duration kSectionStaleAfter = Duration(minutes: 10);

/// Whether data loaded at [loadedAt] is too old to show again at [now].
/// Null (never loaded) is not stale: that is the screens' empty / failed
/// self-heal.
bool isSectionStale(DateTime? loadedAt, DateTime now) =>
    loadedAt != null && now.difference(loadedAt) > kSectionStaleAfter;

/// Shows [current] and keeps every section visited so far alive behind it,
/// so a section's scroll position, filters and loaded rows survive a trip
/// elsewhere. A section is built the first time it becomes [current], never
/// before: the screens fetch in `initState`.
///
/// A system back (browser Back, Android back) on any section but the feed
/// calls [onBack] instead of leaving the app. On the feed it is not
/// intercepted. Only the desktop layout builds this widget, so mobile's own
/// back handling is untouched.
///
/// Its own widget, not a HomeScreen method, so it can be tested without
/// HomeScreen's Supabase-backed state.
class DesktopSectionStack extends StatefulWidget {
  final DesktopSection current;
  final Widget Function(DesktopSection section) builder;

  /// The shell's one back handler: pops what the current section has open,
  /// else returns to [DesktopSection.feed]. Don't add a second [PopScope]
  /// inside a section. A blocked back runs every PopScope on the route, and
  /// hidden sections are still mounted, so one press would act twice.
  final VoidCallback onBack;

  /// The shell's one-scroll link (see [DesktopScrollLink]). With one, each
  /// section's scroll notifications are reported to it per section, a wheel
  /// over a part of a section that can't scroll is forwarded to the centre,
  /// and the screens find it through [DesktopScrollLinkScope]. Null builds
  /// the stack as before.
  final DesktopScrollLink? scrollLink;

  const DesktopSectionStack({
    super.key,
    required this.current,
    required this.builder,
    required this.onBack,
    this.scrollLink,
  });

  @override
  State<DesktopSectionStack> createState() => _DesktopSectionStackState();
}

class _DesktopSectionStackState extends State<DesktopSectionStack> {
  late final Set<DesktopSection> _visited = {widget.current};

  @override
  void didUpdateWidget(DesktopSectionStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    _visited.add(widget.current);
  }

  @override
  Widget build(BuildContext context) {
    final onFeed = widget.current == DesktopSection.feed;
    final stack = PopScope(
      canPop: onFeed,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !onFeed) widget.onBack();
      },
      child: DesktopSectionScope(
        // The shell's header band sits above the sections and owns the top
        // edge. Until the sections dropped their AppBars, each AppBar ate
        // the top inset; without one, a ListView would pad by it again.
        child: MediaQuery.removePadding(
          context: context,
          removeTop: true,
          child: IndexedStack(
            index: widget.current.index,
            sizing: StackFit.expand,
            children: [
              for (final section in DesktopSection.values)
                // IndexedStack hides the others from paint, taps and
                // semantics, but leaves them reachable with the Tab key.
                ExcludeFocus(
                  excluding: section != widget.current,
                  child: _withLink(
                    section,
                    _visited.contains(section)
                        ? widget.builder(section)
                        : const SizedBox.shrink(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final link = widget.scrollLink;
    if (link == null) return stack;
    // The fallback for a wheel no scroll view under the pointer can use:
    // the CVE controls at their end, the fixed column headings, a short
    // centre. Scroll views that can move register first and win.
    return DesktopScrollLinkScope(
      link: link,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerSignal: link.onWheel,
        child: stack,
      ),
    );
  }

  Widget _withLink(DesktopSection section, Widget child) {
    final link = widget.scrollLink;
    if (link == null) return child;
    return NotificationListener<Notification>(
      onNotification: (n) => link.onSectionNotification(section, n),
      child: child,
    );
  }
}

/// Marks a subtree as a desktop centre-column section: everything
/// [DesktopSectionStack] builds, including every route on the CVE and
/// Settings sections' nested Navigators (they sit inside the section).
/// Root routes (the AI briefing, dialogs) and all of mobile are outside it.
///
/// A screen that finds it drops its own AppBar: on desktop the shell's
/// header band is the only bar, and it carries the Back arrow when a
/// nested Navigator has a page open.
class DesktopSectionScope extends InheritedWidget {
  const DesktopSectionScope({super.key, required super.child});

  static DesktopSectionScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DesktopSectionScope>();

  @override
  bool updateShouldNotify(DesktopSectionScope oldWidget) => false;
}
