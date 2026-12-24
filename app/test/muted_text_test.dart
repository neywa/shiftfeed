// Muted grey is never a text colour: it measures 2.08 to 2.85:1, and small
// text needs 4.5:1. Secondary is the readable grey. This pins secondary's
// contrast on every app surface, and scans lib/ so that a muted use can only
// be added on purpose, with a reason, in [_allowed].
//
// What is actually painted is checked in home_cve_section_test.dart and
// cve_detail_view_test.dart.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/theme/app_theme.dart';

import 'cve_test_support.dart';

/// Every use of the muted grey outside app_theme.dart: file, exact count and
/// why it may stay. None of them is text.
const _allowed = <String, (int, String)>{
  'screens/bookmarks_screen.dart': (1, '64dp empty-state icon'),
  'screens/cve_screen.dart': (1, '48dp empty-state and error icon'),
  'screens/daily_shift_screen.dart': (1, '48dp empty-state icon'),
  'screens/home_screen.dart': (
    4,
    '56dp and 48dp empty-state icons; last fallback of the OCP row icon; '
        'the disabled desktop Refresh icon',
  ),
  'screens/releases_screen.dart': (1, '48dp empty-state and error icon'),
  'screens/versions_screen.dart': (1, '48dp empty-state icon'),
  'widgets/auth_sheet.dart': (1, 'sheet grab handle'),
  'widgets/cve_record_row.dart': (1, 'unknown fix-status ring'),
  'widgets/desktop_search_field.dart': (1, 'icon of the disabled field'),
  'widgets/error_state.dart': (1, '48dp error icon'),
  'widgets/main_app_bar.dart': (1, 'icon of a disabled action'),
  'widgets/paywall_sheet.dart': (1, 'sheet grab handle'),
};

final _muted = RegExp(r'\b(textMutedOf|kTextMuted|kLightTextMuted)\b');

/// A `//` comment: at the start of a line or after whitespace, so the `//`
/// in a url string doesn't hide the code after it.
final _comment = RegExp(r'(^|\s)//.*$', multiLine: true);

void main() {
  test('secondary is at least 4.5:1 on every surface, in both themes', () {
    for (final (name, text, surfaces) in [
      ('dark', kTextSecondary, [kBg, kSurface, kSurface2]),
      (
        'light',
        kLightTextSecondary,
        [kLightBg, kLightSurface, kLightSurface2],
      ),
    ]) {
      final ratios = [for (final s in surfaces) contrast(text, s)];
      // ignore: avoid_print
      print(
        '$name secondary on bg / surface / surface2: '
        '${ratios.map((r) => r.toStringAsFixed(2)).join(' / ')}',
      );
      for (final r in ratios) {
        expect(r, greaterThanOrEqualTo(4.5), reason: name);
      }
    }
  });

  test('muted is used only where it is allowed, and never for text', () {
    final found = <String, int>{};
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final code = f.readAsStringSync().replaceAll(_comment, '');
      final count = _muted.allMatches(code).length;
      if (count > 0) found[f.path.replaceFirst('lib/', '')] = count;
    }
    // The definitions themselves. Without them the scan read nothing.
    expect(
      found.remove('theme/app_theme.dart'),
      isNotNull,
      reason: 'the scan found no muted colour at all: is it broken?',
    );
    expect(
      found,
      {for (final MapEntry(:key, :value) in _allowed.entries) key: value.$1},
      reason:
          'Text and small icons use textSecondaryOf. For a use that may '
          'be muted (see textMutedOf), update _allowed with its reason.',
    );
  });
}
