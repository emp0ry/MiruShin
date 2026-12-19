import 'dart:convert';
import 'dart:js_interop';

import '../domain/sora_models.dart';

@JS('miruSora.call')
external JSPromise<JSString> _request(JSString op, JSString data);
@JS('miruSora.status')
external JSString _status();
@JS('miruSora.cancel')
external void _cancel(JSString id, JSBoolean searches);

Map<String, dynamic> soraConnection() {
  try {
    return jsonDecode(_status().toDart) as Map<String, dynamic>;
  } on Object {
    return const {};
  }
}

void cancelSoraRequests(String id, bool searches) =>
    _cancel(id.toJS, searches.toJS);

Future<dynamic> soraRequest(
  String op,
  Map<String, dynamic> data, {
  Set<String>? media,
}) async {
  final String raw;
  try {
    raw = (await _request(op.toJS, jsonEncode(data).toJS).toDart).toDart;
  } on Object {
    throw const SoraAddonException(
      'Sora Web could not start. Reload the page.',
    );
  }
  final result = jsonDecode(raw) as Map<String, dynamic>;
  final error = result['error'];
  if (error == null) {
    final urls = result['media'];
    if (urls is List) media?.addAll(urls.whereType<String>());
    return result['value'];
  }
  final host = result['host'];
  final message = switch (error) {
    'pairing' || 'setup' => 'Check the pairing key and the Worker secret.',
    'endpoint' => 'Enter your HTTPS workers.dev address without a path.',
    'host' when host is String && host.isNotEmpty =>
      'Add the source hostname to ALLOWED_HOSTS and reconnect. ($host)',
    'host' => 'Add the source hostname to ALLOWED_HOSTS and reconnect.',
    'url' => 'Sora Web requires a public HTTPS address.',
    'method' => 'This request method is not supported in Sora Web.',
    'post' =>
      'This POST request is not allowed by your Worker. Check POST_RULES.',
    'update' => 'Update your Sora Worker to use POST requests.',
    'clock' => 'Check the clock on your device.',
    'storage' =>
      'Browser storage is full or unavailable. Allow site data or free up space and retry.',
    'offline' => 'Connect your Worker in Addons → Sora Web first.',
    'cancel' => 'Sora request cancelled.',
    'limit' => 'The Sora request or response is too large.',
    'busy' => 'The Sora queue is full. Try again shortly.',
    'timeout' => 'Sora timed out after 30 seconds. Try again.',
    'sandbox' || 'module' => 'This module could not run in Sora Web.',
    'redirect' => 'Use the final HTTPS link without redirects.',
    'type' => 'The source returned an unsupported document type.',
    'direct' => 'This source does not allow direct browser playback.',
    'upstream403' => 'The source denied the Worker request (HTTP 403).',
    'browserLimit' =>
      'Your Worker reached its browser limit. Wait a moment or choose another source.',
    'upstream520' =>
      'The source returned HTTP 520 to your Worker. Try again later.',
    'upstream' => 'The Worker could not read the source.',
    _ => 'Could not reach your Worker. Check the address and deployment.',
  };
  throw SoraAddonException(
    message,
    directHost: error == 'upstream403' ? result['directHost'] as String? : null,
    retryWithAnotherTitle: !const {
      'direct',
      'host',
      'url',
      'method',
      'upstream403',
      'upstream520',
      'browserLimit',
      'post',
      'update',
      'offline',
      'setup',
      'pairing',
      'clock',
      'busy',
      'cancel',
      'sandbox',
    }.contains(error),
  );
}
