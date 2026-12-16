import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mirushin/features/mirushin_id/data/id_session_store.dart'
    if (dart.library.js_interop) 'package:mirushin/features/mirushin_id/data/id_session_store_web.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const origin = 'https://fixture.invalid';
  final project = sha256.convert(utf8.encode(origin)).toString();
  const store = IdSessionStore();

  Map<String, Object> session(String token, {bool expired = false}) {
    final expiry =
        DateTime.now().millisecondsSinceEpoch ~/ 1000 + (expired ? -300 : 3600);
    final payload = base64Url
        .encode(utf8.encode(jsonEncode({'exp': expiry, 'sub': 'fixture'})))
        .replaceAll('=', '');
    return {
      'access_token': 'e30.$payload.fixture',
      'token_type': 'bearer',
      'expires_in': 3600,
      'refresh_token': token,
      'provider_token': 'discard-me',
      'provider_refresh_token': 'discard-me',
      'user': {
        'id': 'fixture',
        'aud': 'authenticated',
        'created_at': '2026-01-01T00:00:00Z',
        'user_metadata': {'name': 'Тест 新'},
      },
    };
  }

  MirushinIdClient client({
    String url = origin,
    void Function(http.Request)? onRequest,
  }) => MirushinIdClient(
    MirushinIdConfig(url: url, publishableKey: 'sb_publishable_fixture'),
    transport: MockClient((request) async {
      onRequest?.call(request);
      if (request.url.path.endsWith('/logout')) return http.Response('', 204);
      return http.Response.bytes(
        utf8.encode(jsonEncode(session('rotated'))),
        200,
        headers: {'Content-Type': 'application/json'},
      );
    }),
  );

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    await store.write(project, null);
  });
  tearDown(() => store.write(project, null));

  test(
    'ID survives a new client and never persists Google credentials',
    () async {
      final first = client();
      await first.auth.recoverSession(jsonEncode(session('test')));
      await first.saveSession();
      await first.dispose();
      final saved = jsonDecode((await store.read(project))!) as Map;
      expect(saved.containsKey('provider_token'), isFalse);
      expect(saved.containsKey('provider_refresh_token'), isFalse);

      final other = client(url: 'https://other.invalid');
      await other.restore();
      expect(other.user, isNull);
      await other.dispose();
      final next = client();
      await next.restore();
      expect(next.user?.userMetadata?['name'], 'Тест 新');
      await next.auth.signOut();
      await next.saveSession();
      await next.dispose();
      expect(await store.read(project), isNull);
      final reopened = client();
      await reopened.restore();
      expect(reopened.user, isNull);
      await reopened.dispose();
    },
  );

  test('expired ID session is refreshed and a queued sign-out wins', () async {
    await store.write(project, jsonEncode(session('original', expired: true)));
    final requests = <http.Request>[];
    final app = client(onRequest: requests.add);
    await app.restore();
    expect(requests.single.url.queryParameters['grant_type'], 'refresh_token');
    expect(app.auth.currentSession?.refreshToken, 'rotated');
    final writing = app.saveSession();
    await app.auth.signOut();
    await Future.wait([writing, app.saveSession()]);
    expect(await store.read(project), isNull);
    await app.dispose();
  });
}
