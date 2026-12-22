// The desktop left panel's LINKS block on its own: labels, urls, semantics,
// and no overflow in the 240dp panel.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/utils/reading_links.dart';
import 'package:shiftfeed/widgets/left_panel_links.dart';

import 'cve_test_support.dart';

const _docsUrl =
    'https://docs.redhat.com/en/documentation/openshift_container_platform';
const _blogUrl = 'https://www.redhat.com/en/blog';

void main() {
  setUpAll(loadAppFonts);

  Future<List<String>> pump(
    WidgetTester tester, {
    double textScale = 1.0,
    ThemeData? theme,
  }) async {
    setSurface(tester, 1280, heightDp: 800);
    final opened = <String>[];
    await tester.pumpWidget(
      host(
        Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 240,
              child: LeftPanelLinks(onOpenUrl: opened.add),
            ),
          ),
        ),
        textScale: textScale,
        theme: theme,
      ),
    );
    await tester.pumpAndSettle();
    return opened;
  }

  test('the shared list holds the two links with the new docs url', () {
    expect(
      [for (final l in kReadingLinks) (l.label, l.url)],
      [('OpenShift Documentation', _docsUrl), ('Red Hat Blog', _blogUrl)],
    );
  });

  testWidgets('both labels, the heading and the arrows show', (tester) async {
    await pump(tester);
    expect(find.text('LINKS'), findsOneWidget);
    expect(find.text('OpenShift Documentation'), findsOneWidget);
    expect(find.text('Red Hat Blog'), findsOneWidget);
    expect(find.byIcon(Icons.menu_book_outlined), findsOneWidget);
    expect(find.byIcon(Icons.article_outlined), findsOneWidget);
    expect(find.byIcon(Icons.open_in_new), findsNWidgets(2));
    // No favicon: that is the source row's look.
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('a tap opens the exact url through the seam', (tester) async {
    final opened = await pump(tester);
    await tester.tap(find.text('OpenShift Documentation'));
    await tester.tap(find.text('Red Hat Blog'));
    await tester.pump();
    expect(opened, [_docsUrl, _blogUrl]);
  });

  testWidgets('one semantics node per row', (tester) async {
    final handle = tester.ensureSemantics();
    final opened = await pump(tester);
    for (final label in [
      'OpenShift Documentation, opens in a new tab',
      'Red Hat Blog, opens in a new tab',
    ]) {
      expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
      final node = tester.getSemantics(find.bySemanticsLabel(label));
      expect(node.flagsCollection.isLink, isTrue, reason: label);
    }
    // The visible label is excluded, not read a second time.
    expect(find.bySemanticsLabel('Red Hat Blog'), findsNothing);
    // A screen reader can activate a row.
    tester.semantics.tap(
      find.semantics.byLabel('Red Hat Blog, opens in a new tab'),
    );
    await tester.pump();
    expect(opened, [_blogUrl]);
    handle.dispose();
  });

  testWidgets('a row is reachable with Tab', (tester) async {
    await pump(tester);
    final focusable = find.descendant(
      of: find.byKey(const ValueKey('left-panel-link-0')),
      matching: find.byType(InkWell),
    );
    expect(tester.widget<InkWell>(focusable).canRequestFocus, isTrue);
  });

  for (final scale in [1.0, 1.3]) {
    for (final dark in [false, true]) {
      testWidgets('no overflow at 240dp, text scale $scale, '
          '${dark ? 'dark' : 'light'}', (tester) async {
        await pump(
          tester,
          textScale: scale,
          theme: dark ? appTheme() : lightTheme(),
        );
        expect(tester.takeException(), isNull);
        final block = tester.getRect(
          find.byKey(const ValueKey('left-panel-links')),
        );
        expect(block.width, 240);
        // ignore: avoid_print
        print('LINKS block at text scale $scale: ${block.height}dp tall');
        for (final label in ['OpenShift Documentation', 'Red Hat Blog']) {
          final text = tester.renderObject<RenderParagraph>(find.text(label));
          final need = text.getMaxIntrinsicWidth(double.infinity);
          // ignore: avoid_print
          print('  "$label": slot ${text.size.width}dp, needs ${need}dp');
          // One line always. At 1.0 both fit whole; at 1.3 the long label
          // ellipsises, as a long source name does.
          expect(text.size.height, lessThan(scale * 12 * 2), reason: label);
          if (scale == 1.0) {
            expect(text.didExceedMaxLines, isFalse, reason: label);
          }
        }
      });
    }
  }
}
