// Pins the About screen's contact row: the address is visible, a tap opens a
// mailto: Uri, and a failed launch (false or a throw) or a long-press copies
// the address instead, so the tap is never a silent no-op.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shiftfeed/screens/about_screen.dart';

const _snackText = 'Email address copied to clipboard';

/// Records every `Clipboard.setData` text. Other platform calls return null.
List<String> _mockClipboard(WidgetTester tester) {
  final copied = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      copied.add((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return copied;
}

/// A fake [MailLauncher] that records its calls and answers with [result].
class _FakeLauncher {
  final Future<bool> Function() result;
  final calls = <Uri>[];
  _FakeLauncher(this.result);

  Future<bool> call(Uri uri) {
    calls.add(uri);
    return result();
  }
}

Future<void> _pumpTile(WidgetTester tester, _FakeLauncher launcher) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: ContactTile(launcher: launcher.call)),
    ),
  );
}

void main() {
  testWidgets('shows the address, title and mail icon', (tester) async {
    await _pumpTile(tester, _FakeLauncher(() async => true));

    expect(find.text('neywa@neywa.studio'), findsOneWidget);
    expect(find.text('Contact'), findsOneWidget);
    expect(find.byIcon(Icons.mail_outline), findsOneWidget);
  });

  testWidgets('tap launches mailto: once; success copies nothing', (
    tester,
  ) async {
    final copied = _mockClipboard(tester);
    final launcher = _FakeLauncher(() async => true);
    await _pumpTile(tester, launcher);

    await tester.tap(find.byType(ContactTile));
    await tester.pumpAndSettle();

    expect(launcher.calls, hasLength(1));
    expect(launcher.calls.single.scheme, 'mailto');
    expect(launcher.calls.single.path, 'neywa@neywa.studio');
    expect(copied, isEmpty);
    expect(find.text(_snackText), findsNothing);
  });

  testWidgets('launcher returning false copies the address', (tester) async {
    final copied = _mockClipboard(tester);
    final launcher = _FakeLauncher(() async => false);
    await _pumpTile(tester, launcher);

    await tester.tap(find.byType(ContactTile));
    await tester.pump();
    await tester.pump();

    expect(launcher.calls, hasLength(1));
    expect(copied, ['neywa@neywa.studio']);
    expect(find.text(_snackText), findsOneWidget);
  });

  testWidgets('launcher throwing copies the address, no uncaught error', (
    tester,
  ) async {
    final copied = _mockClipboard(tester);
    final launcher = _FakeLauncher(
      () async => throw PlatformException(code: 'ACTIVITY_NOT_FOUND'),
    );
    await _pumpTile(tester, launcher);

    await tester.tap(find.byType(ContactTile));
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(launcher.calls, hasLength(1));
    expect(copied, ['neywa@neywa.studio']);
    expect(find.text(_snackText), findsOneWidget);
  });

  testWidgets('long-press copies without launching', (tester) async {
    final copied = _mockClipboard(tester);
    final launcher = _FakeLauncher(() async => true);
    await _pumpTile(tester, launcher);

    await tester.longPress(find.byType(ContactTile));
    await tester.pump();
    await tester.pump();

    expect(launcher.calls, isEmpty);
    expect(copied, ['neywa@neywa.studio']);
    expect(find.text(_snackText), findsOneWidget);
  });

  testWidgets('AboutScreen puts the contact row last in the Links card', (
    tester,
  ) async {
    // PackageInfo is mocked; EntitlementService returns no RevenueCat id off
    // Android/iOS, so that card collapses without touching a plugin.
    PackageInfo.setMockInitialValues(
      appName: 'ShiftFeed',
      packageName: 'studio.neywa.shiftfeed',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    await tester.pumpWidget(const MaterialApp(home: AboutScreen()));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.byType(ContactTile), 100);
    final card = find.ancestor(
      of: find.byType(ContactTile),
      matching: find.byType(Card),
    );
    expect(card, findsOneWidget);
    final sourceCode = find.descendant(
      of: card,
      matching: find.text('Source Code'),
    );
    expect(sourceCode, findsOneWidget);

    final tiles = tester
        .widgetList<ListTile>(
          find.descendant(of: card, matching: find.byType(ListTile)),
        )
        .toList();
    expect(tiles.last.title, isA<Text>());
    expect((tiles.last.title! as Text).data, 'Contact');
    expect(
      tester.getTopLeft(find.byType(ContactTile)).dy,
      greaterThan(tester.getTopLeft(sourceCode).dy),
    );
  });
}
