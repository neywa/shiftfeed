import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/article.dart';
import '../models/digest.dart';
import '../models/ocp_version.dart';
import '../services/user_service.dart';

/// Thrown by [ArticleRepository] when an underlying Supabase / HTTP call
/// fails. Callers that care about distinguishing "fetch failed (likely
/// offline)" from "fetch succeeded but returned empty" should catch this
/// — the original error is preserved in [cause]. Other call sites can
/// ignore it and the empty/null fallback paths still work via the
/// methods that haven't opted in to rethrow.
class RepoException implements Exception {
  final String operation;
  final Object cause;

  RepoException(this.operation, this.cause);

  @override
  String toString() => 'RepoException($operation): $cause';
}

/// Url prefix of Red Hat's per-CVE pages. Feed reads exclude `articles`
/// rows under it (see [ArticleRepository.fetchArticles]).
///
/// Mirrors `CVE_URL` in scraper/sources/vex/announce.py, the url every VEX
/// announcement (and every retired Hydra row) carries. The same prefix is
/// also written into the `article_sources` view
/// (app/lib/sql/phase12_article_sources.sql), which [ArticleRepository.fetchSources]
/// reads. `TestDartFeedExclusionContract` in scraper/tests/test_vex_announce.py
/// parses this literal and the SQL file, and fails if any of the three drift.
const String kRedHatCvePageUrlPrefix = 'https://access.redhat.com/security/cve/';

class ArticleRepository {
  /// [client] is a test seam. Production passes nothing, so every call
  /// re-reads `Supabase.instance.client`.
  ArticleRepository({SupabaseClient? client}) : _override = client;

  final SupabaseClient? _override;

  // Read at call time rather than caching — the Supabase Flutter client
  // is a process-wide singleton, but going through `instance.client` on
  // every call sidesteps any worry about mid-session auth changes
  // affecting the held reference.
  SupabaseClient get _client => _override ?? Supabase.instance.client;

  bool _hasReachedFreeLimit = false;

  // Defense-in-depth visibility filter for `articles` reads. This MIRRORS
  // the two Supabase RLS select policies on the table — global rows
  // (`submitted_by IS NULL`) plus the signed-in user's own custom-feed
  // rows (`submitted_by = auth.uid()`) — so the client never even
  // requests another user's custom-feed rows. RLS remains the
  // authoritative security boundary; this is a second layer so a future
  // RLS misconfiguration can't silently leak custom feeds. The current
  // user is re-read at call time (like `_client`) so a mid-session
  // sign-in / sign-out is reflected immediately.
  PostgrestFilterBuilder<T> _visibleToCurrentUser<T>(
    PostgrestFilterBuilder<T> query,
  ) {
    final uid = UserService.instance.currentUser?.id;
    if (uid == null) {
      // Signed out: global rows only.
      return query.filter('submitted_by', 'is', null);
    }
    // Signed in: global rows + this user's own custom rows.
    return query.or('submitted_by.is.null,submitted_by.eq.$uid');
  }

  // Feed reads drop Red Hat's per-CVE pages. Those rows exist so the
  // scraper's push / alert-rule / digest path sees each new CVE; users see
  // the CVEs on the CVE screen and in LATEST CVES, from `cve_records`. This
  // is an extra AND filter, separate from `_visibleToCurrentUser`, and not a
  // security boundary.
  PostgrestFilterBuilder<T> _excludeRedHatCvePages<T>(
    PostgrestFilterBuilder<T> query,
  ) =>
      query.not('url', 'like', '$kRedHatCvePageUrlPrefix%');

  /// True when a free-tier caller hit the page-2 wall on the most recent
  /// [fetchArticles] call. Reset whenever a fresh `offset = 0` page is
  /// fetched.
  bool get hasReachedFreeLimit => _hasReachedFreeLimit;

  // Feed visibility is enforced by Supabase RLS on the articles table:
  //   - Unauthenticated / free users: only global articles
  //     (submitted_by IS NULL).
  //   - Authenticated Pro users: global + their own custom-feed articles.
  // RLS (via the JWT in the Supabase client) is authoritative; the
  // `_visibleToCurrentUser` filter applied below mirrors those policies as
  // a defense-in-depth guardrail so a future RLS regression can't leak
  // another user's custom feed.
  //
  // The feed also excludes Red Hat CVE pages (url prefix
  // [kRedHatCvePageUrlPrefix]) via `_excludeRedHatCvePages`. Those CVEs live
  // in `cve_records` and are shown on the CVE screen; their `articles` rows
  // still exist for the push / alert-rule / digest path. The same
  // `_excludeRedHatCvePages` filter applies to search, the source counts and
  // the top tags. The source list is the exception: it reads the
  // `article_sources` view, which does the exclusion in SQL (see
  // [fetchSources]).
  Future<List<Article>> fetchArticles({
    int limit = 50,
    int offset = 0,
    String? source,
    String? tag,
    bool isPro = true,
  }) async {
    if (offset > 0 && !isPro) {
      _hasReachedFreeLimit = true;
      return [];
    }
    if (offset == 0) {
      _hasReachedFreeLimit = false;
    }
    try {
      var query = _excludeRedHatCvePages(
        _visibleToCurrentUser(_client.from('articles').select()),
      );

      if (source != null) {
        query = query.eq('source', source);
      }
      if (tag != null) {
        query = query.contains('tags', [tag]);
      }

      final response = await query
          .order('published_at', ascending: false, nullsFirst: false)
          .limit(limit)
          .range(offset, offset + limit - 1);

      return (response as List)
          .map((row) => Article.fromJson(row as Map<String, dynamic>))
          .toList();
    } catch (e) {
      debugPrint('fetchArticles error: $e');
      throw RepoException('fetchArticles', e);
    }
  }

  Future<List<Article>> searchArticles({
    required String query,
    int limit = 50,
  }) async {
    try {
      if (query.startsWith('#')) {
        final tag = query.substring(1).toLowerCase().trim();
        if (tag.isEmpty) return [];
        final response = await _excludeRedHatCvePages(
          _visibleToCurrentUser(_client.from('articles').select()),
        )
            .contains('tags', [tag])
            .order('published_at', ascending: false)
            .limit(limit);
        return (response as List)
            .map((row) => Article.fromJson(row as Map<String, dynamic>))
            .toList();
      }

      final response = await _excludeRedHatCvePages(
        _visibleToCurrentUser(_client.from('articles').select()),
      )
          .textSearch(
            'search_vector',
            query,
            config: 'english',
            type: TextSearchType.websearch,
          )
          .order('published_at', ascending: false)
          .limit(limit);
      return (response as List)
          .map((row) => Article.fromJson(row as Map<String, dynamic>))
          .toList();
    } catch (e) {
      debugPrint('searchArticles error: $e');
      throw RepoException('searchArticles', e);
    }
  }

  /// One page of the releases screen: every GitHub release, layered
  /// operator GA and OpenShift stable promotion, newest first.
  ///
  /// - Tags overlap `{release, layered-release}`. `.overlaps`, not
  ///   `.or()`: `_visibleToCurrentUser` already sends an `or` param when
  ///   signed in, and a second one would collide with it.
  /// - OCP promotions (`source = 'OCP Versions'`, tagged `release` +
  ///   `stable-channel`) are included by default since 2026-12-15, so the
  ///   screen is the one complete release stream; they get the OPENSHIFT
  ///   pill (`kReleaseProjects`).
  /// - [excludeOcp] re-adds `source != 'OCP Versions'`. Only the desktop
  ///   sidebar's LATEST RELEASES block sets it: LATEST OCP RELEASES sits
  ///   right above it, and Red Hat promotes in batches (8 versions on
  ///   2026-12-08), which would fill all three of its rows.
  /// - [projectTag] narrows to one project (`istio`, `stable-channel`,
  ///   `layered-release`, ...; see `kReleaseProjects` in
  ///   models/release_project.dart).
  /// - Ordered by `published_at` desc, then `url` asc as a stable
  ///   pagination tiebreak.
  ///
  /// Same filters as every feed read (`_visibleToCurrentUser` +
  /// `_excludeRedHatCvePages`). Deliberately not [fetchArticles], which
  /// resets `_hasReachedFreeLimit`; this screen has no free-tier limit.
  ///
  /// The sidebar block reads `limit: 3, excludeOcp: true` with no
  /// [projectTag], so its rows are a subset of the screen's ALL list, not
  /// necessarily its top 3.
  Future<List<Article>> fetchReleases({
    int limit = 30,
    int offset = 0,
    String? projectTag,
    bool excludeOcp = false,
  }) async {
    try {
      var query = _excludeRedHatCvePages(
        _visibleToCurrentUser(_client.from('articles').select()),
      ).overlaps('tags', ['release', 'layered-release']);
      if (excludeOcp) {
        query = query.neq('source', 'OCP Versions');
      }
      if (projectTag != null) {
        query = query.contains('tags', [projectTag]);
      }
      final response = await query
          .order('published_at', ascending: false, nullsFirst: false)
          .order('url', ascending: true)
          .range(offset, offset + limit - 1);
      return (response as List)
          .map((row) => Article.fromJson(row as Map<String, dynamic>))
          .toList();
    } catch (e) {
      debugPrint('fetchReleases error: $e');
      throw RepoException('fetchReleases', e);
    }
  }

  /// Fetches the [Article] rows whose `url` is in [urls].
  ///
  /// Order is determined server-side by `published_at` desc — callers that
  /// want to preserve a specific URL order should re-sort using a lookup
  /// map. URLs that don't exist in the `articles` table are silently
  /// omitted (e.g. bookmarked articles that have aged out of the feed).
  ///
  /// Deliberately NOT filtered by `_excludeRedHatCvePages`: a Red Hat CVE
  /// page a user bookmarked before the feed hid them must still open on the
  /// Saved screen.
  Future<List<Article>> fetchArticlesByUrls(List<String> urls) async {
    if (urls.isEmpty) return [];
    try {
      final response = await _visibleToCurrentUser(
        _client.from('articles').select(),
      )
          .inFilter('url', urls)
          .order('published_at', ascending: false, nullsFirst: false);
      return (response as List)
          .map((row) => Article.fromJson(row as Map<String, dynamic>))
          .toList();
    } catch (e) {
      debugPrint('fetchArticlesByUrls error: $e');
      throw RepoException('fetchArticlesByUrls', e);
    }
  }

  /// One page of daily briefings, newest first: at most [limit] with a
  /// `digest_date` strictly before [before], or the newest ones without it.
  ///
  /// Paged by date, not by offset, so a briefing written while the user is
  /// reading never shifts a page. A row that doesn't parse is skipped and
  /// logged; see [DigestPage] for why the paging doesn't depend on it.
  Future<DigestPage> fetchDigests({int limit = 10, DateTime? before}) async {
    try {
      var query = _client.from('digests').select();
      if (before != null) {
        query = query.lt('digest_date', _calendarDate(before));
      }
      final rows =
          await query.order('digest_date', ascending: false).limit(limit)
              as List;

      final digests = <Digest>[];
      DateTime? oldest;
      for (final row in rows) {
        final json = row as Map<String, dynamic>;
        oldest = DateTime.tryParse('${json['digest_date']}') ?? oldest;
        try {
          digests.add(Digest.fromJson(json));
        } catch (e) {
          debugPrint('fetchDigests: skipped ${json['digest_date']}: $e');
        }
      }
      return DigestPage(
        digests: digests,
        // Without a date there is no next page to ask for.
        hasMore: rows.length >= limit && oldest != null,
        nextBefore: oldest,
      );
    } catch (e) {
      debugPrint('fetchDigests error: $e');
      throw RepoException('fetchDigests', e);
    }
  }

  /// The date of the oldest briefing, or null if there is none.
  Future<DateTime?> fetchFirstDigestDate() async {
    try {
      final rows =
          await _client
                  .from('digests')
                  .select('digest_date')
                  .order('digest_date', ascending: true)
                  .limit(1)
              as List;
      if (rows.isEmpty) return null;
      return DateTime.parse(
        (rows.first as Map<String, dynamic>)['digest_date'] as String,
      );
    } catch (e) {
      debugPrint('fetchFirstDigestDate error: $e');
      throw RepoException('fetchFirstDigestDate', e);
    }
  }

  /// `yyyy-MM-dd` from [d]'s own year, month and day. Never converted to
  /// another timezone, which could move it by a day.
  static String _calendarDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  Future<List<OcpVersion>> fetchOcpVersions() async {
    try {
      // No server-side ORDER BY — `minor_version` is a TEXT column so
      // lex sort puts '4.9' before '4.18'. Both call sites (versions
      // screen, home sidebar) re-sort numerically by `compareChannelTo`.
      final response = await _client.from('ocp_versions').select();
      // Tolerant per-row parse: one malformed row is skipped, not fatal.
      return OcpVersion.parseList(response as List);
    } catch (e) {
      debugPrint('fetchOcpVersions error: $e');
      throw RepoException('fetchOcpVersions', e);
    }
  }

  Future<Map<String, int>> fetchSourceCounts({int days = 7}) async {
    try {
      final since = DateTime.now()
          .subtract(Duration(days: days))
          .toUtc()
          .toIso8601String();
      final response = await _excludeRedHatCvePages(
        _visibleToCurrentUser(_client.from('articles').select('source')),
      ).gte('published_at', since);
      final list = response as List;
      final counts = <String, int>{};
      for (final row in list) {
        final source = (row as Map<String, dynamic>)['source'] as String;
        counts[source] = (counts[source] ?? 0) + 1;
      }
      return counts;
    } catch (e) {
      // ignore: avoid_print
      print('fetchSourceCounts error: $e');
      return {};
    }
  }

  Future<List<String>> fetchTopTags({int limit = 10, int days = 30}) async {
    try {
      final since = DateTime.now()
          .subtract(Duration(days: days))
          .toUtc()
          .toIso8601String();
      final response = await _excludeRedHatCvePages(
        _visibleToCurrentUser(_client.from('articles').select('tags')),
      ).gte('published_at', since);

      final list = response as List;
      final tagCounts = <String, int>{};

      for (final row in list) {
        final tags = List<String>.from(
          (row as Map<String, dynamic>)['tags'] ?? const [],
        );
        for (final tag in tags) {
          if (_isNoisyTag(tag)) continue;
          tagCounts[tag] = (tagCounts[tag] ?? 0) + 1;
        }
      }

      final sorted = tagCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));

      return sorted.take(limit).map((e) => e.key).toList();
    } catch (e) {
      // ignore: avoid_print
      print('fetchTopTags error: $e');
      return [];
    }
  }

  static final RegExp _ocpVersionTag = RegExp(r'^ocp-\d+\.');

  bool _isNoisyTag(String tag) {
    const noise = {
      'blog', 'community', 'hackernoon', 'reddit',
      'stable-channel', 'rhsa', 'rhba', 'advisory',
    };
    final lower = tag.toLowerCase();
    if (lower.startsWith('cve-')) return true;
    // Filter every per-minor OCP version tag (`ocp-4.14`, `ocp-5.0`, …)
    // — they're emitted on every OCP article and would dominate Top Tags.
    if (_ocpVersionTag.hasMatch(lower)) return true;
    return noise.contains(lower);
  }

  static final Uri _scrapeRunsUrl = Uri.parse(
    'https://api.github.com/repos/Neywa/shiftfeed/actions/workflows/scrape.yml/runs?per_page=1&status=success',
  );

  /// A hung GitHub request must not hang the System Status card:
  /// `ScraperStatusPoller` never starts a second fetch while one is in flight.
  static const Duration _scrapeRunsTimeout = Duration(seconds: 15);

  Future<DateTime?> fetchLastScrapedAt() async {
    try {
      final response = await http.get(
        _scrapeRunsUrl,
        headers: const {
          'Accept': 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2022-11-28',
        },
      ).timeout(_scrapeRunsTimeout);
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final runs = body['workflow_runs'] as List?;
      if (runs == null || runs.isEmpty) return null;
      final run = runs.first as Map<String, dynamic>;
      final raw = (run['updated_at'] ?? run['run_started_at']) as String?;
      if (raw == null) return null;
      return DateTime.parse(raw).toLocal();
    } on TimeoutException {
      // ignore: avoid_print
      print('fetchLastScrapedAt: timed out after $_scrapeRunsTimeout');
      return null;
    } catch (e) {
      // ignore: avoid_print
      print('fetchLastScrapedAt error: $e');
      return null;
    }
  }

  /// Every source of the visible feed, sorted, without duplicates.
  ///
  /// Reads the `article_sources` view (app/lib/sql/phase12_article_sources.sql),
  /// one row per distinct (source, submitted_by), not `articles`: PostgREST
  /// returns at most 1000 rows, and a `select source` over every article
  /// lost sources past that cap.
  ///
  /// - `_visibleToCurrentUser` still applies, which is why the view keeps
  ///   `submitted_by`.
  /// - No `_excludeRedHatCvePages`: the view has no url column, and already
  ///   leaves the Red Hat CVE pages out.
  /// - A source can come back twice (a public row and the user's own), so
  ///   duplicates are still removed here.
  Future<List<String>> fetchSources() async {
    try {
      final response = await _visibleToCurrentUser(
        _client.from('article_sources').select('source'),
      );
      final sources = (response as List)
          .map((row) => (row as Map<String, dynamic>)['source'] as String)
          .toSet()
          .toList()
        ..sort();
      return sources;
    } catch (e) {
      // ignore: avoid_print
      print('fetchSources error: $e');
      return [];
    }
  }
}
