import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as digest;
import 'package:pointycastle/export.dart';

import '../protocol/addon_urls.dart';
import '../protocol/guarded_hls.dart';
import 'addon_media_session.dart';
import 'addon_transport.dart';
import 'native_addon_network_policy.dart';

const bool available = true;
const Duration _idleTimeout = Duration(seconds: 15);
// The managed companion bounds every undelivered piece to 120s and
// disconnects after 25s without useful progress. Avoid racing it on seeks.
const _managedReadLimit = Duration(seconds: 125);
const int _playlistLimit = 1024 * 1024;

bool canPlay(AddonMediaAccess access) => true;

Future<AddonMediaSession> open(
  AddonMediaAccess access, {
  AddonCancellation? cancellation,
  required bool offline,
  void Function(TorrentProgress)? onProgress,
}) async {
  cancellation?.check();
  access.checkDestination(access.url);
  final _GuardedMediaSession session = _GuardedMediaSession(access, offline);
  try {
    if (access.isTorrent) {
      session.container = await _probeTorrent(access, cancellation, onProgress);
    }
    cancellation?.check();
    await session.start();
    cancellation?.check();
    return session;
  } on Object {
    await session.close();
    rethrow;
  }
}

// A decoder cannot repair missing metadata or an unavailable piece. Verify
// the actual range and media signature before allocating a playback route.
Future<String> _probeTorrent(
  AddonMediaAccess access,
  AddonCancellation? cancellation,
  void Function(TorrentProgress)? onProgress,
) async {
  final url = access.url;
  if (url.scheme != 'http' ||
      url.host != '127.0.0.1' ||
      !url.hasPort ||
      !access.permitsLocal(url) ||
      url.hasQuery ||
      url.hasFragment) {
    throw TorrentFailure.unavailable;
  }
  final client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..autoUncompress = false
    ..connectionTimeout = const Duration(seconds: 3);
  final expiry = Completer<String>();
  Timer? deadline;
  var best = 0;
  int? targetSize;
  var readySeen = false;
  final clock = Stopwatch()..start();
  void renew() {
    deadline?.cancel();
    final remaining = const Duration(minutes: 2) - clock.elapsed;
    const idle = Duration(seconds: 24);
    deadline = Timer(remaining < idle ? remaining : idle, () {
      if (!expiry.isCompleted) expiry.completeError(TorrentFailure.stalled);
    });
  }

  Timer? ticker;
  var closed = false;
  void close() {
    closed = true;
    deadline?.cancel();
    ticker?.cancel();
    client.close(force: true);
  }

  // Only the bundled authenticated loopback companion implements this
  // endpoint. Peer count and swarm throughput do not renew the deadline.
  // Keep sampling even when the caller does not request UI updates.
  if (access.managedTorrent) {
    final status = url.replace(path: '${url.path}/status');
    var busy = false;
    ticker = Timer.periodic(const Duration(milliseconds: 800), (_) async {
      if (closed || busy) return;
      busy = true;
      try {
        final request = await client.getUrl(status);
        request.followRedirects = false;
        final response = await request.close();
        final bytes = await _readBounded(response, 512);
        if (closed ||
            cancellation?.isCancelled == true ||
            response.statusCode != 200) {
          return;
        }
        final data = jsonDecode(utf8.decode(bytes));
        if (data case {
          'peers': final int peers,
          'bytesPerSecond': final int rate,
          'metadata': final bool metadata,
          'ready': final bool ready,
        }) {
          if (peers < 0 ||
              peers > 1000 ||
              rate < 0 ||
              rate > 1 << 40 ||
              (ready && !metadata)) {
            return;
          }
          final received = data['rangeBytes'];
          final total = data['rangeSize'];
          final valid =
              ready &&
              received is int &&
              total is int &&
              total > 0 &&
              total <= 1 << 40 &&
              received >= 0 &&
              received <= total &&
              (targetSize == null || targetSize == total);
          if (ready && !readySeen) {
            readySeen = true;
            renew();
          }
          if (valid) {
            targetSize = total;
            if (received > best) {
              best = received;
              renew();
            }
          }
          onProgress?.call(
            TorrentProgress(
              rangeBytes: valid ? received : null,
              rangeSize: valid ? total : null,
              peers: peers,
              bytesPerSecond: rate,
              metadata: metadata,
              ready: ready,
              seconds: clock.elapsed.inSeconds,
            ),
          );
        }
      } on Object {
        // A missed sample is not a failed range request.
      } finally {
        busy = false;
      }
    });
  }
  unawaited(cancellation?.cancelled.then((_) => close()));
  Future<String> check() async {
    final request = await client.getUrl(url);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-4095');
    final response = await request.close();
    if (response.statusCode == 404 || response.statusCode == 416) {
      throw TorrentFailure.file;
    }
    if (response.statusCode == 503) {
      throw switch (response.headers.value('x-mirushin-failure')) {
        'busy' => TorrentFailure.busy,
        'trackers' => TorrentFailure.trackers,
        'metadata-invalid' => TorrentFailure.invalidMetadata,
        'metadata-limit' => TorrentFailure.metadataLimit,
        'metadata-timeout' => TorrentFailure.metadata,
        'no-peers' => TorrentFailure.noPeers,
        _ => TorrentFailure.unavailable,
      };
    }
    if (response.statusCode != 206) throw TorrentFailure.unavailable;
    final range = RegExp(
      r'^bytes 0-(\d+)/(\d+)$',
    ).firstMatch(response.headers.value(HttpHeaders.contentRangeHeader) ?? '');
    final total = int.tryParse(range?.group(2) ?? '') ?? 0;
    if (total <= 0 ||
        int.tryParse(range?.group(1) ?? '') != min(total, 4096) - 1 ||
        response.contentLength != min(total, 4096)) {
      throw TorrentFailure.file;
    }
    final head = await _readBounded(
      response,
      4096,
      timeout: access.managedTorrent ? _managedReadLimit : _idleTimeout,
    );
    if (head.length != response.contentLength) throw TorrentFailure.stalled;
    try {
      return switch (_mediaType(
        head,
        null,
        managed: access.managedTorrent,
      ).subType) {
        'x-matroska' => 'mkv',
        'webm' => 'webm',
        _ => 'mp4',
      };
    } on AddonException {
      throw TorrentFailure.file;
    }
  }

  try {
    renew();
    return await Future.any([check(), expiry.future]);
  } on TorrentFailure {
    rethrow;
  } on TimeoutException {
    throw TorrentFailure.stalled;
  } on Object {
    cancellation?.check();
    throw TorrentFailure.unavailable;
  } finally {
    close();
  }
}

class _GuardedMediaSession implements AddonMediaSession {
  _GuardedMediaSession(this.access, this.offline);

  final AddonMediaAccess access;
  final bool offline;
  final Random _random = Random.secure();
  final Map<String, (Uri, HlsResource?, HlsCipher?)> _resources = {};
  final Map<(Uri, HlsResource?, HlsCipher?), String> _paths = {};
  final Set<HttpClient> _active = {};
  HttpServer? _listener;
  late final Uri _entry;
  String container = 'mp4';
  late final String _secret;
  bool _closed = false;

  @override
  Uri get uri => _entry;

  Future<void> start() async {
    _secret = List.generate(
      24,
      (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final HttpServer listener = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    _listener = listener;
    _entry = Uri.parse(
      _reference(
        access.url,
        access.url.path.toLowerCase().endsWith('.m3u8')
            ? HlsResource.playlist
            : null,
      ),
    );
    listener.listen((HttpRequest request) => unawaited(_serve(request)));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final HttpClient client in _active) {
      client.close(force: true);
    }
    await _listener?.close(force: true);
    _resources.clear();
    _paths.clear();
  }

  String _reference(Uri target, HlsResource? kind, {HlsCipher? cipher}) {
    access.checkDestination(target);
    final (Uri, HlsResource?, HlsCipher?) resource = (target, kind, cipher);
    final String path = _paths.putIfAbsent(resource, () {
      if (_paths.length >= 8192) {
        throw const AddonException(
          'The addon playlist contains too many URLs.',
        );
      }
      final String extension = switch (kind) {
        HlsResource.playlist => 'm3u8',
        HlsResource.media =>
          target.path.toLowerCase().endsWith('.ts') ? 'ts' : 'mp4',
        null => container,
      };
      final String id = '/$_secret/${_paths.length}.$extension';
      _resources[id] = resource;
      return id;
    });
    return 'http://127.0.0.1:${_listener!.port}$path';
  }

  Future<void> _serve(HttpRequest inbound) async {
    final HttpResponse response = inbound.response;
    final (Uri, HlsResource?, HlsCipher?)? resource =
        _resources[inbound.uri.path];
    if (resource == null ||
        inbound.uri.hasQuery ||
        _closed ||
        inbound.headers.value('origin') != null ||
        inbound.headers.value(HttpHeaders.hostHeader) !=
            '127.0.0.1:${_listener?.port}') {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    if (inbound.method != 'GET' && inbound.method != 'HEAD') {
      response.statusCode = HttpStatus.methodNotAllowed;
      await response.close();
      return;
    }
    if (_active.length >= 12) {
      response.statusCode = HttpStatus.serviceUnavailable;
      await response.close();
      return;
    }
    final String? range = inbound.headers.value(HttpHeaders.rangeHeader);
    if (range != null && !RegExp(r'^bytes=\d*-\d*$').hasMatch(range)) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      await response.close();
      return;
    }
    final HttpClient client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = _idleTimeout
      ..autoUncompress = false;
    _active.add(client);
    client.connectionFactory = (Uri target, String? proxy, int? _) async {
      access.checkDestination(target);
      final List<InternetAddress> addresses =
          await resolveAllowedAddonAddresses(
            target,
            access.permitsLocal(target),
          );
      if (_closed || proxy != null) {
        throw const AddonException('Media session ended.');
      }
      final ConnectionTask<Socket> task = await startPinnedAddonConnection(
        target,
        addresses.first,
        timeout: _idleTimeout,
      );
      if (_closed) task.cancel();
      return task;
    };
    try {
      final (Uri effective, HttpClientResponse upstream) = await _get(
        client,
        resource.$1,
        resource.$2 == HlsResource.playlist || resource.$3 != null
            ? null
            : range,
      );
      if (upstream.statusCode != HttpStatus.ok &&
          upstream.statusCode != HttpStatus.partialContent) {
        response.statusCode =
            upstream.statusCode == HttpStatus.requestedRangeNotSatisfiable
            ? HttpStatus.requestedRangeNotSatisfiable
            : HttpStatus.badGateway;
        return;
      }
      final String? encoding = upstream.headers.value(
        HttpHeaders.contentEncodingHeader,
      );
      if (encoding != null && encoding != 'identity') {
        throw const AddonException('Unsupported media content encoding.');
      }
      final String? mime = upstream.headers.contentType?.mimeType;
      final bool playlist =
          resource.$2 == HlsResource.playlist ||
          const {
            'application/vnd.apple.mpegurl',
            'application/x-mpegurl',
            'audio/mpegurl',
            'audio/x-mpegurl',
          }.contains(mime);
      if (playlist) {
        if (resource.$2 == HlsResource.media ||
            upstream.statusCode != HttpStatus.ok) {
          throw const AddonException('Unexpected HLS response.');
        }
        final String body = utf8.decode(
          await _readBounded(upstream, _playlistLimit),
        );
        final String rewritten = rewriteGuardedHls(body, effective, _reference);
        if (offline &&
            !rewritten.contains('#EXT-X-STREAM-INF:') &&
            !rewritten.split('\n').contains('#EXT-X-ENDLIST')) {
          throw const AddonException(
            'Only finished HLS playlists can be downloaded.',
          );
        }
        final List<int> bytes = utf8.encode(rewritten);
        response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        response.contentLength = bytes.length;
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        if (inbound.method == 'GET') response.add(bytes);
        return;
      }
      if (resource.$3 case final HlsCipher cipher) {
        final Uint8List plaintext = await _decrypt(client, upstream, cipher);
        response.headers.contentType = _mediaType(plaintext, HlsResource.media);
        _serveDecrypted(inbound, plaintext, range);
        return;
      }
      final String? contentRange = upstream.headers.value(
        HttpHeaders.contentRangeHeader,
      );
      final Match? parsedRange = contentRange == null
          ? null
          : RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(contentRange);
      if (upstream.statusCode == HttpStatus.partialContent &&
          parsedRange == null) {
        throw const AddonException('Invalid media byte range.');
      }
      final String? etag = _strongValidator(upstream);
      if (etag != null) {
        final id = digest.sha256.convert(utf8.encode('$effective\u0000$etag'));
        response.headers.set(HttpHeaders.etagHeader, '"$id"');
      }
      final bool startsAtZero =
          parsedRange == null || parsedRange.group(1) == '0';
      if (startsAtZero) {
        await _streamVerified(
          upstream,
          inbound,
          resource.$2,
          contentRange,
          access.managedTorrent,
        );
      } else {
        // Backends can ask for an MP4 index before reading from offset zero.
        // Check the same final resource independently for every such range.
        final (Uri probeUri, HttpClientResponse probe) = await _get(
          client,
          effective,
          'bytes=0-4095',
        );
        if (effective != probeUri ||
            !_validProbeRange(probe) ||
            (etag != null && etag != _strongValidator(probe))) {
          throw const AddonException('Could not verify the media byte range.');
        }
        final (Uint8List sniff, StreamIterator<List<int>> reader) =
            await _firstBytes(probe, managed: access.managedTorrent);
        await reader.cancel();
        final ContentType type = _mediaType(
          sniff,
          resource.$2,
          managed: access.managedTorrent,
        );
        await _relay(
          upstream,
          inbound,
          type,
          contentRange,
          access.managedTorrent,
        );
      }
    } on Object {
      // A response may already be streaming. Closing the connection also
      // prevents a substitute body from being interpreted as media.
      try {
        response.statusCode = HttpStatus.badGateway;
      } on StateError {
        // The first chunk has already been sent.
      }
    } finally {
      client.close(force: true);
      _active.remove(client);
      try {
        await response.close();
      } on Object {
        // The player cancelled this read or the loopback session ended.
      }
    }
  }

  void _serveDecrypted(HttpRequest request, Uint8List bytes, String? range) {
    final HttpResponse response = request.response;
    final int size = bytes.length;
    var start = 0;
    var end = size - 1;
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (range != null) {
      final List<String> offsets = range.substring(6).split('-');
      final int? first = int.tryParse(offsets[0]);
      final int? last = int.tryParse(offsets[1]);
      if (first == null) {
        start = last == null || last == 0 ? size : max(0, size - last);
      } else {
        start = first;
        if (last != null) end = min(end, last);
      }
      if (start > end) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
        return;
      }
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$size',
      );
    }
    response.contentLength = end - start + 1;
    if (request.method == 'GET') {
      response.add(Uint8List.sublistView(bytes, start, end + 1));
    }
  }

  Future<Uint8List> _decrypt(
    HttpClient client,
    HttpClientResponse upstream,
    HlsCipher cipher,
  ) async {
    if (upstream.statusCode != HttpStatus.ok) {
      throw const AddonException('Unexpected encrypted media response.');
    }
    final Uint8List ciphertext = await _readBounded(upstream, 16 * 1024 * 1024);
    if (ciphertext.isEmpty || ciphertext.length % 16 != 0) {
      throw const AddonException('Invalid AES-128 segment length.');
    }
    final (_, HttpClientResponse keyResponse) = await _get(
      client,
      cipher.key,
      null,
    );
    if (keyResponse.statusCode != HttpStatus.ok) {
      throw const AddonException('The HLS key is unavailable.');
    }
    final Uint8List key = await _readBounded(keyResponse, 16);
    if (key.length != 16) {
      throw const AddonException('Invalid HLS encryption key.');
    }
    BigInt iv = cipher.iv;
    final Uint8List ivBytes = Uint8List(16);
    for (int index = ivBytes.length - 1; index >= 0; index--) {
      ivBytes[index] = (iv & BigInt.from(255)).toInt();
      iv >>= 8;
    }
    final PaddedBlockCipher decoder =
        PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
          ..init(
            false,
            PaddedBlockCipherParameters(
              ParametersWithIV(KeyParameter(key), ivBytes),
              null,
            ),
          );
    return decoder.process(ciphertext);
  }

  Future<(Uri, HttpClientResponse)> _get(
    HttpClient client,
    Uri url,
    String? range,
  ) async {
    Uri target = url;
    for (int index = 0; index < 4; index++) {
      access.checkDestination(target);
      final HttpClientRequest request = await client
          .getUrl(target)
          .timeout(_idleTimeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
      if (target.origin == access.url.origin) {
        for (final MapEntry<String, String> header in access.headers.entries) {
          if (const {
                'accept',
                'accept-language',
                'user-agent',
                'origin',
                'referer',
              }.contains(header.key.toLowerCase()) &&
              !header.value.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
            request.headers.set(header.key, header.value);
          }
        }
      }
      final HttpClientResponse upstream = await request.close().timeout(
        access.managedTorrent ? _managedReadLimit : _idleTimeout,
      );
      if (!const {301, 302, 303, 307, 308}.contains(upstream.statusCode)) {
        return (target, upstream);
      }
      final String? location = upstream.headers.value(
        HttpHeaders.locationHeader,
      );
      if (location == null || location.contains(RegExp(r'[\x00-\x20\x7f\\]'))) {
        break;
      }
      final StreamSubscription<List<int>> discard = upstream.listen(null);
      await discard.cancel();
      final Uri next = target.resolve(location);
      if (target.scheme == 'https' && next.scheme != 'https') break;
      target = next;
    }
    throw const AddonException(
      'The media redirect could not be followed safely.',
    );
  }
}

String? _strongValidator(HttpClientResponse response) {
  final tag = response.headers.value(HttpHeaders.etagHeader);
  return tag != null && RegExp(r'^"[\x21\x23-\x7e]{1,256}"$').hasMatch(tag)
      ? tag
      : null;
}

bool _validProbeRange(HttpClientResponse probe) =>
    probe.statusCode == HttpStatus.ok ||
    (probe.statusCode == HttpStatus.partialContent &&
        (probe.headers
                .value(HttpHeaders.contentRangeHeader)
                ?.startsWith('bytes 0-') ??
            false));

Future<Uint8List> _readBounded(
  HttpClientResponse response,
  int limit, {
  Duration timeout = _idleTimeout,
}) async {
  if (response.contentLength > limit) {
    throw const AddonException('Media resource is too large.');
  }
  final BytesBuilder bytes = BytesBuilder(copy: false);
  await for (final List<int> chunk in response.timeout(timeout)) {
    if (bytes.length + chunk.length > limit) {
      throw const AddonException('Media resource is too large.');
    }
    bytes.add(chunk);
  }
  return bytes.takeBytes();
}

Future<(Uint8List, StreamIterator<List<int>>)> _firstBytes(
  HttpClientResponse upstream, {
  required bool managed,
}) async {
  final StreamIterator<List<int>> reader = StreamIterator(
    upstream.timeout(managed ? _managedReadLimit : _idleTimeout),
  );
  final BytesBuilder bytes = BytesBuilder(copy: false);
  try {
    while (bytes.length < 377 && await reader.moveNext()) {
      bytes.add(reader.current);
    }
    return (bytes.takeBytes(), reader);
  } on Object {
    await reader.cancel();
    rethrow;
  }
}

Future<void> _streamVerified(
  HttpClientResponse upstream,
  HttpRequest request,
  HlsResource? kind,
  String? range,
  bool managed,
) async {
  final (Uint8List first, StreamIterator<List<int>> reader) = await _firstBytes(
    upstream,
    managed: managed,
  );
  try {
    _setHeaders(
      upstream,
      request.response,
      _mediaType(first, kind, managed: managed),
      range,
    );
    if (request.method == 'HEAD') return;
    request.response.add(first);
    await request.response.flush();
    while (await reader.moveNext()) {
      request.response.add(reader.current);
      await request.response.flush();
    }
  } finally {
    await reader.cancel();
  }
}

Future<void> _relay(
  HttpClientResponse upstream,
  HttpRequest request,
  ContentType type,
  String? range,
  bool managed,
) async {
  _setHeaders(upstream, request.response, type, range);
  if (request.method == 'GET') {
    await request.response.addStream(
      upstream.timeout(managed ? _managedReadLimit : _idleTimeout),
    );
  }
}

void _setHeaders(
  HttpClientResponse upstream,
  HttpResponse response,
  ContentType type,
  String? range,
) {
  response.statusCode = upstream.statusCode;
  response.headers.contentType = type;
  response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
  if (upstream.contentLength >= 0) {
    response.contentLength = upstream.contentLength;
  }
  if (range != null) {
    response.headers.set(HttpHeaders.contentRangeHeader, range);
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
  }
}

// Read just the bounded EBML header. Accept a real DocType element rather
// than a filename, advertised MIME type or arbitrary matching substring.
String? _ebmlType(List<int> b) {
  if (b.length < 8 ||
      b[0] != 0x1a ||
      b[1] != 0x45 ||
      b[2] != 0xdf ||
      b[3] != 0xa3) {
    return null;
  }
  var offset = 4;
  int? read(int end, {bool id = false}) {
    if (offset >= end || b[offset] == 0) return null;
    final width = 9 - b[offset].bitLength;
    if (width > 4 || offset + width > end) return null;
    var value = b[offset++] & (id ? 255 : 255 >> width);
    for (var i = 1; i < width; i++) {
      value = value * 256 + b[offset++];
    }
    return value;
  }

  final length = read(b.length);
  if (length == null || length > 360 || offset + length > b.length) return null;
  final end = offset + length;
  String? type;
  while (offset < end) {
    final tag = read(end, id: true);
    final size = read(end);
    if (tag == null || size == null || offset + size > end) return null;
    if (tag == 0x4282) {
      if (type != null) return null;
      type = String.fromCharCodes(b, offset, offset + size);
    }
    offset += size;
  }
  return switch (type) {
    'matroska' => 'x-matroska',
    'webm' => 'webm',
    _ => null,
  };
}

ContentType _mediaType(
  List<int> bytes,
  HlsResource? kind, {
  bool managed = false,
}) {
  if (managed && kind == null) {
    final type = _ebmlType(bytes);
    if (type != null) return ContentType('video', type);
  }
  if (bytes.length >= 12) {
    final String box = String.fromCharCodes(bytes.sublist(4, 8));
    if (box == 'ftyp' ||
        (kind == HlsResource.media &&
            const {'styp', 'moof', 'sidx'}.contains(box))) {
      return ContentType('video', 'mp4');
    }
  }
  if (kind == HlsResource.media &&
      bytes.length >= 377 &&
      bytes[0] == 0x47 &&
      bytes[188] == 0x47 &&
      bytes[376] == 0x47) {
    return ContentType('video', 'mp2t');
  }
  throw const AddonException(
    'Protected playback supports MP4 and HLS with inspected media segments.',
  );
}
