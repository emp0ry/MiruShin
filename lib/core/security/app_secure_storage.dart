import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../shared/models/anilist_models.dart';
import '../platform/private_qa.dart';
import '../platform/retired_drive_sync.dart';
import 'mac_credentials.dart';
import 'platform_credentials_stub.dart'
    if (dart.library.js_interop) 'platform_credentials_web.dart';

class AppSecureStorage {
  const AppSecureStorage({
    FlutterSecureStorage storage = const FlutterSecureStorage(),
  }) : _storage = storage;

  final FlutterSecureStorage _storage;

  static const String tmdbReadAccessTokenKey = 'tmdb.readAccessToken';
  static const String fanartTvApiKeyKey = 'fanartTv.apiKey';
  static const String tvdbApiKeyKey = 'tvdb.apiKey';
  static const String tvdbSubscriberPinKey = 'tvdb.subscriberPin';
  static const String anilistAccessTokenKey = 'anilist.accessToken';
  static const String anilistExpiresAtKey = 'anilist.expiresAt';
  static const String malAccessTokenKey = 'mal.accessToken';
  static const String malRefreshTokenKey = 'mal.refreshToken';
  static const String malExpiresAtKey = 'mal.expiresAt';
  static const String shikimoriAccessTokenKey = 'shikimori.accessToken';
  static const String shikimoriRefreshTokenKey = 'shikimori.refreshToken';
  static const String shikimoriExpiresAtKey = 'shikimori.expiresAt';
  static const String shikimoriCustomClientSecretKey =
      'shikimori.customClientSecret';
  static const String trackerAccountWorkspacesKey = 'tracker.accountWorkspaces';
  static const String _fallbackPrefix = 'secureStorageFallback.';
  static final Map<String, String> _sessionValues = {};
  static MacCredentials? _mac;
  static bool _missingMacEntitlement = false;
  static bool get _loginOnly =>
      _missingMacEntitlement || _mac?.temporary == true;
  static MacCredentials? get macCredentials => _mac;

  static MacCredentials prepareMacCredentials(SharedPreferences preferences) {
    _missingMacEntitlement = false;
    final owned = {
      ...backupKeys,
      _discordSessionKey,
      _addonRegistryKey,
      'universalAddons.torrentCompanion.v1',
      'native.push.v1',
    }.map(PrivateQa.key).toSet();
    return _mac = MacCredentials(
      preferences,
      (key) =>
          owned.contains(key) ||
          key.startsWith(PrivateQa.key('mirushinId.session.v1.')),
    );
  }

  static const int _missingKeychainEntitlement = -34018;
  static const Set<int> _keychainAccessDenied = {
    -128, // errSecUserCanceled
    -25293, // errSecAuthFailed
    -25308, // errSecInteractionNotAllowed
  };
  static Future<void> _macLoginKeychainQueue = Future<void>.value();
  static PlatformException? _macLoginKeychainDenied;

  static bool get _canUseMacLoginKeychain =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  static bool _isMissingKeychainEntitlement(PlatformException error) =>
      _canUseMacLoginKeychain && error.details == _missingKeychainEntitlement;

  static Future<T> _withMacLoginKeychain<T>(
    Future<T> Function(MacOsOptions) operation,
  ) {
    // Several credentials are restored at startup. Wait for the outcome of
    // each lookup before submitting another request that might show a prompt.
    final result = _macLoginKeychainQueue.then((_) async {
      final denial = _macLoginKeychainDenied;
      if (denial != null) throw denial;

      final info = await PackageInfo.fromPlatform();
      try {
        return await operation(
          MacOsOptions(
            accountName: '${info.packageName}.credentials',
            usesDataProtectionKeychain: false,
          ),
        );
      } on PlatformException catch (error) {
        if (_keychainAccessDenied.contains(error.details)) {
          _macLoginKeychainDenied = error;
        }
        rethrow;
      }
    });
    _macLoginKeychainQueue = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  @visibleForTesting
  static void resetMacLoginKeychainAccessForTesting() {
    _macLoginKeychainQueue = Future<void>.value();
    _macLoginKeychainDenied = null;
    _mac = null;
    _missingMacEntitlement = false;
  }

  /// Every secret that belongs in a portable MiruShin backup. Keep this list
  /// explicit so a backup cannot read or restore unrelated platform secrets.
  static const List<String> backupKeys = <String>[
    tmdbReadAccessTokenKey,
    fanartTvApiKeyKey,
    tvdbApiKeyKey,
    tvdbSubscriberPinKey,
    anilistAccessTokenKey,
    anilistExpiresAtKey,
    malAccessTokenKey,
    malRefreshTokenKey,
    malExpiresAtKey,
    shikimoriAccessTokenKey,
    shikimoriRefreshTokenKey,
    shikimoriExpiresAtKey,
    shikimoriCustomClientSecretKey,
    trackerAccountWorkspacesKey,
  ];

  Future<Map<String, String>> exportBackupValues() async {
    final Map<String, String> values = <String, String>{};
    for (final String key in backupKeys) {
      final String? value = await _read(key);
      if (value != null && value.isNotEmpty) values[key] = value;
    }
    return values;
  }

  /// Replaces every MiruShin-owned secure value with [values]. Callers are
  /// expected to warn that these credentials are stored in the backup file.
  Future<void> replaceBackupValues(Map<String, String> values) async {
    final Set<String> allowed = backupKeys.toSet();
    String? unsupported;
    for (final String key in values.keys) {
      if (!allowed.contains(key)) {
        unsupported = key;
        break;
      }
    }
    if (unsupported != null) {
      throw ArgumentError.value(unsupported, 'key', 'Unsupported secure key');
    }
    for (final String key in backupKeys) {
      await _delete(key);
    }
    for (final MapEntry<String, String> entry in values.entries) {
      if (entry.value.isNotEmpty) await _write(entry.key, entry.value);
    }
  }

  // MiruShin ID credentials stay outside app backups and preference fallbacks.
  Future<String?> readMirushinIdSession(String project) {
    final key = 'mirushinId.session.v1.$project';
    final mac = _mac;
    if (mac != null) return mac.read(PrivateQa.key(key));
    if (_canUseMacLoginKeychain) {
      return _withMacLoginKeychain((options) {
        return _storage.read(key: PrivateQa.key(key), mOptions: options);
      });
    }
    return readCredential(_storage, PrivateQa.key(key));
  }

  Future<void> writeMirushinIdSession(String project, String? session) {
    final key = 'mirushinId.session.v1.$project';
    final mac = _mac;
    if (mac != null) {
      return mac.write(
        PrivateQa.key(key),
        session,
        sessionFallback: session == null && !project.startsWith('auto.v1.'),
      );
    }
    if (_canUseMacLoginKeychain) {
      return _withMacLoginKeychain((options) {
        return _storage.write(
          key: PrivateQa.key(key),
          value: session,
          mOptions: options,
        );
      });
    }
    return writeCredential(_storage, PrivateQa.key(key), session);
  }

  Future<String?> readTmdbReadAccessToken() {
    return _read(tmdbReadAccessTokenKey);
  }

  Future<void> writeTmdbReadAccessToken(String token) {
    return _writeOrDelete(tmdbReadAccessTokenKey, token);
  }

  Future<String?> readFanartTvApiKey() => _read(fanartTvApiKeyKey);

  Future<void> writeFanartTvApiKey(String key) =>
      _writeOrDelete(fanartTvApiKeyKey, key);

  Future<String?> readTvdbApiKey() => _read(tvdbApiKeyKey);

  Future<void> writeTvdbApiKey(String key) =>
      _writeOrDelete(tvdbApiKeyKey, key);

  Future<String?> readTvdbSubscriberPin() => _read(tvdbSubscriberPinKey);

  Future<void> writeTvdbSubscriberPin(String pin) =>
      _writeOrDelete(tvdbSubscriberPinKey, pin);

  Future<String?> readAniListAccessToken() {
    return _read(anilistAccessTokenKey);
  }

  Future<void> writeAniListAccessToken(String token) {
    return _writeOrDelete(anilistAccessTokenKey, token);
  }

  Future<DateTime?> readAniListExpiresAt() async {
    final String? value = await _read(anilistExpiresAtKey);
    return value == null ? null : DateTime.tryParse(value);
  }

  Future<void> writeAniListExpiresAt(DateTime? value) {
    return value == null
        ? _delete(anilistExpiresAtKey)
        : _write(anilistExpiresAtKey, value.toIso8601String());
  }

  Future<void> writeAniListSession(String token, DateTime? expiresAt) =>
      _writeGroup({
        anilistAccessTokenKey: token,
        anilistExpiresAtKey: expiresAt?.toIso8601String(),
      });

  Future<void> clearAniListSession() => writeAniListSession('', null);

  /// A switch must never remove an account from the saved list without also
  /// making its entire tracker workspace active in the same Keychain item.
  Future<void> writeTrackerWorkspace({
    required AniListSavedAccount? active,
    String? savedAccounts,
  }) => _writeGroup({
    trackerAccountWorkspacesKey: ?savedAccounts,
    anilistAccessTokenKey: active?.accessToken,
    anilistExpiresAtKey: active?.expiresAt.toIso8601String(),
    malAccessTokenKey: active?.malConnection.accessToken,
    malRefreshTokenKey: active?.malConnection.refreshToken,
    malExpiresAtKey: active?.malConnection.expiresAt?.toIso8601String(),
    shikimoriAccessTokenKey: active?.shikimoriConnection.accessToken,
    shikimoriRefreshTokenKey: active?.shikimoriConnection.refreshToken,
    shikimoriExpiresAtKey: active?.shikimoriConnection.expiresAt
        ?.toIso8601String(),
    shikimoriCustomClientSecretKey: active?.shikimoriConnection.clientSecret,
  });

  // A tracker access token, refresh token and expiry must move together.
  // Ad-hoc builds identify themselves on the first missing entitlement.
  Future<void> _writeGroup(Map<String, String?> changes) async {
    final mac = _mac;
    if (mac == null) {
      for (final entry in changes.entries) {
        await _writeOrDelete(entry.key, entry.value ?? '');
      }
      return;
    }
    final batch = <String, String?>{};
    for (final entry in changes.entries) {
      final value = entry.value?.trim() ?? '';
      batch[PrivateQa.key(entry.key)] = value.isEmpty ? null : value;
    }
    if (!_loginOnly) {
      // Empty protected reads can succeed even when the first protected
      // write will fail. Fall back once for the entire transaction.
      try {
        for (final entry in batch.entries) {
          await writeCredential(_storage, entry.key, entry.value);
        }
      } on PlatformException catch (error) {
        if (!_isMissingKeychainEntitlement(error)) rethrow;
        _missingMacEntitlement = true;
      }
    }
    // Entitled installations retain their protected store. Remove stale
    // login Keychain copies on logout even if both stores were used.
    if (!_loginOnly) batch.removeWhere((_, value) => value != null);
    if (batch.isNotEmpty) await mac.writeAll(batch, sessionFallback: true);
    for (final key in changes.keys) {
      _sessionValues.remove(key);
      final fallback = '$_fallbackPrefix$key';
      if (mac.preferences.containsKey(fallback)) {
        await mac.afterWrite(fallback, () => mac.preferences.remove(fallback));
      }
    }
  }

  // MyAnimeList

  Future<String?> readMalAccessToken() => _read(malAccessTokenKey);

  Future<void> writeMalAccessToken(String token) =>
      _writeOrDelete(malAccessTokenKey, token);

  Future<String?> readMalRefreshToken() => _read(malRefreshTokenKey);

  Future<void> writeMalRefreshToken(String token) =>
      _writeOrDelete(malRefreshTokenKey, token);

  Future<DateTime?> readMalExpiresAt() async {
    final String? value = await _read(malExpiresAtKey);
    return value == null ? null : DateTime.tryParse(value);
  }

  Future<void> writeMalExpiresAt(DateTime? value) {
    return value == null
        ? _delete(malExpiresAtKey)
        : _write(malExpiresAtKey, value.toIso8601String());
  }

  Future<void> writeMalSession(
    String token,
    String? refreshToken,
    DateTime? expiresAt,
  ) => _writeGroup({
    malAccessTokenKey: token,
    malRefreshTokenKey: ?refreshToken,
    malExpiresAtKey: expiresAt?.toIso8601String(),
  });

  Future<void> clearMalSession() => writeMalSession('', '', null);

  // Shikimori

  Future<String?> readShikimoriAccessToken() => _read(shikimoriAccessTokenKey);

  Future<void> writeShikimoriAccessToken(String token) =>
      _writeOrDelete(shikimoriAccessTokenKey, token);

  Future<String?> readShikimoriRefreshToken() =>
      _read(shikimoriRefreshTokenKey);

  Future<void> writeShikimoriRefreshToken(String token) =>
      _writeOrDelete(shikimoriRefreshTokenKey, token);

  Future<DateTime?> readShikimoriExpiresAt() async {
    final String? value = await _read(shikimoriExpiresAtKey);
    return value == null ? null : DateTime.tryParse(value);
  }

  Future<void> writeShikimoriExpiresAt(DateTime? value) {
    return value == null
        ? _delete(shikimoriExpiresAtKey)
        : _write(shikimoriExpiresAtKey, value.toIso8601String());
  }

  Future<void> writeShikimoriSession(
    String token,
    String? refreshToken,
    DateTime? expiresAt,
  ) => _writeGroup({
    shikimoriAccessTokenKey: token,
    shikimoriRefreshTokenKey: ?refreshToken,
    shikimoriExpiresAtKey: expiresAt?.toIso8601String(),
  });

  Future<void> clearShikimoriSession() => writeShikimoriSession('', '', null);

  Future<String?> readShikimoriCustomClientSecret() =>
      _read(shikimoriCustomClientSecretKey);

  Future<void> writeShikimoriCustomClientSecret(String secret) =>
      _writeOrDelete(shikimoriCustomClientSecretKey, secret);

  Future<String?> readTrackerAccountWorkspaces() =>
      _read(trackerAccountWorkspacesKey);

  Future<void> writeTrackerAccountWorkspaces(String value) =>
      _writeOrDelete(trackerAccountWorkspacesKey, value);

  // The Discord sign-in is not part of backups. MiruShin ID can copy it in the
  // encrypted connections.
  static const String _discordSessionKey = 'discord.session.v1';

  Future<String?> readDiscordSession() =>
      _readPlatformValue(_discordSessionKey);

  Future<void> writeDiscordSession(String value) =>
      _writePlatformValue(_discordSessionKey, value);

  /// Deletes the sign-in of the removed Google Drive sync.
  Future<void> removeRetiredDriveSync() =>
      RetiredDriveSync.removeLeftovers(_delete);

  // Configured manifest paths and queries can contain credentials. This
  // registry must persist successfully in the OS store before changing state.
  static const String _addonRegistryKey = 'universalAddons.registry.v1';

  Future<String?> readAddonTorrentCompanion() =>
      _readPlatformValue('universalAddons.torrentCompanion.v1');

  Future<void> writeAddonTorrentCompanion(String url) =>
      _writePlatformValue('universalAddons.torrentCompanion.v1', url);

  Future<String?> readAddonRegistry() => _readPlatformValue(_addonRegistryKey);

  Future<void> writeAddonRegistry(String value) =>
      _writePlatformValue(_addonRegistryKey, value);

  // The native receiver belongs to one installation. Never include this
  // pairing in backups or fall back to unencrypted preferences.
  Future<String?> readPushDevice() => _readPlatformValue('native.push.v1');
  Future<void> writePushDevice(String value) =>
      _writePlatformValue('native.push.v1', value);

  Future<void> _writeOrDelete(String key, String value) {
    final String trimmed = value.trim();
    if (trimmed.isEmpty) {
      return _delete(key);
    }
    return _write(key, trimmed);
  }

  Future<String?> _readPlatformValue(String key) async {
    final mac = _mac;
    if (mac != null && _loginOnly) return mac.read(PrivateQa.key(key));
    try {
      final value = await readCredential(_storage, PrivateQa.key(key));
      if (value != null && value.isNotEmpty) return value;
    } on PlatformException catch (error) {
      if (!_isMissingKeychainEntitlement(error)) rethrow;
      if (mac != null) _missingMacEntitlement = true;
    }
    if (!_canUseMacLoginKeychain) return null;
    if (mac != null) return mac.read(PrivateQa.key(key));
    return _withMacLoginKeychain(
      (options) => _storage.read(key: PrivateQa.key(key), mOptions: options),
    );
  }

  Future<void> _writePlatformValue(
    String key,
    String value, {
    bool sessionFallback = false,
  }) async {
    final mac = _mac;
    if (mac != null && _loginOnly) {
      return mac.write(
        PrivateQa.key(key),
        value,
        sessionFallback: sessionFallback,
      );
    }
    try {
      await writeCredential(_storage, PrivateQa.key(key), value);
    } on PlatformException catch (error) {
      if (!_isMissingKeychainEntitlement(error)) rethrow;
      if (mac != null) {
        _missingMacEntitlement = true;
        return mac.write(
          PrivateQa.key(key),
          value,
          sessionFallback: sessionFallback,
        );
      }
      // GitHub's ad-hoc-signed app can use the login Keychain. Scope entries
      // to this app so an independent preview has its own credentials.
      await _withMacLoginKeychain(
        (options) => _storage.write(
          key: PrivateQa.key(key),
          value: value,
          mOptions: options,
        ),
      );
    }
  }

  Future<String?> _read(String key) async {
    if (_mac?.temporary == true) return _readPlatformValue(key);
    if (_sessionValues.containsKey(key)) return _sessionValues[key];
    final preferences = await SharedPreferences.getInstance();
    final fallbackKey = '$_fallbackPrefix$key';
    try {
      final value = await _readPlatformValue(key);
      if (value != null && value.isNotEmpty) {
        if (preferences.containsKey(fallbackKey)) {
          await preferences.remove(fallbackKey);
        }
        return value;
      }
      final legacy = preferences.getString(fallbackKey);
      if (legacy != null && legacy.isNotEmpty && kReleaseMode) {
        await _writePlatformValue(key, legacy);
        await preferences.remove(fallbackKey);
      }
      return legacy;
    } on Object {
      return kReleaseMode ? null : preferences.getString(fallbackKey);
    }
  }

  Future<void> _write(String key, String value) async {
    final preferences = await SharedPreferences.getInstance();
    final fallbackKey = '$_fallbackPrefix$key';
    try {
      await _writePlatformValue(key, value, sessionFallback: true);
      if (_mac?.writeFailed == true) return;
      _sessionValues.remove(key);
      await preferences.remove(fallbackKey);
    } on Object {
      if (kReleaseMode || _mac != null) {
        // Keep the current login usable while the OS credential store is locked.
        _sessionValues[key] = value;
        await preferences.remove(fallbackKey);
        debugPrint('MiruShin could not persist an item in secure storage.');
      } else {
        await preferences.setString(fallbackKey, value);
      }
    }
  }

  Future<void> _delete(String key) async {
    final mac = _mac;
    if (mac != null && _loginOnly) {
      return _writeGroup({key: null});
    }
    _sessionValues.remove(key);
    final SharedPreferences preferences = await SharedPreferences.getInstance();
    await preferences.remove('$_fallbackPrefix$key');
    try {
      if (kIsWeb) {
        await writeCredential(_storage, PrivateQa.key(key), null);
      } else {
        await _storage.delete(key: PrivateQa.key(key));
      }
    } catch (_) {
      // The local fallback was already removed.
    }
    if (mac != null) {
      return mac.write(PrivateQa.key(key), null, sessionFallback: true);
    }
    if (_canUseMacLoginKeychain) {
      try {
        await _withMacLoginKeychain(
          (options) =>
              _storage.delete(key: PrivateQa.key(key), mOptions: options),
        );
      } catch (_) {
        // The login Keychain can be unavailable when it is locked.
      }
    }
  }
}
