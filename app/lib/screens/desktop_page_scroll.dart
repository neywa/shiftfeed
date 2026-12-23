import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../widgets/back_to_top_button.dart';
import 'desktop_sections.dart';

/// The page offset above which the Back to top button shows.
const double kBackToTopOffset = 400;

/// One scrollable centre page: a section, or a page open on a section's
/// nested Navigator (a CVE detail, About, CVE notifications). Registered by
/// its [DesktopPageScrollView].
class _Page {
  final ScrollController controller;
  final DesktopSection section;
  final ModalRoute<dynamic>? route;

  _Page(this.controller, this.section, this.route);

  /// Null while it has no scroll view, or, for one frame, two (the shell
  /// is being swapped for the mobile layout).
  ScrollPosition? get position {
    if (controller.positions.length != 1) return null;
    final p = controller.position;
    return p.hasPixels && p.hasContentDimensions ? p : null;
  }
}

/// Makes everything below the desktop header scroll as one page.
///
/// The page offset is the scroll offset of the page showing in the centre.
/// Each side column shows its content at min(page offset, its own maximum),
/// always calculated from the offset ([_sync]), never from deltas.
///
/// Which page is showing: the one registered for the current section, and
/// in a section with its own Navigator the one on that Navigator's topmost
/// page route. Owned by HomeScreen, handed to the pages through
/// [DesktopSectionScope]. Call [refresh] after anything that changes it.
class DesktopPageScroll extends ChangeNotifier {
  /// The current section.
  final DesktopSection Function() section;

  /// The topmost route of the section's nested Navigator, a sheet included;
  /// null for a section without one.
  final Route<dynamic>? Function(DesktopSection section) topRoute;

  /// As [topRoute], but the topmost *page*: what is showing under a sheet.
  final Route<dynamic>? Function(DesktopSection section) topPageRoute;

  DesktopPageScroll({
    required this.section,
    required this.topRoute,
    required this.topPageRoute,
  });

  late final DesktopSideController left = DesktopSideController._(this);
  late final DesktopSideController right = DesktopSideController._(this);

  final List<_Page> _pages = [];
  _Page? _shown;
  bool _blocked = false;
  bool _refreshScheduled = false;
  bool _disposed = false;

  /// Relayouts the fillers when a side column's extent changes.
  final ValueNotifier<double> _sideRange = ValueNotifier(0);

  /// Whether the Back to top button shows: the page is past
  /// [kBackToTopOffset] and no sheet is open over it.
  ValueListenable<bool> get showBackToTop => _showBackToTop;
  final ValueNotifier<bool> _showBackToTop = ValueNotifier(false);

  /// Flutter's scroll keys, for a widget in the shell that has no page
  /// Scrollable around it.
  late final Map<Type, Action<Intent>> scrollActions = {
    ScrollIntent: CallbackAction<ScrollIntent>(
      onInvoke: (intent) {
        _onScrollIntent(intent);
        return null;
      },
    ),
  };

  /// The controller of the page showing, for the scrollbar.
  ScrollController? get controller => _shown?.controller;

  ScrollPosition? get _position => _shown?.position;

  /// A sheet is open over the page, so the page must not scroll.
  bool get isBlocked => _blocked;

  /// How far the longer side column scrolls. Read live, because the side
  /// columns are laid out before the centre in the same frame.
  double get sideRange => math.max(left._maxExtent, right._maxExtent);

  @override
  void dispose() {
    _disposed = true;
    left.dispose();
    right.dispose();
    _sideRange.dispose();
    _showBackToTop.dispose();
    super.dispose();
  }

  void _register(_Page page) {
    _pages.add(page);
    page.controller.addListener(_onPageScrolled);
    // Runs while a page builds, so the rest waits for the frame's end.
    _refreshAfterFrame();
  }

  void _unregister(_Page page) {
    _pages.remove(page);
    page.controller.removeListener(_onPageScrolled);
    if (!_disposed) _refreshAfterFrame();
  }

  _Page? _resolve() {
    final current = section();
    final pages = _pages.where((p) => p.section == current);
    final route = topPageRoute(current);
    if (route != null) {
      for (final p in pages) {
        if (identical(p.route, route)) return p;
      }
      // Just pushed and not built yet: keep what is showing.
      if (pages.contains(_shown)) return _shown;
    }
    return pages.lastOrNull;
  }

  void _update() {
    final page = _resolve();
    final top = topRoute(section());
    final blocked = top != null && top is! PageRoute;
    final changed = !identical(page, _shown) || blocked != _blocked;
    _shown = page;
    _blocked = blocked;
    if (changed) notifyListeners();
    _sync();
  }

  /// Looks up the page that is showing and puts the side columns and the
  /// scrollbar right for it: now when possible, and again after the frame,
  /// when a new page has been built and laid out.
  void refresh() {
    // A nested Navigator can report a new route during a build.
    if (WidgetsBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      _update();
    }
    _refreshAfterFrame();
  }

  void _refreshAfterFrame() {
    if (_refreshScheduled) return;
    _refreshScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (_disposed) return;
      _update();
      _announce();
    });
    binding.ensureVisualUpdate();
  }

  /// The scrollbar only learns metrics from notifications, and a page that
  /// was already laid out sends none when it is shown again.
  void _announce() {
    final position = _position;
    final context = position?.context.notificationContext;
    if (position == null || context == null || !context.mounted) return;
    ScrollMetricsNotification(
      metrics: position.copyWith(),
      context: context,
    ).dispatch(context);
  }

  void _onPageScrolled() => _sync();

  void _sync() {
    final offset = _position?.pixels;
    _showBackToTop.value = !_blocked && (offset ?? 0) > kBackToTopOffset;
    if (offset == null) return;
    left._follow(offset);
    right._follow(offset);
  }

  /// A column or the page changed size.
  bool _onMetrics(ScrollMetricsNotification notification) {
    if (_disposed) return false;
    _sideRange.value = sideRange;
    _sync();
    return false;
  }

  /// Whether [context], from a scroll notification, is the page showing.
  bool _isShown(BuildContext? context) {
    if (context == null || !context.mounted) return false;
    final position = _position;
    return position != null &&
        identical(Scrollable.maybeOf(context)?.position, position);
  }

  /// The page showing goes to its top.
  void toTop() => _position?.jumpTo(0);

  /// The Back to top button: [toTop], scrolling there unless [animate] is
  /// false. The side columns follow as they follow every scroll.
  void backToTop({required bool animate}) {
    if (!animate) return toTop();
    _position?.animateTo(
      0,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
    );
  }

  /// [section]'s page goes to its top, showing or not. False when the
  /// section has none, which is always so on mobile.
  bool sectionToTop(DesktopSection section) {
    final page = _pages.where((p) => p.section == section).firstOrNull;
    if (page == null) return false;
    page.position?.jumpTo(0);
    return true;
  }

  /// [side] is asked to show its content at [target] (Tab moved the focus
  /// to an item out of view): scroll the page so that it does.
  void _reveal(DesktopSidePosition side, double target) {
    final page = _position;
    if (page == null || _blocked) return;
    final max = side.maxScrollExtent;
    // At its end a side column stays put for every larger page offset.
    final offset = target >= max ? math.max(page.pixels, max) : target;
    page.jumpTo(
      clampDouble(offset, page.minScrollExtent, page.maxScrollExtent),
    );
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollInertiaCancelEvent) {
      if (!_blocked) _position?.pointerScroll(0);
      return;
    }
    if (event is! PointerScrollEvent) return;
    final resolver = GestureBinding.instance.pointerSignalResolver;
    if (_blocked) {
      // Claimed and dropped, or the scrollbar would take it. A list inside
      // the sheet registered first and still wins.
      resolver.register(event, (_) {});
      return;
    }
    // Shift + wheel scrolls sideways; there is nothing to scroll sideways.
    if (event.kind == PointerDeviceKind.mouse &&
        HardwareKeyboard.instance.isShiftPressed) {
      return;
    }
    final delta = event.scrollDelta.dy;
    if (delta == 0 || _position == null) return;
    // Over the centre the page's own Scrollable registered first and wins.
    resolver.register(event, (_) => _position?.pointerScroll(delta));
  }

  void _onScrollIntent(ScrollIntent intent) {
    final page = _position;
    if (page == null || _blocked) return;
    // The steps of Flutter's own ScrollAction.
    final step = switch (intent.type) {
      ScrollIncrementType.line => 50.0,
      ScrollIncrementType.page => 0.8 * page.viewportDimension,
    };
    final delta = switch (intent.direction) {
      AxisDirection.down => step,
      AxisDirection.up => -step,
      AxisDirection.left || AxisDirection.right => 0.0,
    };
    if (delta == 0) return;
    page.moveTo(
      page.pixels + delta,
      duration: const Duration(milliseconds: 100),
      curve: Curves.easeInOut,
    );
  }
}

/// Drives one side column. Only [DesktopPageScroll] moves it.
class DesktopSideController extends ScrollController {
  final DesktopPageScroll _scroll;

  DesktopSideController._(this._scroll) : super(keepScrollOffset: false);

  DesktopSidePosition? get _single =>
      positions.length == 1 ? position as DesktopSidePosition : null;

  double get _maxExtent {
    final p = _single;
    return p != null && p.hasContentDimensions ? p.maxScrollExtent : 0;
  }

  void _follow(double offset) {
    final p = _single;
    if (p != null && p.hasContentDimensions) p._follow(offset);
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => DesktopSidePosition._(
    _scroll,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

/// A side column's position. It follows the page; anything else that wants
/// to move it (Tab to an item out of view, a screen reader) moves the page
/// instead, so the columns can't fall out of step.
class DesktopSidePosition extends ScrollPositionWithSingleContext {
  final DesktopPageScroll _scroll;

  DesktopSidePosition._(
    this._scroll, {
    required super.physics,
    required super.context,
    super.oldPosition,
  }) : super(keepScrollOffset: false);

  void _follow(double offset) {
    final target = clampDouble(offset, 0, maxScrollExtent);
    if (target != pixels) forcePixels(target);
  }

  /// The column's own size changed: right in the same layout.
  @override
  bool correctForNewDimensions(
    ScrollMetrics oldPosition,
    ScrollMetrics newPosition,
  ) {
    final offset = _scroll._position?.pixels ?? pixels;
    final target = clampDouble(offset, 0, newPosition.maxScrollExtent);
    if (target == pixels) return true;
    correctPixels(target);
    return false;
  }

  @override
  void jumpTo(double value) => _scroll._reveal(this, value);

  @override
  Future<void> animateTo(
    double to, {
    required Duration duration,
    required Curve curve,
  }) async => _scroll._reveal(this, to);
}

/// The frame around the desktop shell's Row: the page's one scrollbar, at
/// the window's right edge, and the wheel forwarding for whatever is under
/// the pointer.
class DesktopPageFrame extends StatelessWidget {
  final DesktopPageScroll scroll;
  final Widget child;

  const DesktopPageFrame({
    super.key,
    required this.scroll,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final content = NotificationListener<ScrollMetricsNotification>(
      onNotification: scroll._onMetrics,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerSignal: scroll._onPointerSignal,
        child: ScrollConfiguration(
          // The one scrollbar is the one below.
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: child,
        ),
      ),
    );
    return ListenableBuilder(
      listenable: scroll,
      // No key that changes per page: it would rebuild the Row and lose
      // every scroll position.
      builder: (context, child) => Scrollbar(
        controller: scroll.controller,
        // Always there while the page can scroll. Null until the first page
        // has registered.
        thumbVisibility: scroll.controller != null,
        interactive: scroll.controller != null && !scroll.isBlocked,
        notificationPredicate: (n) => scroll._isShown(n.context),
        child: child!,
      ),
      child: content,
    );
  }
}

/// A side column: [child] at its natural height, positioned by the page.
/// Drags and scroll keys inside it move the page.
class DesktopSideColumn extends StatefulWidget {
  final DesktopPageScroll scroll;
  final DesktopSideController controller;
  final EdgeInsetsGeometry? padding;
  final Widget child;

  const DesktopSideColumn({
    super.key,
    required this.scroll,
    required this.controller,
    this.padding,
    required this.child,
  });

  @override
  State<DesktopSideColumn> createState() => _DesktopSideColumnState();
}

class _DesktopSideColumnState extends State<DesktopSideColumn> {
  ScrollHoldController? _hold;
  Drag? _drag;

  ScrollPosition? get _page =>
      widget.scroll.isBlocked ? null : widget.scroll._position;

  void _cancel() {
    _hold?.cancel();
    _drag?.cancel();
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Actions(
      actions: widget.scroll.scrollActions,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        excludeFromSemantics: true,
        // Touch, stylus and trackpad, not the mouse: as every scroll view.
        supportedDevices: ScrollConfiguration.of(context).dragDevices,
        onVerticalDragDown: (_) => _hold = _page?.hold(() => _hold = null),
        onVerticalDragStart: (d) => _drag = _page?.drag(d, () => _drag = null),
        onVerticalDragUpdate: (d) => _drag?.update(d),
        onVerticalDragEnd: (d) => _drag?.end(d),
        onVerticalDragCancel: _cancel,
        child: SingleChildScrollView(
          controller: widget.controller,
          physics: const NeverScrollableScrollPhysics(),
          padding: widget.padding,
          child: widget.child,
        ),
      ),
    );
  }
}

/// The scroll view of a centre page. Every page in the desktop shell has
/// exactly one, in every state, so the shell can scroll the whole window
/// with it.
///
/// Inside [DesktopSectionScope]: one [CustomScrollView] that registers
/// with the shell and ends in a filler, so a page shorter than a side
/// column still scrolls until that column has reached its end.
///
/// Outside it (mobile, a screen pumped alone): [outside] if given, else
/// the plain [CustomScrollView].
class DesktopPageScrollView extends StatefulWidget {
  /// The view makes its own inside the shell when this is null.
  final ScrollController? controller;
  final ScrollPhysics? physics;
  final List<Widget> slivers;
  final Widget? outside;

  const DesktopPageScrollView({
    super.key,
    this.controller,
    this.physics,
    required this.slivers,
    this.outside,
  });

  /// A [ListView] of [children] outside the shell.
  DesktopPageScrollView.list({
    super.key,
    EdgeInsets? padding,
    required List<Widget> children,
  }) : controller = null,
       physics = null,
       slivers = [
         SliverPadding(
           padding: padding ?? EdgeInsets.zero,
           sliver: SliverList.list(children: children),
         ),
       ],
       outside = ListView(padding: padding, children: children);

  /// A [SingleChildScrollView] around [child] outside the shell.
  DesktopPageScrollView.box({
    super.key,
    required EdgeInsets padding,
    required Widget child,
  }) : controller = null,
       physics = null,
       slivers = [
         SliverPadding(
           padding: padding,
           sliver: SliverToBoxAdapter(child: child),
         ),
       ],
       outside = SingleChildScrollView(padding: padding, child: child);

  /// A loading, empty or error state filling the viewport. Outside the
  /// shell just [child].
  DesktopPageScrollView.message({super.key, required Widget child})
    : controller = null,
      physics = null,
      slivers = [SliverFillRemaining(hasScrollBody: false, child: child)],
      outside = child;

  @override
  State<DesktopPageScrollView> createState() => _DesktopPageScrollViewState();
}

class _DesktopPageScrollViewState extends State<DesktopPageScrollView> {
  ScrollController? _own;
  DesktopPageScroll? _scroll;
  _Page? _page;

  ScrollController get _controller =>
      widget.controller ?? (_own ??= ScrollController());

  void _attach(DesktopPageScroll? scroll, DesktopSectionScope? scope) {
    final old = _page;
    // No dependency on the route where nothing is registered (mobile).
    final route = scroll == null ? null : ModalRoute.of(context);
    if (old != null &&
        scroll == _scroll &&
        old.controller == _controller &&
        old.route == route) {
      return;
    }
    _detach();
    if (scroll == null) return;
    _scroll = scroll;
    scroll._register(_page = _Page(_controller, scope!.section, route));
  }

  void _detach() {
    final page = _page;
    if (page != null) _scroll?._unregister(page);
    _page = null;
    _scroll = null;
  }

  void _reattach() {
    final scope = DesktopSectionScope.maybeOf(context);
    _attach(scope?.scroll, scope);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reattach();
  }

  @override
  void didUpdateWidget(DesktopPageScrollView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) _reattach();
  }

  @override
  void dispose() {
    _detach();
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scroll = _scroll;
    if (scroll == null) {
      return widget.outside ??
          CustomScrollView(
            controller: widget.controller,
            physics: widget.physics,
            slivers: widget.slivers,
          );
    }
    return CustomScrollView(
      controller: _controller,
      physics: widget.physics,
      slivers: [
        ...widget.slivers,
        _SideFiller(
          key: const ValueKey('desktop-page-filler'),
          scroll: scroll,
          buttonRoom: BackToTopButton.roomOf(context),
        ),
      ],
    );
  }
}

/// The page's last sliver: empty room, only as much as the longer side
/// column needs to reach its end when the page itself is shorter. On a page
/// long enough for the Back to top button, at least [buttonRoom], so that
/// at the end of the page the button covers nothing.
class _SideFiller extends LeafRenderObjectWidget {
  final DesktopPageScroll scroll;

  final double buttonRoom;

  const _SideFiller({
    super.key,
    required this.scroll,
    required this.buttonRoom,
  });

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSideFiller(scroll, buttonRoom);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSideFiller renderObject,
  ) => renderObject
    ..scroll = scroll
    ..buttonRoom = buttonRoom;
}

class _RenderSideFiller extends RenderSliver {
  _RenderSideFiller(this._scroll, this._buttonRoom);

  double _buttonRoom;
  set buttonRoom(double value) {
    if (value == _buttonRoom) return;
    _buttonRoom = value;
    markNeedsLayout();
  }

  DesktopPageScroll _scroll;
  set scroll(DesktopPageScroll value) {
    if (value == _scroll) return;
    if (attached) {
      _scroll._sideRange.removeListener(markNeedsLayout);
      value._sideRange.addListener(markNeedsLayout);
    }
    _scroll = value;
    markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _scroll._sideRange.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    if (!_scroll._disposed) _scroll._sideRange.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void performLayout() {
    final viewport = constraints.viewportMainAxisExtent;
    final content = constraints.precedingScrollExtent;
    var extent = math.max(0.0, viewport + _scroll.sideRange - content);
    // Only where the button can show: a shorter page must end where the
    // longer side column does.
    if (content + extent - viewport > kBackToTopOffset) {
      extent = math.max(extent, _buttonRoom);
    }
    geometry = SliverGeometry(
      scrollExtent: extent,
      paintExtent: calculatePaintOffset(constraints, from: 0, to: extent),
      maxPaintExtent: extent,
    );
  }
}
