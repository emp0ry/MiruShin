import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/core/security/app_secure_storage.dart';
import 'package:mirushin/features/addons/data/legacy_js_addon_store.dart';
import 'package:mirushin/features/settings/application/mirushin_backup_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
  });

  test(
    'secure backup covers MiruShin secrets without unrelated values',
    () async {
      FlutterSecureStorage.setMockInitialValues(<String, String>{
        AppSecureStorage.fanartTvApiKeyKey: 'fanart-key',
        AppSecureStorage.anilistAccessTokenKey: 'anilist-token',
        AppSecureStorage.malRefreshTokenKey: 'mal-refresh',
        AppSecureStorage.shikimoriCustomClientSecretKey: 'shikimori-secret',
        'another.application.secret': 'leave-me-alone',
      });
      SharedPreferences.setMockInitialValues(<String, Object>{});
      const AppSecureStorage secure = AppSecureStorage();

      expect(await secure.exportBackupValues(), <String, String>{
        AppSecureStorage.fanartTvApiKeyKey: 'fanart-key',
        AppSecureStorage.anilistAccessTokenKey: 'anilist-token',
        AppSecureStorage.malRefreshTokenKey: 'mal-refresh',
        AppSecureStorage.shikimoriCustomClientSecretKey: 'shikimori-secret',
      });

      await secure.replaceBackupValues(<String, String>{
        AppSecureStorage.malAccessTokenKey: 'restored-mal-token',
      });

      expect(await secure.readAniListAccessToken(), isNull);
      expect(await secure.readFanartTvApiKey(), isNull);
      expect(await secure.readMalAccessToken(), 'restored-mal-token');
      expect(await secure.readMalRefreshToken(), isNull);
      expect(
        await const FlutterSecureStorage().read(
          key: 'another.application.secret',
        ),
        'leave-me-alone',
      );
    },
  );

  test(
    'backup restores settings and addons while keeping current credentials',
    () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'mirushinId.sync.v1': 'local-consent',
        'mirushinId.adultMetadata.desktop.fixture': true,
        'settings.themeMode': 'oled',
        'settings.compactMode': true,
        'settings.anilistAvatarUrl': 'https://img.test/anilist.jpg',
        'settings.anilistUserSettingsCache': jsonEncode(<String, Object>{
          'titleLanguage': 'RUSSIAN',
          'staffNameLanguage': 'NATIVE',
          'activityMergeTime': 30,
          'displayAdultContent': true,
          'airingNotifications': false,
          'airingNotificationScope': 'watching',
          'scoreFormat': 'POINT_100',
          'rowOrder': 'score',
          'animeCustomLists': <String>['Favorites'],
        }),
        'settings.anilistSavedAccounts': <String>[
          jsonEncode(<String, Object>{
            'viewerId': 77,
            'viewerName': 'Saved AniList user',
            'avatarUrl': 'https://img.test/anilist-saved.jpg',
            'accessToken': 'saved-anilist-token',
            'expiresAt': '2035-02-01T00:00:00.000Z',
          }),
        ],
        'settings.malAvatarUrl': 'https://img.test/mal.jpg',
        'settings.shikimoriAvatarUrl': 'https://img.test/shikimori.jpg',
        // Desktop stores can decode persisted JSON arrays as List<Object?>.
        'library.anilist.ANIME.current.genres': <Object>['Action', 'Drama'],
        'library.local.statuses': <Object>['watching'],
        'library.local.providers.excluded': <Object>['Demo source'],
        'library.local.minRating': 7.5,
        'library.episodeProgress': '{"demo|S1E1.0":{"completed":true}}',
        'mirushin.player.settings': jsonEncode(<String, Object>{
          'playbackSpeed': 2.25,
          'seekInterval': 30,
          'preferredQuality': '1080p',
          'preferredVoiceover': 'Japanese',
          'preferredSubtitleLanguage': 'English',
          'subtitlesEnabled': false,
          'autoSkipOpening': true,
          'autoSkipEnding': true,
          'autoplayNext': false,
          'autoAnilistSync': false,
          'playerBackend': 'fvp',
          'seekPreviewsEnabled': true,
          'seekPreviewMode': 'progressive',
        }),
        'watch.streamSelection.v1.demo': jsonEncode(<String, Object>{
          'serverId': 'server-2',
          'qualityId': '1080p',
        }),
        'mirushin.watch_party.connection.v1': jsonEncode(<String, Object>{
          'mode': 'selfHostedRelay',
          'relayUrl': 'https://relay.example.com',
        }),
        'mirushin.watch_party.trusted_relays.v1': jsonEncode(<String>[
          'https://relay.example.com',
        ]),
        'example.int': 42,
        'example.double': 0.75,
        'mac.keychain.lastBuild': 'this-device',
        'mac.widgets.manual.v1': <String>['watch'],
        'home_widgets.resume.v1': <String>['local-only'],
        'ios.update.method.v1': 'sideStore',
        'ios.update.pendingVersion.v1': '3.3.42+250',
        'metadata.cache.demo': '{"temporary":true}',
        'metadata.cacheTouched.demo': 123456,
        'secureStorageFallback.anilist.accessToken': 'duplicate-fallback',
      });
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      final _FakeSecureStorage secure = _FakeSecureStorage(<String, String>{
        AppSecureStorage.fanartTvApiKeyKey: 'fanart-key',
        AppSecureStorage.anilistAccessTokenKey: 'anilist-token',
        AppSecureStorage.anilistExpiresAtKey: '2035-01-01T00:00:00.000Z',
        AppSecureStorage.malAccessTokenKey: 'mal-token',
        AppSecureStorage.malRefreshTokenKey: 'mal-refresh',
        AppSecureStorage.shikimoriAccessTokenKey: 'shikimori-token',
        AppSecureStorage.shikimoriRefreshTokenKey: 'shikimori-refresh',
        AppSecureStorage.shikimoriCustomClientSecretKey: 'shikimori-secret',
      });
      final Directory support = await Directory.systemTemp.createTemp(
        'mirushin_backup_test_',
      );
      addTearDown(() async {
        if (await support.exists()) await support.delete(recursive: true);
      });
      final Directory addon = Directory(
        '${support.path}${Platform.pathSeparator}${LegacyJsNames.addonFolder}'
        '${Platform.pathSeparator}demo',
      );
      await addon.create(recursive: true);
      await File(
        '${addon.path}${Platform.pathSeparator}manifest.json',
      ).writeAsString('{"sourceName":"Demo"}');
      await File(
        '${addon.path}${Platform.pathSeparator}module.js',
      ).writeAsString('export const demo = true;');
      await File(
        '${support.path}${Platform.pathSeparator}${LegacyJsNames.addonFolder}'
        '${Platform.pathSeparator}cloudflare_cookies.json',
      ).writeAsString('{"demo":{"cookies":"cf_clearance=test"}}');

      final MiruShinBackupService service = MiruShinBackupService(
        preferences: preferences,
        secureStorage: secure,
        supportDirectoryProvider: () async => support,
      );
      final String raw = await service.createBackupJson();
      expect(raw, isNot(contains('mirushinId.')));
      await preferences.setString('mirushinId.sync.v1', 'new-consent');
      final Map<String, dynamic> document = Map<String, dynamic>.from(
        jsonDecode(raw) as Map,
      );

      expect(document['format'], MiruShinBackupService.formatName);
      expect(document['version'], MiruShinBackupService.formatVersion);
      expect(document['containsSecrets'], isFalse);
      expect(document['secureStorage'], isNull);
      expect(document['includedData'], MiruShinBackupService.includedData);
      final Map<String, dynamic> exportedPreferences =
          Map<String, dynamic>.from(document['preferences'] as Map);
      expect(exportedPreferences['settings.anilistAvatarUrl'], isNotNull);
      expect(exportedPreferences['settings.malAvatarUrl'], isNotNull);
      expect(exportedPreferences['settings.shikimoriAvatarUrl'], isNotNull);
      expect(
        exportedPreferences['settings.anilistUserSettingsCache'],
        isNotNull,
      );
      expect(exportedPreferences['settings.anilistSavedAccounts'], isNull);
      expect(
        exportedPreferences['library.anilist.ANIME.current.genres'],
        <String, dynamic>{
          'type': 'stringList',
          'value': <String>['Action', 'Drama'],
        },
      );
      expect(exportedPreferences['library.local.statuses'], <String, dynamic>{
        'type': 'stringList',
        'value': <String>['watching'],
      });
      expect(
        exportedPreferences['library.local.providers.excluded'],
        <String, dynamic>{
          'type': 'stringList',
          'value': <String>['Demo source'],
        },
      );
      expect(exportedPreferences['library.local.minRating'], <String, dynamic>{
        'type': 'double',
        'value': 7.5,
      });
      expect(exportedPreferences['mirushin.player.settings'], isNotNull);
      expect(exportedPreferences['watch.streamSelection.v1.demo'], isNotNull);
      expect(
        exportedPreferences['mirushin.watch_party.connection.v1'],
        isNotNull,
      );
      expect(
        exportedPreferences['mirushin.watch_party.trusted_relays.v1'],
        isNotNull,
      );
      expect(
        exportedPreferences['secureStorageFallback.anilist.accessToken'],
        isNull,
      );
      expect(exportedPreferences['mac.keychain.lastBuild'], isNull);
      expect(exportedPreferences['mac.widgets.manual.v1'], isNull);
      expect(exportedPreferences['home_widgets.resume.v1'], isNull);
      expect(exportedPreferences['ios.update.method.v1'], isNull);
      expect(exportedPreferences['ios.update.pendingVersion.v1'], isNull);
      expect(exportedPreferences['metadata.cache.demo'], isNull);
      expect(exportedPreferences['metadata.cacheTouched.demo'], isNull);
      final Map<String, dynamic> exportedFiles = Map<String, dynamic>.from(
        (document['files'] as Map)[LegacyJsNames.backupFiles] as Map,
      );
      expect(exportedFiles['demo/module.js'], 'export const demo = true;');
      expect(exportedFiles['cloudflare_cookies.json'], isNull);

      await preferences.clear();
      await preferences.setString('should.be.removed', 'old');
      secure.values = <String, String>{
        AppSecureStorage.anilistAccessTokenKey: 'different-token',
      };
      await Directory(
        '${support.path}${Platform.pathSeparator}${LegacyJsNames.addonFolder}',
      ).delete(recursive: true);
      final Directory staleAddon = Directory(
        '${support.path}${Platform.pathSeparator}${LegacyJsNames.addonFolder}'
        '${Platform.pathSeparator}stale',
      );
      await staleAddon.create(recursive: true);
      await File(
        '${staleAddon.path}${Platform.pathSeparator}module.js',
      ).writeAsString('stale');

      await preferences.setString('mirushinId.sync.v1', 'new-consent');
      await preferences.setString('ios.update.method.v1', 'liveContainer');
      await service.importBackupJson(raw);
      expect(preferences.getString('ios.update.method.v1'), 'liveContainer');
      expect(preferences.getString('mirushinId.sync.v1'), 'new-consent');

      expect(preferences.getString('settings.themeMode'), 'oled');
      expect(preferences.getBool('settings.compactMode'), isTrue);
      expect(preferences.getInt('example.int'), 42);
      expect(preferences.getDouble('example.double'), 0.75);
      expect(
        preferences.getStringList('library.anilist.ANIME.current.genres'),
        <String>['Action', 'Drama'],
      );
      expect(preferences.getStringList('library.local.statuses'), <String>[
        'watching',
      ]);
      expect(
        preferences.getStringList('library.local.providers.excluded'),
        <String>['Demo source'],
      );
      expect(preferences.getDouble('library.local.minRating'), 7.5);
      expect(
        preferences.getString('settings.anilistAvatarUrl'),
        'https://img.test/anilist.jpg',
      );
      expect(
        preferences.getString('settings.malAvatarUrl'),
        'https://img.test/mal.jpg',
      );
      expect(
        preferences.getString('settings.shikimoriAvatarUrl'),
        'https://img.test/shikimori.jpg',
      );
      final Map<String, dynamic> restoredAniListSettings =
          jsonDecode(
                preferences.getString('settings.anilistUserSettingsCache')!,
              )
              as Map<String, dynamic>;
      expect(restoredAniListSettings['titleLanguage'], 'RUSSIAN');
      expect(restoredAniListSettings['airingNotificationScope'], 'watching');
      expect(restoredAniListSettings['animeCustomLists'], <String>[
        'Favorites',
      ]);
      expect(
        preferences.getStringList('settings.anilistSavedAccounts'),
        isNull,
      );
      final Map<String, dynamic> restoredPlayer =
          jsonDecode(preferences.getString('mirushin.player.settings')!)
              as Map<String, dynamic>;
      expect(restoredPlayer['playbackSpeed'], 2.25);
      expect(restoredPlayer['preferredVoiceover'], 'Japanese');
      expect(restoredPlayer['autoSkipOpening'], isTrue);
      expect(restoredPlayer['playerBackend'], 'fvp');
      expect(
        preferences.getString('watch.streamSelection.v1.demo'),
        contains('server-2'),
      );
      expect(
        preferences.getString('mirushin.watch_party.connection.v1'),
        contains('relay.example.com'),
      );
      expect(
        preferences.getString('mirushin.watch_party.trusted_relays.v1'),
        contains('relay.example.com'),
      );
      expect(preferences.containsKey('should.be.removed'), isFalse);
      expect(secure.values, {
        AppSecureStorage.anilistAccessTokenKey: 'different-token',
      });
      expect(
        await File(
          '${support.path}${Platform.pathSeparator}${LegacyJsNames.addonFolder}'
          '${Platform.pathSeparator}demo${Platform.pathSeparator}module.js',
        ).readAsString(),
        'export const demo = true;',
      );
      expect(await staleAddon.exists(), isFalse);
    },
  );

  test('invalid backup is rejected before current state changes', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'settings.themeMode': 'dark',
    });
    final SharedPreferences preferences = await SharedPreferences.getInstance();
    final _FakeSecureStorage secure = _FakeSecureStorage(<String, String>{
      AppSecureStorage.anilistAccessTokenKey: 'current-token',
    });
    final MiruShinBackupService service = MiruShinBackupService(
      preferences: preferences,
      secureStorage: secure,
    );

    await expectLater(
      service.importBackupJson('{"format":"something-else","version":1}'),
      throwsA(isA<MiruShinBackupException>()),
    );

    expect(preferences.getString('settings.themeMode'), 'dark');
    expect(
      secure.values[AppSecureStorage.anilistAccessTokenKey],
      'current-token',
    );
  });

  test('full backup rebases addon registry paths on another device', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SharedPreferences preferences = await SharedPreferences.getInstance();
    final _FakeSecureStorage secure = _FakeSecureStorage(<String, String>{});
    final Directory sourceSupport = await Directory.systemTemp.createTemp(
      'mirushin_backup_addon_source_',
    );
    final Directory targetSupport = await Directory.systemTemp.createTemp(
      'mirushin_backup_addon_target_',
    );
    addTearDown(() async {
      if (await sourceSupport.exists()) {
        await sourceSupport.delete(recursive: true);
      }
      if (await targetSupport.exists()) {
        await targetSupport.delete(recursive: true);
      }
    });

    const String addonId = 'sampleanime-12345678';
    final Directory sourceAddon = Directory(
      '${sourceSupport.path}${Platform.pathSeparator}${LegacyJsNames.addonFolder}'
      '${Platform.pathSeparator}$addonId',
    );
    await sourceAddon.create(recursive: true);
    const String manifest = '{"sourceName":"SampleAnime"}';
    const String script = 'export const offline = true;';
    await File(
      '${sourceAddon.path}${Platform.pathSeparator}manifest.json',
    ).writeAsString(manifest);
    await File(
      '${sourceAddon.path}${Platform.pathSeparator}module.js',
    ).writeAsString(script);
    await File(
      '${sourceSupport.path}${Platform.pathSeparator}${LegacyJsNames.addonFolder}'
      '${Platform.pathSeparator}registry.json',
    ).writeAsString(
      jsonEncode(<String, Object?>{
        'version': 1,
        'addons': <Object?>[
          <String, Object?>{
            'id': addonId,
            'manifestUrl': 'mirushin-local-addon://clipboard/12345678',
            'manifest': <String, Object?>{
              'sourceName': 'SampleAnime',
              'scriptUrl': 'https://example.invalid/sampleanime.js',
            },
            'manifestPath': p.join(sourceAddon.path, 'manifest.json'),
            'scriptPath': p.join(sourceAddon.path, 'module.js'),
            'enabled': true,
            'order': 1,
            'installedAt': '2026-09-09T00:00:00.000Z',
            'updatedAt': '2026-09-09T00:00:00.000Z',
            'lastCheckedAt': '2026-09-09T00:00:00.000Z',
            'lastError': null,
          },
        ],
      }),
    );

    final MiruShinBackupService sourceService = MiruShinBackupService(
      preferences: preferences,
      secureStorage: secure,
      supportDirectoryProvider: () async => sourceSupport,
    );
    final String raw = await sourceService.createBackupJson();
    final Map<String, dynamic> document = Map<String, dynamic>.from(
      jsonDecode(raw) as Map,
    );
    final Map<String, dynamic> exportedFiles = Map<String, dynamic>.from(
      (document['files'] as Map)[LegacyJsNames.backupFiles] as Map,
    );
    final Map<String, dynamic> portableRegistry = Map<String, dynamic>.from(
      jsonDecode(exportedFiles['registry.json'] as String) as Map,
    );
    final Map<String, dynamic> portableAddon = Map<String, dynamic>.from(
      (portableRegistry['addons'] as List<dynamic>).single as Map,
    );
    expect(portableAddon['manifestPath'], '$addonId/manifest.json');
    expect(portableAddon['scriptPath'], '$addonId/module.js');
    expect(raw, isNot(contains(sourceSupport.path)));

    final MiruShinBackupService targetService = MiruShinBackupService(
      preferences: preferences,
      secureStorage: secure,
      supportDirectoryProvider: () async => targetSupport,
    );
    await targetService.importBackupJson(raw);

    final String targetRoot = p.join(
      targetSupport.path,
      LegacyJsNames.addonFolder,
    );
    final File restoredRegistryFile = File(p.join(targetRoot, 'registry.json'));
    final Map<String, dynamic> restoredRegistry = Map<String, dynamic>.from(
      jsonDecode(await restoredRegistryFile.readAsString()) as Map,
    );
    final Map<String, dynamic> restoredAddon = Map<String, dynamic>.from(
      (restoredRegistry['addons'] as List<dynamic>).single as Map,
    );
    expect(
      restoredAddon['manifestPath'],
      p.join(targetRoot, addonId, 'manifest.json'),
    );
    expect(
      restoredAddon['scriptPath'],
      p.join(targetRoot, addonId, 'module.js'),
    );
    expect(
      await File(p.join(targetRoot, addonId, 'manifest.json')).readAsString(),
      manifest,
    );
    expect(
      await File(p.join(targetRoot, addonId, 'module.js')).readAsString(),
      script,
    );
    final LegacyJsAddonStore restoredStore = LegacyJsAddonStore(
      supportDirectoryProvider: () async => targetSupport,
    );
    final restoredInstalled = (await restoredStore.loadInstalled()).single;
    expect(restoredInstalled.isLocal, isTrue);
    expect(restoredInstalled.manifest.sourceName, 'SampleAnime');
    expect(await restoredStore.readScript(restoredInstalled), script);
  });

  test('unsafe addon paths are rejected before import', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'settings.themeMode': 'dark',
    });
    final SharedPreferences preferences = await SharedPreferences.getInstance();
    final _FakeSecureStorage secure = _FakeSecureStorage(<String, String>{});
    final MiruShinBackupService service = MiruShinBackupService(
      preferences: preferences,
      secureStorage: secure,
    );
    final Map<String, dynamic> document = Map<String, dynamic>.from(
      jsonDecode(await service.createBackupJson()) as Map,
    );
    document['files'] = <String, dynamic>{
      LegacyJsNames.backupFiles: <String, String>{'../outside.txt': 'blocked'},
    };

    await expectLater(
      service.importBackupJson(jsonEncode(document)),
      throwsA(isA<MiruShinBackupException>()),
    );

    expect(preferences.getString('settings.themeMode'), 'dark');
  });

  test(
    'v1 restores safe settings without replacing current credentials',
    () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settings.themeMode': 'light',
      });
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      final _FakeSecureStorage secure = _FakeSecureStorage(<String, String>{
        AppSecureStorage.anilistAccessTokenKey: 'old-token',
      });
      final MiruShinBackupService service = MiruShinBackupService(
        preferences: preferences,
        secureStorage: secure,
      );
      final document = jsonDecode(await service.createBackupJson()) as Map;
      final backup = jsonEncode({
        ...document,
        'version': 1,
        'secureStorage': {AppSecureStorage.anilistAccessTokenKey: 'old-token'},
      });

      await preferences.setString('settings.themeMode', 'oled');
      secure.values = <String, String>{
        AppSecureStorage.anilistAccessTokenKey: 'current-token',
      };
      secure.failNextReplace = true;
      await service.importBackupJson(backup);
      expect(secure.failNextReplace, isTrue);
      expect(preferences.getString('settings.themeMode'), 'light');
      expect(
        secure.values[AppSecureStorage.anilistAccessTokenKey],
        'current-token',
      );
    },
  );

  test('backup controls are translated in every supported locale', () {
    const List<String> keys = <String>[
      'Data & backup',
      'Full MiruShin backup',
      'Saves app settings, player preferences, library progress, and addons. Account sessions, source cookies, and downloaded videos stay on this device.',
      'Export config',
      'Import config',
      'Export full backup?',
      'Import full backup?',
      'This backup contains app settings, library data, and addons. Sign in separately on the device where you restore it.',
      "Importing replaces this device's saved MiruShin settings, local library state, and addons. Saved passwords, account sessions and site cookies are skipped. Sign in separately.",
      'Backup export cancelled',
      'Backup exported',
      'Backup import cancelled',
      'Backup restored. Restart MiruShin to apply every restored page state.',
      'Backup export failed: {error}',
      'Backup import failed: {error}',
    ];

    for (final String locale in <String>['en', 'ru', 'ja']) {
      final Map<String, dynamic> values =
          jsonDecode(File('lib/l10n/app_$locale.arb').readAsStringSync())
              as Map<String, dynamic>;
      for (final String key in keys) {
        expect(values[key], isA<String>(), reason: '$locale: $key');
        expect((values[key] as String).trim(), isNotEmpty);
        if (locale != 'en') expect(values[key], isNot(key));
      }
    }
  });
}

class _FakeSecureStorage extends AppSecureStorage {
  _FakeSecureStorage(this.values);

  Map<String, String> values;
  bool failNextReplace = false;

  @override
  Future<Map<String, String>> exportBackupValues() async =>
      Map<String, String>.from(values);

  @override
  Future<void> replaceBackupValues(Map<String, String> replacement) async {
    if (failNextReplace) {
      failNextReplace = false;
      throw StateError('simulated secure-storage failure');
    }
    values = Map<String, String>.from(replacement);
  }
}
