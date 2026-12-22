// ArticleCard: the one card layout of the feed and Saved. There used to be a
// second, taller "grid" card; the heights pinned here were measured on the
// list card *before* the grid card was removed, so they prove the list card
// didn't change when it became the only one.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/widgets/article_card.dart';

import 'cve_test_support.dart';

const _longTitle =
    'OpenShift Container Platform 4.20 brings a long list of changes to '
    'networking, storage, observability and the installer that wrap well '
    'past a single line on any phone';
const _summary =
    'A summary that the card never shows: the feed and Saved show the title, '
    'the source, the time and up to two tags, and nothing else.';

final _when = DateTime.utc(2026, 12, 1, 12);

final _cases = <String, Article>{
  'badge and tags': Article(
    id: 'a',
    title: 'Istio 1.28.1 released',
    url: 'https://example.com/a',
    source: 'GitHub Releases',
    tags: const ['release', 'istio', 'stable-channel'],
    createdAt: _when,
  ),
  'no tags': Article(
    id: 'b',
    title: 'A post with no tags',
    url: 'https://example.com/b',
    source: 'Kubernetes Blog',
    tags: const [],
    createdAt: _when,
  ),
  'long title and summary': Article(
    id: 'c',
    title: _longTitle,
    url: 'https://example.com/c',
    source: 'Red Hat Blog',
    tags: const ['openshift', 'networking', 'storage'],
    summary: _summary,
    createdAt: _when,
  ),
};

/// Rendered heights, measured on the list card before the grid card was
/// removed (IBM Plex, 384dp wide).
final _expected = <String, Map<double, double>>{
  'badge and tags': {1.0: 83.16, 1.3: 88.16},
  'no tags': {1.0: 54.32, 1.3: 59.32},
  'long title and summary': {1.0: 83.16, 1.3: 88.16},
};

/// The 'no tags' case also has no bookmark button, so it has no footer.
bool _bookmark(String name) => name != 'no tags';

void main() {
  setUpAll(loadAppFonts);

  for (final scale in [1.0, 1.3]) {
    for (final MapEntry(key: name, value: article) in _cases.entries) {
      testWidgets('$name at text scale $scale', (tester) async {
        setSurface(tester, 384);
        await tester.pumpWidget(
          host(
            Scaffold(
              body: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ArticleCard(
                    article: article,
                    onTap: () {},
                    showBookmarkButton: _bookmark(name),
                    onBookmarkToggle: () {},
                  ),
                ),
              ),
            ),
            textScale: scale,
          ),
        );
        await tester.pumpAndSettle();

        final height = tester.getSize(find.byType(ArticleCard)).height;
        // ignore: avoid_print
        print(
          'ArticleCard height [$name, scale $scale]: '
          '${height.toStringAsFixed(2)}',
        );
        expect(height, closeTo(_expected[name]![scale]!, 0.01));

        // One-line title.
        final title = find.text(article.title);
        expect(tester.widget<Text>(title).maxLines, 1);
        final paragraph = tester.renderObject<RenderParagraph>(title);
        expect(
          paragraph
              .getBoxesForSelection(
                TextSelection(
                  baseOffset: 0,
                  extentOffset: article.title.length,
                ),
              )
              .map((b) => b.top)
              .toSet(),
          hasLength(1),
          reason: 'the title wraps',
        );

        // No summary.
        if (article.summary != null) {
          expect(find.text(article.summary!), findsNothing);
        }

        // At most two tags.
        final tags = find.byWidgetPredicate(
          (w) => w is Text && (w.data?.startsWith('#') ?? false),
        );
        expect(tags.evaluate().length, lessThanOrEqualTo(2));
        expect(tags.evaluate().length, article.tags.length.clamp(0, 2));
        expect(tester.takeException(), isNull);
      });
    }
  }
}
