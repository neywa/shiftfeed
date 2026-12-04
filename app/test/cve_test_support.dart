// Shared fakes and hosts for the CVE screen tests. Not a test file itself
// (no `_test.dart` suffix), so `flutter test` doesn't run it on its own.
import 'dart:async';

import 'package:flutter/material.dart';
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
  publicDate: published ?? DateTime.utc(2026, 11, 20),
  lastFixDate: lastFix,
);

/// One recorded `fetchCveRecords` call.
class RecordsCall {
  final CveFilters filters;
  final CveSort sort;
  final int offset;
  RecordsCall(this.filters, this.sort, this.offset);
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
  });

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
  Future<List<CveFacet>> fetchFamilyFacets() async => families;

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
