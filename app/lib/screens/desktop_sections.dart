import 'package:flutter/material.dart';

/// What the desktop shell's centre column can show. Picked from the left
/// nav and from the right sidebar's VIEW ALL headers.
///
/// Never compare a section to an integer literal; compare to the enum value
/// (the same rule as `NavTab` in nav_tabs.dart, for the same reason).
enum DesktopSection { feed, versions, cves, releases, saved, submit }

/// Shows [current] and keeps every section visited so far alive behind it,
/// so a section's scroll position, filters and loaded rows survive a trip
/// elsewhere. A section is built the first time it becomes [current], never
/// before: the screens fetch in `initState`.
///
/// Its own widget, not a HomeScreen method, so it can be tested without
/// HomeScreen's Supabase-backed state.
class DesktopSectionStack extends StatefulWidget {
  final DesktopSection current;
  final Widget Function(DesktopSection section) builder;

  const DesktopSectionStack({
    super.key,
    required this.current,
    required this.builder,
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
    return IndexedStack(
      index: widget.current.index,
      sizing: StackFit.expand,
      children: [
        for (final section in DesktopSection.values)
          // IndexedStack hides the others from paint, taps and semantics,
          // but leaves them reachable with the Tab key.
          ExcludeFocus(
            excluding: section != widget.current,
            child: _visited.contains(section)
                ? widget.builder(section)
                : const SizedBox.shrink(),
          ),
      ],
    );
  }
}
