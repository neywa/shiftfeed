import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../widgets/cve_record_row.dart' show CveBadge, cveHeaderStyle;
import '../widgets/filter_pill.dart';
import 'desktop_page_scroll.dart';
import 'releases_screen.dart' show ReleaseRow;

/// What the desktop shell's centre column can show. Picked from the left
/// nav and from the right sidebar's VIEW ALL headers.
///
/// Never compare a section to an integer literal; compare to the enum value
/// (the same rule as `NavTab` in nav_tabs.dart, for the same reason).
enum DesktopSection {
  feed,
  briefings,
  versions,
  cves,
  releases,
  saved,
  submit,
  settings,
}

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

  /// The shell's whole-page scrolling, handed to every section's pages.
  /// Null in a test that pumps the stack alone.
  final DesktopPageScroll? scroll;

  const DesktopSectionStack({
    super.key,
    required this.current,
    required this.builder,
    required this.onBack,
    this.scroll,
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
    return PopScope(
      canPop: onFeed,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !onFeed) widget.onBack();
      },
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
                child: _visited.contains(section)
                    ? DesktopSectionScope(
                        section: section,
                        scroll: widget.scroll,
                        child: widget.builder(section),
                      )
                    : const SizedBox.shrink(),
              ),
          ],
        ),
      ),
    );
  }
}

/// Marks a subtree as a desktop centre-column section: everything
/// [DesktopSectionStack] builds, including every route on the CVE and
/// Settings sections' nested Navigators (they sit inside the section).
/// Root routes (dialogs, the paywall) and all of mobile are outside it.
///
/// A screen that finds it drops its own AppBar: on desktop the shell's
/// header band is the only bar, and it carries the Back arrow when a
/// nested Navigator has a page open.
class DesktopSectionScope extends InheritedWidget {
  final DesktopSection section;

  /// What a page registers its scroll view with ([DesktopPageScrollView]).
  final DesktopPageScroll? scroll;

  const DesktopSectionScope({
    super.key,
    required this.section,
    this.scroll,
    required super.child,
  });

  static DesktopSectionScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DesktopSectionScope>();

  /// The same question from an event handler or `initState`, without a
  /// dependency.
  static bool contains(BuildContext context) =>
      context.getInheritedWidgetOfExactType<DesktopSectionScope>() != null;

  @override
  bool updateShouldNotify(DesktopSectionScope oldWidget) =>
      section != oldWidget.section || scroll != oldWidget.scroll;
}

/// The top area of a section without a table, in the table sections'
/// collapsed shape (CLAUDE.md, "One divider position"): [_gap], one row
/// exactly [FilterPill.heightOf] high, then the header band ([_gap], the
/// header line, [_gap], the divider). So its divider sits at the same y as
/// the CVE, releases and versions dividers. The first sliver of the page:
/// it scrolls away with the rows.
///
/// **The header line's height is the tables' by construction.** Those lines
/// are as tall as their tallest reserve copy: the date column (day 30 in
/// [ReleaseRow.dateStyle], on all three tables) and the badges (CVE and
/// versions). This line stacks invisible copies of exactly those behind its
/// words, so it follows them at every text scale, with or without an [end].
/// The copies have no semantics: each word is read once.
class DesktopSectionTopArea extends StatelessWidget {
  static const double _gap = 8;

  /// The table sections' side padding.
  static const double hPad = 12;

  /// Keys: `<keyPrefix>-top-area`, `-controls-slot`, `-header`,
  /// `-header-title`.
  final String keyPrefix;

  /// In the pill-high row, at the start. Null leaves the row empty, and it
  /// keeps its height.
  final Widget? control;

  final String title;

  /// At the end of the header line; null shows nothing.
  final String? end;
  final Key? endKey;

  /// Puts the words where the rows' own content starts and ends.
  final EdgeInsets wordInset;

  const DesktopSectionTopArea({
    super.key,
    required this.keyPrefix,
    this.control,
    required this.title,
    this.end,
    this.endKey,
    this.wordInset = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      key: ValueKey('$keyPrefix-top-area'),
      color: bgOf(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(hPad, _gap, hPad, 0),
            // heightOf is measured in the slot's own context, as the tables'
            // toggle rows and the versions slot are.
            child: Builder(
              builder: (context) => SizedBox(
                key: ValueKey('$keyPrefix-controls-slot'),
                height: FilterPill.heightOf(context),
                child: control == null
                    ? null
                    : Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: control,
                      ),
              ),
            ),
          ),
          Padding(
            key: ValueKey('$keyPrefix-header'),
            padding: const EdgeInsets.symmetric(horizontal: hPad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: _gap),
                _buildLine(context),
                const SizedBox(height: _gap),
                Divider(color: borderOf(context), height: 1),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLine(BuildContext context) {
    final style = cveHeaderStyle(context);
    return Semantics(
      header: true,
      container: true,
      child: Padding(
        padding: wordInset,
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
                    title,
                    key: ValueKey('$keyPrefix-header-title'),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
                if (end case final end?) ...[
                  const SizedBox(width: 12),
                  Text(
                    end,
                    key: endKey,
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
}
