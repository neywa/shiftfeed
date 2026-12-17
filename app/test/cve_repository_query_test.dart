// Pins CveRepository's filter/sort -> PostgREST query params.
//
// Unlike cve_screen_query_test.dart (which can only mirror the ORDER BY
// client-side), this runs the REAL query builders: the repository gets a
// SupabaseClient whose HTTP client is a fake that records each request URL
// and answers with canned JSON. So what's asserted is exactly what would go
// over the wire to PostgREST.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shiftfeed/models/cve_fix_status.dart';
import 'package:shiftfeed/models/cve_record.dart';
import 'package:shiftfeed/models/cve_severity.dart';
import 'package:shiftfeed/repositories/article_repository.dart';
import 'package:shiftfeed/repositories/cve_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Records every request and answers by table name (the last path
/// segment). Tables with no canned response get `[]`.
class _FakeHttp extends http.BaseClient {
  final List<Uri> requests = [];
  final Map<String, Object> responses = {};
  int status = 200;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request.url);
    final table = request.url.pathSegments.last;
    final body = status == 200
        ? jsonEncode(responses[table] ?? const [])
        : jsonEncode({'message': 'boom', 'code': 'XX000'});
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
  }

  /// Query params of the only request made to [table].
  Map<String, String> paramsFor(String table) {
    final hits = requests.where((u) => u.pathSegments.last == table).toList();
    expect(hits, hasLength(1), reason: 'requests to $table: $hits');
    return hits.single.queryParameters;
  }
}

Map<String, dynamic> _record(String id) => {
      'cve_id': id,
      'cve_year': 2026,
      'cve_seq': int.parse(id.split('-').last),
      'title': 't',
      'vex_modified': '2026-03-05T00:00:00+00:00',
      'fix_status': 'none',
      'families': <String>[],
      'products': <String>[],
      'components': <String>[],
      'node_os_only': false,
    };

Map<String, dynamic> _streamRow(String stream, List<String> advisories) => {
      'cve_id': 'CVE-2026-1',
      'family': 'OpenShift Container Platform',
      'product': 'openshift',
      'stream': stream,
      'major_only': false,
      'status': 'fixed',
      'advisories': advisories,
    };

/// The filter columns fetchCveRecords may send; none should appear unless
/// that filter is set.
const _filterColumns = [
  'severity',
  'families',
  'components',
  'fix_status',
  'node_os_only',
  'cve_id',
];

void main() {
  late _FakeHttp fake;
  late SupabaseClient client;
  late CveRepository repo;

  setUp(() {
    fake = _FakeHttp();
    client = SupabaseClient(
      'http://localhost',
      'anon-key',
      httpClient: fake,
      authOptions: const AuthClientOptions(
        autoRefreshToken: false,
        authFlowType: AuthFlowType.implicit,
      ),
    );
    repo = CveRepository(client: client);
  });

  tearDown(() => client.dispose());

  Future<Map<String, String>> recordsParams({
    CveFilters filters = const CveFilters(),
    CveSort sort = CveSort.published,
    int limit = 50,
    int offset = 0,
  }) async {
    await repo.fetchCveRecords(
        filters: filters, sort: sort, limit: limit, offset: offset);
    return fake.paramsFor('cve_records');
  }

  group('fetchCveRecords defaults', () {
    test('published sort, cve_id tiebreak, first page of 50, no filters',
        () async {
      final p = await recordsParams();
      expect(p['order'], 'public_date.desc.nullslast,cve_id.asc.nullslast');
      expect(p['offset'], '0');
      expect(p['limit'], '50');
      for (final col in _filterColumns) {
        expect(p.containsKey(col), isFalse, reason: col);
      }
    });

    test('rows are parsed into CveRecords', () async {
      fake.responses['cve_records'] = [
        _record('CVE-2026-2'),
        _record('CVE-2026-1')
      ];
      final rows = await repo.fetchCveRecords();
      expect(rows.map((r) => r.cveId), ['CVE-2026-2', 'CVE-2026-1']);
    });

    test('offset pages by range', () async {
      final p = await recordsParams(offset: 50);
      expect(p['offset'], '50');
      expect(p['limit'], '50');
    });
  });

  group('sorts: every one ends with cve_id (pagination tiebreak)', () {
    test('published', () async {
      final p = await recordsParams(sort: CveSort.published);
      expect(p['order'], 'public_date.desc.nullslast,cve_id.asc.nullslast');
    });

    test('fixDate', () async {
      final p = await recordsParams(sort: CveSort.fixDate);
      expect(p['order'], 'last_fix_date.desc.nullslast,cve_id.asc.nullslast');
    });

    test('number', () async {
      final p = await recordsParams(sort: CveSort.number);
      expect(p['order'],
          'cve_year.desc.nullslast,cve_seq.desc.nullslast,cve_id.asc.nullslast');
    });

    test('every CveSort is covered and ends in cve_id.asc.nullslast', () async {
      for (final sort in CveSort.values) {
        fake.requests.clear();
        final p = await recordsParams(sort: sort);
        expect(p['order'], endsWith(',cve_id.asc.nullslast'), reason: sort.name);
      }
    });
  });

  group('severity filter', () {
    test("HIGH sends Red Hat 'important' as well as NVD 'high'", () async {
      // The stored words are Red Hat's: a HIGH filter sending only 'high'
      // would match almost nothing in cve_records.
      final p = await recordsParams(
          filters: const CveFilters(severities: {CveSeverity.high}));
      expect(p['severity'], 'in.("high","important")');
    });

    test("MEDIUM sends Red Hat 'moderate' as well as NVD 'medium'", () async {
      final p = await recordsParams(
          filters: const CveFilters(severities: {CveSeverity.medium}));
      expect(p['severity'], 'in.("medium","moderate")');
    });

    test('several buckets send the union of their words', () async {
      final p = await recordsParams(
          filters: const CveFilters(
              severities: {CveSeverity.high, CveSeverity.critical}));
      expect(p['severity'], 'in.("critical","high","important")');
    });
  });

  group('other filters', () {
    test('families overlap (any of), labels with spaces are quoted',
        () async {
      final p = await recordsParams(
          filters: const CveFilters(families: {
        'Other Red Hat operators',
        'Advanced Cluster Management',
      }));
      expect(p['families'],
          'ov.{"Advanced Cluster Management","Other Red Hat operators"}');
    });

    test('components contain (all of)', () async {
      final p = await recordsParams(
          filters: const CveFilters(components: {'runc', 'golang'}));
      expect(p['components'], 'cs.{"golang","runc"}');
    });

    test('fix statuses go as wire strings', () async {
      final p = await recordsParams(
          filters: const CveFilters(
              fixStatuses: {CveFixStatus.none, CveFixStatus.partial}));
      expect(p['fix_status'], 'in.("none","partial")');
    });

    test('hideNodeOsOnly filters node_os_only = false', () async {
      final p =
          await recordsParams(filters: const CveFilters(hideNodeOsOnly: true));
      expect(p['node_os_only'], 'eq.false');
    });

    test('hideNodeOsOnly defaults to no filter (RHCOS CVEs shown)', () async {
      final p = await recordsParams();
      expect(p.containsKey('node_os_only'), isFalse);
    });

    test('filters combine with the sort', () async {
      final p = await recordsParams(
        sort: CveSort.fixDate,
        filters: const CveFilters(
          severities: {CveSeverity.low},
          families: {'OpenShift GitOps'},
          hideNodeOsOnly: true,
        ),
      );
      expect(p['severity'], 'in.("low")');
      expect(p['families'], 'ov.{"OpenShift GitOps"}');
      expect(p['node_os_only'], 'eq.false');
      expect(p['order'], 'last_fix_date.desc.nullslast,cve_id.asc.nullslast');
    });
  });

  group('fetchCveRecords id search', () {
    test('idTerm sends cve_id ilike, anywhere in the id', () async {
      final p = await recordsParams(
        filters: const CveFilters(idTerm: '2026-12'),
      );
      // ignore: avoid_print
      print('cve_id param as sent: ${p['cve_id']}');
      expect(p['cve_id'], 'ilike.%2026-12%');
    });

    test('idTerm is ANDed with a severity filter and the sort', () async {
      final p = await recordsParams(
        sort: CveSort.number,
        filters: const CveFilters(
          severities: {CveSeverity.high},
          idTerm: '1234',
        ),
      );
      expect(p['cve_id'], 'ilike.%1234%');
      expect(p['severity'], 'in.("high","important")');
      expect(
        p['order'],
        'cve_year.desc.nullslast,cve_seq.desc.nullslast,'
        'cve_id.asc.nullslast',
      );
    });

    test('a null or empty idTerm sends no cve_id param', () async {
      expect((await recordsParams()).containsKey('cve_id'), isFalse);
      fake.requests.clear();
      final p = await recordsParams(filters: const CveFilters(idTerm: ''));
      expect(p.containsKey('cve_id'), isFalse);
    });
  });

  group('fetchLatestCveRecords', () {
    test('published sort, limited', () async {
      await repo.fetchLatestCveRecords(limit: 5);
      final p = fake.paramsFor('cve_records');
      expect(p['order'], 'public_date.desc.nullslast,cve_id.asc.nullslast');
      expect(p['limit'], '5');
    });
  });

  group('fetchCveDetail', () {
    test('one advisory query over the distinct ids of all streams',
        () async {
      fake.responses['cve_records'] = [_record('CVE-2026-1')];
      fake.responses['cve_product_status'] = [
        _streamRow('4.16', ['RHSA-2026:2', 'RHSA-2026:1']),
        _streamRow('4.17', ['RHSA-2026:1', 'RHBA-2026:7']),
        _streamRow('4.18', []),
      ];
      fake.responses['rh_advisories'] = [
        {'advisory_id': 'RHSA-2026:1', 'title': 'one', 'versions': {}},
        {'advisory_id': 'RHSA-2026:2', 'title': 'two', 'versions': {}},
      ];

      final detail = await repo.fetchCveDetail('CVE-2026-1');

      expect(fake.paramsFor('cve_records')['cve_id'], 'eq.CVE-2026-1');
      final sp = fake.paramsFor('cve_product_status');
      expect(sp['cve_id'], 'eq.CVE-2026-1');
      expect(sp['order'], 'family.asc.nullslast,product.asc.nullslast,'
          'stream.asc.nullslast');
      // paramsFor asserts exactly ONE rh_advisories request: no N+1.
      expect(fake.paramsFor('rh_advisories')['advisory_id'],
          'in.("RHBA-2026:7","RHSA-2026:1","RHSA-2026:2")');

      expect(detail, isNotNull);
      expect(detail!.record.cveId, 'CVE-2026-1');
      expect(detail.streams.map((s) => s.stream), ['4.16', '4.17', '4.18']);
      // RHBA-2026:7 isn't fetched yet: absent, not an error.
      expect(detail.advisories.keys,
          unorderedEquals(['RHSA-2026:1', 'RHSA-2026:2']));
    });

    test('no advisory query when no stream lists an advisory', () async {
      fake.responses['cve_records'] = [_record('CVE-2026-1')];
      fake.responses['cve_product_status'] = [_streamRow('4.16', [])];
      final detail = await repo.fetchCveDetail('CVE-2026-1');
      expect(detail!.advisories, isEmpty);
      expect(
          fake.requests.where((u) => u.pathSegments.last == 'rh_advisories'),
          isEmpty);
    });

    test('a missing CVE gives null', () async {
      expect(await repo.fetchCveDetail('CVE-2026-404'), isNull);
    });
  });

  group('facets', () {
    test('family facets: biggest first, family as tiebreak', () async {
      fake.responses['cve_family_facets'] = [
        {'family': 'OpenShift Container Platform', 'cve_count': 4000},
        {'family': 'Other Red Hat operators', 'cve_count': 900},
      ];
      final facets = await repo.fetchFamilyFacets();
      expect(fake.paramsFor('cve_family_facets')['order'],
          'cve_count.desc.nullslast,family.asc.nullslast');
      expect(facets.first.value, 'OpenShift Container Platform');
      expect(facets.first.count, 4000);
    });

    test('component search: ilike, biggest first, limit 20', () async {
      fake.responses['cve_component_facets'] = [
        {'component': 'openshift4/ose-kube-rbac-proxy', 'cve_count': 12},
      ];
      final facets = await repo.searchComponentFacets('  kube ');
      final p = fake.paramsFor('cve_component_facets');
      expect(p['component'], 'ilike.%kube%');
      expect(p['order'], 'cve_count.desc.nullslast,component.asc.nullslast');
      // limit + 1: one spare row for the dropped "(product)" marker.
      expect(p['limit'], '21');
      expect(facets.single.value, 'openshift4/ose-kube-rbac-proxy');
    });

    test('component search escapes LIKE wildcards in user input', () async {
      await repo.searchComponentFacets(r'go_lang%*\');
      expect(fake.paramsFor('cve_component_facets')['component'],
          r'ilike.%go\_lang\%\\%');
    });

    test('an empty query sends no ilike (top components)', () async {
      await repo.searchComponentFacets('   ', limit: 7);
      final p = fake.paramsFor('cve_component_facets');
      expect(p.containsKey('component'), isFalse);
      expect(p['limit'], '8');
    });

    test('never returns the whole-product marker', () async {
      // The view counts "(product)" like any component, and it is the
      // most common one, so it would lead the empty-query list.
      fake.responses['cve_component_facets'] = [
        {'component': kWholeProductComponent, 'cve_count': 4000},
        for (var i = 0; i < 3; i++) {'component': 'c$i', 'cve_count': 10 - i},
      ];
      final facets = await repo.searchComponentFacets('', limit: 3);
      expect(facets.map((f) => f.value), ['c0', 'c1', 'c2']);

      fake.responses['cve_component_facets'] = [
        {'component': kWholeProductComponent, 'cve_count': 4000},
      ];
      expect(await repo.searchComponentFacets('prod'), isEmpty);
    });

    test('a full page is still at most limit', () async {
      fake.responses['cve_component_facets'] = [
        for (var i = 0; i < 4; i++) {'component': 'c$i', 'cve_count': 10 - i},
      ];
      final facets = await repo.searchComponentFacets('', limit: 3);
      expect(facets, hasLength(3));
    });
  });

  group('errors', () {
    test('every read throws RepoException on a failed request', () async {
      fake.status = 500;
      await expectLater(repo.fetchCveRecords(), throwsA(isA<RepoException>()));
      await expectLater(
          repo.fetchCveDetail('CVE-2026-1'), throwsA(isA<RepoException>()));
      await expectLater(
          repo.fetchFamilyFacets(), throwsA(isA<RepoException>()));
      await expectLater(
          repo.searchComponentFacets('x'), throwsA(isA<RepoException>()));
    });
  });
}
