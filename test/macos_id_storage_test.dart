@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mirushin/core/security/app_secure_storage.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';
import 'package:package_info_plus/package_info_plus.dart';

String _session() {
  final expiry = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
  final payload = base64Url
      .encode(utf8.encode(jsonEncode({'exp': expiry, 'sub': 'fixture'})))
      .replaceAll('=', '');
  return jsonEncode({
    'access_token': 'e30.$payload.fixture',
    'token_type': 'bearer',
    'refresh_token': 'fixture',
    'user': {
      'id': 'fixture',
      'aud': 'authenticated',
      'created_at': '2026-01-01T00:00:00Z',
    },
  });
}

void main() {
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const delay = Duration(seconds: 15);
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);

  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late MirushinIdClient account;
  late List<String> operations;
  late String? value;
  late bool disposed;

  setUp(() {
    operations = [];
    value = _session();
    disposed = false;
    PackageInfo.setMockInitialValues(
      appName: 'Fixture',
      packageName: 'fixture.test',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      operations.add(call.method);
      await Future<void>.delayed(delay);
      if (call.method == 'read') return value;
      value = (call.arguments as Map)['value'] as String?;
      return null;
    });
    // Supabase creates a JSON isolate, so set up and dispose outside fake time.
    account = MirushinIdClient(
      const MirushinIdConfig(
        url: 'https://staging.fixture.example.com',
        publishableKey: 'sb_publishable_fixture',
        environment: 'staging',
        captchaPage: 'https://staging.fixture.example.com/challenge',
        registrationEnabled: true,
      ),
      transport: MockClient((request) async {
        if (request.url.path == '/auth/v1/logout') {
          return http.Response('', 204);
        }
        if (request.url.path != '/auth/v1/settings') {
          fail('Unexpected network request');
        }
        await Future<void>.delayed(delay);
        return http.Response('{}', 200);
      }),
    );
  });

  tearDown(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    if (!disposed) await account.dispose();
  });

  testWidgets('a slow Keychain prompt still restores the ID session', (
    tester,
  ) async {
    AppSecureStorage.resetMacLoginKeychainAccessForTesting();
    final restoring = account.restore();
    await tester.pump();
    await tester.pump(delay);
    await restoring;
    expect(operations, ['read']);
    expect(account.user?.id, 'fixture');
  }, variant: macOS);

  for (final dispose in [false, true]) {
    testWidgets(
      'late Keychain response cannot reverse ${dispose ? 'disposal' : 'sign-out'}',
      (tester) async {
        AppSecureStorage.resetMacLoginKeychainAccessForTesting();
        final restoring = account.restore();
        await tester.pump();
        expect(operations, ['read']);
        if (dispose) {
          await tester.runAsync(account.dispose);
          disposed = true;
        } else {
          await account.auth.signOut();
        }
        await tester.pump(delay);
        await restoring;
        expect(account.auth.currentSession, isNull);
      },
      variant: macOS,
    );
  }

  testWidgets('queued sign-out wins after a slow Keychain save', (
    tester,
  ) async {
    AppSecureStorage.resetMacLoginKeychainAccessForTesting();
    await account.auth.recoverSession(_session());
    final save = account.saveSession();
    // The initial save queue was created in setUp outside fake time.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(operations, ['write']);
    await account.auth.signOut();
    final deletion = account.saveSession();
    await tester.pump(delay);
    await save;
    await tester.pump(delay);
    await deletion;
    expect(operations, ['write', 'delete']);
    expect(value, isNull);
  }, variant: macOS);

  testWidgets('connection records wait for slow Keychain reads and writes', (
    tester,
  ) async {
    AppSecureStorage.resetMacLoginKeychainAccessForTesting();
    final writing = account.writeConnectionRecord('slot', 'fixture');
    await tester.pump();
    await tester.pump(delay);
    await writing;
    final reading = account.readConnectionRecord('slot');
    await tester.pump();
    await tester.pump(delay);
    expect(await reading, 'fixture');
    expect(operations, ['write', 'read']);
  }, variant: macOS);

  testWidgets(
    'other platforms keep the storage deadline',
    (tester) async {
      final result = expectLater(
        account.restore(),
        throwsA(isA<TimeoutException>()),
      );
      await tester.pump();
      await tester.pump(delay);
      await result;
      expect(account.user, isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('macOS keeps network request deadlines', (tester) async {
    final result = expectLater(
      account.checkRegistration(),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump();
    await tester.pump(delay);
    await result;
  }, variant: macOS);
}
