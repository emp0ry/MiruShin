import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../data/cast/cast_session.dart';
import '../data/subtitle_loader.dart';
import '../domain/player_models.dart';
import '../domain/remote_playback.dart';
import 'media_relay.dart';
import 'player_engine.dart';
import 'remote_player_engine.dart';

/// Plays through Google's player on a Chromecast.
class CastPlayerEngine extends RemotePlayerEngine {
  CastPlayerEngine(this._session, this._details, {this.onClosed}) {
    _session.media.addListener(_changed);
    _session.returning.addListener(_publish);
    _session.volume.addListener(_publish);
    unawaited(_session.done.then((_) => _fail(RemoteFailure.lost)));
  }

  static const Duration _tick = Duration(milliseconds: 250);
  static const Duration _startLimit = Duration(seconds: 30);
  // Subtitle settings often change in several quick steps.
  static const Duration _settle = Duration(milliseconds: 700);

  final CastSession _session;
  final RemoteMediaDetails _details;
  final VoidCallback? onClosed;
  final ValueNotifier<PlayerEngineState> _state =
      ValueNotifier<PlayerEngineState>(const PlayerEngineState());

  MediaRelay? _relay;
  String _type = '';
  late List<SubtitleTrack> _tracks = _details.subtitles;
  List<String> _trackUrls = const <String>[];
  RemoteSubtitles? _subtitles;
  Timer? _subtitleTimer;
  Timer? _timer;

  /// The video on the TV that belongs to this engine.
  int? _mediaId;
  bool _loading = false;
  int _loads = 0;
  bool _playing = false;
  bool _completed = false;
  bool _disposed = false;
  double _speed = 1;
  double? _audible;
  RemoteFailure? _failure;

  // The TV reports its position only when something changes.
  Duration _position = Duration.zero;
  final Stopwatch _since = Stopwatch();
  int _seeks = 0;
  final Stopwatch _sinceRate = Stopwatch()..start();

  @override
  String get deviceName => _session.device.name;

  @override
  RemoteFailure? get failure => _failure;

  @override
  ValueListenable<PlayerEngineState> get state => _state;

  @override
  void addListener(VoidCallback listener) => _state.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _state.removeListener(listener);

  @override
  Widget buildVideoSurface(BuildContext context) => const SizedBox.shrink();

  CastMediaStatus? get _status {
    final CastMediaStatus? status = _session.media.value;
    return status?.sessionId == _mediaId ? status : null;
  }

  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = false,
  }) async {
    _position = startAt ?? Duration.zero;
    _playing = autoplay;
    _publish();
    final MediaRelay relay = await MediaRelay.open(
      address: _session.localAddress,
      source: source,
    );
    if (_disposed) return relay.close();
    _relay = relay;
    final RelayedMedia media = relay.media;
    final List<String> types = <String>[
      media.contentType,
      // Newer devices play Matroska under this name only.
      if (media.contentType == 'video/x-matroska') 'video/mp4',
    ];
    for (final String type in types) {
      _type = type;
      try {
        await _load();
        return;
      } on RemoteFailure catch (failure) {
        if (failure != RemoteFailure.format || type == types.last) {
          _failure = failure;
          rethrow;
        }
      }
    }
  }

  /// Puts the video on the TV from the current position.
  Future<void> _load() async {
    final MediaRelay relay = _relay!;
    final int load = ++_loads;
    final RemoteSubtitles? shown = _subtitles;
    _loading = true;
    _completed = false;
    _mediaId = null;
    _trackUrls = <String>[
      for (final SubtitleTrack track in _tracks)
        relay.addSubtitles(() async => _vtt(track)),
    ];
    _publish();
    final Stopwatch waited = Stopwatch()..start();
    try {
      final CastMediaStatus first = await _session.load(
        _media(relay.media),
        position: _position,
        autoplay: _playing,
        rate: _speed,
        tracks: _active(shown),
      );
      if (_disposed || load != _loads) return;
      _mediaId = first.sessionId;
      // Accepted is not playing yet. The TV still has to read the video.
      while (true) {
        final CastMediaStatus status = _status ?? first;
        if (_failure != null) throw _failure!;
        if (status.player == CastPlayerState.playing ||
            status.player == CastPlayerState.paused) {
          break;
        }
        if (status.player == CastPlayerState.idle &&
            status.idleReason.isNotEmpty) {
          throw _refusal(relay);
        }
        if (waited.elapsed > _startLimit) throw _refusal(relay);
        await Future<void>.delayed(const Duration(milliseconds: 150));
        if (_disposed || load != _loads) return;
      }
    } on RemoteFailure catch (failure) {
      if (_disposed || load != _loads) return;
      throw failure == RemoteFailure.format ? _refusal(relay) : failure;
    } on TimeoutException {
      if (_disposed || load != _loads) return;
      throw _refusal(relay);
    } on Object {
      if (_disposed || load != _loads) return;
      throw _session.isEnded ? RemoteFailure.lost : _refusal(relay);
    } finally {
      if (load == _loads) _loading = false;
    }
    if (_speed != 1) {
      // Not every TV takes the speed together with the video.
      _sinceRate.reset();
      unawaited(_session.setRate(_speed).catchError((Object _) {}));
    }
    _timer ??= Timer.periodic(_tick, (Timer timer) {
      _publish();
      // Asks now and then in case a message was lost on the way.
      if (timer.tick % 40 == 0) {
        unawaited(_session.refresh().catchError((Object _) {}));
      }
    });
    _changed();
  }

  /// A TV that never asked for the video could not reach this device.
  RemoteFailure _refusal(MediaRelay relay) {
    final RelayedMedia media = relay.media;
    debugPrint(
      'Chromecast: video refused ($_type, '
      '${media.isHls ? media.codecs.join(' ') : 'file'}, '
      'read: ${relay.reached}, site: ${relay.failedStatus ?? 'ok'}, '
      'state: ${_status?.player.name} ${_status?.idleReason ?? ''})',
    );
    return relay.reached ? RemoteFailure.format : RemoteFailure.blocked;
  }

  Map<String, Object?> _media(RelayedMedia media) => <String, Object?>{
    'contentId': media.url.toString(),
    'contentUrl': media.url.toString(),
    'contentType': _type,
    'streamType': media.live ? 'LIVE' : 'BUFFERED',
    if (media.isHls) ...<String, Object?>{
      'hlsSegmentFormat': media.fragmentedMp4 ? 'fmp4' : 'ts',
      'hlsVideoSegmentFormat': media.fragmentedMp4 ? 'fmp4' : 'mpeg2_ts',
    },
    if (media.duration > Duration.zero && !media.live)
      'duration': media.duration.inMilliseconds / 1000,
    'metadata': <String, Object?>{
      'metadataType': 0,
      'title': _details.title,
      if (_details.subtitle.isNotEmpty) 'subtitle': _details.subtitle,
      if (_details.artworkUrl.startsWith('http'))
        'images': <Object?>[
          <String, Object?>{'url': _details.artworkUrl},
        ],
    },
    if (_tracks.isNotEmpty) ...<String, Object?>{
      'tracks': <Object?>[
        for (int i = 0; i < _tracks.length; i++)
          <String, Object?>{
            'trackId': i + 1,
            'type': 'TEXT',
            'subtype': 'SUBTITLES',
            'trackContentId': _trackUrls[i],
            'trackContentType': 'text/vtt',
            'name': _tracks[i].label,
            'language': _tracks[i].language.isEmpty
                ? 'und'
                : _tracks[i].language,
          },
      ],
      'textTrackStyle': <String, Object?>{
        'foregroundColor': _rgba(_details.style.textColor),
        'backgroundColor': _rgba(
          (_details.style.backgroundOpacity * 255).round().clamp(0, 255) << 24,
        ),
        'edgeType': 'OUTLINE',
        'edgeColor': '#000000FF',
        'fontScale': _details.style.scale,
        'fontGenericFamily': 'SANS_SERIF',
      },
    },
  };

  static String _rgba(int argb) {
    String part(int shift) =>
        (argb >> shift & 0xff).toRadixString(16).padLeft(2, '0');
    return '#${part(16)}${part(8)}${part(0)}${part(24)}'.toUpperCase();
  }

  // Subtitles

  Future<String> _vtt(SubtitleTrack track) async {
    final RemoteSubtitles? shown = _subtitles;
    return webVttFromCues(
      shown != null && shown.sameTrack(track)
          ? shown.cues
          : await loadSubtitleCues(track),
      delay: shown?.delay ?? Duration.zero,
    );
  }

  List<int> _active(RemoteSubtitles? shown) {
    final int index = shown == null ? -1 : _tracks.indexWhere(shown.sameTrack);
    return index < 0 ? const <int>[] : <int>[index + 1];
  }

  @override
  Future<void> showSubtitles(RemoteSubtitles? subtitles) async {
    if (_disposed) return;
    final RemoteSubtitles? before = _subtitles;
    _subtitles = subtitles;
    _subtitleTimer?.cancel();
    final bool unknown = subtitles != null && !_tracks.any(subtitles.sameTrack);
    if (unknown) {
      _tracks = <SubtitleTrack>[..._tracks, subtitles.track];
    }
    if (_mediaId == null && !_loading) return;
    // The TV keeps what it has read, so another delay needs another file.
    final bool moved =
        subtitles != null &&
        subtitles.delay != (before?.delay ?? Duration.zero);
    if (!unknown && !moved) return _session.showTracks(_active(subtitles));
    _subtitleTimer = Timer(_settle, () => unawaited(_reload()));
  }

  Future<void> _reload() async {
    if (_disposed || _failure != null) return;
    _hold(_now);
    try {
      await _load();
    } on RemoteFailure catch (failure) {
      _fail(failure);
    }
  }

  // Commands

  @override
  Future<void> play() async {
    _playing = true;
    if (_completed) return _again(Duration.zero);
    _publish();
    if (_mediaId != null) await _session.play();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _hold(_now);
    _publish();
    if (_mediaId != null) await _session.pause();
  }

  @override
  Future<void> seekTo(Duration position) async {
    if (_completed) return _again(position);
    final int seek = ++_seeks;
    _hold(position);
    _publish();
    if (_mediaId == null) return;
    try {
      await _session.seek(position);
    } finally {
      if (seek == _seeks) {
        _seeks = 0;
        if (!_disposed) _changed();
      }
    }
  }

  /// A finished video has left the TV and has to be loaded once more.
  Future<void> _again(Duration position) async {
    _hold(position);
    try {
      await _load();
    } on RemoteFailure catch (failure) {
      _fail(failure);
    }
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    if (_disposed) return;
    _shiftTo(speed.clamp(0.5, maxPlaybackSpeed));
    _sinceRate.reset();
    _publish();
    if (_mediaId != null) await _session.setRate(_speed);
  }

  /// The TV's own volume.
  @override
  Future<void> setVolume(double volume) async {
    final double current = _state.value.volume;
    if (current > 0) _audible = current;
    await _session.setVolume(volume);
  }

  @override
  double get audibleVolume => _audible ?? .3;

  // State

  Duration get _now {
    if (!_since.isRunning) return _position;
    final Duration now = _position + _since.elapsed * _speed;
    final Duration end = _duration;
    return end > Duration.zero && now > end ? end : now;
  }

  Duration get _duration {
    final Duration told = _status?.duration ?? Duration.zero;
    if (told > Duration.zero) return told;
    final MediaRelay? relay = _relay;
    return relay == null
        ? Duration.zero
        : relay.media.live
        ? Duration.zero
        : relay.media.duration;
  }

  void _hold(Duration position) {
    _position = position;
    _since
      ..stop()
      ..reset();
  }

  /// The position goes on from here at another speed.
  void _shiftTo(double speed) {
    final bool moving = _since.isRunning;
    _hold(_now);
    _speed = speed;
    if (moving) _since.start();
  }

  void _changed() {
    if (_disposed || _loading) return;
    final CastMediaStatus? status = _status;
    if (status == null) return;
    if (status.player == CastPlayerState.idle) {
      switch (status.idleReason) {
        case 'FINISHED':
          _completed = true;
          _playing = false;
          _hold(_duration);
        case 'ERROR':
          return _fail(RemoteFailure.format);
        case 'CANCELLED' || 'INTERRUPTED':
          return _fail(RemoteFailure.lost);
      }
    } else if (_seeks == 0) {
      _completed = false;
      // Not every TV can play at every speed.
      if (_sinceRate.elapsed > const Duration(seconds: 3)) _speed = status.rate;
      _hold(status.position);
      // The remote of the TV can pause and play as well.
      if (status.player == CastPlayerState.playing) {
        _playing = true;
        if (!status.waiting) _since.start();
      } else if (status.player == CastPlayerState.paused) {
        _playing = false;
      }
    }
    _publish();
  }

  void _publish() {
    if (_disposed) return;
    final CastMediaStatus? status = _status;
    final CastVolume volume = _session.volume.value;
    final bool ready = _mediaId != null && !_loading;
    final Size size = status == null || status.width == 0
        ? _state.value.videoSize
        : Size(status.width.toDouble(), status.height.toDouble());
    _state.value = PlayerEngineState(
      position: _now,
      duration: _duration,
      volume: volume.muted ? 0 : volume.level,
      playbackSpeed: _speed,
      aspectRatio: size.isEmpty ? 16 / 9 : size.aspectRatio,
      videoSize: size,
      isInitialized: ready || _state.value.isInitialized,
      hasVideoSurface: ready || _state.value.hasVideoSurface,
      isPlaying: _playing && !_completed,
      isBuffering:
          _loading ||
          _session.returning.value ||
          status?.player == CastPlayerState.buffering ||
          status?.player == CastPlayerState.loading,
      isCompleted: _completed,
      hasError: _failure != null,
      errorDescription: _failure?.message,
    );
  }

  void _fail(RemoteFailure failure) {
    if (_disposed || _failure != null) return;
    _hold(_now);
    _failure = failure;
    _timer?.cancel();
    _publish();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _loads++;
    _timer?.cancel();
    _subtitleTimer?.cancel();
    _session.media.removeListener(_changed);
    _session.returning.removeListener(_publish);
    _session.volume.removeListener(_publish);
    final bool mine = _status != null && !_completed;
    onClosed?.call();
    _state.dispose();
    if (mine && !_session.isEnded) {
      try {
        await _session.stopMedia().timeout(const Duration(seconds: 2));
      } on Object {
        // Another video may be there already.
      }
    }
    await _relay?.close();
  }
}

/// A Chromecast this app runs its player on.
class CastTarget implements RemoteTarget {
  CastTarget(this.session, {this.onOpened, this.onClosed});

  final CastSession session;
  final VoidCallback? onOpened;
  final VoidCallback? onClosed;

  @override
  String get name => session.device.name;

  @override
  RemotePlayerEngine createEngine(RemoteMediaDetails details) {
    onOpened?.call();
    return CastPlayerEngine(session, details, onClosed: onClosed);
  }
}
