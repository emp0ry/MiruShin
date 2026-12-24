import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mirushin/features/player/data/cast/cast_channel.dart';
import 'package:mirushin/features/player/data/cast/cast_device.dart';

/// A Chromecast without a screen. It speaks the real protocol and reads the
/// video it is given.
class FakeCastReceiver {
  FakeCastReceiver._(this._server);

  static Future<FakeCastReceiver> start([InternetAddress? address]) async {
    final receiver = FakeCastReceiver._(
      await ServerSocket.bind(address ?? InternetAddress.loopbackIPv4, 0),
    );
    receiver._server.listen(receiver._accept);
    return receiver;
  }

  final ServerSocket _server;
  final _sockets = <Socket>{};

  /// Every command but heartbeats and joins.
  final commands = <Map<String, Object?>>[];

  /// What was read of the last video: type and first bytes.
  String videoType = '';
  List<int> video = const [];

  bool opensPlayer = true;
  bool readsVideo = true;
  bool playsVideo = true;
  bool _running = false;
  double _volume = .4;
  bool _muted = false;
  Map<String, Object?>? _media;
  int _mediaId = 0;

  CastDevice get device => CastDevice(
    id: 'fake',
    name: 'Fake TV',
    host: _server.address.address,
    port: _server.port,
  );

  /// The app is always at the loopback address, wherever the TV is.
  static Future<CastLink> connect(String host, int port) => connectFromHome(
    host,
    port,
    addresses: () async => [InternetAddress.loopbackIPv4],
  );

  List<Map<String, Object?>> sent(String type) =>
      commands.where((command) => command['type'] == type).toList();

  Future<void> stop() async {
    drop();
    await _server.close();
  }

  void drop() {
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
  }

  /// The remote of the TV.
  void remote(String state, {double? position, double? rate}) {
    _media?['playerState'] = state;
    if (rate != null) _media?['playbackRate'] = rate;
    if (position != null) _media?['currentTime'] = position;
    _tellMedia();
  }

  void finishVideo([String reason = 'FINISHED']) {
    _media
      ?..['playerState'] = 'IDLE'
      ..['idleReason'] = reason;
    _tellMedia();
  }

  /// Another app takes the TV over.
  void quit() {
    _running = false;
    _all(CastChannel.receiver, _receiverStatus(0), 'receiver-0');
  }

  void _accept(Socket socket) {
    _sockets.add(socket);
    final frames = CastFrames();
    socket.listen(
      (chunk) {
        for (final frame in frames.add(chunk)) {
          final message = CastMessage.decode(frame)!;
          _handle(
            socket,
            message,
            jsonDecode(message.payload) as Map<String, Object?>,
          );
        }
      },
      onError: (_) {},
      onDone: () => _sockets.remove(socket),
    );
    unawaited(socket.done.then((_) {}, onError: (_) {}));
  }

  Future<void> _handle(
    Socket socket,
    CastMessage message,
    Map<String, Object?> data,
  ) async {
    void answer(Map<String, Object?> reply) => _send(
      socket,
      message.namespace,
      {...reply, 'requestId': data['requestId']},
      message.destination,
      message.source,
    );
    if (message.namespace == CastChannel.heartbeat ||
        message.namespace == CastChannel.connection) {
      return;
    }
    commands.add(data);
    if (message.namespace == CastChannel.receiver) {
      switch (data['type']) {
        case 'LAUNCH':
          if (!opensPlayer) {
            return answer({'type': 'LAUNCH_ERROR', 'reason': 'NOT_ALLOWED'});
          }
          // Newer devices first allow the launch and list the app later.
          answer({
            'type': 'LAUNCH_STATUS',
            'launchRequestId': data['requestId'],
            'status': 'USER_ALLOWED',
          });
          answer(_receiverStatus(0));
          _running = true;
          return _all(CastChannel.receiver, _receiverStatus(0), 'receiver-0');
        case 'STOP':
          _running = false;
        case 'SET_VOLUME':
          final volume = data['volume']! as Map<String, Object?>;
          _volume = (volume['level'] as num?)?.toDouble() ?? _volume;
          _muted = volume['muted'] as bool? ?? _muted;
      }
      return answer(_receiverStatus(0));
    }
    switch (data['type']) {
      case 'LOAD':
        final media = data['media']! as Map<String, Object?>;
        if (readsVideo) await _read(Uri.parse('${media['contentUrl']}'));
        if (!playsVideo) return answer({'type': 'LOAD_FAILED'});
        _media = {
          'mediaSessionId': ++_mediaId,
          'playerState': data['autoplay'] == true ? 'PLAYING' : 'PAUSED',
          'currentTime': data['currentTime'],
          'playbackRate': data['playbackRate'] ?? 1,
          'media': media,
          'videoInfo': {'width': 1920, 'height': 1080},
        };
      case 'PLAY':
        _media!['playerState'] = 'PLAYING';
      case 'PAUSE':
        _media!['playerState'] = 'PAUSED';
      case 'SEEK':
        _media!['currentTime'] = data['currentTime'];
      case 'SET_PLAYBACK_RATE':
        _media!['playbackRate'] = data['playbackRate'];
      case 'STOP':
        _media!['playerState'] = 'IDLE';
        _media!['idleReason'] = 'CANCELLED';
    }
    answer(_mediaStatus());
  }

  Future<void> _read(Uri url) async {
    final client = HttpClient();
    Future<HttpClientResponse> get(Uri url) async =>
        (await client.getUrl(url)).close();
    try {
      var response = await get(url);
      while (response.headers.contentType?.subType.contains('mpegurl') ??
          false) {
        final playlist = await utf8.decodeStream(response);
        final next = const LineSplitter()
            .convert(playlist)
            .firstWhere((line) => line.isNotEmpty && !line.startsWith('#'));
        response = await get(url.resolve(next));
      }
      videoType = '${response.headers.contentType?.mimeType}';
      video = await response.expand((chunk) => chunk).take(400).toList();
    } on IOException {
      // The app has closed the video meanwhile.
    } finally {
      client.close(force: true);
    }
  }

  Map<String, Object?> _receiverStatus(int id) => {
    'type': 'RECEIVER_STATUS',
    'requestId': id,
    'status': {
      'volume': {'level': _volume, 'muted': _muted},
      if (_running)
        'applications': [
          {'appId': 'CC1AD845', 'sessionId': 'session', 'transportId': 'web-1'},
        ],
    },
  };

  Map<String, Object?> _mediaStatus() => {
    'type': 'MEDIA_STATUS',
    'requestId': 0,
    'status': [?_media],
  };

  void _tellMedia() => _all(CastChannel.media, _mediaStatus(), 'web-1');

  void _all(String namespace, Map<String, Object?> data, String source) {
    for (final socket in _sockets) {
      _send(socket, namespace, data, source, '*');
    }
  }

  void _send(
    Socket socket,
    String namespace,
    Map<String, Object?> data,
    String source,
    String destination,
  ) => socket.add(
    CastMessage(
      source: source,
      destination: destination,
      namespace: namespace,
      payload: jsonEncode(data),
    ).encode(),
  );
}

/// A site that gives its video only to its own page.
class FakeVideoSite {
  FakeVideoSite._(this._server);

  static Future<FakeVideoSite> start() async {
    final site = FakeVideoSite._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    site._server.listen(site._answer);
    return site;
  }

  static const headers = {'Referer': 'https://player.example/'};
  static const picture = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

  final HttpServer _server;
  bool gone = false;

  String url(String path) => 'http://127.0.0.1:${_server.port}/$path';
  Future<void> stop() => _server.close(force: true);

  /// Three packets of a transport stream, the first with the time 2 seconds.
  static List<int> get segment => [
    ...[0x47, 0x40, 0x00, 0x10, 0, 0, 1, 0xe0, 0, 0, 0x80, 0x80, 5],
    ...[0x21, 0x00, 0x0b, 0x7e, 0x41],
    ...List.filled(170, 0xff),
    for (var i = 0; i < 3; i++) ...[0x47, ...List.filled(187, 0)],
  ];

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    final allowed =
        request.headers.value('referer') == headers['Referer'] && !gone;
    if (!allowed) {
      response.statusCode = gone ? 404 : 403;
      return response.close();
    }
    switch (request.uri.path) {
      case '/video.m3u8':
        response.headers.contentType = ContentType('text', 'plain');
        response.write(
          '#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\n1.png\n'
          '#EXTINF:5.5,\n2.png\n#EXT-X-ENDLIST\n',
        );
      case '/video.mp4':
        final bytes = [0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 1, 2, 3, 4];
        final range = RegExp(
          r'bytes=(\d+)-(\d*)',
        ).firstMatch(request.headers.value('range') ?? '');
        var part = bytes;
        if (range != null) {
          final from = int.parse(range.group(1)!);
          final last = int.tryParse(range.group(2)!) ?? bytes.length - 1;
          final to = last < bytes.length ? last : bytes.length - 1;
          part = bytes.sublist(from, to + 1);
          response
            ..statusCode = 206
            ..headers.set('content-range', 'bytes $from-$to/${bytes.length}');
        }
        response.headers.contentType = ContentType.binary;
        response.add(part);
      default:
        response.headers.contentType = ContentType('image', 'png');
        response.add([...picture, ...segment]);
    }
    await response.close();
  }
}
