// Widget tests for the CVE row's severity badge.
//
// The gap these close: `article_card.dart` styles only critical/important/
// moderate, so an NVD-sourced `high` or `medium` renders as a plain
// SECURITY badge and the user can't see the severity at all. The CVE
// screen's row must style all four buckets, from every raw word of both
// vocabularies. Rewritten for CveRecordRow (was CveRow over articles): it
// now pumps the real row instead of a stand-in container.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';

import 'cve_test_support.dart';

void main() {
  group('every raw severity word renders its bucket badge on the row', () {
    for (final raw in [
      // Red Hat vocabulary
      'critical', 'important', 'moderate', 'low',
      // NVD vocabulary
      'high', 'medium',
    ]) {
      testWidgets('"$raw"', (tester) async {
        final r = record('CVE-2026-1', severity: raw);
        expect(
          r.severity,
          isNotNull,
          reason: '"$raw" fell through to no badge',
        );
        await tester.pumpWidget(
          host(
            Scaffold(
              body: CveRecordRow(record: r, onTap: () {}),
            ),
          ),
        );
        final badge = find.byType(CveSeverityBadge);
        expect(badge, findsOneWidget);
        expect(
          find.descendant(of: badge, matching: find.text(r.severity!.label)),
          findsOneWidget,
        );
      });
    }
  });

  testWidgets('an unrated record shows no severity badge', (tester) async {
    await tester.pumpWidget(
      host(
        Scaffold(
          body: CveRecordRow(
            record: record('CVE-2026-1', severity: null),
            onTap: () {},
          ),
        ),
      ),
    );
    expect(find.byType(CveSeverityBadge), findsNothing);
  });

  test('the two vocabularies collapse to one badge per bucket', () {
    // 'important' (Red Hat) and 'high' (NVD) must be indistinguishable
    // once displayed: that's the whole point of the normalization.
    expect(
      CveSeverity.fromWord('important')!.label,
      CveSeverity.fromWord('high')!.label,
    );
    expect(
      CveSeverity.fromWord('moderate')!.color,
      CveSeverity.fromWord('medium')!.color,
    );
  });
}
