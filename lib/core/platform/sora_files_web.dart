import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:web/web.dart' as web;

// Files only. The pairing key, Legacy consent and user settings stay separate.
const _prefix = 'mirushin.web_file.mirushin_web/sora_addons/';
const _store = 'files';
Future<web.IDBDatabase>? _connection;

Future<web.IDBDatabase> _open() async {
  final prefs = await SharedPreferences.getInstance();
  final ready = Completer<web.IDBDatabase>();
  final request = web.window.indexedDB.open('mirushin.sora.files', 1);
  final copied = <String, String>{};
  request.onupgradeneeded = ((web.Event _) {
    // Creating the store and copying the original files are one transaction.
    // A failed upgrade rolls back the schema too, so the next open can retry.
    try {
      final store = (request.result as web.IDBDatabase).createObjectStore(
        _store,
      );
      for (final key in prefs.getKeys().where((k) => k.startsWith(_prefix))) {
        final text = prefs.getString(key);
        if (text == null) continue;
        store.put(text.toJS, key.substring(_prefix.length).toJS);
        copied[key] = text;
      }
    } on Object {
      request.transaction?.abort();
    }
  }).toJS;
  request.onerror = ((web.Event _) {
    ready.completeError(StateError('Browser addon storage is unavailable.'));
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
    ready.complete(db);
  }).toJS;
  final db = await ready.future;
  // Only release unchanged legacy copies after the upgrade committed.
  for (final entry in copied.entries) {
    try {
      final raw = web.window.localStorage.getItem('flutter.${entry.key}');
      if (raw != null && jsonDecode(raw) == entry.value) {
        await prefs.remove(entry.key);
      }
    } on Object {
      // A retained copy is safe. IndexedDB is authoritative after migration.
    }
  }
  return db;
}

Future<void> _run(
  void Function(web.IDBObjectStore) enqueue, {
  bool write = false,
}) async {
  final web.IDBDatabase db;
  try {
    db = await (_connection ??= _open());
  } on Object {
    _connection = null;
    rethrow;
  }
  final tx = db.transaction(_store.toJS, write ? 'readwrite' : 'readonly');
  final done = Completer<void>();
  tx.oncomplete = ((web.Event _) => done.complete()).toJS;
  tx.onabort = ((web.Event _) {
    done.completeError(StateError('Browser addon storage transaction failed.'));
  }).toJS;
  // Queue every request synchronously so WebKit cannot commit between writes.
  try {
    enqueue(tx.objectStore(_store));
  } on Object {
    tx.abort();
  }
  await done.future;
}

Future<String?> read(String path) async {
  late web.IDBRequest request;
  await _run((store) {
    request = store.get(path.toJS);
  });
  return (request.result as JSString?)?.toDart;
}

Future<Map<String, String>> snapshot() async {
  late web.IDBRequest keys, values;
  await _run((store) {
    keys = store.getAllKeys();
    values = store.getAll();
  });
  final names = (keys.result as JSArray<JSString>).toDart;
  final contents = (values.result as JSArray<JSString>).toDart;
  return {
    for (var i = 0; i < names.length; i++) names[i].toDart: contents[i].toDart,
  };
}

Future<void> commit(
  Map<String, String> files, {
  bool replace = false,
  String? removeAddon,
}) => _run((store) {
  if (replace) store.clear();
  if (removeAddon != null) {
    store.delete('$removeAddon/manifest.json'.toJS);
    store.delete('$removeAddon/module.js'.toJS);
  }
  for (final entry in files.entries) {
    store.put(entry.value.toJS, entry.key.toJS);
  }
}, write: true);
