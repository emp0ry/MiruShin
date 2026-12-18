import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

// Keep this storage separate from preferences, addon exports and catalog data.
// A non-extractable key protects against raw data copies. Like all browser
// storage, this still requires trusted scripts on the application origin.
extension type _Envelope._(JSObject _) implements JSObject {
  external _Envelope({
    required web.CryptoKey key,
    required JSUint8Array iv,
    required JSArrayBuffer ciphertext,
  });
  external web.CryptoKey get key;
  external JSUint8Array get iv;
  external JSArrayBuffer get ciphertext;
}

class IdSessionStore {
  const IdSessionStore();
  static const _store = 'sessions';
  static const _storageTimeout = Duration(seconds: 10);

  Future<web.IDBDatabase> _open() {
    final result = Completer<web.IDBDatabase>();
    final request = web.window.indexedDB.open('mirushin.id.v1', 1);
    request.onupgradeneeded = ((web.Event _) {
      (request.result as web.IDBDatabase).createObjectStore(_store);
    }).toJS;
    request.onerror = ((web.Event _) {
      result.completeError(StateError('Sign-in storage unavailable'));
    }).toJS;
    request.onsuccess = ((web.Event _) {
      result.complete(request.result as web.IDBDatabase);
    }).toJS;
    return result.future;
  }

  // Resolve writes only once committed. Never hold a transaction across a
  // WebCrypto await (WebKit can auto-commit an inactive transaction).
  Future<_Envelope?> _run(
    String project, {
    bool write = false,
    _Envelope? data,
  }) async {
    final db = await _open().timeout(_storageTimeout);
    try {
      final tx = db.transaction(_store.toJS, write ? 'readwrite' : 'readonly');
      final store = tx.objectStore(_store);
      final id = project.toJS;
      final request = !write
          ? store.get(id)
          : data == null
          ? store.delete(id)
          : store.put(data, id);
      final done = Completer<_Envelope?>();
      tx.oncomplete = ((web.Event _) {
        done.complete(write ? null : request.result as _Envelope?);
      }).toJS;
      tx.onabort = ((web.Event _) {
        done.completeError(StateError('Sign-in storage transaction failed'));
      }).toJS;
      // WebKit may wait indefinitely for the OS to allow persisting a
      // non-extractable key. Abort the write instead of leaving a late commit
      // pending after the settings page reports failure.
      return await done.future.timeout(
        _storageTimeout,
        onTimeout: () {
          try {
            tx.abort();
          } on Object {
            // A completed transaction cannot be aborted.
          }
          throw TimeoutException('Protected browser storage unavailable');
        },
      );
    } finally {
      db.close();
    }
  }

  JSObject _algorithm(String project, JSUint8Array iv) =>
      <String, Object>{
            'name': 'AES-GCM',
            'iv': iv,
            'additionalData': utf8.encode(project).toJS,
          }.jsify()!
          as JSObject;

  Future<String?> read(String project) async {
    final data = await _run(project);
    if (data == null) return null;
    final plain =
        await web.window.crypto.subtle
                .decrypt(
                  _algorithm(project, data.iv),
                  data.key,
                  data.ciphertext,
                )
                .toDart
            as JSArrayBuffer;
    return utf8.decode(plain.toDart.asUint8List());
  }

  Future<void> write(String project, String? data) async {
    if (data == null) {
      await _run(project, write: true);
      return;
    }
    final crypto = web.window.crypto;
    final iv = Uint8List(12).toJS;
    crypto.getRandomValues(iv);
    final key =
        await crypto.subtle
                .generateKey(
                  {'name': 'AES-GCM', 'length': 256}.jsify()!,
                  false,
                  ['encrypt'.toJS, 'decrypt'.toJS].toJS,
                )
                .toDart
            as web.CryptoKey;
    final ciphertext =
        await crypto.subtle
                .encrypt(_algorithm(project, iv), key, utf8.encode(data).toJS)
                .toDart
            as JSArrayBuffer;
    await _run(
      project,
      write: true,
      data: _Envelope(key: key, iv: iv, ciphertext: ciphertext),
    );
  }
}
