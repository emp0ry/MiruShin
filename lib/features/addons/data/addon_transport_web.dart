import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../protocol/addon_urls.dart';
import 'addon_transport.dart';

bool get available => web.window.isSecureContext;

Future<AddonPayload> fetch(
  Uri uri, {
  required bool allowLocal,
  required AddonCancellation cancellation,
  required int maxBytes,
  required String accept,
  Duration deadline = const Duration(seconds: 12),
}) async {
  if (!available) {
    throw const AddonException(
      'Open MiruShin on HTTPS or localhost to use web addons.',
    );
  }
  final Uri canonical = addonHttpUri(web.URL(uri.toString()).href);
  final bool loopback =
      canonical.host == 'localhost' ||
      canonical.host.endsWith('.localhost') ||
      canonical.host == '::1' ||
      RegExp(r'^127(?:\.\d{1,3}){3}$').hasMatch(canonical.host);
  final bool local = isLocalAddonHost(canonical.host);
  if (_restrictedLiteral(canonical.host) ||
      (canonical.scheme != 'https' && !loopback)) {
    throw const AddonException(
      'Use an HTTPS addon, or authorize a localhost addon.',
    );
  }
  if (local && !allowLocal) throw const AddonLocalPermissionRequired();
  cancellation.check();
  final web.AbortController abort = web.AbortController();
  final Completer<void> finished = Completer<void>();
  final Timer timer = Timer(deadline, () => abort.abort());
  unawaited(
    Future.any([cancellation.cancelled, finished.future]).then((_) {
      if (cancellation.isCancelled) abort.abort();
    }),
  );
  try {
    final web.Headers headers = web.Headers()..set('Accept', accept);
    final web.Response response = await web.window
        .fetch(
          canonical.toString().toJS,
          web.RequestInit(
            method: 'GET',
            headers: headers,
            mode: 'cors',
            credentials: 'omit',
            redirect: 'error',
            referrerPolicy: 'no-referrer',
            cache: 'no-store',
            signal: abort.signal,
          ),
        )
        .toDart;
    if (response.status != 200) {
      throw AddonException(
        'The addon server returned HTTP ${response.status}.',
        status: response.status,
      );
    }
    final int? size = int.tryParse(
      response.headers.get('Content-Length') ?? '',
    );
    if (size != null && size > maxBytes) {
      throw const AddonException('The addon response is too large.');
    }
    final web.ReadableStream? stream = response.body;
    if (stream == null) {
      throw const AddonException('The addon response is empty.');
    }
    final web.ReadableStreamDefaultReader reader =
        web.ReadableStreamDefaultReader(stream);
    final BytesBuilder bytes = BytesBuilder(copy: false);
    while (true) {
      final web.ReadableStreamReadResult result = await reader.read().toDart;
      cancellation.check();
      if (result.done) break;
      final Uint8List chunk = (result.value! as JSUint8Array).toDart;
      if (bytes.length + chunk.length > maxBytes) {
        throw const AddonException('The addon response is too large.');
      }
      bytes.add(chunk);
    }
    return AddonPayload(
      bytes.takeBytes(),
      contentType: response.headers.get('Content-Type'),
      cacheControl: response.headers.get('Cache-Control'),
    );
  } on AddonException {
    rethrow;
  } on Object {
    cancellation.check();
    throw const AddonException(
      'The browser could not read this addon. Check its HTTPS, CORS, redirect, or local-network settings.',
    );
  } finally {
    timer.cancel();
    finished.complete();
    abort.abort();
  }
}

bool _restrictedLiteral(String host) {
  // URL has already normalized dotted, decimal and hexadecimal literals.
  if (host.contains(':')) {
    return host == '::' ||
        host.startsWith('::ffff:') ||
        host.startsWith('ff') ||
        RegExp(r'^fe[89ab]').hasMatch(host);
  }
  final octets = host.split('.').map(int.tryParse).toList();
  if (octets.length != 4 || octets.any((part) => part == null)) return false;
  final int first = octets.first!;
  final int second = octets[1]!;
  return first == 0 ||
      first >= 224 ||
      (first == 169 && second == 254) ||
      (first == 100 && second >= 64 && second <= 127);
}
