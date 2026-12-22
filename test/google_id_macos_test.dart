import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mirushin/features/mirushin_id/data/auth_attempt.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';
import 'package:supabase/supabase.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
    group(platform.name, () => googleSessionTests(platform));
  }
}

void googleSessionTests(TargetPlatform platform) {
  const channel = MethodChannel('mirushin/id_challenge');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late MirushinIdClient client;
  late List<http.Request> requests;
  late Completer<Uri> started;
  late Completer<String> response;
  late List<String> cancelled;
  setUp(() {
    debugDefaultTargetPlatformOverride = platform;
    requests = [];
    started = Completer();
    response = Completer();
    cancelled = [];
    client = MirushinIdClient(
      const MirushinIdConfig(
        url: 'https://staging.fixture.example.com',
        publishableKey: 'sb_publishable_fixture',
        captchaPage: 'https://staging.fixture.example.com/challenge',
        googleEnabled: true,
        environment: 'staging',
      ),
      transport: MockClient((req) async {
        requests.add(req);
        return http.Response(
          '{"error":"invalid_grant","message":"fixture"}',
          400,
          headers: {'Content-Type': 'application/json'},
        );
      }),
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cancel') {
        cancelled.add(call.arguments as String);
        return null;
      }
      expect(call.method, 'google');
      started.complete(Uri.parse(call.arguments as String));
      return response.future;
    });
  });
  tearDown(() async {
    await client.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });
  test(
    'Google system session exchanges its own code exactly once with PKCE and identity scopes',
    () async {
      final login = client.startGoogle();
      final auth = await started.future;
      final params = auth.queryParameters;
      expect(params['scopes'], 'openid email');
      expect(params['provider'], 'google');
      expect(params['prompt'], 'select_account');
      expect(params['code_challenge_method'], 's256');
      final redirect = params['redirect_to']!;
      expect(redirect, startsWith('mirushin://id-auth/callback?attempt='));
      await client.handleLink(Uri.parse('$redirect&code=external-ignored'));
      expect(requests, isEmpty);
      final result = expectLater(login, throwsA(isA<AuthException>()));
      response.complete('$redirect&code=system-fixture');
      await result;
      await client.handleLink(Uri.parse('$redirect&code=system-fixture'));
      final exchange = requests.single;
      expect(exchange.url.path, '/auth/v1/token');
      expect(exchange.url.queryParameters['grant_type'], 'pkce');
      final body = jsonDecode(exchange.body);
      expect(body['auth_code'], 'system-fixture');
      final digest = sha256.convert(
        utf8.encode(body['code_verifier'] as String),
      );
      expect(
        base64Url.encode(digest.bytes).replaceAll('=', ''),
        params['code_challenge'],
      );
    },
  );
  test(
    'real hosted PKCE trailing empty fragment is not a token payload',
    () async {
      final login = client.startGoogle();
      final redirect = (await started.future).queryParameters['redirect_to']!;
      final done = expectLater(login, throwsA(isA<AuthException>()));
      response.complete('$redirect&code=system-fixture#');
      await done;
      expect(jsonDecode(requests.single.body)['auth_code'], 'system-fixture');
    },
  );
  test('dismissing the system sheet allows a fresh Google sign-in', () async {
    final first = client.startGoogle();
    final oldRedirect = (await started.future).queryParameters['redirect_to'];
    final dismissed = expectLater(first, throwsA(isA<AuthCancelled>()));
    response.completeError(PlatformException(code: 'challenge_canceled'));
    await dismissed;
    expect(requests, isEmpty);

    started = Completer();
    response = Completer();
    final retry = client.startGoogle();
    final redirect = (await started.future).queryParameters['redirect_to'];
    expect(redirect, isNot(oldRedirect));
    final done = expectLater(retry, throwsA(isA<AuthException>()));
    response.complete('$redirect&code=fresh-fixture');
    await done;
    expect(jsonDecode(requests.single.body)['auth_code'], 'fresh-fixture');
  });
  test(
    'explicit cancellation targets only the pending system window and blocks late returns',
    () async {
      final login = client.startGoogle();
      final redirect = (await started.future).queryParameters['redirect_to']!;
      await expectLater(client.startGoogle(), throwsStateError);
      await expectLater(client.getCaptchaToken(), throwsStateError);
      final result = expectLater(login, throwsA(isA<AuthCancelled>()));
      client.cancelBrowser();
      await result;
      response.complete('$redirect&code=old-fixture');
      await Future<void>.delayed(Duration.zero);
      expect(cancelled, [Uri.parse(redirect).queryParameters['attempt']]);
      expect(requests, isEmpty);
    },
  );
  test(
    'deadline releases the native session and rejects stale callbacks on retry',
    () async {
      client.googleTimeout = const Duration(milliseconds: 120);
      final oldResponse = response;
      final old = client.startGoogle();
      final redirect = (await started.future).queryParameters['redirect_to']!;
      await expectLater(old, throwsA(isA<AccountDeadline>()));
      expect(cancelled, [Uri.parse(redirect).queryParameters['attempt']]);
      started = Completer();
      response = Completer();
      client.googleTimeout = const Duration(minutes: 5);
      final fresh = client.startGoogle();
      final freshRedirect =
          (await started.future).queryParameters['redirect_to']!;
      expect(freshRedirect, isNot(redirect));
      oldResponse.complete('$redirect&code=expired-fixture');
      await pumpEventQueue();
      expect(requests, isEmpty);
      final done = expectLater(fresh, throwsA(isA<AuthCancelled>()));
      client.cancelBrowser();
      await done;
    },
  );
  test(
    'denied, mismatched and duplicate native responses cannot install a session',
    () async {
      for (final suffix in [
        '&error=access_denied',
        '&code=fixture-code&attempt=another',
        '&code=fixture-code#token',
        '&code=fixture-code&code=fixture-two',
      ]) {
        started = Completer();
        response = Completer();
        final login = client.startGoogle();
        final redirect = (await started.future).queryParameters['redirect_to']!;
        final result = expectLater(
          login,
          suffix.startsWith('&error')
              ? throwsA(isA<AuthCancelled>())
              : throwsStateError,
        );
        response.complete('$redirect$suffix');
        await result;
      }
      expect(requests, isEmpty);
    },
  );
  test(
    'bound provider refusals and invalid returns have safe distinct reasons and never exchange',
    () async {
      for (final entry in {
        // Supabase Auth redirectErrors appends an empty sb marker.
        '&error=access_denied&error_code=signup_disabled&error_description=Signups+not+allowed#error=access_denied&error_code=signup_disabled&error_description=Signups+not+allowed&sb=':
            ReturnIssue.signupClosed,
        '#error=access_denied&error_code=user_banned&sb=':
            ReturnIssue.providerRejected,
        '#error=server_error&error_code=flow_state_expired&sb=':
            ReturnIssue.expired,
        '&code=fixture-code#sb=': ReturnIssue.fragment,
        '#sb=': ReturnIssue.fragment,
        '#error=server_error&sb=private': ReturnIssue.fragment,
        '#error=access_denied&sb=&sb=': ReturnIssue.fragment,
        '#error=access_denied&sb=&access_token=private': ReturnIssue.fragment,
        '&error=access_denied#error=server_error&sb=': ReturnIssue.mixedResult,
        '&error=access_denied&error_code=signup_disabled&error_description=private%20text#error=access_denied&error_code=signup_disabled':
            ReturnIssue.signupClosed,
        '#error=server_error&error_code=signup_disabled':
            ReturnIssue.signupClosed,
        '&error=server_error&error_code=provider_email_needs_verification':
            ReturnIssue.providerRejected,
        '&code=fixture-code#error=signup_disabled': ReturnIssue.fragment,
        '&code=fixture-code&attempt=other': ReturnIssue.repeatedAttempt,
        '&code=fixture-code&error=access_denied': ReturnIssue.mixedResult,
        '&code=fixture-code&code=fixture-code': ReturnIssue.duplicateCode,
        '&code=fixture-code&extra=private': ReturnIssue.unexpectedField,
        '&code=short': ReturnIssue.codeFormat,
        '#access_token=private': ReturnIssue.fragment,
      }.entries) {
        started = Completer();
        response = Completer();
        final login = client.startGoogle();
        final redirect = (await started.future).queryParameters['redirect_to']!;
        final done = expectLater(
          login,
          throwsA(
            isA<AccountReturnError>()
                .having((e) => e.issue, 'reason', entry.value)
                .having(
                  (e) => e.toString(),
                  'redacted',
                  isNot(contains('private')),
                ),
          ),
        );
        response.complete('$redirect${entry.key}');
        await done;
        expect(requests, isEmpty);
      }
    },
  );
  test(
    'closed staging service stops registration before opening the browser',
    () async {
      final requests = <http.Request>[];
      final client = MirushinIdClient(
        const MirushinIdConfig(
          environment: 'staging',
          registrationEnabled: true,
          url: 'https://staging.fixture.example.com',
          publishableKey: 'sb_publishable_fixture',
          captchaPage: 'https://challenge.fixture.example.com/verify',
        ),
        transport: MockClient((request) async {
          requests.add(request);
          return http.Response(
            '{"disable_signup":true,"external":{"email":true}}',
            200,
          );
        }),
      );
      addTearDown(client.dispose);
      await expectLater(
        client.checkRegistration(),
        throwsA(
          isA<AuthException>().having((e) => e.code, 'code', 'signup_disabled'),
        ),
      );
      expect(requests.single.url.path, '/auth/v1/settings');
      expect(requests.single.method, 'GET');
      expect(requests.single.body, isEmpty);
      expect(requests.single.followRedirects, isFalse);
    },
  );
}
