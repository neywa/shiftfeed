import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'desktop_sections.dart';

/// Makes the desktop shell's three columns feel like one scroll, while the
/// left menu, LINKS and the column headings stay where they are.
///
/// - **The centre** is the main vertical scroll view of the section showing
///   (a CVE detail, About or CVE notifications included). It is found, not
///   declared: [DesktopSectionStack] reports every scroll notification per
///   section through [onSectionNotification], and [center] picks the
///   mounted, vertical scrollable on the section's top page route with the
///   largest viewport. That rules out horizontal chip rows and the CVE
///   screen's filter controls (capped at half the body).
/// - **The wheel** over the side panels or a part of the centre that does
///   not scroll goes to [onWheel], registered as a pointer-signal fallback:
///   any scroll view under the pointer that can really move (the sources
///   list, the CVE controls, the centre itself) registers first and wins.
///   [onWheel] moves the centre, and the right panel by the same distance,
///   so whatever the centre can't use still reaches the panel.
/// - **The right panel** ([panelController]) follows every user scroll of
///   the centre 1:1 (wheel, scrollbar, keyboard, touch), clamped to its own
///   range. A program's scroll must not move it: wrap a `jumpTo` /
///   `animateTo` in a desktop section in [withoutFollowing] (or
///   [runWithoutFollowing] from a screen).
/// - **A sheet** on a section's nested Navigator ([blocked]): the wheel over
///   the side panels moves nothing.
///
/// Plain Dart, owned by HomeScreen, so tests can drive it without Supabase.
class DesktopScrollLink {
  /// The section showing in the centre column.
  final DesktopSection Function() current;

  /// True while the current section has a non-page route (a bottom sheet)
  /// on top of its nested Navigator.
  final bool Function() blocked;

  /// The right panel's controller.
  final ScrollController panelController = ScrollController();

  final Map<DesktopSection, Set<ScrollableState>> _scrollables = {};
  int _suppress = 0;
  final Set<ScrollableState> _settling = {};
  bool _inWheel = false;

  DesktopScrollLink({required this.current, required this.blocked});

  void dispose() => panelController.dispose();

  /// Whether the panel follows the centre right now: false inside
  /// [withoutFollowing].
  bool get following => _suppress == 0;

  /// For [DesktopSectionStack]: every notification that bubbles out of
  /// [section]. Remembers the vertical scrollables and makes the panel follow
  /// the centre. Never stops a notification.
  bool onSectionNotification(DesktopSection section, Notification n) {
    if (n is! ScrollNotification && n is! ScrollMetricsNotification) {
      return false;
    }
    final ctx = switch (n) {
      ScrollNotification(:final context) => context,
      ScrollMetricsNotification(:final context) => context,
      _ => null,
    };
    final state = ctx?.findAncestorStateOfType<ScrollableState>();
    if (state == null || state.position.axis != Axis.vertical) return false;
    _scrollables.putIfAbsent(section, () => {}).add(state);
    // A scroll that starts out of range is the position settling after its
    // content changed size (a list that shrank, Settings loading a card),
    // not the user: never followed, to its end.
    if (n is ScrollStartNotification) {
      if (n.metrics.outOfRange) {
        _settling.add(state);
      } else {
        _settling.remove(state);
      }
    } else if (n is ScrollEndNotification) {
      _settling.remove(state);
    }
    if (n is ScrollUpdateNotification &&
        !n.metrics.outOfRange &&
        !_settling.contains(state) &&
        !_inWheel &&
        following &&
        section == current() &&
        n.scrollDelta != null &&
        identical(_centerState(), state)) {
      _movePanelBy(n.scrollDelta!);
    }
    return false;
  }

  /// The current section's centre: see the class comment. Null while the
  /// section has no scroll view (a loading state) or a sheet is on top.
  ScrollPosition? center() => _centerState()?.position;

  ScrollableState? _centerState() {
    final states = _scrollables[current()];
    if (states == null) return null;
    states.removeWhere((s) => !s.mounted);
    _settling.removeWhere((s) => !s.mounted);
    ScrollableState? best;
    for (final s in states) {
      if (s.position.axis != Axis.vertical) continue;
      if (!s.position.hasViewportDimension) continue;
      final route = ModalRoute.of(s.context);
      if (route == null || !route.isCurrent || route is! PageRoute) continue;
      if (best == null ||
          s.position.viewportDimension > best.position.viewportDimension) {
        best = s;
      }
    }
    return best;
  }

  /// A `Listener.onPointerSignal` for the side panels and the section stack.
  /// It is a fallback: an inner scroll view that can move has already
  /// registered and wins.
  void onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    GestureBinding.instance.pointerSignalResolver.register(event, _handle);
  }

  void _handle(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    // Shift + wheel is horizontal; only the vertical delta is forwarded.
    if (HardwareKeyboard.instance.isShiftPressed) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0 || blocked()) return;
    var moved = false;
    final center = this.center();
    _inWheel = true;
    try {
      if (center != null) {
        final before = center.pixels;
        center.pointerScroll(dy);
        moved = center.pixels != before;
      }
      // The panel moves by the whole delta: what the centre used, as it
      // would by following, plus what it couldn't use.
      moved = _movePanelBy(dy) || moved;
    } finally {
      _inWheel = false;
    }
    if (moved) event.respond(allowPlatformDefault: false);
  }

  bool _movePanelBy(double delta) {
    if (!panelController.hasClients) return false;
    final p = panelController.position;
    if (!p.hasContentDimensions) return false;
    final target = (p.pixels + delta).clamp(p.minScrollExtent, p.maxScrollExtent);
    if (target == p.pixels) return false;
    p.jumpTo(target);
    return true;
  }

  /// Runs a program's scroll of the centre without moving the panel. A
  /// [Future] result (`animateTo`) keeps the panel still until it completes.
  T withoutFollowing<T>(T Function() fn) {
    _suppress++;
    final T result;
    try {
      result = fn();
    } catch (_) {
      _suppress--;
      rethrow;
    }
    if (result is Future) {
      result.whenComplete(() => _suppress--).ignore();
    } else {
      _suppress--;
    }
    return result;
  }

  /// [withoutFollowing] for a screen inside a desktop section; runs [fn]
  /// plainly where there is no link (mobile, a screen pumped alone).
  static T runWithoutFollowing<T>(BuildContext context, T Function() fn) {
    final link = context
        .getInheritedWidgetOfExactType<DesktopScrollLinkScope>()
        ?.link;
    return link == null ? fn() : link.withoutFollowing(fn);
  }
}

/// Puts a [DesktopScrollLink] in reach of the screens inside the desktop
/// sections, for [DesktopScrollLink.runWithoutFollowing].
class DesktopScrollLinkScope extends InheritedWidget {
  final DesktopScrollLink link;

  const DesktopScrollLinkScope({
    super.key,
    required this.link,
    required super.child,
  });

  @override
  bool updateShouldNotify(DesktopScrollLinkScope oldWidget) =>
      link != oldWidget.link;
}
