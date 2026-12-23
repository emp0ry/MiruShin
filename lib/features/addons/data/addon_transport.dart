import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../protocol/addon_urls.dart';
import 'addon_transport_stub.dart'
    if (dart.library.io) 'addon_transport_io.dart'
    if (dart.library.js_interop) 'addon_transport_web.dart'
    as platform;

typedef AddonJson = Map<String, Object?>;

class AddonCancellation {
  final Completer<void> _cancelled = Completer<void>();
  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get cancelled => _cancelled.future;

  void cancel() {
    if (!isCancelled) _cancelled.complete();
  }

  void check() {
    if (isCancelled) throw const AddonException('Addon request was cancelled.');
  }
}

typedef AddonFetch =
    Future<AddonPayload> Function(
      Uri uri, {
      required bool allowLocal,
      required AddonCancellation cancellation,
      required int maxBytes,
      required String accept,
    });

class AddonPayload {
  const AddonPayload(this.bytes, {this.contentType, this.cacheControl});

  final Uint8List bytes;
  final String? contentType;
  final String? cacheControl;
}

bool get addonTransportAvailable => platform.available;

/// The details of a series with over a thousand episodes take several MiB.
const int _maxJsonBytes = 8 * 1024 * 1024;

class AddonTransport {
  AddonTransport({AddonFetch? fetch}) : _fetch = fetch ?? platform.fetch;

  final AddonFetch _fetch;
  final Map<Uri, _CachedJson> _cache = {};
  final Map<Uri, Object> _pendingJsonWrites = {};
  int _active = 0;
  final Map<AddonCancellation, int> _activeCancellations = {};
  bool _closed = false;

  void close() {
    _closed = true;
    for (final cancellation in _activeCancellations.keys) {
      cancellation.cancel();
    }
    clearCache();
  }

  void _checkOpen() {
    if (_closed) throw const AddonException('Addon request was cancelled.');
  }

  Future<AddonJson> json(
    Uri uri, {
    required bool allowLocal,
    required AddonCancellation cancellation,
    bool refresh = false,
  }) async {
    _checkOpen();
    cancellation.check();
    final _CachedJson? cached = _cache[uri];
    if (!refresh &&
        cached != null &&
        cached.allowLocal == allowLocal &&
        cached.expires.isAfter(DateTime.now())) {
      return _decode(cached.bytes);
    }
    _cache.remove(uri);
    final write = Object();
    _pendingJsonWrites[uri] = write;
    try {
      final AddonPayload payload = await _request(
        uri,
        allowLocal: allowLocal,
        cancellation: cancellation,
        maxBytes: _maxJsonBytes,
        accept: 'application/json',
      );
      final AddonJson result = _decode(payload.bytes);
      // A newer request or clearCache() may have invalidated this write.
      if (identical(_pendingJsonWrites[uri], write)) {
        _cacheJson(uri, payload, allowLocal);
      }
      return result;
    } finally {
      if (identical(_pendingJsonWrites[uri], write)) {
        _pendingJsonWrites.remove(uri);
      }
    }
  }

  void _cacheJson(Uri uri, AddonPayload payload, bool allowLocal) {
    final String directives = payload.cacheControl?.toLowerCase() ?? '';
    final Match? maxAge = RegExp(
      r'(?:^|,)\s*max-age=(\d+)(?=\s*(?:,|$))',
    ).firstMatch(directives);
    final int age = int.tryParse(maxAge?.group(1) ?? '') ?? 0;
    if (age <= 0 ||
        directives.contains('no-store') ||
        directives.contains('no-cache') ||
        payload.bytes.length > 128 * 1024) {
      return;
    }
    if (_cache.length >= 64) _cache.remove(_cache.keys.first);
    _cache[uri] = _CachedJson(
      payload.bytes,
      DateTime.now().add(Duration(seconds: age.clamp(0, 300))),
      allowLocal,
    );
  }

  void clearCache() {
    _cache.clear();
    _pendingJsonWrites.clear();
  }

  Future<String> text(
    Uri uri, {
    required bool allowLocal,
    required AddonCancellation cancellation,
  }) async {
    final AddonPayload payload = await _request(
      uri,
      allowLocal: allowLocal,
      cancellation: cancellation,
      maxBytes: 2 * 1024 * 1024,
      accept: 'text/plain,text/vtt,application/x-subrip,*/*',
    );
    return utf8.decode(payload.bytes, allowMalformed: true);
  }

  Future<Uint8List> image(
    Uri uri, {
    required bool allowLocal,
    required AddonCancellation cancellation,
  }) async {
    final AddonPayload payload = await _request(
      uri,
      allowLocal: allowLocal,
      cancellation: cancellation,
      maxBytes: 12 * 1024 * 1024,
      accept: 'image/jpeg,image/png,image/webp,image/gif,image/avif',
    );
    final String? mime = payload.contentType
        ?.split(';')
        .first
        .toLowerCase()
        .trim();
    if (!{
      'image/jpeg',
      'image/png',
      'image/webp',
      'image/gif',
      'image/avif',
    }.contains(mime)) {
      throw const AddonException('The addon returned an unsupported image.');
    }
    return payload.bytes;
  }

  Future<AddonPayload> _request(
    Uri uri, {
    required bool allowLocal,
    required AddonCancellation cancellation,
    required int maxBytes,
    required String accept,
  }) async {
    _checkOpen();
    cancellation.check();
    if (_active >= 8) {
      throw const AddonException(
        'Too many addon requests. Try again in a moment.',
      );
    }
    _active++;
    _activeCancellations.update(
      cancellation,
      (count) => count + 1,
      ifAbsent: () => 1,
    );
    try {
      final AddonPayload result = await _fetch(
        uri,
        allowLocal: allowLocal,
        cancellation: cancellation,
        maxBytes: maxBytes,
        accept: accept,
      );
      cancellation.check();
      if (result.bytes.length > maxBytes) {
        throw const AddonException('The addon response is too large.');
      }
      return result;
    } on AddonException {
      rethrow;
    } on Object {
      throw const AddonException(
        'Could not connect to the addon. Check its address and connection.',
      );
    } finally {
      _active--;
      final remaining = _activeCancellations[cancellation]! - 1;
      if (remaining == 0) {
        _activeCancellations.remove(cancellation);
      } else {
        _activeCancellations[cancellation] = remaining;
      }
    }
  }

  static AddonJson _decode(Uint8List bytes) {
    try {
      final Object? value = jsonDecode(utf8.decode(bytes));
      if (value is Map<String, Object?>) return value;
    } on FormatException {
      // Do not include parse errors containing untrusted input.
    }
    throw const AddonException('The addon returned invalid JSON.');
  }
}

class _CachedJson {
  const _CachedJson(this.bytes, this.expires, this.allowLocal);

  final Uint8List bytes;
  final DateTime expires;
  final bool allowLocal;
}
