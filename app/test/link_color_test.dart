// Link colour contrast. The CVE detail's advisory links and "Show more"
// were kRed, 3.84:1 on the dark surface and 4.16:1 on the light one, under
// WCAG's 4.5:1 for text. linkOf gives each theme a red that passes.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';

import 'cve_test_support.dart';

void main() {
  test('kRed fails as link text (why linkOf exists)', () {
    expect(contrast(kRed, kSurface), lessThan(4.5));
    expect(contrast(kRed, kLightSurface), lessThan(4.5));
  });

  for (final theme in [appTheme(), lightTheme()]) {
    testWidgets('linkOf clears 4.5:1 on surfaceOf (${theme.brightness.name})', (
      tester,
    ) async {
      setSurface(tester, 384);
      final repo = FakeCveRepository(
        detail: CveDetail(
          record: record('CVE-2026-1'),
          streams: const [
            CveStreamStatus(
              cveId: 'CVE-2026-1',
              family: 'OpenShift Container Platform',
              product: 'openshift',
              stream: '4.16',
              status: CveStreamState.fixed,
              advisories: ['RHSA-2026:1'],
            ),
          ],
          advisories: const {},
        ),
      );
      await tester.pumpWidget(
        host(
          Scaffold(
            body: CveDetailView(cveId: 'CVE-2026-1', repository: repo),
          ),
          theme: theme,
        ),
      );
      await tester.pumpAndSettle();

      final ctx = tester.element(find.byType(CveDetailView));
      final link = linkOf(ctx);
      final ratio = contrast(link, surfaceOf(ctx));
      // ignore: avoid_print
      print('${theme.brightness.name} link: ${ratio.toStringAsFixed(2)}:1');
      expect(ratio, greaterThanOrEqualTo(4.5));

      final advisory = tester.widget<Text>(find.text('RHSA-2026:1'));
      expect(advisory.style!.color, link);
    });
  }
}
