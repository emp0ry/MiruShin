import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/app_constants.dart';
import '../platform/legacy_js_names.dart';

class SettingsPreferences {
  const SettingsPreferences(this._preferences, {this.afterCredentialWrite});

  final Future<void> Function(String, Future<void> Function())?
  afterCredentialWrite;

  Future<void> _withCredentials(String key, Future<void> Function() persist) =>
      afterCredentialWrite?.call(key, persist) ?? persist();

  final SharedPreferences _preferences;

  static const String themeModeKey = 'settings.themeMode';
  static const String appLanguageKey = 'settings.appLanguage';
  static const String metadataLanguageKey = 'settings.metadataLanguage';
  static const String accentColorKey = 'settings.accentColor';
  static const String compactModeKey = 'settings.compactMode';
  static const String compactCardsKey = 'settings.compactCards';
  // Keep desktop and phone consent separate when restoring preferences.
  static bool get _phone =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  static String get discordRpcEnabledKey =>
      _phone ? 'settings.discordMobileEnabled' : 'settings.discordRpcEnabled';
  static const bool discordRpcDefault = false;
  static const String tmdbUseCustomKeyKey = 'settings.tmdbUseCustomKey';
  static const String tvdbEnabledKey = 'settings.tvdbEnabled';
  static const String tmdbLanguageKey = 'settings.tmdbLanguage';
  static const String tmdbRegionKey = 'settings.tmdbRegion';
  static const String tmdbShowAdultContentKey = 'settings.tmdbShowAdultContent';
  static const String cacheLimitMbKey = 'settings.cacheLimitMb';
  static const String cacheRetentionKey = 'settings.cacheRetention';
  static const String anilistMobileClientIdKey =
      'settings.anilistMobileClientId';
  static const String anilistDesktopClientIdKey =
      'settings.anilistDesktopClientId';
  static const String anilistDesktopPortKey = 'settings.anilistDesktopPort';
  static const String anilistViewerIdKey = 'settings.anilistViewerId';
  static const String anilistViewerNameKey = 'settings.anilistViewerName';
  static const String anilistAvatarUrlKey = 'settings.anilistAvatarUrl';
  static const String anilistShowAdultContentKey =
      'settings.anilistShowAdultContent';
  static const String anilistTitleLanguageKey = 'settings.anilistTitleLanguage';
  static const String anilistLibraryDefaultPageKey =
      'settings.anilistLibraryDefaultPage';
  static const String anilistSavedAccountsKey = 'settings.anilistSavedAccounts';
  static const String canonicalLibraryOwnerAniListIdKey =
      'settings.canonicalLibraryOwnerAniListId';
  static const String selectedLibraryAniListIdKey =
      'settings.selectedLibraryAniListId';
  static const String anilistScoreFormatKey = 'settings.anilistScoreFormat';
  static const String anilistUserSettingsCacheKey =
      'settings.anilistUserSettingsCache';
  static const String legacyWebProxyUrlKey = LegacyJsNames.workerUrlKey;
  static const String startupPageKey = 'settings.startupPage';
  static const String primaryTrackerSourceKey = 'settings.primaryTrackerSource';
  // MyAnimeList
  static const String malViewerIdKey = 'settings.malViewerId';
  static const String malViewerNameKey = 'settings.malViewerName';
  static const String malAvatarUrlKey = 'settings.malAvatarUrl';
  static const String malUseCustomCredentialsKey =
      'settings.malUseCustomCredentials';
  static const String malCustomClientIdDesktopKey =
      'settings.malCustomClientIdDesktop';
  static const String malCustomClientIdMobileKey =
      'settings.malCustomClientIdMobile';
  // Shikimori
  static const String shikimoriViewerIdKey = 'settings.shikimoriViewerId';
  static const String shikimoriViewerNameKey = 'settings.shikimoriViewerName';
  static const String shikimoriAvatarUrlKey = 'settings.shikimoriAvatarUrl';
  static const String shikimoriUseCustomCredentialsKey =
      'settings.shikimoriUseCustomCredentials';
  static const String shikimoriCustomClientIdKey =
      'settings.shikimoriCustomClientId';
  static const String shikimoriCustomClientSecretKey =
      'settings.shikimoriCustomClientSecret';

  String? readThemeMode() => _preferences.getString(themeModeKey);

  String? readAppLanguage() => _preferences.getString(appLanguageKey);

  String? readMetadataLanguage() => _preferences.getString(metadataLanguageKey);

  int? readAccentColor() => _preferences.getInt(accentColorKey);

  bool readCompactMode() => _preferences.getBool(compactModeKey) ?? false;

  bool readCompactCards() => _preferences.getBool(compactCardsKey) ?? true;

  bool readDiscordRpcEnabled() =>
      _preferences.getBool(discordRpcEnabledKey) ?? discordRpcDefault;

  bool readTmdbUseCustomKey() =>
      _preferences.getBool(tmdbUseCustomKeyKey) ?? false;

  bool readTvdbEnabled() => _preferences.getBool(tvdbEnabledKey) ?? false;

  Future<void> saveTvdbEnabled(bool value) =>
      _preferences.setBool(tvdbEnabledKey, value);

  String readTmdbLanguage() =>
      _preferences.getString(tmdbLanguageKey) ?? 'en-US';

  String readTmdbRegion() => _preferences.getString(tmdbRegionKey) ?? 'US';

  bool readTmdbShowAdultContent() =>
      _preferences.getBool(tmdbShowAdultContentKey) ?? false;

  int readCacheLimitMb() => _preferences.getInt(cacheLimitMbKey) ?? 2048;

  String? readCacheRetention() => _preferences.getString(cacheRetentionKey);

  String readAniListMobileClientId() =>
      _preferences.getString(anilistMobileClientIdKey) ??
      AppConstants.aniListMobileClientId;

  String readAniListDesktopClientId() =>
      _preferences.getString(anilistDesktopClientIdKey) ??
      AppConstants.aniListDesktopClientId;

  int readAniListDesktopPort() =>
      _preferences.getInt(anilistDesktopPortKey) ??
      AppConstants.aniListDesktopCallbackPort;

  int? readAniListViewerId() => _preferences.getInt(anilistViewerIdKey);

  String? readAniListViewerName() =>
      _preferences.getString(anilistViewerNameKey);

  String? readAniListAvatarUrl() => _preferences.getString(anilistAvatarUrlKey);

  bool readAniListShowAdultContent() =>
      _preferences.getBool(anilistShowAdultContentKey) ?? false;

  String readAniListTitleLanguage() =>
      _preferences.getString(anilistTitleLanguageKey) ?? 'ROMAJI';

  String? readAniListLibraryDefaultPage() =>
      _preferences.getString(anilistLibraryDefaultPageKey);

  List<Map<String, dynamic>> readAniListSavedAccounts() {
    final List<String>? list = _preferences.getStringList(
      anilistSavedAccountsKey,
    );
    if (list == null) return <Map<String, dynamic>>[];
    return list
        .map((String s) {
          try {
            final Object? decoded = jsonDecode(s);
            return decoded is Map<String, dynamic> ? decoded : null;
          } catch (_) {
            return null;
          }
        })
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  int? readCanonicalLibraryOwnerAniListId() =>
      _preferences.getInt(canonicalLibraryOwnerAniListIdKey);

  int? readSelectedLibraryAniListId() =>
      _preferences.getInt(selectedLibraryAniListIdKey);

  String readAniListScoreFormat() {
    final String value =
        _preferences.getString(anilistScoreFormatKey) ?? 'POINT_10_DECIMAL';
    return value == 'SMILEY' ? 'POINT_3' : value;
  }

  String readLegacyWebProxyUrl() =>
      _preferences.getString(legacyWebProxyUrlKey) ??
      const String.fromEnvironment('MIRUSHIN_WEB_PROXY');

  String? readStartupPage() => _preferences.getString(startupPageKey);

  String? readAniListUserSettingsCache() =>
      _preferences.getString(anilistUserSettingsCacheKey);

  Future<void> saveThemeMode(String value) {
    return _preferences.setString(themeModeKey, value);
  }

  Future<void> saveAppLanguage(String value) {
    return _preferences.setString(appLanguageKey, value);
  }

  Future<void> saveMetadataLanguage(String? value) {
    if (value == null || value.isEmpty) {
      return _preferences.remove(metadataLanguageKey);
    }
    return _preferences.setString(metadataLanguageKey, value);
  }

  Future<void> saveAccentColor(int value) {
    return _preferences.setInt(accentColorKey, value);
  }

  Future<void> saveCompactMode(bool value) {
    return _preferences.setBool(compactModeKey, value);
  }

  Future<void> saveCompactCards(bool value) {
    return _preferences.setBool(compactCardsKey, value);
  }

  Future<void> saveDiscordRpcEnabled(bool value) {
    return _preferences.setBool(discordRpcEnabledKey, value);
  }

  Future<void> saveTmdbUseCustomKey(bool value) {
    return _preferences.setBool(tmdbUseCustomKeyKey, value);
  }

  Future<void> saveTmdbLanguage(String value) {
    return _preferences.setString(tmdbLanguageKey, value);
  }

  Future<void> saveTmdbRegion(String value) {
    return _preferences.setString(tmdbRegionKey, value);
  }

  Future<void> saveTmdbShowAdultContent(bool value) {
    return _preferences.setBool(tmdbShowAdultContentKey, value);
  }

  Future<void> saveCacheLimitMb(int value) {
    return _preferences.setInt(cacheLimitMbKey, value);
  }

  Future<void> saveCacheRetention(String value) {
    return _preferences.setString(cacheRetentionKey, value);
  }

  Future<void> saveAniListMobileClientId(String value) {
    return _preferences.setString(anilistMobileClientIdKey, value.trim());
  }

  Future<void> saveAniListDesktopClientId(String value) {
    return _preferences.setString(anilistDesktopClientIdKey, value.trim());
  }

  Future<void> saveAniListDesktopPort(int value) {
    return _preferences.setInt(anilistDesktopPortKey, value);
  }

  Future<void> saveAniListShowAdultContent(bool value) =>
      _preferences.setBool(anilistShowAdultContentKey, value);

  Future<void> saveAniListTitleLanguage(String value) =>
      _preferences.setString(anilistTitleLanguageKey, value);

  Future<void> saveAniListLibraryDefaultPage(String value) =>
      _preferences.setString(anilistLibraryDefaultPageKey, value);

  Future<void> saveAniListSavedAccounts(
    List<Map<String, dynamic>> accounts,
  ) async {
    await _preferences.setStringList(
      anilistSavedAccountsKey,
      accounts.map((Map<String, dynamic> a) => jsonEncode(a)).toList(),
    );
  }

  Future<void> clearAniListSavedAccounts() => _withCredentials(
    anilistSavedAccountsKey,
    () => _preferences.remove(anilistSavedAccountsKey),
  );

  Future<void> saveCanonicalLibraryOwnerAniListId(int viewerId) =>
      _withCredentials(
        canonicalLibraryOwnerAniListIdKey,
        () => _preferences.setInt(canonicalLibraryOwnerAniListIdKey, viewerId),
      );

  Future<void> saveSelectedLibraryAniListId(int viewerId) => _withCredentials(
    selectedLibraryAniListIdKey,
    () => _preferences.setInt(selectedLibraryAniListIdKey, viewerId),
  );

  Future<void> saveAniListScoreFormat(String value) => _preferences.setString(
    anilistScoreFormatKey,
    value == 'SMILEY' ? 'POINT_3' : value,
  );

  Future<void> saveStartupPage(String value) =>
      _preferences.setString(startupPageKey, value);

  Future<void> saveLegacyWebProxyUrl(String value) {
    final String trimmed = value.trim();
    if (trimmed.isEmpty) {
      return _preferences.remove(legacyWebProxyUrlKey);
    }
    return _preferences.setString(legacyWebProxyUrlKey, trimmed);
  }

  Future<void> saveAniListUserSettingsCache(String? value) {
    if (value == null || value.trim().isEmpty) {
      return _preferences.remove(anilistUserSettingsCacheKey);
    }
    return _preferences.setString(anilistUserSettingsCacheKey, value);
  }

  // Tracker primary source + MAL/Shikimori connections

  String? readPrimaryTrackerSource() =>
      _preferences.getString(primaryTrackerSourceKey);

  Future<void> savePrimaryTrackerSource(String value) => _withCredentials(
    primaryTrackerSourceKey,
    () => _preferences.setString(primaryTrackerSourceKey, value),
  );

  int? readMalViewerId() => _preferences.getInt(malViewerIdKey);

  String? readMalViewerName() => _preferences.getString(malViewerNameKey);

  String? readMalAvatarUrl() => _preferences.getString(malAvatarUrlKey);

  bool readMalUseCustomCredentials() =>
      _preferences.getBool(malUseCustomCredentialsKey) ?? false;

  String readMalCustomClientIdDesktop() =>
      _preferences.getString(malCustomClientIdDesktopKey) ?? '';

  String readMalCustomClientIdMobile() =>
      _preferences.getString(malCustomClientIdMobileKey) ?? '';

  int? readShikimoriViewerId() => _preferences.getInt(shikimoriViewerIdKey);

  String? readShikimoriViewerName() =>
      _preferences.getString(shikimoriViewerNameKey);

  String? readShikimoriAvatarUrl() =>
      _preferences.getString(shikimoriAvatarUrlKey);

  bool readShikimoriUseCustomCredentials() =>
      _preferences.getBool(shikimoriUseCustomCredentialsKey) ?? false;

  String readShikimoriCustomClientId() =>
      _preferences.getString(shikimoriCustomClientIdKey) ?? '';

  String readShikimoriCustomClientSecret() =>
      _preferences.getString(shikimoriCustomClientSecretKey) ?? '';

  Future<void> saveMalUseCustomCredentials(bool value) => _withCredentials(
    malUseCustomCredentialsKey,
    () => _preferences.setBool(malUseCustomCredentialsKey, value),
  );

  Future<void> saveMalCustomClientIdDesktop(String value) => _withCredentials(
    malCustomClientIdDesktopKey,
    () => _preferences.setString(malCustomClientIdDesktopKey, value.trim()),
  );

  Future<void> saveMalCustomClientIdMobile(String value) => _withCredentials(
    malCustomClientIdMobileKey,
    () => _preferences.setString(malCustomClientIdMobileKey, value.trim()),
  );

  Future<void> saveShikimoriUseCustomCredentials(bool value) =>
      _withCredentials(
        shikimoriUseCustomCredentialsKey,
        () => _preferences.setBool(shikimoriUseCustomCredentialsKey, value),
      );

  Future<void> saveShikimoriCustomClientId(String value) => _withCredentials(
    shikimoriCustomClientIdKey,
    () => _preferences.setString(shikimoriCustomClientIdKey, value.trim()),
  );

  Future<void> clearShikimoriCustomClientSecret() => _withCredentials(
    shikimoriCustomClientSecretKey,
    () => _preferences.remove(shikimoriCustomClientSecretKey),
  );

  Future<void> saveMalViewer({
    required int? id,
    required String? name,
    required String? avatarUrl,
  }) => _saveViewer(
    idKey: malViewerIdKey,
    nameKey: malViewerNameKey,
    avatarKey: malAvatarUrlKey,
    id: id,
    name: name,
    avatarUrl: avatarUrl,
  );

  Future<void> saveShikimoriViewer({
    required int? id,
    required String? name,
    required String? avatarUrl,
  }) => _saveViewer(
    idKey: shikimoriViewerIdKey,
    nameKey: shikimoriViewerNameKey,
    avatarKey: shikimoriAvatarUrlKey,
    id: id,
    name: name,
    avatarUrl: avatarUrl,
  );

  Future<void> _saveViewer({
    required String idKey,
    required String nameKey,
    required String avatarKey,
    required int? id,
    required String? name,
    required String? avatarUrl,
  }) => _withCredentials(idKey, () async {
    if (id == null) {
      await _preferences.remove(idKey);
    } else {
      await _preferences.setInt(idKey, id);
    }
    if (name == null || name.isEmpty) {
      await _preferences.remove(nameKey);
    } else {
      await _preferences.setString(nameKey, name);
    }
    if (avatarUrl == null || avatarUrl.isEmpty) {
      await _preferences.remove(avatarKey);
    } else {
      await _preferences.setString(avatarKey, avatarUrl);
    }
  });

  Future<void> saveAniListViewer({
    required int? id,
    required String? name,
    required String? avatarUrl,
  }) => _saveViewer(
    idKey: anilistViewerIdKey,
    nameKey: anilistViewerNameKey,
    avatarKey: anilistAvatarUrlKey,
    id: id,
    name: name,
    avatarUrl: avatarUrl,
  );
}
