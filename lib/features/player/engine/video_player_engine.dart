import 'dart:async';
import 'dart:ui_web' as ui_web;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

import '../domain/player_models.dart';
import 'player_engine.dart';
import 'web_media_source_session.dart';

class VideoPlayerEngine extends PlayerEngine
    implements PausedBufferProbe, BrowserResumeProbe {
  VideoPlayerEngine({double? initialAspectRatio})
    : _initialAspectRatio = initialAspectRatio,
      _state = ValueNotifier<PlayerEngineState>(
        PlayerEngineState(
          aspectRatio: _usableAspectRatio(initialAspectRatio) ?? 16 / 9,
        ),
      );

  final double? _initialAspectRatio;
  final ValueNotifier<PlayerEngineState> _state;
  VideoPlayerController? _controller;
  WebMediaSourceSession? _mediaSource;
  int _generation = 0;
  Timer? _stallWatch;
  VoidCallback? _controllerListener;
  double _volume = 1;
  double _playbackSpeed = 1;
  bool _disposed = false;

  // WebKit can rebuild its audio and video pipelines when crossing 1x,
  // even with a full buffer. This affects both native video and MSE.
  @override
  bool get supportsSeamlessRateChanges => !ui_web.browser.isSafari;

  @override
  ValueListenable<PlayerEngineState> get state => _state;

  @override
  void addListener(VoidCallback listener) => _state.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _state.removeListener(listener);

  @override
  Widget buildVideoSurface(BuildContext context) {
    final session = _mediaSource;
    if (session != null) return session.surface();
    final VideoPlayerController? controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const SizedBox.shrink();
    }
    final surface = VideoPlayer(controller);
    // The browser platform view is display-only. Let the app's playback
    // gestures win taps, swipes and pinch without affecting trailer embeds.
    return kIsWeb ? IgnorePointer(child: surface) : surface;
  }

  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = true,
  }) async {
    if (_disposed) return;
    final generation = ++_generation;
    await _disposeControllerOnly();
    if (_disposed || generation != _generation) return;

    _volume = _state.value.volume;
    _setState(
      _state.value.copyWith(
        isBuffering: true,
        isInitialized: false,
        clearError: true,
      ),
    );

    final Uri uri = Uri.parse(source.url);
    final format = _formatHint(source);
    final hls = format == VideoFormat.hls && uri.scheme == 'https';
    final mp4 =
        (uri.scheme == 'https' || uri.scheme == 'blob') &&
        (format == VideoFormat.other ||
            (format == null && uri.path.toLowerCase().endsWith('.mp4')));
    WebMediaKind? kind;
    if (source.headers.isEmpty && (hls || mp4)) {
      final wanted = hls ? WebMediaKind.hls : WebMediaKind.mp4;
      if (await WebMediaSourceSession.supported(wanted)) kind = wanted;
      if (_disposed || generation != _generation) return;
    }
    // The video_player plugin creates a new element for every source. Safari
    // would not let the next episode start in it without a tap.
    if (ui_web.browser.isSafari) kind ??= WebMediaKind.native;
    if (kind != null) {
      final session = _mediaSource = WebMediaSourceSession(
        _applyValue,
        kind: kind,
      );
      await session.open(
        source.url,
        startAt: startAt,
        autoplay: autoplay,
        volume: _volume,
        speed: _playbackSpeed,
      );
      return;
    }
    final VideoPlayerController controller = VideoPlayerController.networkUrl(
      uri,
      formatHint: format,
      httpHeaders: source.headers,
      videoPlayerOptions: VideoPlayerOptions(
        webOptions: const VideoPlayerWebOptions(allowContextMenu: false),
      ),
    );
    _controller = controller;
    _controllerListener = () => _syncState();
    controller.addListener(_controllerListener!);

    try {
      await controller.initialize();
      await controller.setVolume(_volume);
      await controller.setPlaybackSpeed(_playbackSpeed);
      final Duration initialPosition = startAt ?? Duration.zero;
      if (initialPosition > Duration.zero) {
        await controller.seekTo(initialPosition);
      }
      if (autoplay) {
        await controller.play();
      }
      _syncState();
    } on Object catch (error) {
      _setState(
        _state.value.copyWith(
          isBuffering: false,
          hasError: true,
          errorDescription: _friendlyOpenError(error, source),
        ),
      );
      rethrow;
    }
  }

  @override
  Future<void> play() async {
    if (_disposed) return;
    if (_mediaSource != null) {
      return _mediaSource!.play();
    }
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    await controller.play();
    _syncState();
  }

  @override
  bool get sourceDiscarded {
    final video = _mediaSource?.video;
    return video != null &&
        _state.value.isInitialized &&
        video.readyState == web.HTMLMediaElement.HAVE_NOTHING &&
        video.networkState == web.HTMLMediaElement.NETWORK_EMPTY;
  }

  @override
  PausedMediaReadiness? get pausedReadiness {
    final session = _mediaSource;
    if (session != null) {
      return session.kind == WebMediaKind.native && !_disposed
          ? _readiness(session.video)
          : null;
    }
    final controller = _controller;
    if (_disposed || controller == null || !controller.value.isInitialized) {
      return null;
    }
    // video_player_web has no canplay notification after initialization.
    // Only trust the mounted video for this source, never a preview or trailer.
    final videos = web.document.querySelectorAll(
      'flutter-view video[id^="videoElement-"]',
    );
    if (videos.length != 1) return null;
    final video = videos.item(0) as web.HTMLVideoElement;
    return video.src == controller.dataSource ? _readiness(video) : null;
  }

  static PausedMediaReadiness? _readiness(web.HTMLVideoElement video) {
    if (!video.paused) return null;
    // WebKit may keep HAVE_ENOUGH_DATA from the old position until seeked.
    if (video.seeking || video.error != null) {
      return PausedMediaReadiness.waiting;
    }
    return switch (video.readyState) {
      web.HTMLMediaElement.HAVE_ENOUGH_DATA =>
        PausedMediaReadiness.canPlayThrough,
      web.HTMLMediaElement.HAVE_FUTURE_DATA => PausedMediaReadiness.canPlay,
      _ => PausedMediaReadiness.waiting,
    };
  }

  @override
  Future<void> refreshBufferedRanges() async {
    final session = _mediaSource;
    if (session != null && !_disposed) {
      session.refresh();
      return;
    }
    final controller = _controller;
    if (_disposed || controller == null || !controller.value.isInitialized) {
      return;
    }
    // video_player_web emits a bufferingUpdate on getPosition, including
    // while paused. MediaSource publishes its own progress events.
    try {
      final position = await controller.position;
      if (!_disposed && controller == _controller && position != null) {
        _applyValue(controller.value.copyWith(position: position));
      }
    } on Object {
      // The engine can be replaced while the asynchronous read completes.
    }
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    if (_mediaSource != null) {
      _mediaSource!.pause();
      return;
    }
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    await controller.pause();
    _syncState();
  }

  @override
  Future<void> seekTo(Duration position) async {
    if (_disposed) return;
    if (_mediaSource != null) {
      _mediaSource!.seek(position);
      return;
    }
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    _setState(_state.value.copyWith(position: position));
    await controller.seekTo(position);
    _syncState();
  }

  @override
  Future<void> setPlaybackSpeed(double speed) =>
      _setSpeed(speed, temporary: false);

  @override
  Future<void> setTemporaryPlaybackSpeed(double speed) =>
      _setSpeed(speed, temporary: true);

  Future<void> _setSpeed(double speed, {required bool temporary}) async {
    if (_disposed) return;
    _playbackSpeed = speed;
    final session = _mediaSource;
    if (session != null) {
      session.setRate(speed, temporary: temporary);
      return;
    }
    final VideoPlayerController? controller = _controller;
    if (controller != null && controller.value.isInitialized) {
      await controller.setPlaybackSpeed(_playbackSpeed);
    }
    _syncState();
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    _volume = volume.clamp(0.0, 1.0).toDouble();
    _mediaSource?.video.volume = _volume;
    final VideoPlayerController? controller = _controller;
    if (controller != null && controller.value.isInitialized) {
      await controller.setVolume(_volume);
    }
    _syncState();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _disposeControllerOnly();
    _state.value = const PlayerEngineState();
    _state.dispose();
  }

  void _syncState() {
    if (_disposed) return;
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    _applyValue(controller.value);
  }

  void _applyValue(VideoPlayerValue value) {
    if (_disposed) return;
    if (value.hasError) {
      if (value.errorDescription == PlayerEngineState.segmentAccessDenied) {
        _setState(_state.value.withSegmentAccessDenied());
        return;
      }
      // Browser error events can drop the timeline. Keep the last position
      // so a signed URL refresh or an explicit retry resumes there.
      _setState(
        _state.value.copyWith(
          isBuffering: false,
          isPlaying: false,
          hasError: true,
          errorDescription: value.errorDescription,
        ),
      );
      return;
    }
    final Size videoSize = value.size;
    final double aspectRatio = _effectiveAspectRatio(value.aspectRatio);
    final List<PlayerBufferedRange> buffered = value.buffered
        .map(
          (DurationRange range) =>
              PlayerBufferedRange(start: range.start, end: range.end),
        )
        .toList(growable: false);

    _setState(
      PlayerEngineState(
        position: value.position,
        duration: value.duration,
        volume: _volume,
        playbackSpeed: _playbackSpeed,
        aspectRatio: aspectRatio,
        videoSize: videoSize,
        buffered: buffered,
        isInitialized: value.isInitialized,
        isPlaying: value.isPlaying,
        isCompleted: value.isCompleted,
        isBuffering: value.isBuffering,
        hasVideoSurface: value.isInitialized,
        hasError: value.hasError,
        errorDescription: value.errorDescription,
      ),
    );
  }

  void _setState(PlayerEngineState value) {
    if (_disposed) return;
    if (!value.isPlaying || value.isCompleted || value.hasError) {
      _stallWatch?.cancel();
      _stallWatch = null;
    } else if (_stallWatch == null) {
      // A browser can report "playing" throughout a stalled fetch. Count
      // consecutive samples rather than wall time across a suspended tab.
      var position = value.position;
      var idle = 0;
      _stallWatch = Timer.periodic(const Duration(seconds: 1), (_) {
        final current = _state.value;
        if (web.document.hidden || current.position != position) {
          position = current.position;
          idle = 0;
        } else if (++idle >= 15) {
          // The controller owns the single source refresh and manual Retry.
          _setState(
            current.copyWith(
              isPlaying: false,
              isBuffering: false,
              hasError: true,
              errorDescription: 'Playback timed out.',
            ),
          );
        }
      });
    }
    _state.value = value;
  }

  Future<void> _disposeControllerOnly() async {
    _stallWatch?.cancel();
    _stallWatch = null;
    _mediaSource?.dispose();
    _mediaSource = null;
    final VideoPlayerController? controller = _controller;
    final VoidCallback? listener = _controllerListener;
    _controller = null;
    _controllerListener = null;
    if (controller == null) return;
    if (listener != null) {
      controller.removeListener(listener);
    }
    await controller.dispose();
  }

  VideoFormat? _formatHint(PlayerSource source) {
    if (source.streamType == StreamType.hls ||
        source.url.toLowerCase().contains('.m3u8')) {
      return VideoFormat.hls;
    }
    if (source.streamType == StreamType.dash ||
        source.url.toLowerCase().contains('.mpd')) {
      return VideoFormat.dash;
    }
    if (source.streamType == StreamType.mp4) {
      return VideoFormat.other;
    }
    return null;
  }

  double _effectiveAspectRatio(double reportedAspectRatio) {
    return _usableAspectRatio(reportedAspectRatio) ??
        _usableAspectRatio(_state.value.aspectRatio) ??
        _usableAspectRatio(_initialAspectRatio) ??
        16 / 9;
  }

  static double? _usableAspectRatio(double? value) {
    if (value == null || value <= 0 || value.isNaN || value.isInfinite) {
      return null;
    }
    if (value < 1.2 || value > 2.4) return null;
    return value;
  }

  String _friendlyOpenError(Object error, PlayerSource source) {
    if (!kIsWeb) return error.toString();
    final List<String> details = <String>[error.toString()];
    if (source.headers.isNotEmpty) {
      details.add(
        'This stream provided custom headers, but browsers do not let HTML video set per-request stream headers.',
      );
    }
    details.add(
      'Web playback requires CORS-enabled media URLs and browser-supported formats.',
    );
    if (source.streamType == StreamType.hls ||
        source.url.toLowerCase().contains('.m3u8')) {
      details.add(
        'This browser could not play the HLS stream. Try a different quality or source.',
      );
    }
    return details.join('\n');
  }
}
