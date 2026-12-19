import 'dart:js_interop';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:web/web.dart' as web;

import 'id_session_store_web.dart';

// Use the same protected IndexedDB storage as MiruShin ID, with a separate
// namespace. Serialize migration, rotation and logout for each credential.
Future<String?> _locked(String key, Future<String?> Function() action) async {
  final result = await web.window.navigator.locks
      .request(
        'mirushin.credential.$key',
        (() => action().then((value) => value?.toJS).toJS).toJS,
      )
      .toDart;
  return (result as JSString?)?.toDart;
}

const _store = IdSessionStore();
String _slot(String key) => 'credential.v1.$key';

Future<String?> readCredential(FlutterSecureStorage legacy, String key) =>
    _locked(key, () async {
      final current = await _store.read(_slot(key));
      if (current != null) return current.isEmpty ? null : current;
      final value = await legacy.read(key: key);
      if (value == null || value.isEmpty) return null;
      try {
        await _store.write(_slot(key), value);
        if (await legacy.read(key: key) == value) await legacy.delete(key: key);
      } on Object {
        // The previous encrypted entry is still usable if migration fails.
      }
      return value;
    });

Future<void> writeCredential(
  FlutterSecureStorage legacy,
  String key,
  String? value,
) async {
  await _locked(key, () async {
    // If the old store is inaccessible on logout, an encrypted tombstone
    // prevents a stale token from being imported on a subsequent launch.
    await _store.write(_slot(key), value ?? '');
    try {
      await legacy.delete(key: key);
      if (value == null) await _store.write(_slot(key), null);
    } on Object {
      /* The committed IndexedDB value remains authoritative. */
    }
    return null;
  });
}
