// Layout tests for CveRecordRow at the real phone width.
//
// What can go wrong is invisible to the analyzer: line 1 (id + severity +
// CVSS + RHCOS on the left, the date and fix dot on the right) overflowing
// or clipping the date at 384dp, which is a render error or a silent cut,
// not a compile one; or the title growing past two lines.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';

import 'cve_test_support.dart';

Future<double> _rowHeight(
  WidgetTester tester,
  CveRecord r, {
  double textScale = 1.0,
  CveSort sort = CveSort.published,
}) async {
  setSurface(tester, 384);
  await tester.pumpWidget(
    host(
      Scaffold(
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Align(
            alignment: Alignment.topCenter,
            child: CveRecordRow(record: r, sort: sort, onTap: () {}),
          ),
        ),
      ),
      textScale: textScale,
    ),
  );
  return tester.getSize(find.byType(CveRecordRow)).height;
}

const _long =
    'A flaw was found in the Kubernetes API server where a crafted request '
    'with chunked transfer encoding bypasses admission and allows an '
    'authenticated user to smuggle a second request past the proxy layer';

void main() {
  // Longest real line 1: a 6-digit sequence, CRITICAL, CVSS, RHCOS, and the
  // longest dates ("20 Nov 2026" vs "No fix yet"). The badges may wrap to a
  // second run; the date must never be clipped or ellipsised.
  for (final scale in [1.0, 1.3]) {
    for (final (sort, date) in [
      (CveSort.published, '20 Nov 2026'),
      (CveSort.fixDate, 'No fix yet'),
    ]) {
      testWidgets('the widest line 1 does not overflow at 384dp '
          '(${sort.name}, text scale $scale)', (tester) async {
        await loadAppFonts();
        await _rowHeight(
          tester,
          record(
            'CVE-2026-123456',
            severity: 'critical',
            cvss: 9.8,
            nodeOsOnly: true,
            fix: CveFixStatus.partial,
            published: DateTime.utc(2026, 11, 20),
          ),
          textScale: scale,
          sort: sort,
        );
        expect(tester.takeException(), isNull);
        final p = tester.renderObject<RenderParagraph>(find.text(date));
        expect(p.didExceedMaxLines, isFalse);
        expect(
          p.size.width,
          greaterThanOrEqualTo(p.getMaxIntrinsicWidth(double.infinity) - 0.01),
        );
      });
    }
  }

  testWidgets('an unrated, unscored record without fix status renders', (
    tester,
  ) async {
    await _rowHeight(
      tester,
      record(
        'CVE-2026-1',
        severity: null,
        cvss: null,
        fix: null,
        families: [],
        components: [],
      ),
    );
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets('a long title clamps at 2 lines at text scale $scale', (
      tester,
    ) async {
      final twoLine = await _rowHeight(
        tester,
        record(
          'CVE-2026-1',
          title:
              'kube-apiserver: request smuggling via chunked encoding '
              'in the aggregated API proxy',
        ),
        textScale: scale,
      );
      final long = await _rowHeight(
        tester,
        record('CVE-2026-1', title: '$_long $_long'),
        textScale: scale,
      );
      expect(tester.takeException(), isNull);
      final title = tester.widget<Text>(find.text('$_long $_long'));
      expect(title.maxLines, 2);
      expect(title.overflow, TextOverflow.ellipsis);
      // The long title must not make the card taller than a title that
      // already fills two lines.
      expect(long, twoLine);
    });
  }
}
