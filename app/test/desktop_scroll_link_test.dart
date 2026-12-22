// DesktopScrollLink on its own, in a DesktopSectionStack with no Supabase:
// how it finds the centre, the follower, and the program-scroll helper.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/screens/desktop_scroll_link.dart';
import 'package:shiftfeed/screens/desktop_sections.dart';

void main() {
  late DesktopScrollLink link;
  late DesktopSection current;
  final big = ScrollController();
  final small = ScrollController();
  final chips = ScrollController();
  final saved = ScrollController();

  setUp(() {
    current = DesktopSection.feed;
    link = DesktopScrollLink(current: () => current, blocked: () => false);
  });

  /// The feed holds a big list, a short vertical list (like the CVE
  /// controls) and a horizontal chip row; Saved a list of its own. The
  /// right panel is a 2000dp column beside the stack.
  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget list(ScrollController c, {Axis axis = Axis.vertical}) =>
        ListView(
          controller: c,
          scrollDirection: axis,
          children: [
            for (var i = 0; i < 80; i++)
              SizedBox(width: 60, height: 40, child: Text('$i')),
          ],
        );
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => Row(
            children: [
              SizedBox(
                width: 700,
                child: DesktopSectionStack(
                  current: current,
                  onBack: () {},
                  scrollLink: link,
                  builder: (section) => switch (section) {
                    DesktopSection.feed => Column(
                      children: [
                        SizedBox(height: 100, child: list(small)),
                        SizedBox(
                          height: 40,
                          child: list(chips, axis: Axis.horizontal),
                        ),
                        Expanded(child: list(big)),
                      ],
                    ),
                    DesktopSection.saved => list(saved),
                    _ => const SizedBox.shrink(),
                  },
                ),
              ),
              Expanded(
                key: const ValueKey('panel'),
                child: SingleChildScrollView(
                  controller: link.panelController,
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerSignal: link.onWheel,
                    child: const SizedBox(height: 2000, width: 300),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> wheel(WidgetTester tester, Offset at, double dy) async {
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(at));
    await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
    await tester.pumpAndSettle();
  }

  Offset overPanel(WidgetTester tester) =>
      tester.getCenter(find.byKey(const ValueKey('panel')));

  testWidgets('the centre is the largest vertical viewport', (tester) async {
    await pump(tester);
    expect(link.center(), same(big.position));
  });

  testWidgets('the wheel over the panel moves the centre and the panel', (
    tester,
  ) async {
    await pump(tester);
    await wheel(tester, overPanel(tester), 120);
    expect(big.offset, 120);
    expect(small.offset, 0);
    expect(link.panelController.offset, 120);
  });

  testWidgets('shift + wheel is not forwarded', (tester) async {
    await pump(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await wheel(tester, overPanel(tester), 120);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(big.offset, 0);
    expect(link.panelController.offset, 0);
  });

  testWidgets('blocked: the wheel moves nothing', (tester) async {
    link = DesktopScrollLink(current: () => current, blocked: () => true);
    await pump(tester);
    await wheel(tester, overPanel(tester), 120);
    expect(big.offset, 0);
    expect(link.panelController.offset, 0);
  });

  testWidgets('a drag on the centre is followed; one on the small list not', (
    tester,
  ) async {
    await pump(tester);
    await tester.drag(find.byType(ListView).at(2), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(big.offset, greaterThan(0));
    expect(link.panelController.offset, moreOrLessEquals(big.offset));
    final p = link.panelController.offset;
    await tester.drag(find.byType(ListView).first, const Offset(0, -60));
    await tester.pumpAndSettle();
    expect(small.offset, greaterThan(0));
    expect(link.panelController.offset, p);
  });

  testWidgets('a hidden section never moves the panel', (tester) async {
    current = DesktopSection.saved;
    await pump(tester);
    current = DesktopSection.feed;
    await pump(tester);
    expect(saved.hasClients, isTrue);
    saved.jumpTo(300);
    await tester.pump();
    expect(link.panelController.offset, 0);
    big.jumpTo(50);
    await tester.pump();
    expect(link.panelController.offset, 50);
  });

  testWidgets('withoutFollowing: a jump and an animation are not followed', (
    tester,
  ) async {
    await pump(tester);
    big.jumpTo(400);
    await tester.pump();
    expect(link.panelController.offset, 400);

    link.withoutFollowing(() => big.jumpTo(100));
    await tester.pump();
    expect(link.panelController.offset, 400);
    expect(link.following, isTrue);

    final done = link.withoutFollowing(
      () => big.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      ),
    );
    expect(done, isA<Future<void>>());
    await tester.pump(const Duration(milliseconds: 150));
    expect(link.following, isFalse);
    await tester.pumpAndSettle();
    expect(big.offset, 0);
    expect(link.panelController.offset, 400);
    expect(link.following, isTrue);

    // runWithoutFollowing finds the link from inside a section.
    final ctx = tester.element(find.text('3').last);
    DesktopScrollLink.runWithoutFollowing(ctx, () => big.jumpTo(200));
    await tester.pump();
    expect(link.panelController.offset, 400);
  });

  testWidgets('runWithoutFollowing without a link just runs', (tester) async {
    await tester.pumpWidget(const SizedBox());
    var ran = false;
    DesktopScrollLink.runWithoutFollowing(
      tester.element(find.byType(SizedBox)),
      () => ran = true,
    );
    expect(ran, isTrue);
  });
}
