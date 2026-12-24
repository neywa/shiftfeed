// Shared fakes and hosts for the CVE screen tests. Not a test file itself
// (no `_test.dart` suffix), so `flutter test` doesn't run it on its own.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:shiftfeed/services/connectivity_notifier.dart';
import 'package:shiftfeed/theme/app_theme.dart';

CveRecord record(
  String id, {
  String title = 'kube-apiserver: request smuggling via chunked encoding',
  String? severity = 'important',
  double? cvss = 7.5,
  CveFixStatus? fix = CveFixStatus.partial,
  List<String> families = const ['OpenShift Container Platform'],
  List<String> components = const ['openshift4/ose-kube-apiserver-rhel9'],
  bool nodeOsOnly = false,
  DateTime? published,
  DateTime? lastFix,
  // Opt-out for a record with no public_date; [published] is ignored.
  bool noPublicDate = false,
}) => CveRecord(
  cveId: id,
  cveYear: int.parse(id.split('-')[1]),
  title: title,
  vexModified: DateTime.utc(2026, 12, 1),
  severityWord: severity,
  severity: severity == null ? null : CveSeverity.fromWord(severity),
  cvssScore: cvss,
  fixStatus: fix,
  families: families,
  components: components,
  nodeOsOnly: nodeOsOnly,
  publicDate: noPublicDate ? null : (published ?? DateTime.utc(2026, 11, 20)),
  lastFixDate: lastFix,
);

/// One recorded `fetchCveRecords` call.
class RecordsCall {
  final CveFilters filters;
  final CveSort sort;
  final int offset;
  RecordsCall(this.filters, this.sort, this.offset);

  /// The CVE number search term sent, if any.
  String? get idTerm => filters.idTerm;
}

/// A [CveRepository] that never touches Supabase. Every call is recorded;
/// responses come from [pageFor] or, when [manual] is set, from completers
/// the test resolves itself.
class FakeCveRepository extends CveRepository {
  FakeCveRepository({
    this.pageFor,
    this.manual = false,
    this.detail,
    this.families = const [CveFacet('OpenShift Container Platform', 120)],
    this.familiesCompleter,
  });

  /// When set, fetchFamilyFacets waits on it (to test the loading state).
  final Completer<List<CveFacet>>? familiesCompleter;

  List<CveRecord> Function(RecordsCall call)? pageFor;
  final bool manual;
  CveDetail? detail;
  final List<CveFacet> families;
  bool failRecords = false;
  bool failDetail = false;

  final List<RecordsCall> calls = [];
  final List<Completer<List<CveRecord>>> pending = [];
  final List<String> componentQueries = [];
  final List<String> detailCalls = [];

  @override
  Future<List<CveRecord>> fetchCveRecords({
    CveFilters filters = const CveFilters(),
    CveSort sort = CveSort.published,
    int limit = 50,
    int offset = 0,
  }) async {
    final call = RecordsCall(filters, sort, offset);
    calls.add(call);
    if (manual) {
      final c = Completer<List<CveRecord>>();
      pending.add(c);
      return c.future;
    }
    if (failRecords) throw Exception('offline');
    return pageFor?.call(call) ?? [record('CVE-2026-1000')];
  }

  @override
  Future<CveDetail?> fetchCveDetail(String cveId) async {
    detailCalls.add(cveId);
    if (failDetail) throw Exception('offline');
    return detail;
  }

  @override
  Future<List<CveFacet>> fetchFamilyFacets() async =>
      familiesCompleter?.future ?? families;

  @override
  Future<List<CveFacet>> searchComponentFacets(
    String query, {
    int limit = 20,
  }) async {
    componentQueries.add(query);
    return [CveFacet('$query-operator', 3)];
  }
}

/// Sets the test surface to [widthDp] × [heightDp] at the S22 Ultra's
/// density.
void setSurface(
  WidgetTester tester,
  double widthDp, {
  double heightDp = 823.5,
}) {
  const dpr = 2.8125;
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = Size(widthDp * dpr, heightDp * dpr);
  addTearDown(tester.view.reset);
}

/// The one vertical scroll view inside [within], failing if there are more
/// or none. (A single-line TextField has a horizontal Scrollable.)
ScrollableState theVerticalScrollable(WidgetTester tester, Finder within) {
  final all = tester
      .stateList<ScrollableState>(
        find.descendant(of: within, matching: find.byType(Scrollable)),
      )
      .where((s) => axisDirectionToAxis(s.axisDirection) == Axis.vertical);
  expect(all, hasLength(1), reason: 'exactly one vertical scroll view');
  return all.single;
}

/// A MaterialApp with the app theme and the providers the CVE screen's
/// widgets read.
Widget host(
  Widget child, {
  ThemeData? theme,
  double textScale = 1.0,
  List<NavigatorObserver> observers = const [],
}) => ChangeNotifierProvider<ConnectivityNotifier>.value(
  value: ConnectivityNotifier.instance,
  child: MaterialApp(
    theme: theme ?? appTheme(),
    navigatorObservers: observers,
    builder: (context, w) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: w!,
    ),
    home: child,
  ),
);

/// Loads the app's bundled IBM Plex fonts, so widths measured in a test
/// match the device. Without this, flutter_test renders every glyph as a
/// full-em square, which is far wider than Plex.
///
/// Also loads Roboto from the Flutter SDK cache. Text with no fontFamily
/// renders in the platform default, which is Roboto on Android (button
/// labels whose ButtonStyle.textStyle replaces the theme's labelLarge are
/// such text, since they never pick up IBM Plex).
Future<void> loadAppFonts() async {
  Future<void> load(
    String family,
    List<String> files, {
    String dir = 'assets/fonts',
  }) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final bytes = File('$dir/$f').readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }

  await load('IBM Plex Sans', [
    'IBMPlexSans-Regular.ttf',
    'IBMPlexSans-Medium.ttf',
    'IBMPlexSans-Bold.ttf',
  ]);
  await load('IBM Plex Mono', [
    'IBMPlexMono-Regular.ttf',
    'IBMPlexMono-SemiBold.ttf',
  ]);
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null) {
    await load('Roboto', [
      'Roboto-Regular.ttf',
      'Roboto-Medium.ttf',
      'Roboto-Bold.ttf',
    ], dir: '$root/bin/cache/artifacts/material_fonts');
  }
}

/// WCAG 2.x contrast ratio, re-derived here rather than imported so a
/// broken app-side helper can't agree with itself.
double contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

/// The answer to a `digests` request: [count] daily briefings, the newest on
/// 2026-12-24, honouring the `before` and the order. A page of ten stays
/// under 10 kB.
List<Map<String, dynamic>> digestRows(Uri url, {int count = 25}) {
  final q = url.queryParameters;
  final before = q['digest_date']?.replaceFirst('lt.', '');
  final dates = [
    for (var i = 0; i < count; i++)
      DateTime.utc(2026, 12, 24 - i).toIso8601String().substring(0, 10),
  ].where((d) => before == null || d.compareTo(before) < 0);
  final ascending = (q['order'] ?? '').contains('.asc');
  final sorted = ascending ? dates.toList().reversed : dates;
  return [
    for (final d in sorted.take(int.parse(q['limit'] ?? '10')))
      {
        'id': d,
        'digest_date': d,
        'summary':
            '**Top Stories**\n- **OpenShift 4.21.47** is out\n'
            '- Istio 1.28 fixes two CVEs\n\n**Releases**\n🚀 Argo CD v3.2',
        'top_articles': [
          {'title': 'Story of $d', 'url': 'https://example.com/$d'},
        ],
        'generated_at': '${d}T00:10:00Z',
      },
  ];
}
