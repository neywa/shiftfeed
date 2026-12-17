import 'package:flutter/foundation.dart';

/// What a valid CVE id search term may contain: digits and hyphens only.
///
/// That is also why the term needs no LIKE escaping: `%`, `_` and `\` are
/// all refused, so it can be put inside an `ilike` pattern as it is.
final RegExp kCveIdTermPattern = RegExp(r'^[0-9-]+$');

enum CveIdQueryKind { empty, valid, invalid }

/// A user's CVE number search, parsed. Pure, so the screen and its tests
/// agree on what "2026 1234" or a pasted "CVE-2026-12345" means.
@immutable
class CveIdQuery {
  final CveIdQueryKind kind;

  /// The normalised term, set only when [kind] is [CveIdQueryKind.valid].
  final String? term;

  const CveIdQuery.empty() : kind = CveIdQueryKind.empty, term = null;
  const CveIdQuery.valid(String this.term) : kind = CveIdQueryKind.valid;
  const CveIdQuery.invalid() : kind = CveIdQueryKind.invalid, term = null;

  bool get isEmpty => kind == CveIdQueryKind.empty;
  bool get isValid => kind == CveIdQueryKind.valid;
  bool get isInvalid => kind == CveIdQueryKind.invalid;

  /// Trim, upper-case, turn each whitespace run into one `-`, then strip a
  /// leading `CVE` and then one leading `-`. Nothing left is empty; digits
  /// and hyphens are valid; anything else is invalid.
  static CveIdQuery parse(String raw) {
    var s = raw.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '-');
    if (s.startsWith('CVE')) s = s.substring(3);
    if (s.startsWith('-')) s = s.substring(1);
    if (s.isEmpty) return const CveIdQuery.empty();
    if (kCveIdTermPattern.hasMatch(s)) return CveIdQuery.valid(s);
    return const CveIdQuery.invalid();
  }

  @override
  bool operator ==(Object other) =>
      other is CveIdQuery && other.kind == kind && other.term == term;

  @override
  int get hashCode => Object.hash(kind, term);

  @override
  String toString() => 'CveIdQuery(${kind.name}${term == null ? '' : ', $term'})';
}
