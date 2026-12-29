@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/mac_credentials_gate.dart';
import 'package:mirushin/core/security/app_secure_storage.dart';
import 'package:mirushin/core/security/mac_credentials.dart';
import 'package:mirushin/core/utils/settings_preferences.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _channel = MethodChannel('mirushin/mac_credentials');
const _secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
const _ani = AppSecureStorage.anilistAccessTokenKey;
const _expires = AppSecureStorage.anilistExpiresAtKey;
const _id = 'mirushinId.session.v1.fixture';
const _storage = AppSecureStorage();

class _Keychain {
  final legacy = <String, String>{};
  final calls = <String>[];
  String build = 'A';
  String? vault;
  String? deny;
  bool corruptRead = false;
  bool conflict = false;

  Map get saved => (jsonDecode(vault!) as Map)['values'] as Map;

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments as Map?;
    final key = args?['key'] as String?;
    final label = key == null ? call.method : '${call.method} $key';
    calls.add(label);
    if (deny == label) {
      throw PlatformException(code: 'mac_keychain', details: -128);
    }
    switch (call.method) {
      case 'inspect':
        return {
          'vault': vault != null,
          'legacy': legacy.keys.toList(),
          'build': build,
        };
      case 'readLegacy':
        return legacy[key];
      case 'writeVault':
        if (args!['create'] != (vault == null)) {
          conflict = true;
          throw PlatformException(code: 'conflict');
        }
        vault = args['value'] as String;
        return true;
      case 'readVault':
        return corruptRead ? 'broken' : vault;
      case 'deleteLegacy':
        legacy.remove(key);
        return true;
      default:
        throw UnimplementedError(call.method);
    }
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late _Keychain os;
  late SharedPreferences prefs;
  MacCredentials store() => AppSecureStorage.prepareMacCredentials(prefs);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    os = _Keychain();
    messenger.setMockMethodCallHandler(_channel, os.handle);
    messenger.setMockMethodCallHandler(_secure, (call) async {
      final options = (call.arguments as Map)['options'] as Map;
      if (options['usesDataProtectionKeychain'] == 'false') {
        os.calls.add('unexpected legacy request');
      }
      throw PlatformException(code: 'no entitlement', details: -34018);
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    messenger.setMockMethodCallHandler(_secure, null);
    AppSecureStorage.resetMacLoginKeychainAccessForTesting();
    debugDefaultTargetPlatformOverride = null;
    expect(os.conflict, isFalse);
    expect(os.calls, isNot(contains('unexpected legacy request')));
  });

  group('ad-hoc macOS', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.macOS);
    test(
      'new install starts silently, real settings restore uses one vault read',
      () async {
        final first = store();
        await first.open();
        expect(first.access, MacAccess.ready);
        final container = ProviderContainer();
        final controller = container.read(settingsProvider.notifier);
        await controller.ready;
        expect(os.calls, ['inspect']);
        await controller.connectAniList(
          oauth: AniListOAuthResult(
            accessToken: 'fixture-token',
            expiresAt: DateTime.utc(2100),
          ),
          viewer: const AniListViewer(id: 42, name: 'Fixture'),
        );
        container.dispose();
        expect(os.saved[_ani], 'fixture-token');
        expect(
          os.saved[AppSecureStorage.trackerAccountWorkspacesKey],
          isNotNull,
        );
        expect(
          prefs.getKeys().map(prefs.get).join(),
          isNot(contains('fixture-token')),
        );
        os.calls.clear();
        await store().open();
        final next = ProviderContainer();
        addTearDown(next.dispose);
        final restored = next.read(settingsProvider.notifier);
        await restored.ready;
        expect(next.read(settingsProvider).hasAniListSession, isTrue);
        expect(next.read(settingsProvider).anilistViewerId, 42);
        expect(os.calls, ['inspect', 'readVault']);
        await restored.disconnectAniList();
        expect(os.saved[_ani], isNull);
        expect(os.saved[_expires], isNull);
      },
    );

    test(
      'only owned entries migrate, on denial stop and retry the missing ones',
      () async {
        os.legacy.addAll({
          _ani: 'a',
          _expires: '2100-01-01',
          _id: 'id',
          'mirushinId.session.v1.auto.v1.x': 'conn',
          'discord.session.v1': 'd',
          'other': 'other',
          'qa.test.$_ani': 'qa',
        });
        final mac = store();
        await mac.open();
        expect(mac.access, MacAccess.migrate);
        expect(mac.count, 5);
        expect(os.calls, ['inspect']);
        os.deny = 'readLegacy $_expires';
        await mac.open(requested: true);
        expect(mac.access, MacAccess.failed);
        expect(os.calls.last, os.deny);
        expect(os.vault, isNull);
        expect(os.legacy, hasLength(7));
        os.deny = null;
        await mac.open(requested: true);
        expect(mac.access, MacAccess.ready);
        expect(os.calls.where((c) => c == 'readLegacy $_ani'), hasLength(1));
        expect(
          os.calls.indexOf('readVault'),
          lessThan(os.calls.indexOf('deleteLegacy $_ani')),
        );
        expect(os.legacy, {'other': 'other', 'qa.test.$_ani': 'qa'});
        expect(await _storage.readAniListAccessToken(), 'a');
        expect(await _storage.readMirushinIdSession('fixture'), 'id');
        expect(await _storage.readMirushinIdSession('auto.v1.x'), 'conn');
        expect(await _storage.readDiscordSession(), 'd');
        expect(await _storage.exportBackupValues(), {
          _ani: 'a',
          _expires: '2100-01-01',
        });
        expect(prefs.getKeys().map(prefs.get), ['A']);
      },
    );

    test(
      'failed verification preserves the originals and blocks providers',
      () async {
        os.legacy[_ani] = 'token';
        os.corruptRead = true;
        final mac = store();
        await mac.open();
        await mac.open(requested: true);
        expect(mac.access, MacAccess.failed);
        expect(os.legacy[_ani], 'token');
        expect(mac.canStartFresh, isFalse);
        os.corruptRead = false;
        await mac.open(requested: true);
        expect(await _storage.readAniListAccessToken(), 'token');
        expect(os.calls.where((c) => c == 'writeVault'), hasLength(1));
      },
    );

    test(
      'failed cleanup cannot resurrect signed-out credentials on restart',
      () async {
        os.legacy[_ani] = 'token';
        os.deny = 'deleteLegacy $_ani';
        final mac = store();
        await mac.open();
        await mac.open(requested: true);
        await _storage.clearAniListSession();
        expect(os.legacy[_ani], 'token');
        expect(os.saved, isEmpty);
        os.calls.clear();
        await store().open();
        expect(await _storage.readAniListAccessToken(), isNull);
        expect(os.calls, ['inspect', 'readVault']);
      },
    );

    test(
      'explicit fresh start leaves inaccessible entries untouched',
      () async {
        os.legacy[_ani] = 'old';
        os.deny = 'readLegacy $_ani';
        final mac = store();
        await mac.open();
        await mac.open(requested: true);
        expect(mac.canStartFresh, isTrue);
        await mac.startFresh();
        expect(mac.access, MacAccess.ready);
        expect(os.legacy[_ani], 'old');
        expect(os.saved, isEmpty);
        await _storage.writeAniListAccessToken('new');
        await store().open();
        expect(await _storage.readAniListAccessToken(), 'new');
      },
    );

    test(
      'temporary session isolates credentials and tracker identity',
      () async {
        await prefs.setInt('owner', 42);
        await prefs.setString('mirushinId.sync.v1', 'previous');
        await prefs.setString('mirushinId.portable.v1.owner', 'journal');
        await prefs.setStringList(SettingsPreferences.anilistSavedAccountsKey, [
          'legacy',
        ]);
        await prefs.setString(
          SettingsPreferences.shikimoriCustomClientSecretKey,
          'secret',
        );
        final persisted = SharedPreferencesStorePlatform.instance;
        os.legacy[_ani] = 'old';
        final mac = store();
        await mac.open();
        await mac.continueTemporarily();
        expect(prefs.containsKey('mirushinId.sync.v1'), isFalse);
        expect(prefs.containsKey('mirushinId.portable.v1.owner'), isFalse);
        expect(
          prefs.containsKey(SettingsPreferences.anilistSavedAccountsKey),
          isFalse,
        );
        expect(
          prefs.containsKey(SettingsPreferences.shikimoriCustomClientSecretKey),
          isFalse,
        );
        expect(
          (await persisted.getAll())['flutter.mirushinId.sync.v1'],
          'previous',
        );
        expect(await _storage.readAniListAccessToken(), isNull);
        await _storage.writeAniListAccessToken('guest');
        await _storage.writeMirushinIdSession('fixture', 'guest id');
        await prefs.setInt('owner', 21);
        expect(await _storage.readAniListAccessToken(), 'guest');
        expect(await _storage.readMirushinIdSession('fixture'), 'guest id');
        expect(os.calls, ['inspect']);
        expect(os.legacy[_ani], 'old');
        expect((await persisted.getAll())['flutter.owner'], 42);
        expect(os.vault, isNull);
      },
    );

    test(
      'failed saves retain tracker changes and never stage rejected add-ons',
      () async {
        final mac = store();
        await mac.open();
        await Future.wait([
          _storage.writeAniListAccessToken('a'),
          _storage.writeMirushinIdSession('fixture', 'id'),
          _storage.writeAddonRegistry('registry'),
        ]);
        os.deny = 'writeVault';
        await expectLater(
          _storage.writeAddonRegistry('bad'),
          throwsA(isA<PlatformException>()),
        );
        expect(mac.writeFailed, isFalse);
        expect(await _storage.readAddonRegistry(), 'registry');
        os.calls.clear();
        await _storage.writeAniListAccessToken('b');
        await _storage.writeMalRefreshToken('m');
        expect(os.calls, ['writeVault']);
        expect(await _storage.readAniListAccessToken(), 'b');
        expect(os.saved[_ani], 'a');
        expect(mac.writeFailed, isTrue);
        os.deny = null;
        await mac.retrySave();
        expect(mac.writeFailed, isFalse);
        expect(os.saved, {
          _ani: 'b',
          _id: 'id',
          'universalAddons.registry.v1': 'registry',
          AppSecureStorage.malRefreshTokenKey: 'm',
        });
        expect(prefs.getKeys().map(prefs.get), ['A']);
      },
    );

    test(
      'retry commits the new viewer and sign-out with pending tracker changes',
      () async {
        final mac = store();
        await mac.open();
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final controller = container.read(settingsProvider.notifier);
        await controller.ready;
        Future<void> connect(int id) => controller.connectAniList(
          oauth: AniListOAuthResult(
            accessToken: 'token-$id',
            expiresAt: DateTime.utc(2100),
          ),
          viewer: AniListViewer(id: id, name: 'Viewer $id'),
        );
        await connect(1);
        await _storage.writeMirushinIdSession('fixture', 'previous');
        os.deny = 'writeVault';
        await connect(2);
        await _storage.writeMirushinIdSession('fixture', null);
        expect(mac.writeFailed, isTrue);
        expect(os.saved[_ani], 'token-1');
        expect(prefs.getInt(SettingsPreferences.anilistViewerIdKey), 1);
        expect(
          prefs.getInt(SettingsPreferences.selectedLibraryAniListIdKey),
          1,
        );
        await mac.retrySave();
        expect(mac.writeFailed, isTrue);
        os.deny = null;
        await mac.retrySave();
        expect(mac.writeFailed, isFalse);
        expect(prefs.getInt(SettingsPreferences.anilistViewerIdKey), 2);
        expect(
          prefs.getInt(SettingsPreferences.selectedLibraryAniListIdKey),
          2,
        );
        await store().open();
        expect(await _storage.readAniListAccessToken(), 'token-2');
        expect(await _storage.readMirushinIdSession('fixture'), isNull);
      },
    );

    test(
      'legacy settings survive denied writes until the secure copy succeeds',
      () async {
        const key = SettingsPreferences.shikimoriCustomClientSecretKey;
        await prefs.setString(key, 'legacy');
        final mac = store();
        await mac.open();
        os.deny = 'writeVault';
        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container.read(settingsProvider.notifier).ready;
        expect(prefs.getString(key), 'legacy');
        expect(mac.writeFailed, isTrue);
        os.deny = null;
        await mac.retrySave();
        expect(
          os.saved[AppSecureStorage.shikimoriCustomClientSecretKey],
          'legacy',
        );
        expect(prefs.containsKey(key), isFalse);
      },
    );

    test(
      'one atomic save for access, refresh, and expiry on ad-hoc builds',
      () async {
        final mac = store();
        await mac.open();
        await _storage.readMalAccessToken();
        final expiry = DateTime.utc(2100);
        await _storage.writeMalSession('a', 'r', expiry);
        expect(os.calls, ['inspect', 'writeVault']);
        expect(os.saved, {
          AppSecureStorage.malAccessTokenKey: 'a',
          AppSecureStorage.malRefreshTokenKey: 'r',
          AppSecureStorage.malExpiresAtKey: expiry.toIso8601String(),
        });
        await _storage.writeMalSession('b', null, expiry);
        expect(os.saved[AppSecureStorage.malRefreshTokenKey], 'r');
        os.deny = 'writeVault';
        await _storage.clearMalSession();
        expect(os.saved[AppSecureStorage.malAccessTokenKey], 'b');
        expect(os.saved[AppSecureStorage.malRefreshTokenKey], 'r');
        os.deny = null;
        await mac.retrySave();
        expect(os.saved, isEmpty);
      },
    );

    test(
      'a missing vault during retry does not silently import old tokens',
      () async {
        os.vault = '{"version":2,"values":{}}';
        os.legacy[_ani] = 'old';
        final mac = store();
        await mac.open();
        os.vault = null;
        await mac.open(requested: true);
        expect(mac.access, MacAccess.failed);
        expect(mac.canStartFresh, isFalse);
        expect(os.calls, ['inspect', 'inspect']);
      },
    );

    test(
      'denied switch followed by quit keeps both complete tracker workspaces',
      () async {
        final mac = store();
        await mac.open();
        final first = ProviderContainer();
        final controller = first.read(settingsProvider.notifier);
        await controller.ready;
        AniListSavedAccount account(int n) => AniListSavedAccount(
          viewerId: n,
          viewerName: 'Viewer $n',
          accessToken: 'ani-$n',
          expiresAt: DateTime.utc(2100),
          malConnection: TrackerConnectionSnapshot(
            viewerId: n,
            accessToken: 'mal-$n',
            refreshToken: 'mal-r-$n',
            expiresAt: DateTime.utc(2100),
          ),
          shikimoriConnection: TrackerConnectionSnapshot(
            viewerId: n,
            accessToken: 'shiki-$n',
            refreshToken: 'shiki-r-$n',
            expiresAt: DateTime.utc(2100),
          ),
        );
        await controller.switchAniListAccount(account(1));
        await controller.saveAniListAccount(account(2));
        final previous = os.vault;
        os.calls.clear();
        os.deny = 'writeVault';
        await controller.switchAniListAccount(account(2));
        expect(os.calls, ['writeVault']);
        expect(os.vault, previous);
        expect(mac.writeFailed, isTrue);
        expect(first.read(settingsProvider).anilistViewerId, 2);
        first.dispose();

        os.deny = null;
        await store().open();
        final next = ProviderContainer();
        addTearDown(next.dispose);
        final restored = next.read(settingsProvider.notifier);
        await restored.ready;
        final state = next.read(settingsProvider);
        expect(state.anilistViewerId, 1);
        expect(state.anilistAccessToken, 'ani-1');
        expect(state.malAccessToken, 'mal-1');
        expect(state.shikimoriAccessToken, 'shiki-1');
        final target = state.anilistSavedAccounts.single;
        expect(target.accessToken, 'ani-2');
        expect(target.malConnection.refreshToken, 'mal-r-2');
        expect(target.shikimoriConnection.refreshToken, 'shiki-r-2');
        os.calls.clear();
        await restored.switchAniListAccount(target);
        expect(os.calls, ['writeVault']);
        expect(os.saved[_ani], 'ani-2');
        expect(os.saved[AppSecureStorage.malAccessTokenKey], 'mal-2');
        expect(os.saved[AppSecureStorage.shikimoriAccessTokenKey], 'shiki-2');
      },
    );

    test(
      'missing entitlement only on write falls back with the full workspace',
      () async {
        messenger.setMockMethodCallHandler(_secure, (call) async {
          if (call.method == 'read') return null;
          throw PlatformException(code: 'no entitlement', details: -34018);
        });
        final mac = store();
        await mac.open();
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final controller = container.read(settingsProvider.notifier);
        await controller.ready;
        await controller.connectAniList(
          oauth: AniListOAuthResult(
            accessToken: 'ani',
            expiresAt: DateTime.utc(2100),
          ),
          viewer: const AniListViewer(id: 1, name: 'Fixture'),
        );
        expect(os.calls, ['inspect', 'writeVault']);
        expect(os.saved[_ani], 'ani');
        expect(os.saved[_expires], isNotNull);
        expect(os.saved[AppSecureStorage.trackerAccountWorkspacesKey], '[]');
      },
    );

    test(
      'entitled installs use protected storage and clear both on sign-out',
      () async {
        final protected = <String, String>{};
        messenger.setMockMethodCallHandler(_secure, (call) async {
          final args = call.arguments as Map;
          final key = args['key'] as String;
          if (call.method == 'read') return protected[key];
          if (call.method == 'delete') {
            protected.remove(key);
          } else {
            protected[key] = args['value'] as String;
          }
          return null;
        });
        os.legacy[_ani] = 'old';
        final mac = store();
        await mac.open();
        await mac.open(requested: true);
        await _storage.writeAniListSession('new', DateTime.utc(2100));
        expect(protected[_ani], 'new');
        expect(await _storage.readAniListAccessToken(), 'new');
        await _storage.clearAniListSession();
        expect(protected, isEmpty);
        expect(os.saved, isEmpty);
      },
    );

    for (final invalid in [
      'invalid',
      '{"version":3,"values":{}}',
      '{"version":2,"values":{"key":1}}',
    ]) {
      test('invalid vault fails closed ($invalid)', () async {
        os.vault = invalid;
        final mac = store();
        await mac.open();
        expect(mac.access, MacAccess.unlock);
        await mac.open(requested: true);
        expect(mac.access, MacAccess.failed);
        expect(mac.canStartFresh, isFalse);
        expect(os.calls, isNot(contains('writeVault')));
      });
    }
  });

  testWidgets(
    'updated build waits for consent and allows retry before app startup',
    (tester) async {
      final first = store();
      await first.open();
      await first.write(_ani, 'token');
      os.build = 'B';
      os.calls.clear();
      os.deny = 'readVault';
      final mac = store();
      await tester.runAsync(() => AppLocalizations.load(const Locale('en')));
      await tester.pumpWidget(
        MacCredentialsGate(
          credentials: mac,
          child: const Text('started', textDirection: TextDirection.ltr),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('started'), findsNothing);
      expect(os.calls, ['inspect']);
      const lifecycle = MethodChannel('mirushin/lifecycle');
      final reply = Completer<ByteData?>();
      messenger.handlePlatformMessage(
        lifecycle.name,
        lifecycle.codec.encodeMethodCall(const MethodCall('prepareForExit')),
        reply.complete,
      );
      await tester.pump();
      expect(lifecycle.codec.decodeEnvelope((await reply.future)!), isTrue);
      await tester.tap(find.text('Open Keychain'));
      await tester.pumpAndSettle();
      expect(find.text('started'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
      os.deny = null;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('started'), findsOneWidget);
      expect(await mac.read(_ani), 'token');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
