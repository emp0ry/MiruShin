import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../domain/player_models.dart';
import '../domain/remote_playback.dart';
import 'local_hls_proxy.dart';
import 'player_engine.dart';
import 'relay_playlist.dart';

/// The video as the TV gets it.
class RelayedMedia {
  const RelayedMedia({
    required this.url,
    required this.contentType,
    this.isHls = false,
    this.fragmentedMp4 = false,
    this.live = false,
    this.duration = Duration.zero,
    this.codecs = const <String>{},
  });

  final Uri url;
  final String contentType;
  final bool isHls;
  final bool fragmentedMp4;
  final bool live;
  final Duration duration;
  final Set<String> codecs;
}

class _Resource {
  _Resource(this.kind, this.upstream);

  final RelayKind kind;
  final Uri upstream;
}

/// Shares one video with a TV on the home network.
///
/// TVs cannot send the headers a stream asks for, reach a file on this device
/// or its loopback proxy. The relay stands in front of [LocalHlsProxy], which
/// takes care of all that. It listens on one address of this device, knows
/// only the addresses of the current video and hides them behind a random
/// path, so nothing else on the network can use it to reach other sites.
class MediaRelay {
  MediaRelay._(this._server, this._secret, this._base);

  static const Duration _probeTimeout = Duration(seconds: 15);
  static const int _maxPlaylist = 4 * 1024 * 1024;
  static const int _maxResources = 50000;
  static const String _playlistType = 'application/vnd.apple.mpegurl';

  final HttpServer _server;
  final String _secret;
  final Uri _base;
  final LocalHlsProxy _proxy = LocalHlsProxy();
  // The proxy must not take this client for the player's own.
  final HttpClient _client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..userAgent = null
    ..autoUncompress = false
    ..idleTimeout = const Duration(seconds: 20);
  final Map<String, _Resource> _resources = <String, _Resource>{};
  final Map<Uri, String> _paths = <Uri, String>{};
  final Map<String, Future<String> Function()> _texts =
      <String, Future<String> Function()>{};
  late final RelayedMedia media;
  Uri? _entry;
  RemoteSubtitles? _hlsSubtitles;
  int? _subtitleStart;
  bool _reached = false;
  bool _closed = false;
  int? _failedStatus;

  /// Whether a device has asked for anything.
  bool get reached => _reached;

  /// The last refusal of the site the video comes from.
  int? get failedStatus => _failedStatus;

  /// Starts sharing [source] on [address].
  ///
  /// [hlsSubtitles] become part of the stream. AirPlay has no other way to show
  /// them; for Chromecast use [addSubtitles].
  static Future<MediaRelay> open({
    required InternetAddress address,
    required PlayerSource source,
    RemoteSubtitles? hlsSubtitles,
  }) async {
    final HttpServer server;
    try {
      server = await HttpServer.bind(address, 0);
    } on SocketException {
      throw RemoteFailure.noNetwork;
    }
    final math.Random random = math.Random.secure();
    final String secret = base64UrlEncode(
      List<int>.generate(18, (_) => random.nextInt(256)),
    );
    final MediaRelay relay = MediaRelay._(
      server,
      secret,
      Uri(scheme: 'http', host: address.address, port: server.port),
    ).._hlsSubtitles = hlsSubtitles;
    server.listen(
      (HttpRequest request) => unawaited(relay._serve(request)),
      onError: (Object _) {},
    );
    try {
      await relay._proxy.start();
      relay.media = await relay._prepare(source).timeout(_probeTimeout * 2);
      return relay;
    } on Object {
      await relay.close();
      rethrow;
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _client.close(force: true);
    await Future.wait<void>(<Future<void>>[
      _server.close(force: true).then((_) {}, onError: (Object _) {}),
      _proxy.stop(),
    ]);
    _resources.clear();
    _paths.clear();
    _texts.clear();
  }

  /// Address of subtitles that are read when the TV first asks for them.
  String addSubtitles(Future<String> Function() read) {
    final String path = '/$_secret/t${_texts.length}.vtt';
    _texts[path] = read;
    return _base.replace(path: path).toString();
  }

  // Preparing

  Future<RelayedMedia> _prepare(PlayerSource source) async {
    final Uri upstream = await _upstreamOf(source);
    final (HttpClientResponse response, List<int> head, String? text) =
        await _probe(upstream);
    if (text == null) {
      final String type =
          sniffMediaType(head) ?? _usableType(response.headers) ?? 'video/mp4';
      // The playlist route of the proxy also passes files through, but only
      // the media route keeps doing so without another look at each request.
      final Uri file = upstream.path == '/m3u8'
          ? upstream.replace(path: '/media')
          : upstream;
      return RelayedMedia(
        url: Uri.parse(_share(file, RelayKind.media, _extensionOf(type))),
        contentType: type,
      );
    }

    final RelayPlaylist entry = RelayPlaylist.parse(text, upstream);
    RelayPlaylist details = entry;
    if (entry.isMaster) {
      if (entry.variants.isEmpty) throw RemoteFailure.format;
      final Uri variant = entry.variants.first;
      final (_, _, String? body) = await _probe(variant);
      if (body == null) throw RemoteFailure.format;
      details = RelayPlaylist.parse(body, variant);
    }
    _entry = upstream;
    if (_hlsSubtitles != null) {
      _subtitleStart = details.fragmentedMp4
          ? null
          : await _firstPts(details) ?? 0;
    }
    return RelayedMedia(
      url: Uri.parse(_share(upstream, RelayKind.playlist, 'm3u8')),
      contentType: 'application/x-mpegURL',
      isHls: true,
      fragmentedMp4: details.fragmentedMp4,
      live: details.live,
      duration: details.duration,
      codecs: entry.codecs,
    );
  }

  Future<Uri> _upstreamOf(PlayerSource source) async {
    if (LocalHlsProxy.isInlineDashUrl(source.url)) {
      final String manifest = LocalHlsProxy.decodeInlineDashSourceUrl(
        source.url,
      );
      return Uri.parse(
        _dash(() => _proxy.inlineDashHlsUrl(manifest, headers: source.headers)),
      );
    }
    final Uri uri = Uri.parse(source.url);
    // A session of this app already guards the stream of an ordinary addon.
    if (source.protectedAddonMedia && uri.host == '127.0.0.1') return uri;
    if (uri.isScheme('file')) return Uri.parse(_proxy.playlistUrl(uri));
    if (!uri.isScheme('http') && !uri.isScheme('https')) {
      throw RemoteFailure.format;
    }
    final Map<String, String> headers = _headers(source.headers);
    final String lower = source.url.toLowerCase();
    if (source.streamType == StreamType.dash ||
        uri.path.toLowerCase().endsWith('.mpd')) {
      try {
        return Uri.parse(await _proxy.dashHlsUrl(uri, headers: headers));
      } on FormatException {
        throw RemoteFailure.format;
      } on UnsupportedError {
        throw RemoteFailure.format;
      }
    }
    final bool file =
        source.streamType == StreamType.mp4 && !lower.contains('.m3u8');
    return Uri.parse(
      file
          ? _proxy.mediaUrl(uri, headers: headers)
          : _proxy.playlistUrl(uri, headers: headers),
    );
  }

  String _dash(String Function() build) {
    try {
      return build();
    } on FormatException {
      throw RemoteFailure.format;
    } on UnsupportedError {
      throw RemoteFailure.format;
    }
  }

  static Map<String, String> _headers(Map<String, String> source) {
    final Map<String, String> headers = <String, String>{
      for (final MapEntry<String, String>(:key, :value) in source.entries)
        if (key.trim().isNotEmpty && value.trim().isNotEmpty)
          key.trim(): value.trim(),
    };
    String? find(String name) => headers.entries
        .where((entry) => entry.key.toLowerCase() == name)
        .firstOrNull
        ?.value;
    final Uri? referer = Uri.tryParse(find('referer') ?? '');
    if (find('origin') == null &&
        referer != null &&
        referer.hasScheme &&
        referer.host.isNotEmpty) {
      headers['Origin'] = '${referer.scheme}://${referer.host}';
    }
    return headers;
  }

  /// Reads a playlist whole, or only the first bytes of anything else.
  Future<(HttpClientResponse, List<int>, String?)> _probe(Uri uri) async {
    final HttpClientRequest request = await _client
        .getUrl(uri)
        .timeout(_probeTimeout);
    if (uri.path == '/media') {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-4095');
    }
    final HttpClientResponse response = await request.close().timeout(
      _probeTimeout,
    );
    if (response.statusCode >= 400) {
      _failedStatus = response.statusCode;
      unawaited(response.listen(null).cancel());
      throw HttpException('HTTP ${response.statusCode}');
    }
    final BytesBuilder bytes = BytesBuilder(copy: false);
    bool? playlist;
    await for (final List<int> chunk in response.timeout(_probeTimeout)) {
      bytes.add(chunk);
      if (playlist == null && bytes.length >= 600) {
        playlist = _isPlaylist(bytes.toBytes());
      }
      if (playlist == false || bytes.length > _maxPlaylist) break;
    }
    final Uint8List read = bytes.takeBytes();
    if (read.isEmpty) throw const HttpException('Empty response');
    return _isPlaylist(read)
        ? (response, read, utf8.decode(read, allowMalformed: true))
        : (response, read, null);
  }

  static bool _isPlaylist(List<int> bytes) => latin1
      .decode(bytes.take(64).toList())
      .replaceFirst('\u00ef\u00bb\u00bf', '')
      .trimLeft()
      .startsWith('#EXTM3U');

  /// Subtitles in a stream follow the clock of its segments, which rarely
  /// starts at zero.
  Future<int?> _firstPts(RelayPlaylist playlist) async {
    final Uri? segment = playlist.firstSegment;
    if (segment == null || playlist.encrypted) return null;
    try {
      final HttpClientResponse response = await (await _client.getUrl(
        segment,
      )).close().timeout(_probeTimeout);
      final BytesBuilder bytes = BytesBuilder(copy: false);
      await for (final List<int> chunk in response.timeout(_probeTimeout)) {
        bytes.add(chunk);
        if (bytes.length > 256 * 1024) break;
      }
      return firstTransportStreamPts(bytes.takeBytes());
    } on Object {
      return null;
    }
  }

  static String? _usableType(HttpHeaders headers) {
    final String? type = headers.contentType?.mimeType;
    return type != null &&
            (type.startsWith('video/') || type.startsWith('audio/'))
        ? type
        : null;
  }

  static String _extensionOf(String type) => switch (type) {
    'video/x-matroska' => 'mkv',
    'video/webm' => 'webm',
    'video/mp2t' => 'ts',
    'video/x-msvideo' => 'avi',
    'video/x-flv' => 'flv',
    _ => 'mp4',
  };

  // Serving

  String _share(Uri upstream, RelayKind kind, String extension) {
    final String path = _paths.putIfAbsent(upstream, () {
      if (_resources.length >= _maxResources) {
        // Only a live stream gets here. Its oldest segments are gone anyway.
        final String oldest = _resources.keys.firstWhere(
          (String key) => _resources[key]!.kind == RelayKind.segment,
          orElse: () => _resources.keys.last,
        );
        _paths.remove(_resources.remove(oldest)!.upstream);
      }
      final String path = '/$_secret/${_nextId++}.$extension';
      _resources[path] = _Resource(kind, upstream);
      return path;
    });
    return _base.replace(path: path).toString();
  }

  int _nextId = 0;

  Future<void> _serve(HttpRequest request) async {
    final HttpResponse response = request.response;
    response.headers
      ..set('Access-Control-Allow-Origin', '*')
      ..set('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS')
      ..set(
        'Access-Control-Allow-Headers',
        'Accept, Accept-Encoding, Content-Type, Range',
      )
      ..set(
        'Access-Control-Expose-Headers',
        'Accept-Ranges, Content-Length, Content-Range, Content-Type',
      )
      ..set('Access-Control-Allow-Private-Network', 'true')
      ..set('Access-Control-Max-Age', '600');
    try {
      final String path = request.uri.path;
      final _Resource? resource = _resources[path];
      final Future<String> Function()? text = _texts[path];
      if (_closed || (resource == null && text == null)) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      _reached = true;
      if (request.method == 'OPTIONS') {
        response.statusCode = HttpStatus.noContent;
        await response.close();
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }
      if (text != null) {
        await _write(
          request,
          await text(),
          path.endsWith('.vtt') ? 'text/vtt; charset=utf-8' : _playlistType,
        );
      } else if (resource!.kind == RelayKind.playlist) {
        await _servePlaylist(request, resource);
      } else {
        await _serveBody(request, resource);
      }
    } on Object catch (error) {
      if (!_closed) {
        debugPrint('TV relay: request failed (${error.runtimeType})');
      }
      try {
        response.statusCode = HttpStatus.badGateway;
      } on StateError {
        // The first bytes are already on their way.
      }
      try {
        await response.close();
      } on Object {
        // The TV has gone, for example after a jump in the video.
      }
    }
  }

  Future<void> _write(HttpRequest request, String text, String type) async {
    final List<int> bytes = utf8.encode(text);
    request.response.headers
      ..set(HttpHeaders.contentTypeHeader, type)
      ..set(HttpHeaders.cacheControlHeader, 'no-cache')
      ..contentLength = bytes.length;
    if (request.method == 'GET') request.response.add(bytes);
    await request.response.close();
  }

  Future<void> _servePlaylist(HttpRequest request, _Resource resource) async {
    final (HttpClientResponse _, _, String? text) = await _probe(
      resource.upstream,
    );
    if (text == null) throw const FormatException('Not a playlist.');
    String playlist = rewriteRelayPlaylist(text, resource.upstream, _share);
    final RemoteSubtitles? subtitles = _hlsSubtitles;
    if (subtitles != null &&
        resource.upstream == _entry &&
        !request.uri.hasQuery) {
      // A plain stream needs a master playlist to carry subtitles. The video
      // itself is then the same address with a mark.
      final bool master = text.contains('#EXT-X-STREAM-INF');
      playlist = addRelaySubtitles(
        master
            ? playlist
            : '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=5000000\n'
                  '${_base.replace(path: request.uri.path, query: 'v')}\n',
        url: _subtitlePlaylist(subtitles),
        name: subtitles.track.label,
        language: subtitles.track.language,
      );
    }
    await _write(request, playlist, _playlistType);
  }

  String? _subtitlePlaylistUrl;

  String _subtitlePlaylist(RemoteSubtitles subtitles) =>
      _subtitlePlaylistUrl ??= () {
        final String text = addSubtitles(
          () async => webVttFromCues(
            subtitles.cues,
            delay: subtitles.delay,
            mpegTs: _subtitleStart,
          ),
        );
        final int seconds = math.max(1, media.duration.inSeconds + 1);
        final String path = '/$_secret/s.m3u8';
        _texts[path] = () async =>
            '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:$seconds\n'
            '#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n'
            '#EXTINF:$seconds,\n$text\n#EXT-X-ENDLIST\n';
        return _base.replace(path: path).toString();
      }();

  Future<void> _serveBody(HttpRequest request, _Resource resource) async {
    final HttpClientRequest outgoing = request.method == 'HEAD'
        ? await _client.headUrl(resource.upstream)
        : await _client.getUrl(resource.upstream);
    final String? range = request.headers.value(HttpHeaders.rangeHeader);
    if (range != null) outgoing.headers.set(HttpHeaders.rangeHeader, range);
    final HttpClientResponse upstream = await outgoing.close();
    if (upstream.statusCode >= 400) _failedStatus = upstream.statusCode;

    final HttpResponse response = request.response;
    response
      ..statusCode = upstream.statusCode
      ..bufferOutput = false;
    for (final String name in const <String>[
      HttpHeaders.acceptRangesHeader,
      HttpHeaders.contentRangeHeader,
      HttpHeaders.etagHeader,
      HttpHeaders.lastModifiedHeader,
    ]) {
      final String? value = upstream.headers.value(name);
      if (value != null) response.headers.set(name, value);
    }
    String type =
        _usableType(upstream.headers) ?? _typeOf(request.uri.path, resource);
    if (request.method == 'HEAD' || upstream.statusCode >= 400) {
      response.headers.set(HttpHeaders.contentTypeHeader, type);
      if (request.method == 'HEAD') {
        response.contentLength = upstream.contentLength;
      }
      unawaited(upstream.listen(null).cancel());
      await response.close();
      return;
    }

    final StreamIterator<List<int>> body = StreamIterator<List<int>>(upstream);
    try {
      List<int> head = await body.moveNext() ? body.current : const <int>[];
      int length = upstream.contentLength;
      final bool fromStart =
          range == null || range.replaceAll(' ', '').startsWith('bytes=0-');
      if (fromStart && resource.kind != RelayKind.key) {
        if (range == null &&
            resource.kind == RelayKind.segment &&
            startsLikePicture(head)) {
          while (head.length < 4096 && await body.moveNext()) {
            head = <int>[...head, ...body.current];
          }
          final int start = transportStreamStart(head);
          if (start > 0) {
            head = head.sublist(start);
            if (length >= 0) length -= start;
          }
        }
        type = sniffMediaType(head) ?? type;
      } else if (resource.kind == RelayKind.media) {
        type = media.contentType;
      }
      response.headers.set(HttpHeaders.contentTypeHeader, type);
      if (length >= 0) response.contentLength = length;
      await response.addStream(_rest(head, body));
      await response.close();
    } finally {
      await body.cancel();
    }
  }

  static Stream<List<int>> _rest(
    List<int> head,
    StreamIterator<List<int>> body,
  ) async* {
    if (head.isNotEmpty) yield head;
    while (await body.moveNext()) {
      yield body.current;
    }
  }

  String _typeOf(String path, _Resource resource) =>
      switch (path.split('.').last) {
        'ts' => 'video/mp2t',
        'm4s' || 'mp4' => 'video/mp4',
        'aac' => 'audio/aac',
        'mp3' => 'audio/mpeg',
        'vtt' => 'text/vtt',
        'mkv' => 'video/x-matroska',
        'webm' => 'video/webm',
        _ => 'application/octet-stream',
      };
}

/// The address of this device on the home network, for a TV that has not
/// connected yet. Prefers Wi-Fi and Ethernet to virtual networks.
Future<InternetAddress?> homeNetworkAddress() async =>
    (await homeAddresses()).firstOrNull;

/// Every address of this device on a private network, the likeliest first.
Future<List<InternetAddress>> homeAddresses() async {
  final List<(int, InternetAddress)> found = <(int, InternetAddress)>[
    for (final NetworkInterface interface in await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    ))
      for (final InternetAddress address in interface.addresses)
        if (!address.isLoopback && !address.isLinkLocal)
          (networkRank(interface.name, address.rawAddress), address),
  ]..sort((a, b) => b.$1.compareTo(a.$1));
  return <InternetAddress>[
    for (final (int rank, InternetAddress address) in found)
      if (rank > 0) address,
  ];
}

@visibleForTesting
int networkRank(String name, List<int> address) {
  final bool private =
      address[0] == 192 && address[1] == 168 ||
      address[0] == 10 ||
      address[0] == 172 && address[1] >= 16 && address[1] < 32;
  if (!private) return 0;
  final String lower = name.toLowerCase();
  if (RegExp(
    r'^(utun|tun|tap|ppp|ipsec|bridge|awdl|llw|docker|br-|veth|vmnet|vboxnet|'
    r'rmnet|pdp_ip|zt)|vethernet|virtual|vpn|tailscale|wireguard|hyper-v',
  ).hasMatch(lower)) {
    return 1;
  }
  return RegExp(r'^(en0|wlan|wlp|wi-?fi|eth|enp|ethernet)').hasMatch(lower)
      ? 3
      : 2;
}
