// Pins the article reader's "Release status" link: the release stream must
// come from the matched version's own major (5.0.1 -> 5-stable), never a
// hardcoded 4-stable, and only OCP Versions articles get a link at all.
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/screens/article_detail_screen.dart';

const _base =
    'https://openshift-release.apps.ci.l2s4.p1.openshiftapps.com/releasestream';

Article _article({
  required String title,
  String? summary,
  String source = 'OCP Versions',
}) {
  return Article(
    id: '1',
    title: title,
    url: 'https://example.com/a',
    source: source,
    tags: const [],
    summary: summary,
    createdAt: DateTime.utc(2026, 11, 30),
  );
}

void main() {
  test('4.x patch release links to 4-stable', () {
    expect(
      releaseStatusUrl(_article(title: 'OpenShift 4.20.5 is now stable')),
      '$_base/4-stable/release/4.20.5',
    );
  });

  test('5.x patch release links to 5-stable', () {
    expect(
      releaseStatusUrl(_article(title: 'OpenShift 5.0.1 is now stable')),
      '$_base/5-stable/release/5.0.1',
    );
  });

  test('new-channel title skips the bare minor and uses the patch version', () {
    expect(
      releaseStatusUrl(
        _article(
          title: 'OpenShift 5.0 stable channel now available — latest: 5.0.1',
        ),
      ),
      '$_base/5-stable/release/5.0.1',
    );
  });

  test('two-digit major', () {
    expect(
      releaseStatusUrl(_article(title: 'OpenShift 10.0.0 is now stable')),
      '$_base/10-stable/release/10.0.0',
    );
  });

  test('non-OCP-Versions source gets no link', () {
    expect(
      releaseStatusUrl(
        _article(title: 'OpenShift 4.20.5 is now stable', source: 'Red Hat'),
      ),
      isNull,
    );
  });

  test('no patch-level version gets no link', () {
    expect(
      releaseStatusUrl(_article(title: 'OpenShift 5.0 stable channel')),
      isNull,
    );
  });
}
