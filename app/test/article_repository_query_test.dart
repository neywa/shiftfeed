// Pins ArticleRepository's feed reads -> PostgREST query params.
//
// Built like cve_repository_query_test.dart: the repository gets a
// SupabaseClient whose HTTP client is a fake that records each request URL
// and answers `[]`, so what's asserted is exactly what would go over the
// wire to PostgREST.
//
// What it pins: every feed-facing `articles` read excludes Red Hat's
// per-CVE pages (`url=not.like.<prefix>%`, see kRedHatCvePageUrlPrefix) AND
// still sends the `_visibleToCurrentUser` filter. fetchArticlesByUrls is the
// exception, so a saved CVE page still opens on the Saved screen.
//
// fetchSources is the other exception: it reads the `article_sources` view
// (phase12), which does the CVE-page exclusion in SQL and has no url
// column, so it sends the visibility filter only.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/repositories/article_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeHttp extends http.BaseClient {
  final List<Uri> requests = [];

  /// The JSON body and status every request gets.
  String body = '[]';
  int status = 200;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request.url);
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
  }

  /// The only request made to `articles`.
  Uri articlesRequest() {
    final hits =
        requests.where((u) => u.pathSegments.last == 'articles').toList();
    expect(hits, hasLength(1), reason: 'requests to articles: $hits');
    return hits.single;
  }

  /// Every value sent for [key] on the only `articles` request.
  List<String> articlesParam(String key) =>
      articlesRequest().queryParametersAll[key] ?? const [];
}

const _exclusion = 'not.like.$kRedHatCvePageUrlPrefix%';

void main() {
  late _FakeHttp fake;
  late SupabaseClient client;
  late ArticleRepository repo;

  setUpAll(() async {
    // `_visibleToCurrentUser` reads UserService.instance.currentUser, which
    // goes through Supabase.instance. Initialise it with no session so the
    // real signed-out branch runs. It never makes a request here.
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://localhost',
      anonKey: 'anon-key',
      httpClient: _FakeHttp(),
      authOptions: FlutterAuthClientOptions(
        localStorage: const EmptyLocalStorage(),
        detectSessionInUri: false,
        autoRefreshToken: false,
      ),
    );
  });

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
    repo = ArticleRepository(client: client);
  });

  tearDown(() => client.dispose());

  void expectFeedFilters() {
    expect(fake.articlesParam('url'), [_exclusion]);
    expect(fake.articlesParam('submitted_by'), ['is.null']);
  }

  test('the prefix is Red Hat\'s CVE page path', () {
    expect(kRedHatCvePageUrlPrefix, 'https://access.redhat.com/security/cve/');
  });

  group('feed reads exclude Red Hat CVE pages and keep visibility', () {
    test('fetchArticles', () async {
      await repo.fetchArticles();
      // ignore: avoid_print
      print('fetchArticles request: ${fake.articlesRequest()}');
      expectFeedFilters();
    });

    test('fetchArticles with a source', () async {
      await repo.fetchArticles(source: 'Kubernetes Blog');
      expectFeedFilters();
      expect(fake.articlesParam('source'), ['eq.Kubernetes Blog']);
    });

    test('searchArticles #tag', () async {
      await repo.searchArticles(query: '#Istio');
      expectFeedFilters();
      expect(fake.articlesParam('tags'), ['cs.{"istio"}']);
    });

    test('searchArticles full text', () async {
      await repo.searchArticles(query: 'etcd backup');
      expectFeedFilters();
      expect(fake.articlesParam('search_vector'), hasLength(1));
    });

    test('fetchSourceCounts', () async {
      await repo.fetchSourceCounts();
      expectFeedFilters();
    });

    test('fetchTopTags', () async {
      await repo.fetchTopTags();
      expectFeedFilters();
    });

    test('fetchReleases, page 2', () async {
      await repo.fetchReleases(offset: 30);
      // ignore: avoid_print
      print('fetchReleases request: ${fake.articlesRequest()}');
      expectFeedFilters();
      expect(fake.articlesParam('tags'), ['ov.{"release","layered-release"}']);
      // OCP promotions are in by default: no source filter at all.
      expect(fake.articlesParam('source'), isEmpty);
      expect(fake.articlesParam('order'), [
        'published_at.desc.nullslast,url.asc.nullslast',
      ]);
      expect(fake.articlesParam('offset'), ['30']);
      expect(fake.articlesParam('limit'), ['30']);
      // Signed out, visibility is `submitted_by=is.null`, so no `or` at
      // all: the overlaps must not add one (signed in, visibility's own
      // `or` is the only one).
      expect(fake.articlesParam('or'), isEmpty);
    });

    test('fetchReleases with a project', () async {
      await repo.fetchReleases(projectTag: 'istio');
      expectFeedFilters();
      expect(fake.articlesParam('tags'), [
        'ov.{"release","layered-release"}',
        'cs.{"istio"}',
      ]);
      expect(fake.articlesParam('offset'), ['0']);
      expect(fake.articlesParam('or'), isEmpty);
    });

    test('fetchReleases with excludeOcp (the sidebar block)', () async {
      await repo.fetchReleases(limit: 3, excludeOcp: true);
      expectFeedFilters();
      expect(fake.articlesParam('tags'), ['ov.{"release","layered-release"}']);
      expect(fake.articlesParam('source'), ['neq.OCP Versions']);
      expect(fake.articlesParam('limit'), ['3']);
      expect(fake.articlesParam('or'), isEmpty);
    });

    test('fetchReleases with the OPENSHIFT project', () async {
      await repo.fetchReleases(projectTag: 'stable-channel');
      expectFeedFilters();
      expect(fake.articlesParam('tags'), [
        'ov.{"release","layered-release"}',
        'cs.{"stable-channel"}',
      ]);
      expect(fake.articlesParam('source'), isEmpty);
      expect(fake.articlesParam('or'), isEmpty);
    });
  });

  group('fetchSources reads the article_sources view', () {
    test('one request, to article_sources, visibility only', () async {
      await repo.fetchSources();
      // ignore: avoid_print
      print('fetchSources requests: ${fake.requests}');
      expect(fake.requests, hasLength(1));
      final req = fake.requests.single;
      expect(req.pathSegments.last, 'article_sources');
      expect(req.queryParametersAll['select'], ['source']);
      expect(req.queryParametersAll['submitted_by'], ['is.null']);
      // The view has no url column: the CVE-page exclusion is in its SQL.
      expect(req.queryParameters.containsKey('url'), isFalse);
      expect(
        fake.requests.where((u) => u.pathSegments.last == 'articles'),
        isEmpty,
      );
    });

    test('duplicates collapse and the result is sorted', () async {
      // A source can come back twice: a public row and the user's own.
      fake.body = jsonEncode([
        {'source': 'Red Hat Blog'},
        {'source': 'Aqua Security'},
        {'source': 'Red Hat Blog'},
        {'source': 'Azure Red Hat OpenShift'},
      ]);
      expect(await repo.fetchSources(), [
        'Aqua Security',
        'Azure Red Hat OpenShift',
        'Red Hat Blog',
      ]);
    });

    test('an error gives an empty list', () async {
      fake.status = 400;
      fake.body = jsonEncode({'message': 'relation does not exist'});
      expect(await repo.fetchSources(), isEmpty);
    });
  });

  test('the SECURITY chip sends the tag filter and the exclusion', () async {
    await repo.fetchArticles(tag: 'security');
    expectFeedFilters();
    expect(fake.articlesParam('tags'), ['cs.{"security"}']);
  });

  test('fetchArticlesByUrls does not exclude CVE pages (saved bookmarks)',
      () async {
    const saved = '${kRedHatCvePageUrlPrefix}CVE-2026-1234';
    await repo.fetchArticlesByUrls([saved]);
    final urlParams = fake.articlesParam('url');
    expect(urlParams, hasLength(1));
    expect(urlParams.single, startsWith('in.('));
    expect(urlParams.single, contains(saved));
    expect(urlParams.any((v) => v.startsWith('not.')), isFalse);
    expect(fake.articlesParam('submitted_by'), ['is.null']);
  });
}
