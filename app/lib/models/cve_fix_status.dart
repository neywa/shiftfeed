import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Overall fix state of a CVE across every in-scope stream, as stored in
/// `cve_records.fix_status`.
///
/// **The three wire strings are a cross-language paired contract.** They are
/// produced by `rollup()` in scraper/sources/vex/parser.py (its `Rollup`
/// literal type) and enforced by the phase9 check constraint
/// `fix_status in ('none','partial','full')`. app/ and scraper/ never import
/// from each other, so
/// `scraper/tests/test_vex_parser.py::TestDartFixStatusContract` parses THIS
/// file's source text and fails if either side changes alone. Keep each
/// `case 'word':` in [fromWire] on its own line, and each `=> 'word'` in
/// [wire] likewise: that parser reads them.
enum CveFixStatus {
  none,
  partial,
  full;

  /// Values already reported by [fromWire], so a bad value logs once rather
  /// than once per row of every page.
  static final Set<String> _warned = <String>{};

  /// Parses the stored wire string. Exact match only: anything else
  /// (including null or a different case) returns null and is logged once.
  /// Never guesses: a wrong guess would show an unfixed CVE as fixed.
  static CveFixStatus? fromWire(String? raw) {
    switch (raw) {
      case 'none':
        return CveFixStatus.none;
      case 'partial':
        return CveFixStatus.partial;
      case 'full':
        return CveFixStatus.full;
    }
    final key = raw ?? '<null>';
    if (_warned.add(key)) {
      debugPrint('CveFixStatus: unknown fix_status "$key", ignored');
    }
    return null;
  }

  /// The string stored in `cve_records.fix_status`.
  String get wire => switch (this) {
        CveFixStatus.none => 'none',
        CveFixStatus.partial => 'partial',
        CveFixStatus.full => 'full',
      };

  String get label => switch (this) {
        CveFixStatus.none => 'Not fixed',
        CveFixStatus.partial => 'Partially fixed',
        CveFixStatus.full => 'Fixed',
      };

  /// Status colour for the current theme. Each colour reaches at least 3:1
  /// (WCAG non-text contrast) against [surfaceOf] in its own theme; the
  /// bright dark-theme hues would fail on the light surface and vice versa,
  /// hence two palettes. `test/cve_fix_status_test.dart` measures this.
  ///
  /// Measured: light on #F5F5F5 red 5.16, amber 4.29, green 4.70;
  /// dark on #1A1A1A red 5.75, amber 9.52, green 9.75.
  Color colorOf(BuildContext context) {
    final dark = isDark(context);
    return switch (this) {
      CveFixStatus.none =>
        dark ? const Color(0xFFFF5C5C) : const Color(0xFFC62828),
      CveFixStatus.partial =>
        dark ? const Color(0xFFFFB020) : const Color(0xFFB25E00),
      CveFixStatus.full =>
        dark ? const Color(0xFF3DDC84) : const Color(0xFF2E7D32),
    };
  }

  /// Fill for a SELECTED fix-status pill, whose label and dot then take
  /// `onAccent` of it. Differs from [colorOf] for one case only: dark-theme
  /// "Not fixed". Its [colorOf] red #FF5C5C is bright enough for 3:1 against
  /// the dark surface (an unselected dot needs that), but white text on it
  /// is only 3.03:1. So the selected fill borrows the light theme's #C62828,
  /// 5.62:1 with white. The rest keep [colorOf]; measured text-on-fill:
  /// dark partial 11.48, full 11.77; light none 5.62, partial 4.67,
  /// full 5.13. `test/cve_filter_panel_test.dart` asserts >= 4.5 for all six.
  Color selectedFillOf(BuildContext context) => switch (this) {
        CveFixStatus.none => const Color(0xFFC62828),
        _ => colorOf(context),
      };
}
