import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../domain/remote_playback.dart';
import 'cast_channel.dart';
import 'cast_device.dart';

enum CastPlayerState { idle, loading, buffering, playing, paused }

class CastMediaStatus {
  const CastMediaStatus({
    required this.sessionId,
    required this.player,
    this.idleReason = '',
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.rate = 1,
    this.waiting = false,
    this.width = 0,
    this.height = 0,
  });

  final int sessionId;
  final CastPlayerState player;
  final String idleReason;
  final Duration position;
  final Duration duration;
  final double rate;

  /// Whether the picture stands still while the TV reads on.
  final bool waiting;
  final int width;
  final int height;

  /// [before] fills in what a TV only reports once.
  static CastMediaStatus? parse(Object? data, [CastMediaStatus? before]) {
    if (data is! Map<String, Object?>) return null;
    final Object? id = data['mediaSessionId'];
    if (id is! num) return null;
    final CastMediaStatus? known = before?.sessionId == id.toInt()
        ? before
        : null;
    Duration? seconds(Object? value) => value is num && value.isFinite
        ? Duration(milliseconds: (value * 1000).round())
        : null;
    final Object? media = data['media'];
    final Object? video = data['videoInfo'];
    final Object? extended = data['extendedStatus'];
    final CastPlayerState player = switch (data['playerState']) {
      'PLAYING' => CastPlayerState.playing,
      'PAUSED' => CastPlayerState.paused,
      'BUFFERING' => CastPlayerState.buffering,
      'LOADING' => CastPlayerState.loading,
      // A new video on its way still reports the state of the old one.
      _ when extended is Map && extended['playerState'] == 'LOADING' =>
        CastPlayerState.loading,
      _ => CastPlayerState.idle,
    };
    // A TV that is still reading says it plays at speed 0.
    final double? rate = (data['playbackRate'] as num?)?.toDouble();
    int side(String name) =>
        video is Map && video[name] is num ? (video[name] as num).toInt() : 0;
    return CastMediaStatus(
      sessionId: id.toInt(),
      player: player,
      idleReason: data['idleReason'] as String? ?? '',
      position:
          seconds(data['currentTime']) ?? known?.position ?? Duration.zero,
      duration:
          seconds(media is Map ? media['duration'] : null) ??
          known?.duration ??
          Duration.zero,
      rate: rate != null && rate > 0 ? rate : known?.rate ?? 1,
      waiting: rate == 0,
      width: side('width') > 0 ? side('width') : known?.width ?? 0,
      height: side('height') > 0 ? side('height') : known?.height ?? 0,
    );
  }
}

typedef CastVolume = ({double level, bool muted, bool fixed});

/// Google's own player on a Cast device, run by this app.
class CastSession {
  CastSession._(this.device, this._connect, this._channel);

  /// The Default Media Receiver, open to every sender.
  static const String app = 'CC1AD845';
  static const List<Duration> _returns = <Duration>[
    Duration(milliseconds: 400),
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 6),
  ];

  final CastDevice device;
  final CastConnector _connect;
  CastChannel _channel;
  String _transport = '';
  String _sessionId = '';
  bool _ended = false;
  StreamSubscription<CastEvent>? _subscription;
  final Completer<void> _done = Completer<void>();

  final ValueNotifier<CastMediaStatus?> media = ValueNotifier<CastMediaStatus?>(
    null,
  );
  final ValueNotifier<CastVolume> volume = ValueNotifier<CastVolume>((
    level: 1,
    muted: false,
    fixed: false,
  ));

  /// Whether the connection broke and is being restored.
  final ValueNotifier<bool> returning = ValueNotifier<bool>(false);

  /// Completes when the TV has left for good: it was turned off, another app
  /// took it over or the user stopped it with its remote.
  Future<void> get done => _done.future;
  bool get isEnded => _ended;

  InternetAddress get localAddress => _channel.localAddress;

  static Future<CastSession> start(
    CastDevice device, {
    CastConnector connect = connectCastSocket,
  }) async {
    final CastChannel channel;
    try {
      channel = await CastChannel.open(
        device.host,
        device.port,
        connect: connect,
      );
    } on RemoteFailure {
      rethrow;
    } on Object catch (error) {
      debugPrint('Chromecast: no connection ($error)');
      throw RemoteFailure.unreachable;
    }
    final CastSession session = CastSession._(device, connect, channel);
    session._attach();
    try {
      session._adopt(await _launch(channel));
    } on RemoteFailure {
      session._finish();
      rethrow;
    } on TimeoutException {
      session._finish();
      throw RemoteFailure.refused;
    } on Object {
      session._finish();
      throw RemoteFailure.unreachable;
    }
    return session;
  }

  /// Opens the player and waits until it runs.
  ///
  /// The first answer may only say that the launch is allowed, or list the
  /// apps from before it.
  static Future<Map<String, Object?>> _launch(CastChannel channel) async {
    // A TV that was asleep needs a while.
    const Duration limit = Duration(seconds: 25);
    final Completer<Map<String, Object?>> opened =
        Completer<Map<String, Object?>>();
    final StreamSubscription<CastEvent> answers = channel.events.listen((
      CastEvent event,
    ) {
      if (opened.isCompleted || event.namespace != CastChannel.receiver) return;
      switch (event.data['type']) {
        case 'RECEIVER_STATUS' when _transportOf(event.data) != null:
          opened.complete(event.data);
        case 'LAUNCH_ERROR' || 'INVALID_REQUEST':
          debugPrint('Chromecast: not opened (${event.data['reason']})');
          opened.completeError(RemoteFailure.refused);
      }
    });
    unawaited(
      channel.done.then((_) {
        if (!opened.isCompleted) {
          opened.completeError(const SocketException('Closed'));
        }
      }),
    );
    channel.request(
      CastChannel.receiver,
      CastChannel.platform,
      const <String, Object?>{'type': 'LAUNCH', 'appId': app},
      timeout: limit,
    ).ignore();
    try {
      return await opened.future.timeout(limit);
    } finally {
      unawaited(answers.cancel());
    }
  }

  void _attach() {
    final CastChannel channel = _channel;
    _subscription = channel.events.listen(_received);
    unawaited(channel.done.then((_) => _lost(channel)));
  }

  /// Takes the running player from a receiver status and joins it.
  bool _adopt(Map<String, Object?> data) {
    final String? transport = _transportOf(data);
    if (transport == null) return false;
    _transport = transport;
    _sessionId = _running(data)?['sessionId'] as String? ?? '';
    _channel.join(transport);
    return true;
  }

  static String? _transportOf(Map<String, Object?> data) {
    final Object? transport = _running(data)?['transportId'];
    return transport is String ? transport : null;
  }

  static Map<String, Object?>? _running(Map<String, Object?> data) {
    final Object? status = data['status'];
    final Object? apps = status is Map ? status['applications'] : null;
    if (apps is! List) return null;
    return apps
        .whereType<Map<String, Object?>>()
        .where((Map<String, Object?> entry) => entry['appId'] == app)
        .firstOrNull;
  }

  void _received(CastEvent event) {
    final Object? type = event.data['type'];
    switch (event.namespace) {
      case CastChannel.receiver when type == 'RECEIVER_STATUS':
        final Object? status = event.data['status'];
        final Object? level = status is Map ? status['volume'] : null;
        if (level is Map) {
          volume.value = (
            level: (level['level'] as num?)?.toDouble() ?? volume.value.level,
            muted: level['muted'] as bool? ?? volume.value.muted,
            fixed: level['controlType'] == 'fixed',
          );
        }
        // Answers without a list of apps say nothing about ours.
        if (_sessionId.isNotEmpty &&
            status is Map &&
            _running(event.data)?['sessionId'] != _sessionId) {
          _finish();
        }
      case CastChannel.media when type == 'MEDIA_STATUS':
        final Object? list = event.data['status'];
        if (list is List && list.isNotEmpty) {
          final CastMediaStatus? next = CastMediaStatus.parse(
            list.first,
            media.value,
          );
          if (next != null) media.value = next;
        }
      case CastChannel.connection
          when type == 'CLOSE' && event.source == _transport:
        _finish();
    }
  }

  Future<void> _lost(CastChannel channel) async {
    if (_ended || channel != _channel) return;
    returning.value = true;
    for (final Duration pause in _returns) {
      await Future<void>.delayed(pause);
      if (_ended) return;
      try {
        final InternetAddress before = _channel.localAddress;
        final CastChannel next = await CastChannel.open(
          device.host,
          device.port,
          connect: _connect,
        );
        if (_ended) return next.close();
        await _subscription?.cancel();
        _channel = next;
        _attach();
        final Map<String, Object?> answer = await next.request(
          CastChannel.receiver,
          CastChannel.platform,
          const <String, Object?>{'type': 'GET_STATUS'},
        );
        // Under another address the TV would not find the video any more.
        if (_ended || !_adopt(answer) || next.localAddress != before) break;
        await refresh();
        returning.value = false;
        return;
      } on Object {
        if (_ended) return;
      }
    }
    _finish();
  }

  void _finish() {
    if (_ended) return;
    _ended = true;
    returning.value = false;
    unawaited(_subscription?.cancel());
    _channel.close();
    _done.complete();
  }

  Future<Map<String, Object?>> _media(
    Map<String, Object?> data, {
    Duration timeout = const Duration(seconds: 10),
  }) => _channel.request(CastChannel.media, _transport, data, timeout: timeout);

  Future<void> _command(
    String type, [
    Map<String, Object?> data = const <String, Object?>{},
  ]) async {
    final int? id = media.value?.sessionId;
    if (id == null || _ended) return;
    final Map<String, Object?> command = <String, Object?>{
      'type': type,
      'mediaSessionId': id,
      ...data,
    };
    try {
      await _media(command);
    } on SocketException {
      // The Wi-Fi may have dropped for a moment.
      if (await _returned()) await _media(command);
    }
  }

  /// Waits for a broken connection. False when it stays broken.
  Future<bool> _returned() async {
    // The break is noticed a moment after the command has failed.
    await Future<void>.delayed(Duration.zero);
    if (returning.value) {
      final Completer<void> settled = Completer<void>();
      void changed() {
        if (!settled.isCompleted) settled.complete();
      }

      returning.addListener(changed);
      await settled.future;
      returning.removeListener(changed);
    }
    return !_ended;
  }

  /// Opens a video. Completes once the TV has accepted it.
  Future<CastMediaStatus> load(
    Map<String, Object?> media, {
    required Duration position,
    required bool autoplay,
    required double rate,
    List<int> tracks = const <int>[],
  }) async {
    final Map<String, Object?> answer = await _media(<String, Object?>{
      'type': 'LOAD',
      'sessionId': _sessionId,
      'media': media,
      'autoplay': autoplay,
      'currentTime': position.inMilliseconds / 1000,
      if (rate != 1) 'playbackRate': rate,
      'activeTrackIds': tracks,
    }, timeout: const Duration(seconds: 40));
    final Object? list = answer['status'];
    final CastMediaStatus? status =
        answer['type'] == 'MEDIA_STATUS' && list is List && list.isNotEmpty
        ? CastMediaStatus.parse(list.first)
        : null;
    if (status == null) {
      debugPrint(
        'Chromecast: ${answer['type']} for ${media['contentType']} '
        '(${answer['reason'] ?? answer['detailedErrorCode'] ?? '-'})',
      );
      throw RemoteFailure.format;
    }
    return status;
  }

  Future<void> play() => _command('PLAY');
  Future<void> pause() => _command('PAUSE');
  Future<void> stopMedia() => _command('STOP');

  Future<void> seek(Duration position) => _command('SEEK', <String, Object?>{
    'currentTime': position.inMilliseconds / 1000,
  });

  Future<void> setRate(double rate) =>
      _command('SET_PLAYBACK_RATE', <String, Object?>{'playbackRate': rate});

  Future<void> showTracks(List<int> ids) =>
      _command('EDIT_TRACKS_INFO', <String, Object?>{'activeTrackIds': ids});

  Future<void> refresh() async {
    final int? id = media.value?.sessionId;
    if (id == null || _ended || _channel.isClosed) return;
    await _media(<String, Object?>{'type': 'GET_STATUS', 'mediaSessionId': id});
  }

  Future<void> setVolume(double level) async {
    if (_ended) return;
    final double value = level.clamp(0.0, 1.0);
    volume.value = (level: value, muted: value == 0, fixed: volume.value.fixed);
    // Two commands: a device takes either the level or the mute state.
    for (final Map<String, Object?> change in <Map<String, Object?>>[
      <String, Object?>{'level': value},
      <String, Object?>{'muted': value == 0},
    ]) {
      await _channel.request(
        CastChannel.receiver,
        CastChannel.platform,
        <String, Object?>{'type': 'SET_VOLUME', 'volume': change},
      );
    }
  }

  /// Closes the player on the TV.
  Future<void> stop() async {
    if (_ended) return;
    try {
      await _channel.request(
        CastChannel.receiver,
        CastChannel.platform,
        <String, Object?>{'type': 'STOP', 'sessionId': _sessionId},
        timeout: const Duration(seconds: 3),
      );
    } on Object {
      // The TV may already be off.
    }
    _finish();
  }
}
