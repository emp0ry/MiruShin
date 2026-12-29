import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../platform/private_qa.dart';
import '../utils/settings_preferences.dart';

enum MacAccess { checking, migrate, unlock, failed, ready }

/// One login Keychain item for the ad-hoc macOS app. The build marker only
/// selects when to explain the macOS dialog. Keychain still authorizes access.
class MacCredentials extends ChangeNotifier {
  MacCredentials(this.preferences, this.isOwnedKey);

  final SharedPreferences preferences;
  final bool Function(String) isOwnedKey;
  static const _channel = MethodChannel('mirushin/mac_credentials');
  static final _marker = PrivateQa.key('mac.keychain.lastBuild');
  final _values = <String, String>{};
  final _staged = <String, String>{};
  final _metadata = <String, Future<void> Function()>{};
  Future<void> _tail = Future.value();
  String _build = '';
  bool _exists = false;
  bool _seenVault = false;
  bool _busy = false;
  bool _approved = false;
  bool _temporary = false;
  bool _writeFailed = false;
  int _count = 0;
  MacAccess _access = MacAccess.checking;

  MacAccess get access => _access;
  bool get temporary => _temporary;
  bool get writeFailed => _writeFailed;
  int get count => _count;
  bool get canStartFresh =>
      _approved && !_seenVault && _count > 0 && _access == MacAccess.failed;
  int get completed => _staged.length;

  Future<void> _mark(String build) async {
    try {
      await preferences.setString(_marker, build);
    } on Object {
      // A missing hint only means we explain the prompt again next launch.
    }
  }

  /// Never interpret a cancelled read, incomplete snapshot or malformed record
  /// as an empty account. No providers run before the user makes a choice.
  Future<void> open({bool requested = false}) async {
    if (_busy || _access == MacAccess.ready) return;
    _busy = true;
    if (requested && _access == MacAccess.migrate) _approved = true;
    _access = MacAccess.checking;
    notifyListeners();
    try {
      final info = (await _channel.invokeMapMethod<String, dynamic>(
        'inspect',
      ))!;
      _build = info['build'] as String;
      _exists = info['vault'] as bool;
      if (!_exists && _seenVault) throw StateError('Keychain item missing');
      _seenVault = _exists;
      final keys = (info['legacy'] as List)
          .cast<String>()
          .where(isOwnedKey)
          .toSet();
      if (!_exists && _count > 0 && keys.length < _count) {
        throw StateError('Keychain entries changed during import');
      }
      _count = _exists ? 0 : keys.length;
      if (_exists) {
        if (!requested &&
            (_build.isEmpty || preferences.get(_marker) != _build)) {
          _access = MacAccess.unlock;
          return;
        }
        final raw = await _channel.invokeMethod<String>('readVault');
        final decoded = jsonDecode(raw!) as Map;
        if (decoded['version'] != 2) throw const FormatException();
        _values.addAll(Map<String, String>.from(decoded['values'] as Map));
      } else if (keys.isNotEmpty) {
        if (!_approved) {
          _access = MacAccess.migrate;
          return;
        }
        _staged.removeWhere((key, _) => !keys.contains(key));
        for (final key in keys) {
          if (_staged.containsKey(key)) continue;
          final value = await _channel.invokeMethod<String>('readLegacy', {
            'key': key,
          });
          if (value == null) throw StateError('Keychain item unavailable');
          _staged[key] = value;
          notifyListeners();
        }
        final encoded = _encode(_staged);
        await _store(encoded);
        final saved = await _channel.invokeMethod<String>('readVault');
        if (saved != encoded) throw StateError('Keychain verification failed');
        _values.addAll(_staged);
        // The new item (including an empty one after sign-out) is authoritative.
        // Stop cleanup on the first denial. Do not prompt again on later starts.
        for (final key in keys) {
          try {
            if (await _channel.invokeMethod<bool>('deleteLegacy', {
                  'key': key,
                }) !=
                true) {
              break;
            }
          } on Object {
            break;
          }
        }
      }
      _staged.clear();
      if (_exists) await _mark(_build);
      _access = MacAccess.ready;
    } on Object {
      await _mark('');
      _access = MacAccess.failed;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  // An old installation can be inaccessible even with the correct password.
  // Only offer this after an explicit import attempt. A create-only operation
  // cannot overwrite a vault that appeared in the meantime.
  Future<void> startFresh() async {
    if (_busy || !canStartFresh) return;
    _busy = true;
    _access = MacAccess.checking;
    notifyListeners();
    try {
      await _store(_encode({}));
      await _disablePreviousSync();
      _staged.clear();
      await _mark(_build);
      _access = MacAccess.ready;
    } on Object {
      _access = MacAccess.failed;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  // An empty add-on registry must never be synced as deletions against the
  // previous profile. Let the user enable sync again after reconnecting.
  Future<void> _disablePreviousSync() async {
    await preferences.remove('mirushinId.sync.v1');
  }

  /// Keep tracker identity preferences paired with their tokens. A temporary
  /// sign-in must never change the owner of the next normal session.
  Future<void> continueTemporarily() async {
    if (_busy || _access == MacAccess.ready) return;
    _busy = true;
    SharedPreferencesStorePlatform.instance =
        InMemorySharedPreferencesStore.withData({
          for (final key in preferences.getKeys())
            'flutter.$key': preferences.get(key)!,
        });
    // The legacy SharedPreferences API caches values above the platform store.
    // Remove inherited logins and sync consent from that cache as well.
    await _disablePreviousSync();
    for (final key in preferences.getKeys().toList()) {
      if (key.startsWith('mirushinId.portable.v1.') ||
          key.startsWith('secureStorageFallback.') ||
          key == SettingsPreferences.anilistSavedAccountsKey ||
          key == SettingsPreferences.shikimoriCustomClientSecretKey) {
        await preferences.remove(key);
      }
    }
    _busy = false;
    _staged.clear();
    _values.clear();
    _temporary = true;
    _access = MacAccess.ready;
    notifyListeners();
  }

  String _encode(Map<String, String> values) =>
      jsonEncode({'version': 2, 'values': values});

  Future<void> _store(String encoded) async {
    final ok = await _channel.invokeMethod<bool>('writeVault', {
      'value': encoded,
      'create': !_exists,
    });
    if (ok != true) throw StateError('Keychain save failed');
    _exists = true;
    _seenVault = true;
  }

  Future<String?> read(String key) async {
    await _tail;
    if (_access != MacAccess.ready) throw StateError('Keychain not ready');
    return _values[key];
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Tracker settings can stay usable in memory while locked. Callers that
  /// require durable storage (ID, add-ons) must observe failures instead.
  Future<void> write(
    String key,
    String? value, {
    bool sessionFallback = false,
  }) => writeAll({key: value}, sessionFallback: sessionFallback);

  Future<void> writeAll(
    Map<String, String?> changes, {
    bool sessionFallback = false,
  }) => _enqueue(() async {
    if (_access != MacAccess.ready) throw StateError('Keychain not ready');
    if (changes.entries.every((entry) => _values[entry.key] == entry.value)) {
      return;
    }
    final next = Map.of(_values);
    for (final entry in changes.entries) {
      final value = entry.value;
      if (value == null) {
        next.remove(entry.key);
      } else {
        next[entry.key] = value;
      }
    }
    if (!_temporary) {
      try {
        if (_writeFailed) throw StateError('Keychain waiting for retry');
        await _save(next);
      } on Object {
        if (!sessionFallback) rethrow;
        _writeFailed = true;
        notifyListeners();
      }
    }
    _values
      ..clear()
      ..addAll(next);
  });

  Future<void> _save(Map<String, String> values) async {
    final creating = !_exists;
    await _store(_encode(values));
    if (creating) await _mark(_build);
    if (_writeFailed) {
      while (_metadata.isNotEmpty) {
        final entry = _metadata.entries.first;
        await entry.value();
        if (identical(_metadata[entry.key], entry.value)) {
          _metadata.remove(entry.key);
        }
      }
      _writeFailed = false;
      notifyListeners();
    }
  }

  // Preserve the last successful token and viewer as a pair across restarts.
  // Also defer removing an old preference until its secure copy is durable.
  Future<void> afterWrite(String key, Future<void> Function() persist) async {
    if (_writeFailed) {
      _metadata[key] = persist;
    } else {
      await persist();
    }
  }

  Future<void> retrySave() => _enqueue(() async {
    if (!_writeFailed || _temporary) return;
    try {
      await _save(_values);
    } on Object {
      // Keep the warning visible. Only a user action retries a failed write.
    }
  });
}
