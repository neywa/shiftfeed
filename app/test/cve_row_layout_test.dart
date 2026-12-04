// Layout tests for CveRecordRow at the real phone width.
//
// What can go wrong is invisible to the analyzer: line 1 (id + severity +
// CVSS + the right-aligned fix light) overflowing at 384dp, which is a
// render error, not a compile one; or the title growing past two lines.
// Rewritten from the CveRow (article) version: same device size, same
// "doesn't overflow" and "unscored still renders" guarantees.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/widgets/cve_record_row.dart';

import 'cve_test_support.dart';

Future<double> _rowHeight(
  WidgetTester tester,
  CveRecord r, {
  double textScale = 1.0,
}) async {
  setSurface(tester, 384);
  await tester.pumpWidget(
    host(
      Scaffold(
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Align(
            alignment: Alignment.topCenter,
            child: CveRecordRow(record: r, onTap: () {}),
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
  testWidgets('the widest line 1 does not overflow at 384dp', (tester) async {
    // Longest real combination: a 6-digit sequence, CRITICAL, CVSS and
    // "Partially fixed", the longest fix label.
    await _rowHeight(
      tester,
      record(
        'CVE-2026-123456',
        severity: 'critical',
        cvss: 9.8,
        fix: CveFixStatus.partial,
      ),
    );
    expect(tester.takeException(), isNull);
  });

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

  // CVE-2016-2183 (SWEET32): 2 families and 79 components at 384dp. The
  // family names already fill most of line 3, so the first component's name
  // can't get a usable width. The row must still say there ARE components:
  // either the name (with "+78 more") or the short "79 components".
  group('a narrow row keeps the component signal', () {
    final sweet32 = record(
      'CVE-2016-2183',
      title: 'SSL/TLS: Birthday attack against 64-bit block ciphers (SWEET32)',
      severity: 'moderate',
      fix: CveFixStatus.partial,
      families: const [
        'OpenShift Container Platform',
        'Other Red Hat operators',
      ],
      components: [
        'openshift3/ose-cluster-monitoring-operator',
        for (var i = 1; i < 79; i++) 'openshift3/ose-component-$i',
      ],
    );

    for (final scale in [1.0, 1.3]) {
      testWidgets('at text scale $scale', (tester) async {
        await loadAppFonts();
        await _rowHeight(tester, sweet32, textScale: scale);
        expect(tester.takeException(), isNull);

        final short = find.text(' · 79 components');
        final name = find.text('openshift3/ose-cluster-monitoring-operator');
        // Measured with IBM Plex loaded: at 1.0 the name gets a usable
        // width; at 1.3 it drops to the short form. Before the fallback,
        // 1.3 showed the families and nothing about components.
        if (scale > 1.0) {
          expect(short, findsOneWidget);
          final card = tester.getRect(find.byType(CveRecordRow));
          final r = tester.getRect(short);
          expect(r.width, greaterThan(0));
          expect(r.right, lessThanOrEqualTo(card.right));
          expect(name, findsNothing);
        } else {
          // The name is shown at a usable width, with its count.
          expect(name, findsOneWidget);
          expect(find.text(' +78 more'), findsOneWidget);
          final box = find.ancestor(of: name, matching: find.byType(SizedBox));
          expect(tester.getSize(box.first).width,
              greaterThanOrEqualTo(CveRowSummary.minComponentWidth));
        }
      });
    }
  });

  test('componentCountLabel singular and plural', () {
    expect(componentCountLabel(1), '1 component');
    expect(componentCountLabel(79), '79 components');
  });

  // Found on the S22: the first cut of the fallback replaced a short single
  // component with "· 1 component". "runc" is ~40dp, so its proportional
  // share is always under 48dp, and the count is longer than the name.
  for (final scale in [1.0, 1.3]) {
    testWidgets('a short component name is shown whole, not counted '
        '(scale $scale)', (tester) async {
      await loadAppFonts();
      await _rowHeight(
        tester,
        record(
          'CVE-2026-119101',
          title: 'runc: github.com/opencontainers/runc: runc: CRIU external '
              'mount key delimiter injection',
          severity: 'important',
          cvss: 7.9,
          fix: CveFixStatus.none,
          families: const ['OpenShift Container Platform'],
          components: const ['runc'],
        ),
        textScale: scale,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('runc'), findsOneWidget);
      expect(find.textContaining('component'), findsNothing);
      final box = find.ancestor(
        of: find.text('runc'),
        matching: find.byType(SizedBox),
      );
      final natural = (TextPainter(
        text: TextSpan(
          text: 'runc',
          style: tester.widget<Text>(find.text('runc')).style,
        ),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.linear(scale),
      )..layout()).width;
      // Not ellipsised: the slot is at least the measured width.
      expect(tester.getSize(box.first).width, greaterThanOrEqualTo(natural - 1));
    });
  }
}
