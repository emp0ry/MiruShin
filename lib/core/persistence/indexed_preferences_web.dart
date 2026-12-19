import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';
import 'package:web/web.dart' as web;

/// Back the existing Flutter preference API with per-key IndexedDB writes.
/// The platform interface passes fully prefixed keys. Other origin data and
/// the separate credential stores are never enumerated into preferences.
class IndexedPreferences extends SharedPreferencesStorePlatform {
  IndexedPreferences({this.name = 'mirushin.preferences.v1'});
  final String name;
  static const _store = 'preferences';
  static const _prefix = 'flutter.';
  static const _theme = 'flutter.settings.themeMode';
  Future<web.IDBDatabase>? _connection;

  Future<web.IDBDatabase> _open() {
    final ready = Completer<web.IDBDatabase>();
    final request = web.window.indexedDB.open(name, 1);
    final copied = <String, String>{};
    request.onupgradeneeded = ((web.Event _) {
      try {
        final store = (request.result as web.IDBDatabase).createObjectStore(
          _store,
        );
        final web.Storage local;
        try {
          local = web.window.localStorage;
        } on Object {
          // A new profile can use IndexedDB without a legacy storage area.
          return;
        }
        for (var i = 0; i < local.length; i++) {
          final key = local.key(i);
          if (key == null || !key.startsWith(_prefix)) continue;
          // RussianBucketStore migrates these public text buckets itself.
          if (key.startsWith('flutter.metadata.cache.shikimori.ru.web.v3.') ||
              key.startsWith(
                'flutter.metadata.cacheTouched.shikimori.ru.web.v3.',
              )) {
            continue;
          }
          final raw = local.getItem(key);
          if (raw == null || _decode(raw) == null) continue;
          store.put(raw.toJS, key.toJS);
          copied[key] = raw;
        }
      } on Object {
        request.transaction?.abort();
      }
    }).toJS;
    request.onerror = ((web.Event _) {
      _connection = null;
      ready.completeError(StateError('Could not open browser preferences'));
    }).toJS;
    request.onsuccess = ((web.Event _) {
      final db = request.result as web.IDBDatabase;
      db.onversionchange = ((web.Event _) {
        db.close();
        _connection = null;
      }).toJS;
      db.onclose = ((web.Event _) {
        _connection = null;
      }).toJS;
      // The upgrade is committed now. Never remove a concurrent change.
      try {
        final local = web.window.localStorage;
        for (final entry in copied.entries) {
          if (entry.key != _theme && local.getItem(entry.key) == entry.value) {
            local.removeItem(entry.key);
          }
        }
      } on Object {
        /* IndexedDB is authoritative after a successful upgrade. */
      }
      ready.complete(db);
    }).toJS;
    return ready.future;
  }

  static Object? _decode(String raw) {
    try {
      final value = jsonDecode(raw);
      if (value is List && value.every((e) => e is String)) {
        return value.cast<String>();
      }
      if (value is String || value is num || value is bool) return value;
    } on FormatException {
      /* Ignore malformed legacy values individually. */
    }
    return null;
  }

  Future<void> _run(
    void Function(web.IDBObjectStore) enqueue, {
    bool write = false,
  }) async {
    final db = await (_connection ??= _open());
    final tx = db.transaction(_store.toJS, write ? 'readwrite' : 'readonly');
    final done = Completer<void>();
    tx.oncomplete = ((web.Event _) => done.complete()).toJS;
    tx.onabort = ((web.Event _) => done.completeError(
      StateError('Could not commit browser preferences'),
    )).toJS;
    try {
      enqueue(tx.objectStore(_store));
    } on Object {
      tx.abort();
    }
    return done.future;
  }

  @override
  Future<Map<String, Object>> getAll() => getAllWithPrefix(_prefix);

  @override
  Future<Map<String, Object>> getAllWithPrefix(String prefix) =>
      getAllWithParameters(
        GetAllParameters(filter: PreferencesFilter(prefix: prefix)),
      );

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    late web.IDBRequest keys, values;
    await _run((store) {
      keys = store.getAllKeys();
      values = store.getAll();
    });
    final names = (keys.result as JSArray<JSString>).toDart;
    final data = (values.result as JSArray<JSString>).toDart;
    final result = <String, Object>{};
    final filter = parameters.filter;
    for (var i = 0; i < names.length; i++) {
      final key = names[i].toDart;
      if (!key.startsWith(filter.prefix) ||
          filter.allowList?.contains(key) == false) {
        continue;
      }
      final value = _decode(data[i].toDart);
      if (value != null) result[key] = value;
    }
    return result;
  }

  // Only the pre-Flutter splash reads this optional, non-sensitive hint.
  // Failing to cache it cannot prevent saving a theme.
  void _mirrorTheme(String? raw) {
    try {
      final local = web.window.localStorage;
      if (raw == null) {
        local.removeItem(_theme);
      } else {
        local.setItem(_theme, raw);
      }
    } on Object {
      /* The app applies the saved theme on the first frame. */
    }
  }

  @override
  Future<bool> setValue(String valueType, String key, Object? value) async {
    final raw = jsonEncode(value);
    await _run((store) => store.put(raw.toJS, key.toJS), write: true);
    if (key == _theme) _mirrorTheme(raw);
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    await _run((store) => store.delete(key.toJS), write: true);
    if (key == _theme) _mirrorTheme(null);
    return true;
  }

  @override
  Future<bool> clear() => clearWithPrefix(_prefix);

  @override
  Future<bool> clearWithPrefix(String prefix) => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: prefix)),
  );

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    final filter = parameters.filter;
    bool matches(String key) =>
        key.startsWith(filter.prefix) &&
        (filter.allowList?.contains(key) ?? true);
    await _run((store) {
      final keys = store.getAllKeys();
      keys.onsuccess = ((web.Event _) {
        for (final key in (keys.result as JSArray<JSString>).toDart) {
          if (matches(key.toDart)) store.delete(key);
        }
      }).toJS;
    }, write: true);
    if (matches(_theme)) _mirrorTheme(null);
    return true;
  }
}

void configurePreferences() {
  SharedPreferencesStorePlatform.instance = IndexedPreferences();
}
