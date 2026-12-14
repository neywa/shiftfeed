// CveDetailView: stream grouping and labels, advisory text, the components
// collapse, the outbound URLs, and the load/error/retry states.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/widgets/cve_detail_view.dart';
import 'package:shiftfeed/widgets/cve_filter_panel.dart' show CveRowAnchor;
import 'package:shiftfeed/widgets/cve_record_row.dart' show CveDot;
import 'package:shiftfeed/widgets/error_state.dart';

import 'cve_test_support.dart';

const _ocp = 'OpenShift Container Platform';

CveStreamStatus _s(
  String stream, {
  bool majorOnly = false,
  CveStreamState status = CveStreamState.affected,
  String family = _ocp,
  String product = 'openshift',
  List<String> components = const ['etcd'],
  List<String> advisories = const [],
  List<String> fixedIn = const [],
}) => CveStreamStatus(
  cveId: 'CVE-2026-1',
  family: family,
  product: product,
  stream: stream,
  majorOnly: majorOnly,
  status: status,
  components: components,
  advisories: advisories,
  fixedIn: fixedIn,
);

/// OCP 4.22 fixed + the 4.x aggregate + 5.x, in the repository's text
/// order ("4" < "4.22" < "5"), which is not the display order.
final _ocpStreams = [
  _s('4', majorOnly: true),
  _s(
    '4.22',
    status: CveStreamState.fixed,
    fixedIn: ['4.22.3'],
    advisories: ['RHSA-2026:1001'],
  ),
  _s('5', majorOnly: true),
];

void main() {
  group('stream grouping and labels', () {
    test('OCP 4.22 fixed + 4 + 5 → 4.22, 4.x (other versions), 5.x', () {
      final groups = groupStreams(_ocpStreams);
      expect(groups, hasLength(1));
      expect(groups.single.family, _ocp);
      final streams = groups.single.products.single.streams;
      expect(
        [for (final s in streams) streamDisplayLabel(s, streams)],
        ['4.22', '4.x (other versions)', '5.x'],
      );
    });

    test('minors sort numerically, not as text', () {
      final streams = groupStreams([
        _s('4.9'),
        _s('4.16'),
        _s('4.14'),
      ]).single.products.single.streams;
      expect(streams.map((s) => s.stream), ['4.9', '4.14', '4.16']);
    });

    test('families and products keep their arrival order', () {
      final groups = groupStreams([
        _s('2.11', family: 'ACM', product: 'acm'),
        _s('2.6', family: 'ACM', product: 'multicluster_engine'),
        _s('4.16'),
      ]);
      expect(groups.map((g) => g.family), ['ACM', _ocp]);
      expect(groups.first.products.map((p) => p.product), [
        'acm',
        'multicluster_engine',
      ]);
    });

    test('an unversioned stream shows its product name', () {
      final s = _s('', product: 'quay', family: 'Other Red Hat operators');
      expect(streamDisplayLabel(s, [s]), 'Red Hat Quay');
    });

    testWidgets('renders the labels and status chips', (tester) async {
      await _pumpDetail(tester, streams: _ocpStreams);
      expect(find.text('4.22'), findsOneWidget);
      expect(find.text('4.x (other versions)'), findsOneWidget);
      expect(find.text('5.x'), findsOneWidget);
      expect(find.text('Fixed in 4.22.3'), findsOneWidget);
      expect(find.text('Affected'), findsNWidgets(2));
      expect(find.text('RHSA-2026:1001'), findsOneWidget);
    });
  });

  group('advisory text', () {
    final noVersions = RhAdvisory(
      advisoryId: 'RHSA-2026:73165',
      releaseDate: DateTime.utc(2026, 12, 3, 14),
    );

    test('an advisory without versions shows its release date', () {
      expect(
        advisoryText('RHSA-2026:73165', noVersions),
        'RHSA-2026:73165 · 3 Dec 2026',
      );
    });

    test('an advisory with versions shows just the id', () {
      final withVersions = RhAdvisory(
        advisoryId: 'RHSA-2026:1',
        releaseDate: DateTime.utc(2026, 12, 3),
        versions: const {'4.16': '4.16.30'},
      );
      expect(advisoryText('RHSA-2026:1', withVersions), 'RHSA-2026:1');
    });

    test('an unknown or failed advisory shows just the id', () {
      expect(advisoryText('RHSA-2026:2', null), 'RHSA-2026:2');
      expect(
        advisoryText(
          'RHSA-2026:3',
          RhAdvisory(
            advisoryId: 'RHSA-2026:3',
            releaseDate: DateTime.utc(2026, 12, 3),
            fetchError: '404',
          ),
        ),
        'RHSA-2026:3',
      );
    });

    testWidgets('rendered on the stream line', (tester) async {
      await _pumpDetail(
        tester,
        streams: [
          _s('4.16', advisories: ['RHSA-2026:73165']),
        ],
        advisories: {'RHSA-2026:73165': noVersions},
      );
      expect(find.text('RHSA-2026:73165 · 3 Dec 2026'), findsOneWidget);
    });
  });

  group('components collapse', () {
    final six = ['a1', 'a2', 'a3', 'a4', 'a5', 'a6'];

    testWidgets('more than 5 collapse behind "N components"', (tester) async {
      await _pumpDetail(tester, streams: [_s('4.16', components: six)]);
      expect(find.text('6 components'), findsOneWidget);
      expect(find.text(six.join(', ')), findsNothing);

      await tester.tap(find.text('6 components'));
      await tester.pump();
      expect(find.text(six.join(', ')), findsOneWidget);
    });

    testWidgets('5 or fewer are listed inline', (tester) async {
      final five = six.take(5).toList();
      await _pumpDetail(tester, streams: [_s('4.16', components: five)]);
      expect(find.text('5 components'), findsNothing);
      expect(find.text(five.join(', ')), findsOneWidget);
    });
  });

  group('the whole-product marker', () {
    testWidgets('renders as "Entire product", muted italic, last', (
      tester,
    ) async {
      await _pumpDetail(
        tester,
        streams: [
          _s('4.16', components: [kWholeProductComponent, 'runc', 'crun']),
        ],
      );
      expect(find.textContaining(kWholeProductComponent), findsNothing);
      final line = find.text('runc, crun, Entire product');
      expect(line, findsOneWidget);

      final rich = tester.widget<Text>(line).textSpan! as TextSpan;
      final entire = rich.children!.whereType<TextSpan>().last;
      expect(entire.text, 'Entire product');
      expect(entire.style!.fontStyle, FontStyle.italic);
      expect(rich.style!.color, textMutedOf(tester.element(line)));
    });

    testWidgets('alone, it is the whole list', (tester) async {
      await _pumpDetail(
        tester,
        streams: [
          _s('4.16', components: [kWholeProductComponent]),
        ],
      );
      expect(find.text('Entire product'), findsOneWidget);
      expect(find.textContaining(kWholeProductComponent), findsNothing);
    });

    testWidgets('collapsed, the toggle does not count it as a component', (
      tester,
    ) async {
      await _pumpDetail(
        tester,
        streams: [
          _s(
            '4.16',
            components: [kWholeProductComponent, 'a1', 'a2', 'a3', 'a4', 'a5'],
          ),
        ],
      );
      expect(find.text('5 components + entire product'), findsOneWidget);
      await tester.tap(find.text('5 components + entire product'));
      await tester.pump();
      expect(find.text('a1, a2, a3, a4, a5, Entire product'), findsOneWidget);
    });
  });

  group('links', () {
    test('Red Hat CVE page', () {
      expect(
        redHatCveUrl('CVE-2026-12143'),
        'https://access.redhat.com/security/cve/CVE-2026-12143',
      );
    });
    test('VEX data: year from the id, id lowercased', () {
      expect(
        vexDataUrl('CVE-2025-9999'),
        'https://security.access.redhat.com/data/csaf/v2/vex/2025/cve-2025-9999.json',
      );
      expect(
        vexDataUrl('CVE-2025-9999', year: 2025),
        'https://security.access.redhat.com/data/csaf/v2/vex/2025/cve-2025-9999.json',
      );
    });
    test('errata', () {
      expect(
        advisoryUrl('RHSA-2026:73165'),
        'https://access.redhat.com/errata/RHSA-2026:73165',
      );
    });
  });

  group('load states', () {
    testWidgets('error shows ErrorState, and Retry refetches', (tester) async {
      final repo = FakeCveRepository()..failDetail = true;
      setSurface(tester, 384);
      await tester.pumpWidget(
        host(
          Scaffold(
            body: CveDetailView(cveId: 'CVE-2026-1', repository: repo),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ErrorState), findsOneWidget);

      repo
        ..failDetail = false
        ..detail = _detail(streams: _ocpStreams);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(repo.detailCalls, ['CVE-2026-1', 'CVE-2026-1']);
      expect(find.byType(ErrorState), findsNothing);
      expect(find.text('4.22'), findsOneWidget);
    });

    testWidgets('the header carries id, CVSS, fix light and links', (
      tester,
    ) async {
      await _pumpDetail(tester, streams: _ocpStreams);
      expect(find.text('CVE-2026-1'), findsOneWidget);
      expect(find.byKey(const ValueKey('cve-fact-cvss-score')), findsOneWidget);
      expect(find.text('7.5'), findsOneWidget);
      expect(find.text('Partially fixed'), findsOneWidget);
      expect(find.text('Red Hat CVE page'), findsOneWidget);
      expect(find.text('VEX data'), findsOneWidget);
    });
  });

  group('type scale and facts', () {
    setUpAll(loadAppFonts);

    for (final width in [384.0, 1280.0]) {
      for (final scale in [1.0, 1.3]) {
        final tag = '${width.toInt()}dp @ $scale';

        testWidgets('type scale: $tag', (tester) async {
          await _pumpLoaded(tester, width: width, textScale: scale);
          final texts = _paintedTexts(tester);
          expect(texts, isNotEmpty);
          var sixteen = 0;
          for (final t in texts) {
            for (final st in t.styles) {
              expect(
                st.fontSize,
                anyOf(11.0, 13.0, 16.0),
                reason: '"${t.text}" is ${st.fontSize}',
              );
              expect(
                st.fontWeight ?? FontWeight.w400,
                anyOf(FontWeight.w400, FontWeight.w600),
                reason: '"${t.text}" is ${st.fontWeight}',
              );
              if (st.fontFamily == 'IBM Plex Mono') {
                expect(
                  t.text,
                  anyOf(_stress.cveId, _stress.cvssVector),
                  reason: 'mono is for identifiers only',
                );
              }
            }
            if (t.styles.any((st) => st.fontSize == 16)) {
              sixteen++;
              expect(t.text, _stress.title);
            }
          }
          expect(sixteen, 1);
          expect(tester.takeException(), isNull);
        });

        testWidgets('facts align: $tag', (tester) async {
          await _pumpLoaded(tester, width: width, textScale: scale);
          final present = [
            for (final l in kCveFactLabels)
              if (find
                  .byKey(ValueKey('cve-fact-label-$l'))
                  .evaluate()
                  .isNotEmpty)
                l,
          ];
          expect(present, kCveFactLabels);
          final valueLefts = <double>{};
          for (final l in present) {
            final value = find.byKey(ValueKey('cve-fact-value-$l'));
            valueLefts.add(tester.getTopLeft(value).dx);
            final label = tester.getCenter(
              find.byKey(ValueKey('cve-fact-label-$l')),
            );
            final anchor = find
                .descendant(of: value, matching: find.byType(CveRowAnchor))
                .first;
            expect(
              label.dy,
              closeTo(tester.getCenter(anchor).dy, 0.5),
              reason: '$l label vs its value\'s first line',
            );
          }
          final lefts = valueLefts.toList();
          for (final x in lefts) {
            expect(x, closeTo(lefts.first, 0.5));
          }
          final col = tester.getSize(
            find.byKey(const ValueKey('cve-fact-labelcol-SEVERITY')),
          );
          // ignore: avoid_print
          print(
            'facts label column at $tag: ${col.width.toStringAsFixed(1)}dp',
          );
        });

        testWidgets('links are at least 40dp: $tag', (tester) async {
          await _pumpLoaded(tester, width: width, textScale: scale);
          for (final l in ['Red Hat CVE page', 'VEX data']) {
            final h = tester
                .getSize(find.byKey(ValueKey('cve-detail-link-$l')))
                .height;
            expect(h, greaterThanOrEqualTo(40));
          }
        });

        testWidgets('Show more expands without overflow: $tag', (tester) async {
          await _pumpLoaded(tester, width: width, textScale: scale);
          expect(find.text('Show more'), findsOneWidget);
          await tester.tap(find.text('Show more'));
          await tester.pumpAndSettle();
          expect(find.text('Show less'), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('a record with no CWE has no CWE row', (tester) async {
      await _pumpLoaded(tester, record: _stressWith(cwe: null));
      expect(find.byKey(const ValueKey('cve-fact-label-CWE')), findsNothing);
      expect(
        find.byKey(const ValueKey('cve-fact-label-PUBLISHED')),
        findsOneWidget,
      );
    });

    testWidgets('null severity: "Not rated", no dot', (tester) async {
      await _pumpLoaded(tester, record: _stressWith(severity: null));
      final value = find.byKey(const ValueKey('cve-fact-value-SEVERITY'));
      expect(
        find.descendant(of: value, matching: find.text('Not rated')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: value, matching: find.byType(CveDot)),
        findsNothing,
      );
    });

    testWidgets('a null fix status omits the row', (tester) async {
      await _pumpLoaded(tester, record: _stressWith(fix: null));
      expect(
        find.byKey(const ValueKey('cve-fact-label-FIX STATUS')),
        findsNothing,
      );
    });

    for (final (word, expected) in [
      ('important', 'High · Important'),
      ('high', 'High'),
      ('moderate', 'Medium · Moderate'),
      ('critical', 'Critical'),
    ]) {
      testWidgets('severity "$word" reads "$expected"', (tester) async {
        await _pumpLoaded(tester, record: _stressWith(severity: word));
        final text = tester.widget<Text>(
          find.byKey(const ValueKey('cve-fact-severity-text')),
        );
        expect(text.textSpan!.toPlainText(), expected);
      });
    }

    for (final (name, theme) in [
      ('dark', appTheme()),
      ('light', lightTheme()),
    ]) {
      testWidgets('severity and fix words take text colours ($name)', (
        tester,
      ) async {
        await _pumpLoaded(tester, theme: theme);
        final ctx = tester.element(
          find.byKey(const ValueKey('cve-detail-facts')),
        );
        final allowed = [textPrimaryOf(ctx), textSecondaryOf(ctx)];

        final sevFinder = find.byKey(const ValueKey('cve-fact-severity-text'));
        final sev = tester.widget<Text>(sevFinder).textSpan! as TextSpan;
        final sevColors = [
          sev.style!.color,
          for (final c in sev.children!.cast<TextSpan>())
            if (c.style?.color != null) c.style!.color,
        ];
        for (final c in sevColors) {
          expect(allowed, contains(c));
          expect(c, isNot(CveSeverity.high.color));
        }

        final fix = tester.widget<Text>(
          find.byKey(const ValueKey('cve-fact-fix-text')),
        );
        expect(allowed, contains(fix.style!.color));
        expect(fix.style!.color, isNot(CveFixStatus.partial.colorOf(ctx)));
      });
    }
  });
}

CveDetail _detail({
  required List<CveStreamStatus> streams,
  Map<String, RhAdvisory> advisories = const {},
}) => CveDetail(
  record: record('CVE-2026-1'),
  streams: streams,
  advisories: advisories,
);

Future<void> _pumpDetail(
  WidgetTester tester, {
  required List<CveStreamStatus> streams,
  Map<String, RhAdvisory> advisories = const {},
}) async {
  setSurface(tester, 384, heightDp: 2000);
  final repo = FakeCveRepository(
    detail: _detail(streams: streams, advisories: advisories),
  );
  await tester.pumpWidget(
    host(
      Scaffold(
        body: CveDetailView(cveId: 'CVE-2026-1', repository: repo),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

final _longDescription = List.filled(
  14,
  'A flaw in the chunked transfer encoding parser lets a remote attacker '
  'smuggle a second request past the front proxy.',
).join(' ');

final _stress = _stressWith();

CveRecord _stressWith({
  String? severity = 'important',
  String? cwe = 'CWE-444',
  CveFixStatus? fix = CveFixStatus.partial,
}) => CveRecord(
  cveId: 'CVE-2017-1000117',
  cveYear: 2017,
  title: 'kube-apiserver: request smuggling via chunked encoding',
  description: _longDescription,
  vexModified: DateTime.utc(2026, 12, 1),
  severityWord: severity,
  severity: severity == null ? null : CveSeverity.fromWord(severity),
  cvssScore: 9.8,
  cvssVector: 'CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H',
  cwe: cwe,
  fixStatus: fix,
  publicDate: DateTime.utc(2026, 11, 20),
);

Future<void> _pumpLoaded(
  WidgetTester tester, {
  double width = 384,
  double textScale = 1.0,
  ThemeData? theme,
  CveRecord? record,
}) async {
  setSurface(tester, width, heightDp: 3000);
  final repo = FakeCveRepository(
    detail: CveDetail(
      record: record ?? _stress,
      streams: _ocpStreams,
      advisories: const {},
    ),
  );
  await tester.pumpWidget(
    host(
      Scaffold(
        body: CveDetailView(
          cveId: (record ?? _stress).cveId,
          repository: repo,
          maxContentWidth: width > 900 ? 860 : null,
        ),
      ),
      theme: theme,
      textScale: textScale,
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

/// One painted text: its plain text and the resolved style of every span.
class _PaintedText {
  final String text;
  final List<TextStyle> styles;
  _PaintedText(this.text, this.styles);
}

/// Every visible paragraph (RenderParagraph, and RenderEditable for
/// SelectableText) under the header, facts, description and links.
/// Invisible reserve copies (Visibility(visible: false)) are skipped, and
/// so are icon glyphs, which are not text.
List<_PaintedText> _paintedTexts(WidgetTester tester) {
  final seen = <RenderObject>{};
  final out = <_PaintedText>[];
  void visit(Element e) {
    final w = e.widget;
    if (w is Visibility && !w.visible) return;
    final ro = e.renderObject;
    if (ro != null && seen.add(ro)) {
      InlineSpan? span;
      if (ro is RenderParagraph) span = ro.text;
      if (ro is RenderEditable) span = ro.text;
      if (span != null) {
        final styles = <TextStyle>[];
        void walk(InlineSpan s, TextStyle inherited) {
          final st = s.style == null ? inherited : inherited.merge(s.style);
          if (s is TextSpan) {
            if (s.text != null && s.text!.isNotEmpty) styles.add(st);
            for (final c in s.children ?? const <InlineSpan>[]) {
              walk(c, st);
            }
          }
        }

        walk(span, const TextStyle());
        final isIcon = styles.every((st) => st.fontFamily == 'MaterialIcons');
        if (!isIcon) out.add(_PaintedText(span.toPlainText(), styles));
      }
    }
    e.visitChildren(visit);
  }

  for (final k in [
    'cve-detail-header',
    'cve-detail-facts',
    'cve-detail-description',
    'cve-detail-links',
  ]) {
    visit(tester.element(find.byKey(ValueKey(k))));
  }
  return out;
}
