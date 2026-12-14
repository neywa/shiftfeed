// The OCP versions screen's reload on revisit. Supabase runs against a fake
// HTTP client, as in article_repository_query_test.dart.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftfeed/screens/versions_screen.dart';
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

  late DateTime clock;

  setUp(() {
    clock = DateTime.utc(2026, 12, 14, 12);
    fake.requests.clear();
    fake.status = 200;
    fake.body = jsonEncode([
      {
        'id': 'row-4.21',
        'minor_version': '4.21',
        'latest_stable': '4.21.45',
        'updated_at': '2026-12-08T00:00:00Z',
      },
    ]);
  });

  Future<void> show(WidgetTester tester, {required bool active}) async {
    await tester.pumpWidget(
      host(VersionsScreen(isActive: active, now: () => clock)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> revisit(WidgetTester tester, Duration away) async {
    await show(tester, active: false);
    clock = clock.add(away);
    await show(tester, active: true);
  }

  testWidgets('a revisit after 11 min reloads', (tester) async {
    await show(tester, active: true);
    expect(fake.requests, hasLength(1));
    fake.body = fake.body.replaceAll('4.21.45', '4.21.46');
    await revisit(tester, const Duration(minutes: 11));
    expect(fake.requests, hasLength(2));
    expect(find.textContaining('4.21.46', findRichText: true), findsWidgets);
  });

  testWidgets('a revisit after 5 min does not', (tester) async {
    await show(tester, active: true);
    await revisit(tester, const Duration(minutes: 5));
    expect(fake.requests, hasLength(1));
  });

  testWidgets('an empty load is retried on any revisit', (tester) async {
    fake.body = '[]';
    await show(tester, active: true);
    await revisit(tester, Duration.zero);
    expect(fake.requests, hasLength(2));
  });
}
