import 'dart:convert';
import 'package:web/web.dart' as web;

/// A deliberate, local read only for a user-selected encrypted transfer.
/// Never expose the pairing key through the addon bridge or its status API.
Map<String, dynamic>? readSoraPairing() {
  final raw = web.window.localStorage.getItem('mirushin.sora.connection.v1');
  if (raw == null) return null;
  final value = jsonDecode(raw) as Map<String, dynamic>;
  return {'origin': value['origin'] as String, 'key': value['key'] as String};
}
