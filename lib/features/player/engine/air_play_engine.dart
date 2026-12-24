import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../domain/remote_playback.dart';
import 'media_relay.dart';
import 'player_engine.dart';
import 'remote_player_engine.dart';

/// The system player of Apple devices, the only one that reaches an Apple TV.
class AirPlay {
  AirPlay._();

  static final AirPlay instance = AirPlay._();
  static const MethodChannel _channel = MethodChannel('mirushin/tv/airplay');
  static const EventChannel _events = EventChannel(
    'mirushin/tv/airplay/events',
  );

  late final Stream<Map<Object?, Object?>> events = _events
      .receiveBroadcastStream()
      .where((Object? event) => event is Map)
      .cast<Map<Object?, Object?>>();

  /// The name of the chosen device, or null once there is none.
  Stream<String?> get routes => events
      .where((Map<Object?, Object?> event) => event['type'] == 'route')
      .map(
        (Map<Object?, Object?> event) =>
            event['active'] == true ? event['name'] as String? ?? '' : null,
      );

  Future<void> pick(Uri? video) => _channel.invokeMethod<void>(
    'pick',
    <String, Object?>{if (video != null) 'url': video.toString()},
  );

  Future<void> leave() => call('leave');

  Future<void> call(String method, [Map<String, Object?>? arguments]) =>
      _channel.invokeMethod<void>(method, arguments);
}

class AirPlayEngine extends RemotePlayerEngine {
  AirPlayEngine(this._airPlay, this.deviceName, this._details, {this.onClosed});

  final AirPlay _airPlay;
  final RemoteMediaDetails _details;
  final VoidCallback? onClosed;
  final ValueNotifier<PlayerEngineState> _state =
      ValueNotifier<PlayerEngineState>(const PlayerEngineState());

  @override
  final String deviceName;

  StreamSubscription<Map<Object?, Object?>>? _subscription;
  PlayerSource? _source;
  MediaRelay? _relay;
  RemoteSubtitles? _subtitles;
  Timer? _subtitleTimer;
  RemoteFailure? _failure;
  int _opens = 0;
  double _speed = 1;
  bool _playing = false;
  bool _disposed = false;

  @override
  RemoteFailure? get failure => _failure;
  @override
  ValueListenable<PlayerEngineState> get state => _state;
  @override
  bool get hasVolume => false;
  @override
  double get audibleVolume => 1;

  @override
  void addListener(VoidCallback listener) => _state.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => _state.removeListener(listener);
  @override
  Widget buildVideoSurface(BuildContext context) => const SizedBox.shrink();

  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = false,
  }) async {
    _source = source;
    _playing = autoplay;
    _subscription = _airPlay.events.listen(_received);
    try {
      await _load(startAt ?? Duration.zero);
    } on RemoteFailure catch (failure) {
      _failure = failure;
      rethrow;
    }
  }

  Future<void> _load(Duration position) async {
    final int open = ++_opens;
    final address = await homeNetworkAddress();
    if (address == null) throw RemoteFailure.noNetwork;
    final MediaRelay relay = await MediaRelay.open(
      address: address,
      source: _source!,
      hlsSubtitles: _subtitles,
    );
    if (_disposed || open != _opens) return relay.close();
    final MediaRelay? before = _relay;
    _relay = relay;
    _set(_state.value.copyWith(position: position, isBuffering: true));
    // Apple's player does not know these at all.
    const Set<String> unknown = <String>{
      'video/x-matroska',
      'video/webm',
      'video/x-msvideo',
      'video/x-flv',
    };
    if (unknown.contains(relay.media.contentType)) throw RemoteFailure.format;
    try {
      await _airPlay.call('open', <String, Object?>{
        'id': open,
        'url': relay.media.url.toString(),
        'position': position.inMilliseconds,
        'playing': _playing,
        'rate': _speed,
        'subtitles': _subtitles != null && relay.media.isHls,
        'title': _details.title,
        'subtitle': _details.subtitle,
        'artwork': _details.artworkUrl,
      });
    } on PlatformException catch (error) {
      if (_disposed || open != _opens) return;
      throw switch (error.code) {
        'sound' => RemoteFailure.noVideo,
        'left' => RemoteFailure.lost,
        _ when !relay.reached => RemoteFailure.blocked,
        _ => RemoteFailure.format,
      };
    } finally {
      await before?.close();
    }
  }

  void _received(Map<Object?, Object?> event) {
    if (_disposed || event['type'] != 'status' || event['id'] != _opens) return;
    if (event['error'] == true) return _fail(RemoteFailure.format);
    Duration time(String name) =>
        Duration(milliseconds: (event[name] as num?)?.toInt() ?? 0);
    final Size size = Size(
      (event['width'] as num?)?.toDouble() ?? 0,
      (event['height'] as num?)?.toDouble() ?? 0,
    );
    final bool ended = event['completed'] == true;
    // The remote of the TV can pause and play as well.
    if (event['playing'] case final bool playing) _playing = playing;
    _set(
      PlayerEngineState(
        // The player leaves it out while it still seeks.
        position: event.containsKey('position')
            ? time('position')
            : _state.value.position,
        duration: time('duration'),
        playbackSpeed: _speed,
        videoSize: size,
        aspectRatio: size.isEmpty ? 16 / 9 : size.aspectRatio,
        isInitialized: true,
        hasVideoSurface: true,
        isPlaying: _playing && !ended,
        isBuffering: event['buffering'] == true,
        isCompleted: ended,
      ),
    );
  }

  void _set(PlayerEngineState value) {
    if (!_disposed) _state.value = value;
  }

  void _fail(RemoteFailure failure) {
    if (_disposed || _failure != null) return;
    _failure = failure;
    _set(
      _state.value.copyWith(
        hasError: true,
        isPlaying: false,
        errorDescription: failure.message,
      ),
    );
  }

  /// An Apple TV takes subtitles only as part of the stream, so another choice
  /// opens the stream again.
  @override
  Future<void> showSubtitles(RemoteSubtitles? subtitles) async {
    final RemoteSubtitles? before = _subtitles;
    _subtitles = subtitles;
    if (_disposed || _relay?.media.isHls != true) return;
    if (before == null && subtitles == null) return;
    if (before != null &&
        subtitles != null &&
        before.sameTrack(subtitles.track) &&
        before.delay == subtitles.delay &&
        identical(before.cues, subtitles.cues)) {
      return;
    }
    _subtitleTimer?.cancel();
    _subtitleTimer = Timer(const Duration(milliseconds: 700), () async {
      if (_disposed || _failure != null) return;
      try {
        await _load(_state.value.position);
      } on Object catch (error) {
        _fail(error is RemoteFailure ? error : RemoteFailure.source);
      }
    });
  }

  @override
  Future<void> play() async {
    _playing = true;
    _set(_state.value.copyWith(isPlaying: true));
    await _airPlay.call('play');
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _set(_state.value.copyWith(isPlaying: false));
    await _airPlay.call('pause');
  }

  @override
  Future<void> seekTo(Duration position) async {
    _set(_state.value.copyWith(position: position, isCompleted: false));
    await _airPlay.call('seek', <String, Object?>{
      'position': position.inMilliseconds,
    });
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    _speed = speed.clamp(0.5, maxPlaybackSpeed);
    _set(_state.value.copyWith(playbackSpeed: _speed));
    if (_relay != null) {
      await _airPlay.call('rate', <String, Object?>{'rate': _speed});
    }
  }

  /// The remote of the TV and the buttons of this device set the volume.
  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _opens++;
    _subtitleTimer?.cancel();
    await _subscription?.cancel();
    onClosed?.call();
    _state.dispose();
    try {
      if (_relay != null) await _airPlay.call('close');
    } finally {
      await _relay?.close();
    }
  }
}

/// The AirPlay device the user has chosen in the menu of the system.
class AirPlayTarget implements RemoteTarget {
  AirPlayTarget(this._airPlay, this.name, {this.onOpened, this.onClosed});

  final AirPlay _airPlay;
  @override
  final String name;
  final VoidCallback? onOpened;
  final VoidCallback? onClosed;

  @override
  RemotePlayerEngine createEngine(RemoteMediaDetails details) {
    onOpened?.call();
    return AirPlayEngine(_airPlay, name, details, onClosed: onClosed);
  }
}
