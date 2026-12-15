import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/platform/io_compat.dart' if (dart.library.io) 'dart:io';
import '../../../core/security/app_secure_storage.dart';

class MiruShinBackupException implements Exception {
  const MiruShinBackupException(this.message);

  final String message;

  @override
  String toString() => message;
}

class MiruShinBackupService {
  MiruShinBackupService({
    required SharedPreferences preferences,
    AppSecureStorage secureStorage = const AppSecureStorage(),
    Future<dynamic> Function()? supportDirectoryProvider,
  }) : _preferences = preferences,
       _supportDirectoryProvider = supportDirectoryProvider;

  static const String formatName = 'mirushin-full-backup';
  static const int formatVersion = 2;
  static const List<String> includedData = <String>[
    'appSettings',
    'pageAndLibraryState',
    'playerSettingsAndStreamChoices',
    'watchWithFriendsRelayAndTrustSettings',
    'anilistUserSettings',
    'trackerProfileAvatars',
    'addonsAndSourceState',
  ];
  static const Set<String> _privatePreferenceKeys = {
    'settings.anilistSavedAccounts',
    'settings.shikimoriCustomClientSecret',
    'settings.anilistAccessToken',
    'settings.malAccessToken',
    'settings.malRefreshToken',
    'settings.shikimoriAccessToken',
    'settings.shikimoriRefreshToken',
  };
  static bool _deviceOnly(String key) =>
      key.startsWith('localAddonChoice.') ||
      key.startsWith('mirushinId.') ||
      key.startsWith('drive.') ||
      key.startsWith('downloads.inventory.') ||
      key.startsWith('google.drive.') ||
      key.contains('.drive.') ||
      key == 'settings.googleDriveLibrarySyncEnabled' ||
      key == 'settings.soraWebProxyUrl' ||
      key == 'sora.moduleSources' ||
      key.startsWith('network_addon') ||
      RegExp(
        r'(password|accessToken|refreshToken|apiKey|clientSecret|subscriberPin)',
        caseSensitive: false,
      ).hasMatch(key);

  static const String _siteCookiesFile = 'cloudflare_cookies.json';
  static const String _secureFallbackPrefix = 'secureStorageFallback.';
  static const String _webSoraFilePrefix =
      'mirushin.web_file.mirushin_web/sora_addons/';
  static const List<String> _temporaryPreferencePrefixes = <String>[
    'metadata.cache.',
    'metadata.cacheTouched.',
  ];

  final SharedPreferences _preferences;
  final Future<dynamic> Function()? _supportDirectoryProvider;

  static Future<MiruShinBackupService> create() async {
    return MiruShinBackupService(
      preferences: await SharedPreferences.getInstance(),
    );
  }

  Future<String> createBackupJson() async {
    final files = await _snapshotSoraFiles()
      ..remove(_siteCookiesFile);
    final registry = files['registry.json'];
    if (registry != null) {
      final decoded = jsonDecode(registry);
      if (decoded is Map && decoded['addons'] is List) {
        for (final addon in decoded['addons'] as List) {
          if (addon is! Map) continue;
          final url = addon['manifestUrl'];
          if (url is String &&
              !url.startsWith('mirushin-local-addon://') &&
              !RegExp(
                r'^https://[a-zA-Z0-9.-]+/manifest\.json$',
              ).hasMatch(url)) {
            throw const MiruShinBackupException(
              'A configured addon URL cannot be saved in an unencrypted backup.',
            );
          }
        }
      }
    }
    final Map<String, dynamic> document = <String, dynamic>{
      'format': formatName,
      'version': formatVersion,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'containsSecrets': false,
      'includedData': includedData,
      'preferences': _snapshotPreferences(includeInternalValues: false),
      'files': <String, dynamic>{'soraAddons': files},
    };
    return const JsonEncoder.withIndent('  ').convert(document);
  }

  Future<void> importBackupJson(String raw) async {
    final _ParsedBackup backup = _parse(raw);
    final Map<String, dynamic> previousPreferences = _snapshotPreferences(
      includeInternalValues: true,
    );
    final Map<String, String> previousSoraFiles = await _snapshotSoraFiles();

    try {
      await _replacePreferences({
        ...backup.preferences,
        // Cloud consent and age preferences belong to this account and device.
        for (final entry in previousPreferences.entries)
          if (_deviceOnly(entry.key)) entry.key: entry.value,
        for (final entry in previousPreferences.entries)
          if (_privatePreferenceKeys.contains(entry.key))
            entry.key: entry.value,
      });
      await _replaceSoraFiles({
        ...backup.soraFiles,
        if (previousSoraFiles[_siteCookiesFile] != null)
          _siteCookiesFile: previousSoraFiles[_siteCookiesFile]!,
      });
    } on Object catch (error) {
      try {
        await _replacePreferences(previousPreferences);
        await _replaceSoraFiles(previousSoraFiles);
      } on Object catch (rollbackError) {
        throw MiruShinBackupException(
          'Import failed ($error) and rollback failed ($rollbackError).',
        );
      }
      if (error is MiruShinBackupException) rethrow;
      throw MiruShinBackupException('Could not restore backup: $error');
    }
  }

  Map<String, dynamic> _snapshotPreferences({
    required bool includeInternalValues,
  }) {
    final Map<String, dynamic> values = <String, dynamic>{};
    final List<String> keys = _preferences.getKeys().toList()..sort();
    for (final String key in keys) {
      if (!includeInternalValues &&
          (_deviceOnly(key) ||
              _privatePreferenceKeys.contains(key) ||
              key.startsWith(_secureFallbackPrefix) ||
              key.startsWith(_webSoraFilePrefix) ||
              _temporaryPreferencePrefixes.any(key.startsWith))) {
        continue;
      }
      final Object? value = _preferences.get(key);
      if (!includeInternalValues &&
          RegExp(r'https?://[^\s"]*(?:[?@#]|%3[fF])').hasMatch('$value')) {
        continue;
      }
      final Map<String, dynamic>? encoded = _encodePreference(value);
      if (encoded != null) values[key] = encoded;
    }
    return values;
  }

  Map<String, dynamic>? _encodePreference(Object? value) {
    if (value is String) {
      return <String, dynamic>{'type': 'string', 'value': value};
    }
    if (value is bool) {
      return <String, dynamic>{'type': 'bool', 'value': value};
    }
    if (value is int) {
      return <String, dynamic>{'type': 'int', 'value': value};
    }
    if (value is double) {
      return <String, dynamic>{'type': 'double', 'value': value};
    }
    if (value is List<Object?> &&
        value.every((Object? item) => item is String)) {
      return <String, dynamic>{
        'type': 'stringList',
        'value': List<String>.from(value),
      };
    }
    return null;
  }

  _ParsedBackup _parse(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (error) {
      throw MiruShinBackupException('Backup is not valid JSON: $error');
    }
    if (decoded is! Map) {
      throw const MiruShinBackupException('Backup root must be an object.');
    }
    final Map<String, dynamic> root = _stringMap(decoded, 'backup root');
    if (root['format'] != formatName) {
      throw const MiruShinBackupException(
        'This is not a MiruShin full-backup file.',
      );
    }
    final Object? rawVersion = root['version'];
    if (rawVersion != 1 && rawVersion != formatVersion) {
      throw MiruShinBackupException(
        'Unsupported backup version: ${root['version']}.',
      );
    }

    final Map<String, dynamic> rawPreferences = _stringMap(
      root['preferences'],
      'preferences',
    );
    final Map<String, dynamic> preferences = <String, dynamic>{};
    for (final MapEntry<String, dynamic> entry in rawPreferences.entries) {
      if (entry.key.isEmpty || entry.key.startsWith(_secureFallbackPrefix)) {
        throw MiruShinBackupException(
          'Backup contains an invalid preference key: ${entry.key}.',
        );
      }
      if (_deviceOnly(entry.key)) continue;
      if (!_privatePreferenceKeys.contains(entry.key)) {
        preferences[entry.key] = _validatePreference(entry.key, entry.value);
      }
    }

    // Validate legacy envelopes without granting imported sessions any authority.
    final rawSecure = rawVersion == 1
        ? _stringMap(root['secureStorage'], 'secureStorage')
        : <String, dynamic>{};
    final Set<String> allowedSecure = AppSecureStorage.backupKeys.toSet();

    for (final MapEntry<String, dynamic> entry in rawSecure.entries) {
      if (!allowedSecure.contains(entry.key) || entry.value is! String) {
        throw MiruShinBackupException(
          'Backup contains an invalid secure-storage value: ${entry.key}.',
        );
      }
    }

    final Map<String, dynamic> files = _stringMap(root['files'], 'files');
    final Map<String, dynamic> rawSoraFiles = _stringMap(
      files['soraAddons'],
      'files.soraAddons',
    );
    final Map<String, String> soraFiles = <String, String>{};
    for (final MapEntry<String, dynamic> entry in rawSoraFiles.entries) {
      final String relative = _safeRelativePath(entry.key);
      if (soraFiles.containsKey(relative)) {
        throw MiruShinBackupException(
          'Backup contains the addon file path more than once: $relative.',
        );
      }
      if (entry.value is! String) {
        throw MiruShinBackupException(
          'Addon file $relative must contain text.',
        );
      }
      if (relative != _siteCookiesFile) {
        soraFiles[relative] = entry.value as String;
      }
    }

    return _ParsedBackup(preferences: preferences, soraFiles: soraFiles);
  }

  Map<String, dynamic> _validatePreference(String key, Object? value) {
    final Map<String, dynamic> encoded = _stringMap(value, 'preference $key');
    final Object? rawValue = encoded['value'];
    switch (encoded['type']) {
      case 'string':
        if (rawValue is String) return encoded;
        break;
      case 'bool':
        if (rawValue is bool) return encoded;
        break;
      case 'int':
        if (rawValue is int) return encoded;
        break;
      case 'double':
        if (rawValue is num) {
          return <String, dynamic>{
            'type': 'double',
            'value': rawValue.toDouble(),
          };
        }
        break;
      case 'stringList':
        if (rawValue is List<dynamic> && rawValue.every((e) => e is String)) {
          return <String, dynamic>{
            'type': 'stringList',
            'value': rawValue.cast<String>(),
          };
        }
        break;
    }
    throw MiruShinBackupException(
      'Preference $key has an unsupported type or value.',
    );
  }

  Map<String, dynamic> _stringMap(Object? value, String label) {
    if (value is! Map) {
      throw MiruShinBackupException('$label must be an object.');
    }
    final Map<String, dynamic> result = <String, dynamic>{};
    for (final MapEntry<dynamic, dynamic> entry in value.entries) {
      if (entry.key is! String) {
        throw MiruShinBackupException('$label contains a non-string key.');
      }
      result[entry.key as String] = entry.value;
    }
    return result;
  }

  Future<void> _replacePreferences(Map<String, dynamic> values) async {
    if (!await _preferences.clear()) {
      throw const MiruShinBackupException(
        'Could not clear the current preferences.',
      );
    }
    final List<String> keys = values.keys.toList()..sort();
    for (final String key in keys) {
      final Map<String, dynamic> encoded = _stringMap(
        values[key],
        'preference $key',
      );
      final Object? value = encoded['value'];
      final bool saved = switch (encoded['type']) {
        'string' => await _preferences.setString(key, value as String),
        'bool' => await _preferences.setBool(key, value as bool),
        'int' => await _preferences.setInt(key, value as int),
        'double' => await _preferences.setDouble(
          key,
          (value as num).toDouble(),
        ),
        'stringList' => await _preferences.setStringList(
          key,
          (value as List<dynamic>).cast<String>(),
        ),
        _ => false,
      };
      if (!saved) {
        throw MiruShinBackupException('Could not restore preference $key.');
      }
    }
  }

  Future<Map<String, String>> _snapshotSoraFiles() async {
    if (kIsWeb) {
      final Map<String, String> files = <String, String>{};
      for (final String key in _preferences.getKeys()) {
        if (!key.startsWith(_webSoraFilePrefix)) continue;
        final String? value = _preferences.getString(key);
        if (value == null) continue;
        files[_safeRelativePath(key.substring(_webSoraFilePrefix.length))] =
            value;
      }
      return _rewriteSoraRegistryPaths(files);
    }

    final Directory? root = await _soraRootDirectory();
    if (root == null || !await root.exists()) return <String, String>{};
    final Map<String, String> files = <String, String>{};
    await for (final FileSystemEntity entity in root.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final String relative = _safeRelativePath(
        p.relative(entity.path, from: root.path).replaceAll('\\', '/'),
      );
      files[relative] = await entity.readAsString();
    }
    final Map<String, String> sorted = Map<String, String>.fromEntries(
      files.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );
    return _rewriteSoraRegistryPaths(sorted);
  }

  Future<void> _replaceSoraFiles(Map<String, String> files) async {
    if (kIsWeb) {
      final Map<String, String> rebased = _rewriteSoraRegistryPaths(
        files,
        rootPath: 'mirushin_web/sora_addons',
        posixRoot: true,
      );
      final List<String> oldKeys = _preferences
          .getKeys()
          .where((String key) => key.startsWith(_webSoraFilePrefix))
          .toList(growable: false);
      for (final String key in oldKeys) {
        await _preferences.remove(key);
      }
      for (final MapEntry<String, String> entry in rebased.entries) {
        await _preferences.setString(
          '$_webSoraFilePrefix${_safeRelativePath(entry.key)}',
          entry.value,
        );
      }
      return;
    }

    final Directory? root = await _soraRootDirectory();
    if (root == null) {
      if (files.isNotEmpty) {
        throw const MiruShinBackupException(
          'Application support storage is unavailable.',
        );
      }
      return;
    }
    final Map<String, String> rebased = _rewriteSoraRegistryPaths(
      files,
      rootPath: root.path,
    );
    if (await root.exists()) await root.delete(recursive: true);
    if (rebased.isEmpty) return;
    await root.create(recursive: true);
    for (final MapEntry<String, String> entry in rebased.entries) {
      final String relative = _safeRelativePath(entry.key);
      final File target = File(
        p.joinAll(<String>[root.path, ...p.posix.split(relative)]),
      );
      await target.parent.create(recursive: true);
      await target.writeAsString(entry.value, flush: true);
    }
  }

  Map<String, String> _rewriteSoraRegistryPaths(
    Map<String, String> files, {
    String? rootPath,
    bool posixRoot = false,
  }) {
    final Map<String, String> rewritten = Map<String, String>.from(files);
    final String? rawRegistry = rewritten['registry.json'];
    if (rawRegistry == null) return rewritten;

    final Object? decoded;
    try {
      decoded = jsonDecode(rawRegistry);
    } on FormatException catch (error) {
      throw MiruShinBackupException('Addon registry is not valid JSON: $error');
    }
    final Map<String, dynamic> registry = _stringMap(decoded, 'addon registry');
    final Object? rawAddons = registry['addons'];
    if (rawAddons is! List<dynamic>) {
      throw const MiruShinBackupException(
        'Addon registry addons must be a list.',
      );
    }
    final List<Map<String, dynamic>> addons = <Map<String, dynamic>>[];
    for (final Object? rawAddon in rawAddons) {
      final Map<String, dynamic> addon = _stringMap(
        rawAddon,
        'addon registry entry',
      );
      final Object? rawId = addon['id'];
      if (rawId is! String || !_isSafeAddonDirectoryName(rawId)) {
        throw MiruShinBackupException(
          'Addon registry contains an invalid addon id: $rawId.',
        );
      }
      final String manifestRelative = p.posix.join(rawId, 'manifest.json');
      final String scriptRelative = p.posix.join(rawId, 'module.js');
      addon['manifestPath'] = rootPath == null
          ? manifestRelative
          : posixRoot
          ? p.posix.join(rootPath, manifestRelative)
          : p.joinAll(<String>[rootPath, rawId, 'manifest.json']);
      addon['scriptPath'] = rootPath == null
          ? scriptRelative
          : posixRoot
          ? p.posix.join(rootPath, scriptRelative)
          : p.joinAll(<String>[rootPath, rawId, 'module.js']);
      addons.add(addon);
    }
    registry['addons'] = addons;
    rewritten['registry.json'] = const JsonEncoder.withIndent(
      '  ',
    ).convert(registry);
    return rewritten;
  }

  bool _isSafeAddonDirectoryName(String value) {
    if (value.isEmpty || value == '.' || value == '..') return false;
    return RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(value);
  }

  Future<Directory?> _soraRootDirectory() async {
    try {
      final Future<dynamic> Function()? provider = _supportDirectoryProvider;
      final dynamic support = provider == null
          ? await getApplicationSupportDirectory()
          : await provider();
      final String supportPath = support.path as String;
      if (supportPath.trim().isEmpty) return null;
      return Directory(p.join(supportPath, 'sora_addons'));
    } on Object {
      return null;
    }
  }

  String _safeRelativePath(String raw) {
    final String normalized = p.posix.normalize(raw.replaceAll('\\', '/'));
    if (normalized.isEmpty ||
        normalized == '.' ||
        p.posix.isAbsolute(normalized) ||
        normalized == '..' ||
        normalized.startsWith('../') ||
        normalized.contains(':')) {
      throw MiruShinBackupException('Unsafe addon file path: $raw.');
    }
    return normalized;
  }
}

class _ParsedBackup {
  const _ParsedBackup({required this.preferences, required this.soraFiles});

  final Map<String, dynamic> preferences;
  final Map<String, String> soraFiles;
}
