import 'package:flutter/foundation.dart';

import 'cve_fix_status.dart';
import 'cve_severity.dart';

// Models for the phase9 VEX CVE catalogue (app/lib/sql/phase9_cve_vex.sql):
// cve_records, cve_product_status and rh_advisories. Written by the scraper's
// VEX store (scraper/sources/vex/store.py); the app only reads them.

final RegExp _kCalendarDate = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

/// Parses a Postgres `date` as PostgREST returns it (`"YYYY-MM-DD"`) into a
/// UTC calendar date: midnight UTC on that day.
///
/// Deliberately NOT `DateTime.parse(raw).toUtc()`: a date-only string parses
/// as *local* midnight, so `.toUtc()` shifts it by the device's UTC offset
/// (a day early east of UTC). Returns null, never throws, for anything that
/// isn't exactly a real `YYYY-MM-DD` date. Same rule (and same code) as
/// `_parseCalendarDate` in ocp_version.dart.
DateTime? _parseCalendarDate(Object? raw) {
  if (raw is! String) return null;
  final m = _kCalendarDate.firstMatch(raw);
  if (m == null) return null;
  final y = int.parse(m.group(1)!);
  final mo = int.parse(m.group(2)!);
  final d = int.parse(m.group(3)!);
  final date = DateTime.utc(y, mo, d);
  if (date.year != y || date.month != mo || date.day != d) return null;
  return date;
}

/// Parses a `timestamptz` column. These carry an offset, so the normal
/// parser is correct here (it yields a UTC DateTime). Null when absent or
/// malformed.
DateTime? _parseTimestamp(Object? raw) =>
    raw is String ? DateTime.tryParse(raw) : null;

/// `numeric` columns arrive as a JSON number; tolerate a numeric string too.
double? _parseDouble(Object? raw) {
  if (raw is num) return raw.toDouble();
  if (raw is String) return double.tryParse(raw);
  return null;
}

List<String> _stringList(Object? raw) =>
    raw is List ? raw.whereType<String>().toList() : const <String>[];

/// Display label per CPE product token, for `cve_product_status.product`.
///
/// **A literal copy of `PRODUCT_LABELS` in scraper/sources/vex/products.py,
/// and a paired contract with it.** The stream rows carry the CPE token, not
/// a label, and the record's `products[]` labels can't be matched back to
/// rows: within one family two products share stream numbers (ACM's `acm`
/// 2.x and `multicluster_engine` 2.x), "Other Red Hat operators" holds ~30
/// products, and an unversioned stream has nothing but its product to show.
/// `scraper/tests/test_vex_parser.py::TestDartProductLabelsContract` parses
/// this map and fails if it differs from PRODUCT_LABELS. Keep one
/// `'token': 'Label',` entry per line: that parser reads them.
const Map<String, String> kCveProductLabels = {
  'openshift': 'OpenShift Container Platform',
  'acm': 'Advanced Cluster Management',
  'multicluster_engine': 'Multicluster Engine',
  'advanced_cluster_security': 'Advanced Cluster Security',
  'openshift_gitops': 'OpenShift GitOps',
  'openshift_pipelines': 'OpenShift Pipelines',
  'service_mesh': 'OpenShift Service Mesh',
  'container_native_virtualization': 'OpenShift Virtualization',
  'logging': 'OpenShift Logging',
  'cluster_observability_operator': 'Cluster Observability Operator',
  'openshift_distributed_tracing': 'OpenShift distributed tracing',
  'network_observ_optr': 'Network Observability Operator',
  'openshift_power_monitoring': 'Power monitoring for OpenShift',
  'multicluster_globalhub': 'Multicluster Global Hub',
  'openshift_data_foundation': 'OpenShift Data Foundation',
  'openshift_container_storage': 'OpenShift Container Storage (legacy name of OpenShift Data Foundation)',
  'serverless': 'OpenShift Serverless',
  'openshift_serverless': 'OpenShift Serverless',
  'openshift_api_data_protection': 'OpenShift API for Data Protection',
  'openshift_builds': 'Builds for OpenShift',
  'openshift_sandboxed_containers': 'OpenShift sandboxed containers',
  'cert_manager': 'cert-manager Operator',
  'external_secrets_operator': 'External Secrets Operator',
  'openshift_compliance_operator': 'Compliance Operator',
  'openshift_file_integrity_operator': 'File Integrity Operator',
  'openshift_security_profiles_operator': 'Security Profiles Operator',
  'openshift_custom_metrics_autoscaler': 'Custom Metrics Autoscaler',
  'kube_descheduler_operator': 'Kube Descheduler Operator',
  'openshift_update_service': 'OpenShift Update Service',
  'multiarch_tuning_operator': 'Multiarch Tuning Operator',
  'openshift_secondary_scheduler': 'Secondary Scheduler Operator',
  'kueue_operator': 'Red Hat build of Kueue',
  'run_once_duration_override_operator': 'Run Once Duration Override Operator',
  'workload_availability_nhc': 'Node Health Check Operator',
  'workload_availability_far': 'Fence Agents Remediation Operator',
  'workload_availability_nmo': 'Node Maintenance Operator',
  'workload_availability_mdr': 'Machine Deletion Remediation Operator',
  'workload_availability_snr': 'Self Node Remediation Operator',
  'workload_availability_sbr': 'Storage Based Remediation Operator',
  'workload_availability_node_healthcheck': 'Node Health Check Operator',
  'connectivity_link': 'Red Hat Connectivity Link',
  'quay': 'Red Hat Quay',
};

/// The component a status carries when it names a whole product rather
/// than a specific component: the scraper's `PRODUCT_COMPONENT` in
/// scraper/sources/vex/parser.py, written into `cve_records.components`,
/// `cve_product_status.components` and so the `cve_component_facets` view.
///
/// **Never display it raw.** The row summary skips it, the detail shows it
/// as "Entire product", and component search drops it.
/// `scraper/tests/test_vex_parser.py::TestDartWholeProductContract` parses
/// this line and fails if it drifts from the parser's marker, so keep it a
/// single-quoted literal on one line.
const String kWholeProductComponent = '(product)';

/// [components] without [kWholeProductComponent], order kept.
List<String> namedComponents(Iterable<String> components) =>
    [for (final c in components) if (c != kWholeProductComponent) c];

/// One row of `cve_records`: a CVE and its rollup across every in-scope
/// stream.
class CveRecord {
  final String cveId;
  final int? cveYear;
  final int? cveSeq;
  final String title;
  final String? description;

  /// The stored word, Red Hat's vocabulary (low/moderate/important/critical),
  /// kept so the detail view can show Red Hat's own term.
  final String? severityWord;

  /// [severityWord] collapsed onto the display scale; null when unrated.
  final CveSeverity? severity;
  final double? cvssScore;
  final String? cvssVector;
  final String? cwe;
  final DateTime? publicDate;
  final DateTime vexModified;

  /// Null only if the stored value is outside the wire contract (logged).
  final CveFixStatus? fixStatus;

  /// UTC calendar dates (see [_parseCalendarDate]).
  final DateTime? firstFixDate;
  final DateTime? lastFixDate;

  /// Family display labels, e.g. "OpenShift Container Platform".
  final List<String> families;

  /// Product display labels (values of [kCveProductLabels]).
  final List<String> products;
  final List<String> components;

  /// True when the CVE's only OpenShift exposure is RHCOS, the node OS.
  final bool nodeOsOnly;

  const CveRecord({
    required this.cveId,
    required this.title,
    required this.vexModified,
    this.cveYear,
    this.cveSeq,
    this.description,
    this.severityWord,
    this.severity,
    this.cvssScore,
    this.cvssVector,
    this.cwe,
    this.publicDate,
    this.fixStatus,
    this.firstFixDate,
    this.lastFixDate,
    this.families = const [],
    this.products = const [],
    this.components = const [],
    this.nodeOsOnly = false,
  });

  /// Throws on a row missing `cve_id`, `title` or a parseable
  /// `vex_modified` (all NOT NULL in the schema); [parseList] skips those.
  /// Everything else is tolerant.
  factory CveRecord.fromJson(Map<String, dynamic> json) {
    final vexModified = _parseTimestamp(json['vex_modified']);
    if (vexModified == null) {
      throw FormatException('bad vex_modified: ${json['vex_modified']}');
    }
    final severityWord = json['severity'] as String?;
    return CveRecord(
      cveId: json['cve_id'] as String,
      cveYear: (json['cve_year'] as num?)?.toInt(),
      cveSeq: (json['cve_seq'] as num?)?.toInt(),
      title: json['title'] as String,
      description: json['description'] as String?,
      severityWord: severityWord,
      severity: severityWord == null ? null : CveSeverity.fromWord(severityWord),
      cvssScore: _parseDouble(json['cvss_score']),
      cvssVector: json['cvss_vector'] as String?,
      cwe: json['cwe'] as String?,
      publicDate: _parseTimestamp(json['public_date']),
      vexModified: vexModified,
      fixStatus: CveFixStatus.fromWire(json['fix_status'] as String?),
      firstFixDate: _parseCalendarDate(json['first_fix_date']),
      lastFixDate: _parseCalendarDate(json['last_fix_date']),
      families: _stringList(json['families']),
      products: _stringList(json['products']),
      components: _stringList(json['components']),
      nodeOsOnly: json['node_os_only'] == true,
    );
  }

  /// Parses raw rows, skipping (and logging) any malformed one so a single
  /// bad row can't discard the whole page. Same pattern as
  /// `OcpVersion.parseList`.
  static List<CveRecord> parseList(List<dynamic> rows) {
    final result = <CveRecord>[];
    for (final row in rows) {
      try {
        result.add(CveRecord.fromJson(row as Map<String, dynamic>));
      } catch (e) {
        debugPrint('CveRecord: skipping malformed row: $e');
      }
    }
    return result;
  }
}

/// `cve_product_status.status`.
enum CveStreamState {
  fixed,
  affected,
  investigating,
  willNotFix;

  /// Exact wire match; anything else is null (the row is then skipped).
  static CveStreamState? fromWire(String? raw) => switch (raw) {
        'fixed' => CveStreamState.fixed,
        'affected' => CveStreamState.affected,
        'investigating' => CveStreamState.investigating,
        'will_not_fix' => CveStreamState.willNotFix,
        _ => null,
      };
}

/// One row of `cve_product_status`: a CVE's status in one
/// (family, product, stream).
class CveStreamStatus {
  final String cveId;

  /// Family display label, as in [CveRecord.families].
  final String family;

  /// The CPE product TOKEN ("openshift", "multicluster_engine"), not a
  /// label. Use [productLabel] for display.
  final String product;

  /// "4.16"; "4" when [majorOnly] (the aggregate of that major's other
  /// versions); "" when the CPE has no version.
  final String stream;
  final bool majorOnly;
  final CveStreamState status;
  final List<String> components;
  final List<String> fixedComponents;

  /// RHSA/RHBA/RHEA ids.
  final List<String> advisories;

  /// Fixed versions, e.g. ["4.16.30"].
  final List<String> fixedIn;

  /// UTC calendar date.
  final DateTime? fixDate;

  const CveStreamStatus({
    required this.cveId,
    required this.family,
    required this.product,
    required this.stream,
    required this.status,
    this.majorOnly = false,
    this.components = const [],
    this.fixedComponents = const [],
    this.advisories = const [],
    this.fixedIn = const [],
    this.fixDate,
  });

  /// Throws on a missing key column or an unknown `status`; [parseList]
  /// skips those rows rather than guessing a status.
  factory CveStreamStatus.fromJson(Map<String, dynamic> json) {
    final status = CveStreamState.fromWire(json['status'] as String?);
    if (status == null) {
      throw FormatException('unknown status: ${json['status']}');
    }
    return CveStreamStatus(
      cveId: json['cve_id'] as String,
      family: json['family'] as String,
      product: json['product'] as String,
      stream: json['stream'] as String,
      majorOnly: json['major_only'] == true,
      status: status,
      components: _stringList(json['components']),
      fixedComponents: _stringList(json['fixed_components']),
      advisories: _stringList(json['advisories']),
      fixedIn: _stringList(json['fixed_in']),
      fixDate: _parseCalendarDate(json['fix_date']),
    );
  }

  static List<CveStreamStatus> parseList(List<dynamic> rows) {
    final result = <CveStreamStatus>[];
    for (final row in rows) {
      try {
        result.add(CveStreamStatus.fromJson(row as Map<String, dynamic>));
      } catch (e) {
        debugPrint('CveStreamStatus: skipping malformed row: $e');
      }
    }
    return result;
  }

  /// Display name of [product]. A token missing from [kCveProductLabels]
  /// (the scraper added a product before the app) shows the raw token
  /// rather than throwing.
  String get productLabel {
    final label = kCveProductLabels[product];
    if (label != null) return label;
    debugPrint('CveStreamStatus: no label for product token "$product"');
    return product;
  }
}

/// Display text for a stream row's version column.
///
/// - A minor stream ("4.16") shows as itself.
/// - An unversioned stream ("") gives '' — the caller shows
///   [CveStreamStatus.productLabel] alone.
/// - A major-only stream ("4") gives "4.x (other versions)" when [siblings]
///   hold a minor stream of the same product and major (so "other" has a
///   referent), else plain "4.x". Same product means the same
///   [CveStreamStatus.productLabel]: some products have two CPE tokens.
///
/// Deliberately differs from Python's `stream_label` in
/// scraper/sources/vex/parser.py, which feeds the measurement report: that
/// one always says "(other versions)" and inlines the product name.
String streamLabel(CveStreamStatus s, Iterable<CveStreamStatus> siblings) {
  if (s.stream.isEmpty) return '';
  if (!s.majorOnly) return s.stream;
  final prefix = '${s.stream}.';
  final hasMinorSibling = siblings.any((o) =>
      !identical(o, s) &&
      !o.majorOnly &&
      o.stream.startsWith(prefix) &&
      o.productLabel == s.productLabel);
  return hasMinorSibling
      ? '${s.stream}.x (other versions)'
      : '${s.stream}.x';
}

/// One row of `rh_advisories`.
class RhAdvisory {
  final String advisoryId;
  final String? title;
  final DateTime? releaseDate;

  /// Raw `versions` jsonb: the scraper's per-stream fixed versions. The
  /// stream rows' [CveStreamStatus.fixedIn] is already derived from it.
  final Map<String, dynamic> versions;

  /// Set when the scraper could not fetch or parse the advisory; such a row
  /// has no usable title or versions.
  final String? fetchError;

  const RhAdvisory({
    required this.advisoryId,
    this.title,
    this.releaseDate,
    this.versions = const {},
    this.fetchError,
  });

  bool get isError => fetchError != null;

  factory RhAdvisory.fromJson(Map<String, dynamic> json) => RhAdvisory(
        advisoryId: json['advisory_id'] as String,
        title: json['title'] as String?,
        releaseDate: _parseTimestamp(json['release_date']),
        versions: json['versions'] is Map
            ? Map<String, dynamic>.from(json['versions'] as Map)
            : const {},
        fetchError: json['fetch_error'] as String?,
      );

  static List<RhAdvisory> parseList(List<dynamic> rows) {
    final result = <RhAdvisory>[];
    for (final row in rows) {
      try {
        result.add(RhAdvisory.fromJson(row as Map<String, dynamic>));
      } catch (e) {
        debugPrint('RhAdvisory: skipping malformed row: $e');
      }
    }
    return result;
  }
}
