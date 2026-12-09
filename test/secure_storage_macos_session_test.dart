import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/security/app_secure_storage.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const bundleId = 'com.emp0ry.mirushin.test';
  final protected = <String, String>{};
  final login = <String, String>{};
  var hasEntitlement = false;
  int? loginKeychainError;
  var loginKeychainRequests = 0;

  setUp(() {
    AppSecureStorage.resetMacLoginKeychainAccessForTesting();
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    PackageInfo.setMockInitialValues(
      appName: 'MiruShin',
      packageName: bundleId,
      version: '3.0.0',
      buildNumber: '113',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({});
    protected.clear();
    login.clear();
    hasEntitlement = false;
    loginKeychainError = null;
    loginKeychainRequests = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      final args = call.arguments as Map;
      final options = args['options'] as Map;
      final key = args['key'] as String;
      final fallback = options['usesDataProtectionKeychain'] == 'false';
      if (!fallback && !hasEntitlement) {
        throw PlatformException(
          code: 'Unexpected security result code',
          details: -34018,
        );
      }
      if (fallback) {
        expect(options['accountName'], '$bundleId.credentials');
        loginKeychainRequests++;
        if (loginKeychainError case final error?) {
          throw PlatformException(
            code: 'Unexpected security result code',
            details: error,
          );
        }
      }
      final values = fallback ? login : protected;
      switch (call.method) {
        case 'read':
          return values[key];
        case 'write':
          values[key] = args['value'] as String;
          return null;
        case 'delete':
          values.remove(key);
          return null;
        default:
          throw StateError('Unexpected storage action: ${call.method}');
      }
    });
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'addon secure writes preserve v3.0.10 tracker and Drive storage',
    () async {
      const storage = AppSecureStorage();
      login.addAll({
        AppSecureStorage.anilistAccessTokenKey: 'fixture-tracker-token',
        AppSecureStorage.googleDriveRefreshTokenKey: 'fixture-drive-token',
      });
      await storage.writeAddonRegistry('fixture-registry');
      await storage.writeAddonTorrentCompanion('fixture-companion');
      expect(await storage.readAniListAccessToken(), 'fixture-tracker-token');
      expect(
        await storage.readGoogleDriveRefreshToken(),
        'fixture-drive-token',
      );
      expect(await storage.readAddonRegistry(), 'fixture-registry');
      expect(await storage.readAddonTorrentCompanion(), 'fixture-companion');

      loginKeychainError = -25308;
      await expectLater(
        storage.writeAddonRegistry('rejected'),
        throwsA(isA<PlatformException>()),
      );
      expect(login['universalAddons.registry.v1'], 'fixture-registry');
      expect(
        login[AppSecureStorage.anilistAccessTokenKey],
        'fixture-tracker-token',
      );
      expect(
        login[AppSecureStorage.googleDriveRefreshTokenKey],
        'fixture-drive-token',
      );
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    },
  );

  test('ad-hoc macOS restores AniList from the login Keychain', () async {
    final expiresAt = DateTime.utc(2100);
    final first = ProviderContainer();
    final initial = first.read(settingsProvider.notifier);
    await initial.ready;
    await initial.connectAniList(
      oauth: AniListOAuthResult(
        accessToken: 'test-token',
        expiresAt: expiresAt,
      ),
      viewer: const AniListViewer(id: 25, name: 'Test viewer'),
    );
    first.dispose();

    expect(login[AppSecureStorage.anilistAccessTokenKey], 'test-token');
    expect(
      login[AppSecureStorage.anilistExpiresAtKey],
      expiresAt.toIso8601String(),
    );
    expect(
      (await SharedPreferences.getInstance()).getKeys().where(
        (key) => key.startsWith('secureStorageFallback.'),
      ),
      isEmpty,
    );

    final restarted = ProviderContainer();
    addTearDown(restarted.dispose);
    final controller = restarted.read(settingsProvider.notifier);
    await controller.ready;
    final settings = restarted.read(settingsProvider);
    expect(settings.hasAniListSession, isTrue);
    expect(settings.anilistViewerId, 25);
    expect(settings.anilistExpiresAt, expiresAt);

    await controller.disconnectAniList();
    expect(login[AppSecureStorage.anilistAccessTokenKey], isNull);
    expect(login[AppSecureStorage.anilistExpiresAtKey], isNull);
    expect(restarted.read(settingsProvider).hasAniListSession, isFalse);
  });

  test(
    'existing protected credentials still work and sign-out clears both stores',
    () async {
      hasEntitlement = true;
      const storage = AppSecureStorage();
      protected[AppSecureStorage.anilistAccessTokenKey] = 'existing-token';
      login[AppSecureStorage.anilistAccessTokenKey] = 'old-fallback';
      expect(await storage.readAniListAccessToken(), 'existing-token');

      await storage.writeAniListAccessToken('updated-token');
      expect(
        protected[AppSecureStorage.anilistAccessTokenKey],
        'updated-token',
      );
      await storage.clearAniListSession();
      expect(await storage.readAniListAccessToken(), isNull);
      expect(login, isEmpty);
    },
  );

  for (final error in [-128, -25293, -25308]) {
    test('login Keychain requests stop after access fails ($error)', () async {
      loginKeychainError = error;
      const storage = AppSecureStorage();
      const anotherStorage = AppSecureStorage();

      await Future.wait([
        storage.readAniListAccessToken(),
        anotherStorage.readMalAccessToken(),
        storage.readShikimoriAccessToken(),
      ]);
      await anotherStorage.writeGoogleDriveAccessToken('new-token');
      await storage.clearAniListSession();
      expect(loginKeychainRequests, 1);
      expect(await storage.readGoogleDriveAccessToken(), 'new-token');

      hasEntitlement = true;
      protected[AppSecureStorage.malAccessTokenKey] = 'protected-token';
      expect(await anotherStorage.readMalAccessToken(), 'protected-token');
    });
  }
}
