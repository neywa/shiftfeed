// Submit a Link as a kept-alive desktop section: a revisit after a success
// starts over, a half-typed form survives. Supabase runs against a fake HTTP
// client, so nothing is submitted anywhere.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/screens/submit_screen.dart';
import 'package:shiftfeed/theme/app_theme.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'cve_test_support.dart';

/// Answers every request with [status] / [body] and records it.
class _FakeHttp extends http.BaseClient {
  final List<http.BaseRequest> requests = [];
  int status = 200;
  String body = '[]';

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
  }
}

void main() {
  final fake = _FakeHttp();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://localhost',
      anonKey: 'anon-key',
      httpClient: fake,
      authOptions: FlutterAuthClientOptions(
        localStorage: const EmptyLocalStorage(),
        detectSessionInUri: false,
        autoRefreshToken: false,
      ),
    );
  });

  setUp(() {
    fake.requests.clear();
    fake.status = 201;
    fake.body = '';
  });

  Future<void> show(WidgetTester tester, {required bool active}) async {
    await tester.pumpWidget(host(SubmitScreen(isActive: active)));
    await tester.pumpAndSettle();
  }

  Future<void> revisit(WidgetTester tester) async {
    await show(tester, active: false);
    await show(tester, active: true);
  }

  Future<void> type(WidgetTester tester) async {
    await tester.enterText(
      find.byType(TextField).first,
      'https://example.com/post',
    );
    await tester.enterText(find.byType(TextField).last, 'A title');
  }

  List<String> fields(WidgetTester tester) => [
    for (final f in tester.widgetList<TextField>(find.byType(TextField)))
      f.controller!.text,
  ];

  Future<void> submit(WidgetTester tester) async {
    await tester.tap(find.text('Submit for Review'));
    await tester.pumpAndSettle();
  }

  testWidgets('after a success, a revisit shows an empty form', (
    tester,
  ) async {
    setSurface(tester, 1040, heightDp: 900);
    await show(tester, active: true);
    await type(tester);
    await submit(tester);
    expect(fake.requests.single.url.path, endsWith('/submissions'));
    expect(find.text('Link submitted!'), findsOneWidget);

    await revisit(tester);
    expect(find.text('Link submitted!'), findsNothing);
    expect(fields(tester), ['', '']);
  });

  testWidgets('typed but unsubmitted text is kept', (tester) async {
    setSurface(tester, 1040, heightDp: 900);
    await show(tester, active: true);
    await type(tester);
    await revisit(tester);
    expect(fields(tester), ['https://example.com/post', 'A title']);
    expect(fake.requests, isEmpty);
  });

  testWidgets('a failed submit keeps the text and the error', (tester) async {
    setSurface(tester, 1040, heightDp: 900);
    fake.status = 409;
    fake.body = jsonEncode({'code': '23505', 'message': 'duplicate'});
    await show(tester, active: true);
    await type(tester);
    await submit(tester);
    await revisit(tester);
    expect(fields(tester), ['https://example.com/post', 'A title']);
    expect(find.text('This URL has already been submitted.'), findsOneWidget);
  });

  for (final theme in [appTheme(), lightTheme()]) {
    final name = theme.brightness.name;

    testWidgets('the error message is at least 4.5:1 ($name)', (tester) async {
      setSurface(tester, 1040, heightDp: 900);
      await tester.pumpWidget(host(const SubmitScreen(), theme: theme));
      await tester.pumpAndSettle();
      // An empty URL is refused before any request.
      await submit(tester);
      expect(fake.requests, isEmpty);

      final message = find.text('Please enter a URL');
      final context = tester.element(message);
      final color = tester.widget<Text>(message).style!.color!;
      final box = find.ancestor(of: message, matching: find.byType(Container));
      final deco =
          tester.widget<Container>(box.first).decoration! as BoxDecoration;
      final page = tester
          .widget<Scaffold>(find.byType(Scaffold))
          .backgroundColor!;
      final background = Color.alphaBlend(deco.color!, page);

      final before = contrast(Colors.red, background);
      final after = contrast(color, background);
      // ignore: avoid_print
      print(
        '$name: Colors.red ${before.toStringAsFixed(2)} -> '
        'message ${after.toStringAsFixed(2)}',
      );
      expect(after, greaterThanOrEqualTo(4.5));
      expect(color, accentTextOf(context, Colors.red));

      // Only the text changes: the box and the icon keep the raw red.
      expect(page, bgOf(context));
      expect(deco.color, Colors.red.withValues(alpha: 0.1));
      expect(
        deco.border,
        Border.all(color: Colors.red.withValues(alpha: 0.3)),
      );
      final icon = tester.widget<Icon>(find.byIcon(Icons.error_outline));
      expect(icon.color, Colors.red);
    });
  }
}
