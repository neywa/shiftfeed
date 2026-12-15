// useWideTable: the one rule for when the CVE list, the CVE detail and the
// releases list use their tables. Window >= 900 AND own width >= 720 AND
// text scale <= 1.3.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/repositories/article_repository.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/screens/cve_screen.dart';
import 'package:shiftfeed/screens/releases_screen.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';

import 'cve_test_support.dart';

/// Non-linear: 1.2 up to 12px, 1.5 above. Read anywhere but at the row
/// title's 14 it could look small enough for the table.
class _NonLinearScaler extends TextScaler {
  const _NonLinearScaler();

  @override
  double scale(double fontSize) => fontSize * (fontSize > 12 ? 1.5 : 1.2);

  @override
  double get textScaleFactor => 1.2;
}

class _FakeReleases extends ArticleRepository {
  @override
  Future<List<Article>> fetchReleases({
    int limit = 30,
    int offset = 0,
    String? projectTag,
    bool excludeOcp = false,
  }) async => [
    Article(
      id: '1',
      title: 'Istio 1.30.0 released',
      url: 'https://example.com/1',
      source: 'GitHub Releases',
      tags: const ['release', 'istio'],
      publishedAt: DateTime.utc(2026, 5, 30),
      createdAt: DateTime.utc(2026, 5, 30),
    ),
  ];
}

FakeCveRepository _repo() => FakeCveRepository(
  detail: CveDetail(
    record: record('CVE-2026-1'),
    streams: const [
      CveStreamStatus(
        cveId: 'CVE-2026-1',
        family: 'OpenShift Container Platform',
        product: 'openshift',
        stream: '4.20',
        majorOnly: false,
        status: CveStreamState.affected,
        components: ['etcd'],
        fixedComponents: [],
        advisories: [],
        fixedIn: [],
      ),
    ],
    advisories: const {},
  ),
);

void main() {
  setUpAll(loadAppFonts);

  for (final (window, own, scale, wide) in [
    (1280.0, 760.0, 1.0, true),
    (1280.0, 760.0, 1.3, true),
    (1280.0, 760.0, 1.31, false),
    (1280.0, 760.0, 2.0, false),
    (1280.0, 720.0, 1.0, true),
    (1280.0, 719.0, 1.0, false),
    (900.0, 900.0, 1.0, true),
    (899.0, 899.0, 1.0, false),
    // The S22 Ultra in landscape: the mobile shell.
    (823.0, 823.0, 1.0, false),
  ]) {
    final where =
        '${own.toInt()}dp in a ${window.toInt()}dp window, text scale $scale';

    testWidgets('$where: ${wide ? 'table' : 'two lines'}', (tester) async {
      setSurface(tester, window, heightDp: 800);
      Future<void> pump(Widget child) async {
        await tester.pumpWidget(
          host(
            Center(
              child: SizedBox(width: own, child: child),
            ),
            textScale: scale,
          ),
        );
        await tester.pumpAndSettle();
      }

      await pump(CveScreen(repository: _repo()));
      expect(
        useWideTable(tester.element(find.byType(CveScreen)), own),
        wide,
      );
      expect(
        tester.widget<CveRecordRow>(find.byType(CveRecordRow)).wide,
        wide,
      );
      expect(
        find.byType(CveTableHeader),
        wide ? findsOneWidget : findsNothing,
      );
      // The list's side padding follows the same rule.
      expect(
        tester.getRect(find.byType(CveRecordRow)).left -
            tester.getRect(find.byType(CveScreen)).left,
        closeTo(wide ? 12 : 16, 0.01),
      );

      await pump(
        Scaffold(
          body: CveDetailView(cveId: 'CVE-2026-1', repository: _repo()),
        ),
      );
      expect(
        find.byKey(const ValueKey('cve-detail-header-version')),
        wide ? findsOneWidget : findsNothing,
      );
      expect(
        find.byKey(const ValueKey('cve-detail-line1')),
        wide ? findsNothing : findsOneWidget,
      );

      await pump(ReleasesScreen(repository: _FakeReleases()));
      expect(tester.widget<ReleaseRow>(find.byType(ReleaseRow)).wide, wide);
      expect(
        find.byType(ReleasesTableHeader),
        wide ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a non-linear scaler is read at the title size', (tester) async {
    setSurface(tester, 1280);
    late BuildContext inner;
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const _NonLinearScaler()),
            child: Builder(
              builder: (context) {
                inner = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      ),
    );
    expect(useWideTable(inner, 760), isFalse);
  });
}
