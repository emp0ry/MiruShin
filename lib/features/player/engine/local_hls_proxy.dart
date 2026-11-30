import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../../../core/diagnostics/player_diagnostics.dart';

import 'dash_hls_manifest.dart';
import 'stream_url_policy.dart';

// The per-request timeout detects failures while allowing slow HLS CDNs that
// send a chunk only every few seconds.
const Duration _kConnectTimeout = Duration(seconds: 10);
const Duration _kReadTimeout = Duration(seconds: 30);
const int _kPlaylistRetries = 3;
const int _kSegmentRetries = 4;
const int _kRetryBackoffBaseMs = 150;
const int _kMaxPlaylistBytes = 4 * 1024 * 1024;
const List<String> _kHttp11Protocols = <String>['http/1.1'];

class _DirectMediaResponse implements Exception {
  const _DirectMediaResponse();
}

bool _startsWithHlsHeader(Uint8List bytes) {
  int index = 0;
  if (bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf) {
    index = 3;
  }
  while (index < bytes.length &&
      (bytes[index] == 0x20 ||
          bytes[index] == 0x09 ||
          bytes[index] == 0x0a ||
          bytes[index] == 0x0d)) {
    index++;
  }
  const List<int> signature = <int>[0x23, 0x45, 0x58, 0x54, 0x4d, 0x33, 0x55];
  if (bytes.length - index < signature.length) return false;
  for (int i = 0; i < signature.length; i++) {
    if (bytes[index + i] != signature[i]) return false;
  }
  return true;
}

bool _looksLikeDirectMedia(Uint8List bytes, String mimeType) {
  if (_startsWithHlsHeader(bytes)) return false;
  int first = 0;
  while (first < bytes.length &&
      (bytes[first] == 0x20 ||
          bytes[first] == 0x09 ||
          bytes[first] == 0x0a ||
          bytes[first] == 0x0d)) {
    first++;
  }
  if (first < bytes.length && bytes[first] == 0x3c) {
    return false; // HTML/XML error pages are never media.
  }
  if (mimeType.startsWith('video/') || mimeType.startsWith('audio/')) {
    return true;
  }
  if (bytes.length >= 8 &&
      bytes[4] == 0x66 &&
      bytes[5] == 0x74 &&
      bytes[6] == 0x79 &&
      bytes[7] == 0x70) {
    return true; // ISO BMFF / MP4: box type "ftyp".
  }
  if (bytes.length >= 4 &&
      bytes[0] == 0x1a &&
      bytes[1] == 0x45 &&
      bytes[2] == 0xdf &&
      bytes[3] == 0xa3) {
    return true; // Matroska / WebM.
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0x46 &&
      bytes[1] == 0x4c &&
      bytes[2] == 0x56) {
    return true; // FLV.
  }
  return bytes.length >= 377 &&
      bytes[0] == 0x47 &&
      bytes[188] == 0x47 &&
      bytes[376] == 0x47; // MPEG-TS.
}

String _safeUpstream(Uri uri) {
  if (uri.scheme == 'http' || uri.scheme == 'https') {
    final String port = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.scheme}://${uri.host}$port/<redacted>';
  }
  return '${uri.scheme}:<redacted>';
}

String _safeFailure(Object error) {
  if (error is HttpException) {
    final Match? status = RegExp(r'^HTTP (\d{3})$').firstMatch(error.message);
    if (status != null) return 'HTTP ${status.group(1)}';
  }
  return error.runtimeType.toString();
}

/// Local HTTP/HLS proxy that sits between MPV/native PiP and the upstream CDN.
///
/// Why it helps vs. MPV fetching directly:
///  - Retries failed segment connections before bytes are sent downstream.
///  - Reuses a single HttpClient connection pool -> fewer TCP handshakes.
///  - Forwards all necessary headers on every request (MPV drops them after
///    the first playlist fetch when URLs are rewritten to localhost).
///  - Expires idle pooled sockets without interrupting active audio/video.
///  - Streams bodies with backpressure instead of prebuffering whole segments.
///
/// Architecture: one `LocalHlsProxy` instance per `MediaKitPlayerEngine`.
/// The engine calls `start()` / `stop()` around each network stream open.
class LocalHlsProxy {
  static const String inlineDashScheme = 'mirushin-dash';

  static bool isInlineDashUrl(String url) {
    return Uri.tryParse(url)?.scheme == inlineDashScheme;
  }

  static String inlineDashSourceUrl(String manifest) {
    final String encoded = base64Url.encode(utf8.encode(manifest));
    return '$inlineDashScheme:$encoded';
  }

  static String decodeInlineDashSourceUrl(String url) {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != inlineDashScheme) {
      return '';
    }
    final String encoded = url.substring('$inlineDashScheme:'.length);
    if (encoded.isEmpty) {
      return '';
    }
    try {
      return utf8.decode(base64Url.decode(encoded));
    } on Object {
      return '';
    }
  }

  HttpServer? _server;
  int? _port;
  HttpClient? _httpClient;
  // A signed URL can advertise an edge which has become unreachable. Keep the
  // original hostname, SNI, URL and headers, but try normal DNS after that
  // edge fails. This is scoped to one proxy session, never persisted.
  final Set<String> _dnsFallbackHosts = <String>{};
  final Set<String> _directMediaUrls = <String>{};
  Map<String, String> _forwardHeaders = <String, String>{};
  final Map<String, String> _offlineRoots = <String, String>{};
  final Map<String, String> _inlineDashManifests = <String, String>{};
  final Map<String, Map<String, String>> _inlineDashHeaders =
      <String, Map<String, String>>{};
  final Map<String, DashHlsPresentation> _dashHlsPresentations =
      <String, DashHlsPresentation>{};
  int _inlineDashCounter = 0;
  int _dashHlsCounter = 0;
  bool _stopping = false;

  bool get isRunning => _server != null;

  Uri get _base {
    final int? p = _port;
    if (p == null) throw StateError('LocalHlsProxy not started');
    return Uri(scheme: 'http', host: '127.0.0.1', port: p);
  }

  // Lifecycle

  Future<void> start() async {
    if (_server != null) return;
    _stopping = false;
    _httpClient ??= _makeClient();
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _port = _server!.port;
    _server!.listen(_dispatch, onError: (_) {}, cancelOnError: false);
    debugPrint('HlsProxy: started on port $_port');
  }

  Future<void> stop() async {
    final HttpServer? s = _server;
    final bool hadResources = s != null || _httpClient != null;
    _stopping = true;
    _server = null;
    _port = null;
    _forwardHeaders = <String, String>{};
    _dnsFallbackHosts.clear();
    _directMediaUrls.clear();
    _offlineRoots.clear();
    _inlineDashManifests.clear();
    _inlineDashHeaders.clear();
    _dashHlsPresentations.clear();
    try {
      await s?.close(force: true);
    } catch (_) {}
    _destroyClient();
    if (hadResources) {
      debugPrint('HlsProxy: stopped');
    }
  }

  // Public URL builder

  /// Returns the proxied URL for the given HLS master/media playlist.
  /// Headers are embedded as JSON in the `h` query-param so that the proxy
  /// can forward them to the CDN for both playlist AND segment requests.
  String playlistUrl(
    Uri remoteUrl, {
    Map<String, String> headers = const <String, String>{},
  }) {
    if (remoteUrl.scheme == 'file') {
      return _registerOfflinePlaylist(remoteUrl);
    }
    final String u = Uri.encodeQueryComponent(remoteUrl.toString());
    if (headers.isEmpty) {
      return '$_base/m3u8?u=$u';
    }
    final String h = Uri.encodeQueryComponent(jsonEncode(headers));
    return '$_base/m3u8?u=$u&h=$h';
  }

  /// Register a local package as a small HTTP origin. Relative playlist,
  /// segment, key and map references resolve just as they do on disk.
  String _registerOfflinePlaylist(Uri uri) {
    final file = File.fromUri(uri);
    final String root = file.parent.resolveSymbolicLinksSync();
    final random = math.Random.secure();
    final token = base64UrlEncode(
      List<int>.generate(18, (_) => random.nextInt(256)),
    );
    final url = _base.replace(
      pathSegments: ['offline', token, p.basename(file.path)],
    );
    _offlineRoots[token] = root;
    return url.toString();
  }

  /// Returns the proxied URL for a direct network media resource.
  ///
  /// Direct URLs do not need playlist rewriting, but still need the same
  /// header forwarding, connection retrying, and Range support as HLS segments.
  String mediaUrl(
    Uri remoteUrl, {
    Map<String, String> headers = const <String, String>{},
  }) {
    final String u = Uri.encodeQueryComponent(remoteUrl.toString());
    if (headers.isEmpty) {
      return '$_base/media?u=$u';
    }
    final String h = Uri.encodeQueryComponent(jsonEncode(headers));
    return '$_base/media?u=$u&h=$h';
  }

  /// Returns a proxied remote DASH manifest URL.
  ///
  /// A remote MPD cannot be served through [mediaUrl] unchanged: relative
  /// SegmentTemplate paths would resolve against localhost and never reach the
  /// CDN. This endpoint rewrites DASH resource attributes to individual
  /// `/media` URLs while preserving MPD template variables.
  String dashUrl(
    Uri remoteUrl, {
    Map<String, String> headers = const <String, String>{},
  }) {
    final String u = Uri.encodeQueryComponent(remoteUrl.toString());
    if (headers.isEmpty) {
      return '$_base/mpd?u=$u';
    }
    final String h = Uri.encodeQueryComponent(jsonEncode(headers));
    return '$_base/mpd?u=$u&h=$h';
  }

  /// Converts a static MPEG-DASH MPD to HLS metadata for FVP on Windows.
  ///
  /// The media is not transcoded or remuxed. Generated HLS playlists point at
  /// the MPD's original fragmented-MP4 initialization and media segments,
  /// either directly or through a streaming relay. Building eagerly makes
  /// malformed/unsupported MPDs fail as a normal Dart exception instead of
  /// becoming an opaque native `MediaStatus(+invalid)` several seconds later.
  Future<String> dashHlsUrl(
    Uri remoteUrl, {
    Map<String, String> headers = const <String, String>{},
    bool proxyMedia = true,
  }) async {
    if (remoteUrl.scheme != 'http' && remoteUrl.scheme != 'https') {
      throw ArgumentError.value(remoteUrl, 'remoteUrl', 'Must be HTTP(S).');
    }
    for (final MapEntry<String, String> header in headers.entries) {
      _putForwardHeader(header.key, header.value, overwrite: true);
    }
    debugPrint('HlsProxy DASH→HLS manifest ← ${_safeUpstream(remoteUrl)}');
    final String manifest = await _fetchPlaylist(remoteUrl);
    return _registerDashHlsPresentation(
      manifest: manifest,
      manifestUri: remoteUrl,
      headers: Map<String, String>.from(_forwardHeaders),
      proxyMedia: proxyMedia,
    );
  }

  String inlineDashHlsUrl(
    String manifest, {
    Map<String, String> headers = const <String, String>{},
  }) {
    return _registerDashHlsPresentation(
      manifest: manifest,
      manifestUri: _base.resolve('/inline.mpd'),
      headers: headers,
    );
  }

  String inlineDashUrl(
    String manifest, {
    Map<String, String> headers = const <String, String>{},
  }) {
    final String id =
        '${DateTime.now().microsecondsSinceEpoch}-${_inlineDashCounter++}';
    _inlineDashManifests[id] = manifest;
    _inlineDashHeaders[id] = Map<String, String>.from(headers);
    return '$_base/dash?id=${Uri.encodeQueryComponent(id)}';
  }

  // Request dispatch

  Future<void> _dispatch(HttpRequest req) async {
    try {
      if (req.uri.pathSegments.firstOrNull == 'offline') {
        await _serveOffline(req);
        return;
      }
      switch (req.uri.path) {
        case '/m3u8':
          await _servePlaylist(req);
        case '/seg':
          await _serveSegment(req);
        case '/media':
          await _serveSegment(req, preserveContentType: true);
        case '/dash-media':
          await _serveSegment(req, preserveContentType: true);
        case '/mpd':
          await _serveRemoteDash(req);
        case '/dash':
          await _serveInlineDash(req);
        case '/dash-hls-master':
          await _serveDashHlsMaster(req);
        case '/dash-hls-media':
          await _serveDashHlsMedia(req);
        default:
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
      }
    } catch (_) {
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _serveOffline(HttpRequest req) async {
    if (req.method != 'GET' && req.method != 'HEAD') {
      req.response
        ..statusCode = HttpStatus.methodNotAllowed
        ..headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
      return req.response.close();
    }
    final parts = req.uri.pathSegments;
    final root = parts.length > 2 ? _offlineRoots[parts[1]] : null;
    if (root == null || !_isOfflineRelativePath(parts.skip(2))) {
      req.response.statusCode = HttpStatus.notFound;
      return req.response.close();
    }
    final file = File(p.joinAll([root, ...parts.skip(2)]));
    if (!await file.exists()) {
      req.response.statusCode = HttpStatus.notFound;
      return req.response.close();
    }
    final realPath = await file.resolveSymbolicLinks();
    if (!p.isWithin(root, realPath)) {
      req.response.statusCode = HttpStatus.forbidden;
      return req.response.close();
    }
    final uri = Uri.file(realPath);
    if (p.extension(file.path).toLowerCase() == '.m3u8') {
      try {
        final manifest = await _fetchPlaylist(uri);
        if (!manifest.trimLeft().startsWith('#EXTM3U') ||
            !_isOfflineManifest(manifest)) {
          throw const FormatException('Invalid offline playlist.');
        }
      } on FormatException {
        req.response.statusCode = HttpStatus.badGateway;
        return req.response.close();
      }
    }
    return _serveLocalFileSegment(
      req,
      uri,
      req.headers.value(HttpHeaders.rangeHeader),
    );
  }

  static final _offlineUriAttribute = RegExp(
    r'(?:^|[:,])\s*URI\s*=\s*(?:"([^"]*)"|([^,]*))',
    caseSensitive: false,
  );

  bool _isOfflineManifest(String manifest) {
    bool isLocal(String input) {
      final uri = Uri.tryParse(input);
      return uri != null &&
          !uri.hasScheme &&
          !uri.hasAuthority &&
          !uri.hasAbsolutePath &&
          !uri.hasQuery &&
          !uri.hasFragment &&
          _isOfflineRelativePath(uri.pathSegments);
    }

    for (final raw in const LineSplitter().convert(manifest)) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (!line.startsWith('#')) {
        if (!isLocal(line)) return false;
        continue;
      }
      if (!line.startsWith('#EXT')) continue;
      for (final match in _offlineUriAttribute.allMatches(line)) {
        final reference = match.group(1) ?? match.group(2)!;
        if (!isLocal(reference.trim())) return false;
      }
    }
    return true;
  }

  bool _isOfflineRelativePath(Iterable<String> parts) =>
      parts.isNotEmpty &&
      parts.every(
        (part) =>
            part.isNotEmpty &&
            part != '.' &&
            part != '..' &&
            !part.contains('/') &&
            !part.contains('\\') &&
            !part.contains(':'),
      );

  Future<void> _serveInlineDash(HttpRequest req) async {
    final String? id = req.uri.queryParameters['id'];
    final String? manifest = id == null ? null : _inlineDashManifests[id];
    if (id == null || manifest == null) {
      req.response.statusCode = HttpStatus.notFound;
      return req.response.close();
    }
    final Map<String, String> headers =
        _inlineDashHeaders[id] ?? const <String, String>{};
    final String rewritten = _rewriteDashBaseUrls(manifest, headers);
    req.response
      ..statusCode = HttpStatus.ok
      ..headers.set(HttpHeaders.contentTypeHeader, 'application/dash+xml')
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    req.response.write(rewritten);
    return req.response.close();
  }

  String _registerDashHlsPresentation({
    required String manifest,
    required Uri manifestUri,
    required Map<String, String> headers,
    bool proxyMedia = true,
  }) {
    final String id =
        '${DateTime.now().microsecondsSinceEpoch}-${_dashHlsCounter++}';
    final DashHlsPresentation presentation = buildDashHlsPresentation(
      manifest: manifest,
      manifestUri: manifestUri,
      // FVP already receives the source HTTP headers through avio.headers. For
      // remote MPDs it is considerably faster and more reliable to keep only
      // the compatibility playlists local and let the native HTTP stack fetch
      // the large fMP4 fragments directly. Inline manifests retain the relay
      // route because their media/header provenance is not otherwise visible
      // to the native player.
      mediaUrlFor: (Uri mediaUri) => proxyMedia
          ? _streamingMediaUrl(mediaUri, headers: headers)
          : mediaUri.toString(),
      mediaPlaylistUrlFor: (String playlistId) =>
          '$_base/dash-hls-media?id=${Uri.encodeQueryComponent(id)}'
          '&track=${Uri.encodeQueryComponent(playlistId)}',
    );
    _dashHlsPresentations[id] = presentation;
    debugPrint(
      'HlsProxy DASH→HLS ready: '
      '${presentation.mediaPlaylists.length} media playlist(s), '
      'media=${proxyMedia ? 'relayed' : 'direct'}',
    );
    return '$_base/dash-hls-master?id=${Uri.encodeQueryComponent(id)}';
  }

  String _streamingMediaUrl(
    Uri remoteUrl, {
    Map<String, String> headers = const <String, String>{},
  }) {
    final String u = Uri.encodeQueryComponent(remoteUrl.toString());
    if (headers.isEmpty) return '$_base/dash-media?u=$u';
    final String h = Uri.encodeQueryComponent(jsonEncode(headers));
    return '$_base/dash-media?u=$u&h=$h';
  }

  Future<void> _serveDashHlsMaster(HttpRequest req) async {
    final String? id = req.uri.queryParameters['id'];
    final DashHlsPresentation? presentation = id == null
        ? null
        : _dashHlsPresentations[id];
    if (presentation == null) {
      req.response.statusCode = HttpStatus.notFound;
      return req.response.close();
    }
    req.response
      ..statusCode = HttpStatus.ok
      ..headers.set(
        HttpHeaders.contentTypeHeader,
        'application/vnd.apple.mpegurl',
      )
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-cache')
      ..write(presentation.masterPlaylist);
    return req.response.close();
  }

  Future<void> _serveDashHlsMedia(HttpRequest req) async {
    final String? id = req.uri.queryParameters['id'];
    final String? track = req.uri.queryParameters['track'];
    final String? playlist = id == null || track == null
        ? null
        : _dashHlsPresentations[id]?.mediaPlaylists[track];
    if (playlist == null) {
      req.response.statusCode = HttpStatus.notFound;
      return req.response.close();
    }
    req.response
      ..statusCode = HttpStatus.ok
      ..headers.set(
        HttpHeaders.contentTypeHeader,
        'application/vnd.apple.mpegurl',
      )
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-cache')
      ..write(playlist);
    return req.response.close();
  }

  Future<void> _serveRemoteDash(HttpRequest req) async {
    final String? rawUrl = req.uri.queryParameters['u'];
    if (rawUrl == null) {
      req.response.statusCode = HttpStatus.badRequest;
      return req.response.close();
    }

    _absorbQueryHeaders(req.uri.queryParameters['h']);
    _absorbInboundHeaders(req.headers);
    final Uri source = Uri.parse(rawUrl);
    if (source.scheme != 'http' && source.scheme != 'https') {
      req.response.statusCode = HttpStatus.badRequest;
      return req.response.close();
    }

    debugPrint('HlsProxy DASH manifest ← ${_safeUpstream(source)}');
    try {
      final String manifest = await _fetchPlaylist(source);
      if (!RegExp(r'<MPD(?:\s|>)', caseSensitive: false).hasMatch(manifest)) {
        throw const FormatException('Upstream response is not a DASH MPD.');
      }
      final String rewritten = _rewriteRemoteDashResources(
        manifest,
        source,
        Map<String, String>.from(_forwardHeaders),
      );
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.set(HttpHeaders.contentTypeHeader, 'application/dash+xml')
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-cache')
        ..write(rewritten);
      debugPrint(
        'HlsProxy DASH manifest OK '
        '(${manifest.length} -> ${rewritten.length} bytes)',
      );
      return req.response.close();
    } on Object catch (error) {
      debugPrint(
        'HlsProxy DASH manifest FAIL ${_safeUpstream(source)} '
        '(${_safeFailure(error)})',
      );
      req.response.statusCode = HttpStatus.badGateway;
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'text/plain');
      req.response.write('upstream DASH request failed');
      return req.response.close();
    }
  }

  String _rewriteRemoteDashResources(
    String manifest,
    Uri manifestUrl,
    Map<String, String> headers,
  ) {
    return manifest.replaceAllMapped(
      RegExp(
        r'\b(initialization|media|sourceURL|index)="([^"]+)"',
        caseSensitive: false,
      ),
      (Match match) {
        final String attribute = match.group(1) ?? '';
        final String raw = _xmlUnescape(match.group(2) ?? '').trim();
        if (raw.isEmpty || raw.startsWith('data:')) {
          return match.group(0) ?? '';
        }
        final String proxied = _dashTemplateMediaUrl(manifestUrl, raw, headers);
        return '$attribute="${_xmlEscape(proxied)}"';
      },
    );
  }

  String _dashTemplateMediaUrl(
    Uri manifestUrl,
    String raw,
    Map<String, String> headers,
  ) {
    final Map<String, String> templates = <String, String>{};
    int templateIndex = 0;
    final String protected = raw.replaceAllMapped(RegExp(r'\$[^$]+\$'), (
      Match match,
    ) {
      final String marker = '__MIRUSHIN_DASH_$templateIndex';
      templateIndex++;
      templates[marker] = match.group(0) ?? '';
      return marker;
    });
    final Uri resolved = manifestUrl.resolve(protected);
    String proxied = mediaUrl(resolved, headers: headers);
    templates.forEach((String marker, String template) {
      proxied = proxied.replaceAll(marker, template);
    });
    return proxied;
  }

  String _rewriteDashBaseUrls(String manifest, Map<String, String> headers) {
    return manifest.replaceAllMapped(
      RegExp(r'<BaseURL>([^<]+)</BaseURL>', caseSensitive: false),
      (Match match) {
        final String rawUrl = _xmlUnescape(match.group(1) ?? '').trim();
        final Uri? remoteUri = Uri.tryParse(rawUrl);
        if (remoteUri == null ||
            (remoteUri.scheme != 'http' && remoteUri.scheme != 'https')) {
          return match.group(0) ?? '';
        }
        final String proxied = mediaUrl(remoteUri, headers: headers);
        return '<BaseURL>${_xmlEscape(proxied)}</BaseURL>';
      },
    );
  }

  static String _xmlUnescape(String value) {
    return value
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&#47;', '/')
        .replaceAll('&#x2F;', '/')
        .replaceAll('&#x2f;', '/');
  }

  static String _xmlEscape(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  // Playlist handler

  Future<void> _servePlaylist(HttpRequest req) async {
    final diagnosticStart = PlayerDiagnostics.instance.begin();
    if (diagnosticStart != null) {
      unawaited(
        req.response.done.then<void>(
          (_) => PlayerDiagnostics.instance.finish(
            'proxy.playlist',
            diagnosticStart,
            {'status': req.response.statusCode},
          ),
          onError: (Object error) => PlayerDiagnostics.instance.finish(
            'proxy.playlist',
            diagnosticStart,
            {'failure': error.runtimeType.toString()},
          ),
        ),
      );
    }
    final String? rawUrl = req.uri.queryParameters['u'];
    if (rawUrl == null) {
      req.response.statusCode = HttpStatus.badRequest;
      return req.response.close();
    }

    // Headers arrive via two channels:
    //   1. `h` query-param (JSON, set by the engine when building the URL).
    //   2. Inbound HTTP headers forwarded by MPV from httpHeaders.
    // The explicit query payload is the source of truth. Child playlist/segment
    // requests can arrive with localhost Referer/Origin values, so inbound
    // headers only fill gaps instead of replacing provider headers.
    _absorbQueryHeaders(req.uri.queryParameters['h']);
    _absorbInboundHeaders(req.headers);

    final Uri src = Uri.parse(rawUrl);
    if (src.scheme == 'file') {
      req.response.statusCode = HttpStatus.forbidden;
      return req.response.close();
    }
    debugPrint('HlsProxy playlist ← ${_safeUpstream(src)}');

    if (_directMediaUrls.contains(src.toString())) {
      return _serveSegment(req);
    }

    try {
      bool directMediaServed = false;
      final String raw = await _fetchPlaylist(
        src,
        range: req.headers.value(HttpHeaders.rangeHeader),
        onDirectMedia:
            (
              HttpClientResponse upstream,
              List<int> firstBytes,
              StreamIterator<List<int>> remaining,
            ) async {
              directMediaServed = true;
              _directMediaUrls.add(src.toString());
              debugPrint(
                'HlsProxy: source is direct media, streaming first response',
              );
              req.response.statusCode = upstream.statusCode;
              req.response.bufferOutput = false;
              _copyResponseHeaders(
                upstream.headers,
                req.response.headers,
                defaultContentType: 'application/octet-stream',
              );
              if (upstream.contentLength >= 0) {
                req.response.contentLength = upstream.contentLength;
              }
              try {
                await req.response.addStream(
                  _iteratorBody(remaining, firstBytes),
                );
                await req.response.close();
              } on Object catch (error) {
                if (!_stopping || !_isShutdownError(error)) {
                  debugPrint(
                    'HlsProxy direct stream FAIL ${_safeUpstream(src)} '
                    '(${_safeFailure(error)})',
                  );
                }
                try {
                  await req.response.close();
                } catch (_) {}
              }
            },
      );
      if (directMediaServed) return;

      // Validate: every HLS playlist must start with #EXTM3U.
      final String trimmed = raw.trimLeft();
      if (!trimmed.startsWith('#EXTM3U')) {
        debugPrint('HlsProxy: invalid playlist from ${_safeUpstream(src)}');
        req.response.statusCode = HttpStatus.badGateway;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'text/plain');
        req.response.write('invalid HLS response from upstream');
        return req.response.close();
      }

      final bool isMaster = raw.contains('#EXT-X-STREAM-INF');
      final String rewritten = isMaster
          ? _rewriteMaster(src, raw)
          : _rewriteMedia(src, raw);

      debugPrint(
        'HlsProxy playlist OK '
        '(${isMaster ? "master" : "media"}, '
        '${raw.length} -> ${rewritten.length} bytes)',
      );

      req.response
        ..statusCode = HttpStatus.ok
        ..headers.set(
          HttpHeaders.contentTypeHeader,
          'application/vnd.apple.mpegurl',
        )
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      req.response.write(rewritten);
      return req.response.close();
    } on Object catch (error) {
      debugPrint(
        'HlsProxy playlist FAIL ${_safeUpstream(src)} '
        '(${_safeFailure(error)})',
      );
      req.response.statusCode = HttpStatus.badGateway;
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'text/plain');
      req.response.write('upstream playlist request failed');
      return req.response.close();
    }
  }

  Future<String> _fetchPlaylist(
    Uri url, {
    String? range,
    Future<void> Function(
      HttpClientResponse upstream,
      List<int> firstBytes,
      StreamIterator<List<int>> remaining,
    )?
    onDirectMedia,
  }) async {
    if (url.scheme == 'file') {
      // Apply the same manifest ceiling as HTTP. A mislabeled local video or
      // a growing file must not be decoded wholesale into a Dart String.
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in File.fromUri(
        url,
      ).openRead(0, _kMaxPlaylistBytes + 1)) {
        bytes.add(chunk);
      }
      if (bytes.length > _kMaxPlaylistBytes) {
        throw const FormatException('Playlist exceeds size limit.');
      }
      return utf8.decode(bytes.takeBytes());
    }

    for (int attempt = 1; attempt <= _kPlaylistRetries; attempt++) {
      try {
        if (_stopping) throw StateError('proxy stopping');
        final HttpClientRequest r = await _client()
            .getUrl(url)
            .timeout(_kConnectTimeout);
        _applyUpstreamHeaders(r, url);
        if (range != null && range.trim().isNotEmpty) {
          r.headers.set(HttpHeaders.rangeHeader, range.trim());
        }
        final HttpClientResponse resp = await r.close().timeout(_kReadTimeout);

        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          // Cancel only this response. Draining an arbitrarily large/slow
          // error page delays retry; closing the shared client aborts peers.
          await _discardResponse(resp);
          throw HttpException('HTTP ${resp.statusCode}', uri: url);
        }

        // Inspect a small prefix before decoding. Some extensionless URLs are
        // direct media despite an addon's HLS hint; reading those to EOF would
        // buffer the entire video in memory before failing UTF-8 decoding.
        final BytesBuilder body = BytesBuilder(copy: false);
        final BytesBuilder prefix = BytesBuilder(copy: false);
        final String mimeType = resp.headers.contentType?.mimeType ?? '';
        final StreamIterator<List<int>> chunks = StreamIterator<List<int>>(
          resp.timeout(_kReadTimeout),
        );
        try {
          while (await chunks.moveNext()) {
            final List<int> chunk = chunks.current;
            if (prefix.length < 377) {
              prefix.add(chunk.take(377 - prefix.length).toList());
            }
            if (prefix.length >= 12 &&
                _looksLikeDirectMedia(prefix.toBytes(), mimeType)) {
              if (onDirectMedia == null) {
                throw const _DirectMediaResponse();
              }
              final List<int> firstBytes = <int>[...body.takeBytes(), ...chunk];
              await onDirectMedia(resp, firstBytes, chunks);
              return '';
            }
            body.add(chunk);
            if (body.length > _kMaxPlaylistBytes) {
              throw const FormatException('Playlist exceeds size limit.');
            }
          }
        } finally {
          await chunks.cancel();
        }
        final Uint8List bytes = body.takeBytes();
        try {
          return utf8.decode(bytes);
        } on FormatException {
          // Content classification must stay useful without logging signed
          // URLs, response bytes, cookies, or provider credentials.
          debugPrint(
            'HlsProxy: invalid UTF-8 response '
            '(mime=${mimeType.isEmpty ? 'unknown' : mimeType}, '
            'hlsHeader=${_startsWithHlsHeader(bytes)})',
          );
          rethrow;
        }
      } on _DirectMediaResponse {
        rethrow;
      } on Object catch (error) {
        debugPrint(
          'HlsProxy playlist attempt $attempt/$_kPlaylistRetries FAIL '
          '(${_safeFailure(error)})',
        );
        if (attempt == _kPlaylistRetries) rethrow;
        _switchToDnsAfterPinnedEdgeFailure(url);
        await _beforeRetry(attempt);
      }
    }
    throw StateError('unreachable');
  }

  // Segment handler

  Future<void> _serveSegment(
    HttpRequest req, {
    bool preserveContentType = true,
  }) async {
    final String? rawUrl = req.uri.queryParameters['u'];
    if (rawUrl == null) {
      req.response.statusCode = HttpStatus.badRequest;
      return req.response.close();
    }

    _absorbQueryHeaders(req.uri.queryParameters['h']);
    _absorbInboundHeaders(req.headers);
    final Uri uri = Uri.parse(rawUrl);
    final String? range = req.headers.value(HttpHeaders.rangeHeader);

    if (uri.scheme == 'file') {
      req.response.statusCode = HttpStatus.forbidden;
      return req.response.close();
    }

    return _serveStreamingSegment(
      req,
      uri,
      range,
      preserveContentType: preserveContentType,
    );
  }

  Future<void> _serveLocalFileSegment(
    HttpRequest req,
    Uri uri,
    String? range,
  ) async {
    final File file = File.fromUri(uri);
    if (!file.existsSync()) {
      req.response.statusCode = HttpStatus.notFound;
      return req.response.close();
    }

    final int length = await file.length();
    final ({int start, int end})? selectedRange =
        range == null || range.trim().isEmpty
        ? null
        : _parseByteRange(range, length);
    if (range != null && range.trim().isNotEmpty && selectedRange == null) {
      req.response
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
      return req.response.close();
    }

    final int start = selectedRange?.start ?? 0;
    final int end = selectedRange?.end ?? math.max(0, length - 1);
    final int contentLength = length == 0 ? 0 : end - start + 1;

    req.response
      ..statusCode = selectedRange == null
          ? HttpStatus.ok
          : HttpStatus.partialContent
      ..bufferOutput = false
      ..contentLength = contentLength
      ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..headers.set(HttpHeaders.contentTypeHeader, _localContentType(req.uri));
    if (selectedRange != null) {
      req.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$length',
      );
    }

    if (req.method == 'HEAD' || contentLength == 0) {
      return req.response.close();
    }

    await req.response.addStream(file.openRead(start, end + 1));
    return req.response.close();
  }

  ({int start, int end})? _parseByteRange(String range, int length) {
    if (length <= 0) return null;
    final RegExpMatch? match = RegExp(
      r'^bytes=(\d*)-(\d*)$',
      caseSensitive: false,
    ).firstMatch(range.trim());
    if (match == null) return null;

    final String startText = match.group(1) ?? '';
    final String endText = match.group(2) ?? '';
    if (startText.isEmpty && endText.isEmpty) return null;

    int start;
    int end;
    if (startText.isEmpty) {
      final int? suffixLength = int.tryParse(endText);
      if (suffixLength == null || suffixLength <= 0) return null;
      start = math.max(0, length - suffixLength);
      end = length - 1;
    } else {
      final int? parsedStart = int.tryParse(startText);
      if (parsedStart == null) return null;
      start = parsedStart;
      final int? parsedEnd = endText.isEmpty ? null : int.tryParse(endText);
      if (endText.isNotEmpty && parsedEnd == null) return null;
      end = parsedEnd ?? length - 1;
    }

    if (start < 0 || start >= length || end < start) return null;
    end = math.min(end, length - 1);
    return (start: start, end: end);
  }

  String _localContentType(Uri uri) {
    final String path = uri.path.toLowerCase();
    if (path.endsWith('.ts')) return 'video/mp2t';
    if (path.endsWith('.m4s') ||
        path.endsWith('.mp4') ||
        path.endsWith('.m4v') ||
        path.endsWith('.mov')) {
      return 'video/mp4';
    }
    if (path.endsWith('.aac')) return 'audio/aac';
    if (path.endsWith('.vtt')) return 'text/vtt; charset=utf-8';
    if (path.endsWith('.m3u8')) return 'application/vnd.apple.mpegurl';
    return 'application/octet-stream';
  }

  Future<void> _serveStreamingSegment(
    HttpRequest req,
    Uri uri,
    String? range, {
    required bool preserveContentType,
  }) async {
    final diagnosticStart = PlayerDiagnostics.instance.begin();
    if (diagnosticStart != null) {
      unawaited(
        req.response.done.then<void>(
          (_) => PlayerDiagnostics.instance.finish(
            'proxy.media',
            diagnosticStart,
            {'status': req.response.statusCode, 'ranged': range != null},
          ),
          onError: (Object error) => PlayerDiagnostics.instance.finish(
            'proxy.media',
            diagnosticStart,
            {'failure': error.runtimeType.toString()},
          ),
        ),
      );
    }
    for (int attempt = 1; attempt <= _kSegmentRetries; attempt++) {
      if (_stopping) {
        try {
          await req.response.close();
        } catch (_) {}
        return;
      }

      HttpClientRequest? outbound;
      StreamIterator<List<int>>? body;
      bool committed = false;
      try {
        final HttpClientRequest r =
            await (req.method == 'HEAD'
                    ? _client().headUrl(uri)
                    : _client().getUrl(uri))
                .timeout(_kConnectTimeout);
        outbound = r;
        r.persistentConnection = attempt == 1;
        _applyUpstreamHeaders(r, uri);
        if (range != null && range.trim().isNotEmpty) {
          r.headers.set(HttpHeaders.rangeHeader, range.trim());
        }

        final HttpClientResponse upstream = await r.close().timeout(
          _kReadTimeout,
        );

        final bool changedEdge =
            upstream.statusCode >= 400 &&
            _switchToDnsAfterPinnedEdgeFailure(uri);
        if (attempt < _kSegmentRetries &&
            (_isRetriableStatus(upstream.statusCode) || changedEdge)) {
          await _discardResponse(upstream);
          debugPrint(
            'HlsProxy seg retry $attempt '
            '(HTTP ${upstream.statusCode}) ${_safeUpstream(uri)}',
          );
          await _beforeRetry(attempt);
          continue;
        }

        // Prime at most one chunk before committing the response. A failed
        // connection may still retry here, but a partial media response must
        // never be silently replayed/appended from byte zero.
        List<int> firstBytes = const <int>[];
        if (req.method != 'HEAD') {
          body = StreamIterator<List<int>>(_activeStream(upstream));
          if (await body.moveNext()) firstBytes = body.current;
        }

        req.response.statusCode = upstream.statusCode;
        PlayerDiagnostics.instance.finish('proxy.firstBytes', diagnosticStart, {
          'attempt': attempt,
          'status': upstream.statusCode,
          'bytes': firstBytes.length,
        });
        req.response.bufferOutput = false;
        _copyResponseHeaders(
          upstream.headers,
          req.response.headers,
          defaultContentType: 'application/octet-stream',
          preserveContentType: preserveContentType,
        );
        if (upstream.contentLength >= 0) {
          req.response.contentLength = upstream.contentLength;
        }
        committed = true;
        if (body != null) {
          await req.response.addStream(_iteratorBody(body, firstBytes));
        } else {
          await _discardResponse(upstream);
        }
        return await req.response.close();
      } on Object catch (error) {
        // Abort only this request, never the pooled client's other streams.
        outbound?.abort();
        if (_stopping && _isShutdownError(error)) {
          try {
            await req.response.close();
          } catch (_) {}
          return;
        }
        if (committed) {
          debugPrint(
            'HlsProxy seg stream FAIL ${_safeUpstream(uri)} '
            '(${_safeFailure(error)})',
          );
          // Signal a truncated HTTP body to the backend. It may reconnect
          // using a new Range request; the proxy must not concatenate bodies.
          try {
            await req.response.close();
          } catch (_) {}
          return;
        }
        final bool canRetry =
            _isRetriableError(error) && attempt < _kSegmentRetries;
        if (canRetry) {
          _switchToDnsAfterPinnedEdgeFailure(uri);
          debugPrint(
            'HlsProxy seg retry $attempt (${_safeFailure(error)}) '
            '${_safeUpstream(uri)}',
          );
          await _beforeRetry(attempt);
          continue;
        }
        debugPrint(
          'HlsProxy seg FAIL ${_safeUpstream(uri)} '
          '(${_safeFailure(error)})',
        );
        req.response.statusCode = HttpStatus.badGateway;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'text/plain');
        req.response.write('upstream media request failed');
        return req.response.close();
      } finally {
        try {
          await body?.cancel();
        } catch (_) {}
      }
    }
  }

  // M3U8 rewriting

  String _rewriteMaster(Uri base, String text) {
    final List<String> lines = const LineSplitter().convert(text);
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < lines.length; i++) {
      String line = lines[i].trimRight();
      if (line.startsWith('#EXT-X-STREAM-INF')) {
        out.writeln(line);
        if (i + 1 < lines.length) {
          final String next = lines[++i].trimRight();
          if (next.isEmpty || next.startsWith('#')) {
            out.writeln(next);
          } else {
            out.writeln(_proxiedPlaylist(base.resolve(next)));
          }
        }
        continue;
      }
      if (line.startsWith('#') && _hasUriAttr(line)) {
        out.writeln(
          _rewriteUriAttr(
            base,
            line,
            isPlaylist: _masterUriAttrIsPlaylist(line),
          ),
        );
        continue;
      }
      if (line.isEmpty || line.startsWith('#')) {
        out.writeln(line);
        continue;
      }
      out.writeln(_proxiedPlaylist(base.resolve(line)));
    }
    return out.toString();
  }

  String _rewriteMedia(Uri base, String text) {
    final List<String> lines = const LineSplitter().convert(text);
    final StringBuffer out = StringBuffer();
    for (final String rawLine in lines) {
      final String line = rawLine.trimRight();
      if (line.startsWith('#') && _hasUriAttr(line)) {
        out.writeln(
          _rewriteUriAttr(
            base,
            line,
            isPlaylist: _mediaUriAttrIsPlaylist(line),
          ),
        );
        continue;
      }
      if (line.isEmpty || line.startsWith('#')) {
        out.writeln(line);
        continue;
      }
      out.writeln(_proxiedSegment(base.resolve(line)));
    }
    return out.toString();
  }

  String _proxiedPlaylist(Uri r) => _canProxy(r)
      ? '$_base/m3u8?u=${Uri.encodeQueryComponent(r.toString())}${_headersQuerySuffix()}'
      : r.toString();

  String _proxiedSegment(Uri r) => _canProxy(r)
      ? '$_base/seg?u=${Uri.encodeQueryComponent(r.toString())}${_headersQuerySuffix()}'
      : r.toString();

  String _headersQuerySuffix() {
    if (_forwardHeaders.isEmpty) return '';
    return '&h=${Uri.encodeQueryComponent(jsonEncode(_forwardHeaders))}';
  }

  String _rewriteUriAttr(
    Uri base,
    String line, {
    required bool isPlaylist,
  }) => line.replaceAllMapped(RegExp(r'URI="([^"]+)"', caseSensitive: false), (
    Match m,
  ) {
    final Uri resolved = base.resolve(m.group(1)!);
    return 'URI="${isPlaylist ? _proxiedPlaylist(resolved) : _proxiedSegment(resolved)}"';
  });

  bool _hasUriAttr(String line) =>
      RegExp(r'URI="[^"]+"', caseSensitive: false).hasMatch(line);

  bool _masterUriAttrIsPlaylist(String line) =>
      line.startsWith('#EXT-X-MEDIA') ||
      line.startsWith('#EXT-X-I-FRAME-STREAM-INF');

  bool _mediaUriAttrIsPlaylist(String line) =>
      line.startsWith('#EXT-X-RENDITION-REPORT');

  bool _canProxy(Uri uri) => uri.scheme == 'http' || uri.scheme == 'https';

  Stream<List<int>> _activeStream(Stream<List<int>> upstream) async* {
    try {
      await for (final List<int> chunk in upstream.timeout(_kReadTimeout)) {
        if (_stopping) break;
        yield chunk;
      }
    } on Object catch (e) {
      if (_stopping && _isShutdownError(e)) return;
      rethrow;
    }
  }

  Stream<List<int>> _iteratorBody(
    StreamIterator<List<int>> remaining,
    List<int> firstBytes,
  ) async* {
    if (firstBytes.isNotEmpty) yield firstBytes;
    while (!_stopping && await remaining.moveNext()) {
      yield remaining.current;
    }
  }

  Future<void> _discardResponse(HttpClientResponse response) async {
    try {
      await response.listen(null).cancel();
    } catch (_) {}
  }

  // HttpClient helpers

  HttpClient _makeClient() => HttpClient()
    ..connectionTimeout = _kConnectTimeout
    ..idleTimeout = const Duration(seconds: 20)
    ..maxConnectionsPerHost = 16
    ..autoUncompress = true
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = _openSocket
    // ignore: avoid_redundant_argument_values
    ..badCertificateCallback = (cert, host, port) => true;

  Future<ConnectionTask<Socket>> _openSocket(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) async {
    if (proxyHost != null) {
      return Socket.startConnect(proxyHost, proxyPort ?? 80);
    }

    final String connectHost = _dnsFallbackHosts.contains(uri.host)
        ? uri.host
        : explicitMediaEdgeAddress(uri) ?? uri.host;
    final int port = uri.hasPort ? uri.port : _defaultPort(uri);
    final Future<ConnectionTask<Socket>> pending = Socket.startConnect(
      connectHost,
      port,
    );

    return pending.then((ConnectionTask<Socket> task) {
      Future<Socket> socket = task.socket;
      if (uri.scheme == 'https') {
        socket = socket.then(
          (Socket raw) => SecureSocket.secure(
            raw,
            host: uri.host,
            onBadCertificate: (_) => true,
            supportedProtocols: _kHttp11Protocols,
          ),
        );
      }
      return ConnectionTask.fromSocket<Socket>(socket, task.cancel);
    });
  }

  int _defaultPort(Uri uri) => uri.scheme == 'https'
      ? HttpClient.defaultHttpsPort
      : HttpClient.defaultHttpPort;

  HttpClient _client() {
    _httpClient ??= _makeClient();
    return _httpClient!;
  }

  void _destroyClient() {
    try {
      _httpClient?.close(force: true);
    } catch (_) {}
    _httpClient = null;
  }

  bool _switchToDnsAfterPinnedEdgeFailure(Uri uri) {
    if (explicitMediaEdgeAddress(uri) == null ||
        !_dnsFallbackHosts.add(uri.host)) {
      return false;
    }
    debugPrint('HlsProxy: pinned edge failed; retrying host via DNS');
    return true;
  }

  void _applyUpstreamHeaders(HttpClientRequest r, Uri url) {
    final bool hasPinnedEdge = explicitMediaEdgeAddress(url) != null;
    if (hasPinnedEdge) {
      // Signed URLs may carry a concrete edge address. Do not reuse a pooled
      // socket across links that can select different edges.
      r.persistentConnection = false;
    }

    // Always send cache-busting headers.
    r.headers.set('Cache-Control', 'no-cache');
    r.headers.set('Pragma', 'no-cache');

    // Set Accept explicitly because some CDNs reject requests that omit it.
    if (r.headers.value('Accept') == null) {
      r.headers.set('Accept', '*/*');
    }

    // Forward all cached session headers (User-Agent, Referer, Origin, etc.).
    _forwardHeaders.forEach((String k, String v) {
      final String lk = k.toLowerCase();
      if (lk == 'host' || lk == 'connection' || lk == 'content-length') {
        return;
      }
      if (hasPinnedEdge && lk == 'origin') {
        return;
      }
      if (v.trim().isEmpty) return;
      try {
        r.headers.set(k, v);
      } catch (_) {}
    });

    // HLS proxying needs the bytes the player will consume, not HTTP-compressed
    // variants. Some CDNs default to zstd/br for browser-like user agents, but
    // Dart's HttpClient only reliably auto-decodes gzip; identity keeps both
    // playlist rewriting and segment forwarding codec-agnostic.
    r.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');

    // Ensure Referer is set because many CDNs require it.
    if (r.headers.value(HttpHeaders.refererHeader) == null) {
      r.headers.set(HttpHeaders.refererHeader, '${url.scheme}://${url.host}/');
    }

    // Default User-Agent if none was forwarded.
    if (r.headers.value(HttpHeaders.userAgentHeader) == null) {
      r.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
        'AppleWebKit/537.36 (KHTML, like Gecko) '
        'Chrome/126.0 Safari/537.36',
      );
    }
  }

  void _copyResponseHeaders(
    HttpHeaders from,
    HttpHeaders to, {
    String defaultContentType = 'application/octet-stream',
    bool preserveContentType = true,
  }) {
    const Set<String> hopByHop = <String>{
      'connection',
      'transfer-encoding',
      'content-length',
      'content-encoding',
      'keep-alive',
      'proxy-connection',
      'trailer',
      'upgrade',
    };
    from.forEach((String name, List<String> values) {
      final String lower = name.toLowerCase();
      if (hopByHop.contains(lower)) return;
      if (!preserveContentType && lower == HttpHeaders.contentTypeHeader) {
        return;
      }
      for (final String v in values) {
        try {
          to.add(name, v);
        } catch (_) {}
      }
    });
    if (to.value(HttpHeaders.contentTypeHeader) == null) {
      to.set(HttpHeaders.contentTypeHeader, defaultContentType);
    }
  }

  /// Capture User-Agent, Referer, Origin etc. from an inbound MPV request
  /// and merge them into `_forwardHeaders` so they survive playlist rewrites
  /// (MPV doesn't re-send them for sub-playlist / segment requests).
  void _absorbInboundHeaders(HttpHeaders headers) {
    const List<String> interestingHeaders = <String>[
      'user-agent',
      'referer',
      'origin',
      'cookie',
      'authorization',
      'accept',
    ];
    for (final String name in interestingHeaders) {
      final String? v = headers.value(name);
      if (v == null || v.trim().isEmpty) continue;
      _putForwardHeader(name, v, overwrite: false);
    }
  }

  void _absorbQueryHeaders(String? rawH) {
    if (rawH == null || rawH.isEmpty) return;
    try {
      final Map<String, dynamic> dec = jsonDecode(rawH) as Map<String, dynamic>;
      for (final MapEntry<String, dynamic> entry in dec.entries) {
        _putForwardHeader(entry.key, entry.value.toString(), overwrite: true);
      }
    } on Object catch (error) {
      debugPrint('HlsProxy: failed to parse h-param (${_safeFailure(error)})');
    }
  }

  void _putForwardHeader(String name, String value, {required bool overwrite}) {
    final String canonical = _canonicalForwardHeaderName(name);
    final String trimmed = value.trim();
    if (canonical.isEmpty || trimmed.isEmpty) return;
    if (overwrite) {
      _forwardHeaders[canonical] = trimmed;
    } else {
      _forwardHeaders.putIfAbsent(canonical, () => trimmed);
    }
  }

  String _canonicalForwardHeaderName(String name) {
    switch (name.trim().toLowerCase()) {
      case 'user-agent':
        return HttpHeaders.userAgentHeader;
      case 'referer':
      case 'referrer':
        return HttpHeaders.refererHeader;
      case 'origin':
        return 'Origin';
      case 'cookie':
        return HttpHeaders.cookieHeader;
      case 'authorization':
        return 'Authorization';
      case 'accept':
        return HttpHeaders.acceptHeader;
      default:
        return name.trim();
    }
  }

  Future<void> _beforeRetry(int attempt) async {
    if (_stopping) return;
    await Future<void>.delayed(
      Duration(milliseconds: _kRetryBackoffBaseMs * attempt),
    );
  }

  bool _isRetriableStatus(int code) =>
      code == HttpStatus.requestTimeout ||
      code == HttpStatus.tooManyRequests ||
      (code >= 500 && code < 600);

  bool _isRetriableError(Object e) =>
      e is TimeoutException || e is SocketException || e is HttpException;

  bool _isShutdownError(Object e) =>
      e is HttpException ||
      e is SocketException ||
      e is TimeoutException ||
      e is StateError;
}
