import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mirushin/features/mirushin_id/data/auth_attempt.dart';

void main() {
  test('late auth body cannot install a session after cancel', () async {
    final received = Completer<void>();
    final response = Completer<http.Response>();
    final transport = AccountHttpClient(
      MockClient((request) async {
        if (request.url.path == '/rest/v1/rpc') return http.Response('{}', 200);
        received.complete();
        return response.future;
      }),
    );
    addTearDown(transport.close);
    final attempt = AuthAttempt();
    var installed = false;
    final request = attempt.run(() async {
      await transport.post(Uri.https('example.invalid', '/auth/v1/token'));
      installed = true;
    });
    await received.future;
    final cancelled = expectLater(request, throwsA(isA<AuthCancelled>()));
    attempt.cancel();
    attempt.cancel();
    await cancelled;
    response.complete(http.Response('{}', 200));
    await pumpEventQueue();
    expect(installed, isFalse);
    expect(
      (await transport.post(
        Uri.https('example.invalid', '/rest/v1/rpc'),
      )).statusCode,
      200,
    );
  });
  test('leaving the form does not interrupt an in-flight logout', () async {
    final attempt = AuthAttempt();
    final started = Completer<http.BaseRequest>();
    final reply = Completer<http.Response>();
    final transport = AccountHttpClient(
      MockClient((request) {
        started.complete(request);
        return reply.future;
      }),
    );
    addTearDown(transport.close);
    final logout = Completer<int>();
    final pending = attempt.run(() async {
      final result = await transport.post(
        Uri.https('example.invalid', '/auth/v1/logout'),
      );
      logout.complete(result.statusCode);
    });
    await started.future;
    final done = expectLater(pending, throwsA(isA<AuthCancelled>()));
    attempt.cancel();
    await done;
    reply.complete(http.Response('', 204));
    expect(await logout.future.timeout(const Duration(seconds: 2)), 204);
  });
  test('cancel before sending blocks only the retired attempt', () async {
    int sent = 0;
    final transport = AccountHttpClient(
      MockClient((request) async {
        sent++;
        return http.Response('{}', 200);
      }),
    );
    addTearDown(transport.close);
    final old = AuthAttempt()..cancel();
    Future<http.Response> token() =>
        transport.post(Uri.https('example.invalid', '/auth/v1/token'));
    await expectLater(old.run(token), throwsA(isA<AuthCancelled>()));
    expect(sent, 0);
    expect((await AuthAttempt().run(token)).statusCode, 200);
    expect(sent, 1);
  });
}
