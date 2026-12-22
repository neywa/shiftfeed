// Pins SourceIcon: a mapped source draws its own file, an unmapped one a
// neutral RSS icon (never another company's logo), both exactly
// size x size in both themes, and every mapped file exists on disk.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:shiftfeed/utils/favicons.dart';
import 'package:shiftfeed/widgets/source_icon.dart';

String? _assetOf(WidgetTester tester) {
  final images = tester.widgetList<Image>(find.byType(Image));
  if (images.isEmpty) return null;
  final provider = images.single.image;
  return provider is AssetImage ? provider.assetName : '$provider';
}

void main() {
  final themes = {'dark': appTheme(), 'light': lightTheme()};

  Future<void> pump(
    WidgetTester tester,
    String source, {
    required ThemeData theme,
    double size = 20,
    double radius = 4,
  }) {
    return tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Center(
            child: SourceIcon(source, size: size, radius: radius),
          ),
        ),
      ),
    );
  }

  group('which icon', () {
    for (final (source, file) in [
      ('Kubernetes Blog', 'assets/favicons/kubernetes.png'),
      ('Aqua Security', 'assets/favicons/aquasec.png'),
      ('OCP Versions', 'assets/favicons/redhat.png'),
      ('Red Hat Operator Life Cycles', 'assets/favicons/redhat.png'),
    ]) {
      testWidgets('$source draws $file', (tester) async {
        await pump(tester, source, theme: appTheme());
        expect(_assetOf(tester), file);
        expect(find.byKey(const ValueKey('source-icon-neutral')), findsNothing);
      });
    }

    testWidgets('an unknown source draws the neutral icon and no image', (
      tester,
    ) async {
      expect(faviconAsset('My Blog'), isNull);
      await pump(tester, 'My Blog', theme: appTheme());
      expect(find.byType(Image), findsNothing);
      expect(find.byIcon(Icons.rss_feed), findsOneWidget);
    });

    testWidgets('the neutral icon is textSecondaryOf in both themes', (
      tester,
    ) async {
      for (final (theme, colour) in [
        (appTheme(), kTextSecondary),
        (lightTheme(), kLightTextSecondary),
      ]) {
        await pump(tester, 'My Blog', theme: theme);
        // MaterialApp animates a theme change: let it finish.
        await tester.pumpAndSettle();
        expect(tester.widget<Icon>(find.byType(Icon)).color, colour);
      }
    });
  });

  group('exactly size x size', () {
    for (final MapEntry(key: name, value: theme) in themes.entries) {
      for (final (size, radius) in [(16.0, 3.0), (20.0, 4.0)]) {
        for (final source in ['Aqua Security', 'My Blog']) {
          testWidgets('$source at $size, $name', (tester) async {
            await pump(
              tester,
              source,
              theme: theme,
              size: size,
              radius: radius,
            );
            expect(tester.getSize(find.byType(SourceIcon)), Size(size, size));
            final drawn = source == 'My Blog'
                ? find.byIcon(Icons.rss_feed)
                : find.byType(Image);
            expect(tester.getSize(drawn), Size(size, size));
          });
        }
      }
    }
  });

  testWidgets('decorative: no semantics of its own', (tester) async {
    final handle = tester.ensureSemantics();
    for (final source in ['Aqua Security', 'My Blog']) {
      await pump(tester, source, theme: appTheme());
      expect(
        tester.getSemantics(find.byType(SourceIcon)).label,
        isEmpty,
        reason: source,
      );
    }
    handle.dispose();
  });

  test('every file named in the map exists on disk', () {
    final files = faviconAssets.toSet();
    expect(files, isNotEmpty);
    for (final file in files) {
      expect(File(file).existsSync(), isTrue, reason: file);
    }
  });
}
