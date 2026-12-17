import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/cve_fix_status.dart';
import '../models/cve_id_query.dart';
import '../models/cve_record.dart';
import '../models/cve_severity.dart';
import 'article_repository.dart' show RepoException;

/// CVE list orderings. Every one ends with `cve_id` as a tiebreak.
enum CveSort {
  /// `public_date desc nulls last`.
  published,

  /// `last_fix_date desc nulls last`.
  fixDate,

  /// `cve_year desc, cve_seq desc`: numeric, so CVE-2026-10000 sorts above
  /// CVE-2026-9999 (a text sort on `cve_id` would not).
  number,
}

/// Filters for [CveRepository.fetchCveRecords]. An empty set (or a false
/// flag) means "no filter on that column".
@immutable
class CveFilters {
  /// Display buckets; each expands to every raw word via
  /// [CveSeverity.wordsFor] and the union is sent.
  final Set<CveSeverity> severities;

  /// Family labels; a CVE matches if it touches ANY of them (overlaps).
  final Set<String> families;

  /// Component names; a CVE matches only if it touches ALL of them
  /// (contains).
  final Set<String> components;
  final Set<CveFixStatus> fixStatuses;

  /// When true, CVEs whose only exposure is RHCOS are left out.
  final bool hideNodeOsOnly;

  /// Part of a CVE id (`2026-12`), matched anywhere in `cve_id`. Only ever
  /// a [CveIdQuery.parse]d valid term: digits and hyphens, so it needs no
  /// LIKE escaping. Null (or empty) means no id search.
  final String? idTerm;

  const CveFilters({
    this.severities = const {},
    this.families = const {},
    this.components = const {},
    this.fixStatuses = const {},
    this.hideNodeOsOnly = false,
    this.idTerm,
  });
}

/// A facet value with the number of CVEs carrying it.
@immutable
class CveFacet {
  final String value;
  final int count;

  const CveFacet(this.value, this.count);
}

/// Everything the CVE detail view needs, fetched in three round trips.
@immutable
class CveDetail {
  final CveRecord record;

  /// Ordered by family, product, stream.
  final List<CveStreamStatus> streams;

  /// Every advisory referenced by [streams] that exists in `rh_advisories`,
  /// keyed by id. Ids the scraper hasn't fetched yet are simply absent.
  final Map<String, RhAdvisory> advisories;

  const CveDetail({
    required this.record,
    required this.streams,
    required this.advisories,
  });
}

/// Reads the phase9 VEX CVE catalogue (`cve_records`,
/// `cve_product_status`, `rh_advisories`) and the phase10 facet views.
///
/// **No `_visibleToCurrentUser` here, on purpose.** That helper in
/// [ArticleRepository] mirrors the `articles` RLS policies, which exist to
/// keep one user's custom-feed rows away from others. These catalogue tables
/// hold no per-user rows: they are public, select-only data written by the
/// scraper, so there is nothing to mirror.
class CveRepository {
  /// [client] is a test seam. Production code passes nothing, and the
  /// Supabase singleton is read at call time (same reasoning as
  /// [ArticleRepository]'s `_client` getter: mid-session auth changes are
  /// picked up).
  CveRepository({SupabaseClient? client}) : _override = client;

  final SupabaseClient? _override;

  SupabaseClient get _client => _override ?? Supabase.instance.client;

  /// A page of CVEs matching [filters], ordered by [sort].
  ///
  /// **The trailing `cve_id` order is load-bearing**: it is the unique
  /// tiebreak that makes `range()` pagination deterministic. Every sort
  /// key ties heavily: one Red Hat batch publishes dozens of CVEs with the
  /// same `public_date`, `last_fix_date` is a plain date, and many rows have
  /// neither. Postgres gives no stable order among rows that tie on every
  /// ORDER BY key, so without a unique tiebreak `range()` pagination
  /// re-shuffles them between requests and page 2 repeats or skips rows
  /// from page 1. `cve_id` is the primary key.
  Future<List<CveRecord>> fetchCveRecords({
    CveFilters filters = const CveFilters(),
    CveSort sort = CveSort.published,
    int limit = 50,
    int offset = 0,
  }) async {
    try {
      var query = _client.from('cve_records').select();

      if (filters.severities.isNotEmpty) {
        // Sorted so the request (and its test) is stable regardless of the
        // set's iteration order.
        final words = {
          for (final s in filters.severities) ...CveSeverity.wordsFor(s),
        }.toList()
          ..sort();
        query = query.inFilter('severity', words);
      }
      if (filters.families.isNotEmpty) {
        query = query.overlaps('families', filters.families.toList()..sort());
      }
      if (filters.components.isNotEmpty) {
        query =
            query.contains('components', filters.components.toList()..sort());
      }
      if (filters.fixStatuses.isNotEmpty) {
        final wires = filters.fixStatuses.map((s) => s.wire).toList()..sort();
        query = query.inFilter('fix_status', wires);
      }
      if (filters.hideNodeOsOnly) {
        query = query.eq('node_os_only', false);
      }
      final idTerm = filters.idTerm;
      if (idTerm != null && idTerm.isNotEmpty) {
        assert(
          kCveIdTermPattern.hasMatch(idTerm),
          'idTerm must be a parsed CveIdQuery term, got "$idTerm"',
        );
        query = query.ilike('cve_id', '%$idTerm%');
      }

      final ordered = switch (sort) {
        CveSort.published =>
          query.order('public_date', ascending: false, nullsFirst: false),
        CveSort.fixDate =>
          query.order('last_fix_date', ascending: false, nullsFirst: false),
        CveSort.number => query
            .order('cve_year', ascending: false)
            .order('cve_seq', ascending: false),
      };

      final response = await ordered
          .order('cve_id', ascending: true)
          .range(offset, offset + limit - 1);
      return CveRecord.parseList(response as List);
    } catch (e) {
      debugPrint('fetchCveRecords error: $e');
      throw RepoException('fetchCveRecords', e);
    }
  }

  /// The newest CVEs by publication date, for the desktop sidebar.
  Future<List<CveRecord>> fetchLatestCveRecords({int limit = 10}) =>
      fetchCveRecords(limit: limit);

  /// The record, its stream rows, and every advisory those rows reference.
  /// Null when no such CVE exists.
  ///
  /// The advisories come from ONE `advisory_id in (...)` query over the
  /// distinct ids on all streams, not one query per stream or per id.
  Future<CveDetail?> fetchCveDetail(String cveId) async {
    try {
      final results = await Future.wait([
        _client.from('cve_records').select().eq('cve_id', cveId).limit(1),
        _client
            .from('cve_product_status')
            .select()
            .eq('cve_id', cveId)
            .order('family', ascending: true)
            .order('product', ascending: true)
            .order('stream', ascending: true),
      ]);
      final records = CveRecord.parseList(results[0] as List);
      if (records.isEmpty) return null;
      final streams = CveStreamStatus.parseList(results[1] as List);

      final ids = {for (final s in streams) ...s.advisories}.toList()..sort();
      final advisories = <String, RhAdvisory>{};
      if (ids.isNotEmpty) {
        final rows = await _client
            .from('rh_advisories')
            .select()
            .inFilter('advisory_id', ids);
        for (final a in RhAdvisory.parseList(rows as List)) {
          advisories[a.advisoryId] = a;
        }
      }
      return CveDetail(
        record: records.first,
        streams: streams,
        advisories: advisories,
      );
    } catch (e) {
      debugPrint('fetchCveDetail error: $e');
      throw RepoException('fetchCveDetail', e);
    }
  }

  /// Every family with its CVE count, largest first.
  Future<List<CveFacet>> fetchFamilyFacets() async {
    try {
      final rows = await _client
          .from('cve_family_facets')
          .select()
          .order('cve_count', ascending: false)
          .order('family', ascending: true);
      return _parseFacets(rows as List, 'family');
    } catch (e) {
      debugPrint('fetchFamilyFacets error: $e');
      throw RepoException('fetchFamilyFacets', e);
    }
  }

  /// Components whose name contains [query] (case-insensitive), largest
  /// first. An empty query returns the top [limit] components overall.
  Future<List<CveFacet>> searchComponentFacets(
    String query, {
    int limit = 20,
  }) async {
    try {
      var q = _client.from('cve_component_facets').select();
      final needle = escapeLikePattern(query.trim());
      if (needle.isNotEmpty) {
        q = q.ilike('component', '%$needle%');
      }
      // One extra row, because kWholeProductComponent ("(product)", the
      // scraper's whole-product marker) is in the view like any component
      // and is dropped here, client-side, rather than in phase10's SQL.
      // It is not a component anyone can search for, and it would match
      // queries like "prod". The extra row keeps a full page of [limit].
      final rows = await q
          .order('cve_count', ascending: false)
          .order('component', ascending: true)
          .limit(limit + 1);
      return _parseFacets(rows as List, 'component')
          .where((f) => f.value != kWholeProductComponent)
          .take(limit)
          .toList();
    } catch (e) {
      debugPrint('searchComponentFacets error: $e');
      throw RepoException('searchComponentFacets', e);
    }
  }

  static List<CveFacet> _parseFacets(List<dynamic> rows, String key) {
    final result = <CveFacet>[];
    for (final row in rows) {
      final map = row as Map<String, dynamic>;
      final value = map[key];
      final count = map['cve_count'];
      if (value is String && count is num) {
        result.add(CveFacet(value, count.toInt()));
      }
    }
    return result;
  }
}

/// Makes user input literal inside an ILIKE pattern: escapes `\`, `%` and
/// `_` (LIKE's escape and wildcards) and drops `*`, which PostgREST turns
/// into `%`.
@visibleForTesting
String escapeLikePattern(String input) => input
    .replaceAll('*', '')
    .replaceAll(r'\', r'\\')
    .replaceAll('%', r'\%')
    .replaceAll('_', r'\_');
