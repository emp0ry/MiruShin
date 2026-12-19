import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'id_session_store_web.dart';

const _slot = 'mirushin.sora.connection.v1';
const _store = IdSessionStore();

@JS('miruSora.initialize')
external JSPromise<JSAny?> _initialize(JSFunction read, JSFunction write);

/// Invoked under the Sora Web Lock. A browser grant stays with its exact
/// pairing and never goes into the portable connection projection.
Future<String?> _readSoraRecord() async {
  final current = await _store.read(_slot);
  if (current != null) return current;
  final String? raw;
  try {
    raw = web.window.localStorage.getItem(_slot);
    if (raw == null) return null;
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic> ||
        value['origin'] is! String ||
        value['key'] is! String ||
        value['hosts'] is! List) {
      return null;
    }
  } on Object {
    // A missing or unreadable legacy entry must not prevent a fresh pairing.
    return null;
  }
  await _store.write(_slot, raw);
  if (web.window.localStorage.getItem(_slot) == raw) {
    web.window.localStorage.removeItem(_slot);
  }
  return raw;
}

Future<void> initializeSoraPairing() async {
  try {
    await _initialize(
      (() => _readSoraRecord().then((raw) => raw?.toJS).toJS).toJS,
      ((JSString? raw) => _store.write(_slot, raw?.toDart).toJS).toJS,
    ).toDart.timeout(const Duration(seconds: 10));
  } on Object {
    // A denied browser store must not block the rest of the app.
  }
}

/// Never expose the key through the addon bridge or its status API.
Future<Map<String, dynamic>?> readSoraPairing() async {
  final raw = await _store.read(_slot);
  if (raw == null) return null;
  final value = jsonDecode(raw) as Map<String, dynamic>;
  return {'origin': value['origin'] as String, 'key': value['key'] as String};
}
