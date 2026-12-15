import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Each read/modify/write runs in one IndexedDB transaction. WebKit can return
/// stale localStorage values across processes even when tabs use Web Locks.
class RussianBucketStore {
  const RussianBucketStore();
  static const _store = 'buckets';
  static const _prefix = 'shikimori.ru.web.v3.';
  static const _data = 'flutter.metadata.cache.';
  static const _touch = 'flutter.metadata.cacheTouched.';
  static Future<web.IDBDatabase>? _connection;

  Future<web.IDBDatabase> _open() {
    final done = Completer<web.IDBDatabase>();
    final request = web.window.indexedDB.open('mirushin.public.russian.v3', 1);
    final copied = <String>[];
    request.onupgradeneeded = ((web.Event event) {
      final db = request.result as web.IDBDatabase;
      final store = db.createObjectStore(_store);
      // Migrate only public text, retaining the existing budget and keys.
      for (var i = 0; i < 32; i++) {
        final key = '$_prefix$i';
        try {
          final raw = web.window.localStorage.getItem('$_data$key');
          if (raw == null) continue;
          final decoded = jsonDecode(raw) as String;
          if (jsonDecode(decoded) is! Map) continue;
          store.put(decoded.toJS, key.toJS);
          copied.add(key);
        } catch (_) {}
      }
    }).toJS;
    request.onsuccess = ((web.Event event) {
      final db = request.result as web.IDBDatabase;
      db.onversionchange = ((web.Event event) {
        db.close();
        _connection = null;
      }).toJS;
      db.onclose = ((web.Event event) {
        _connection = null;
      }).toJS;
      for (final key in copied) {
        _removeLegacy(key);
      }
      done.complete(db);
    }).toJS;
    request.onerror = ((web.Event event) {
      _connection = null;
      done.completeError(StateError('Public text index unavailable'));
    }).toJS;
    return done.future;
  }

  void _removeLegacy(String key) {
    try {
      web.window.localStorage.removeItem('$_data$key');
      web.window.localStorage.removeItem('$_touch$key');
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> read(String key) => _run(key);

  Future<void> update(
    String key,
    void Function(Map<String, dynamic>) change,
  ) async {
    await _run(key, change);
  }

  Future<Map<String, dynamic>?> _run(
    String? key, [
    void Function(Map<String, dynamic>)? change,
  ]) async {
    try {
      final db = await (_connection ??= _open());
      final writable = key == null || change != null;
      final tx = db.transaction(
        _store.toJS,
        writable ? 'readwrite' : 'readonly',
      );
      final done = Completer<Map<String, dynamic>?>();
      Map<String, dynamic>? result;
      tx.oncomplete = ((web.Event event) {
        done.complete(result);
      }).toJS;
      tx.onabort = ((web.Event event) {
        done.complete(null);
      }).toJS;
      final store = tx.objectStore(_store);
      if (key == null) {
        store.clear();
      } else {
        final request = store.get(key.toJS);
        request.onsuccess = ((web.Event event) {
          final raw = request.result;
          if (raw != null) {
            try {
              result =
                  jsonDecode((raw as JSString).toDart) as Map<String, dynamic>;
            } catch (_) {}
          }
          if (change != null) {
            try {
              final values = result ?? <String, dynamic>{};
              change(values);
              store.put(jsonEncode(values).toJS, key.toJS);
            } catch (_) {
              tx.abort();
            }
          }
        }).toJS;
      }
      return await done.future;
    } catch (_) {
      // Disabled storage must not take down catalog browsing.
      return null;
    }
  }

  Future<void> removeByPrefix(String prefix) async {
    if (prefix != _prefix) return;
    await _run(null);
    for (var i = 0; i < 32; i++) {
      _removeLegacy('$prefix$i');
    }
  }
}
