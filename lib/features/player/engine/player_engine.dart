import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../domain/player_models.dart';
import '../domain/video_segments.dart';

enum PausedMediaReadiness { waiting, canPlay, canPlayThrough }

/// Some browser backends only publish fresh buffered ranges when polled.
/// A paused player has no playback timer to trigger that poll.
abstract interface class PausedBufferProbe {
  /// Null when the backend has no independent signal for the paused player.
  PausedMediaReadiness? get pausedReadiness;
  Future<void> refreshBufferedRanges();
}

/// An HTML player can lose its media source while its tab is suspended.
/// Calling play on an empty element can leave the promise pending forever.
abstract interface class BrowserResumeProbe {
  bool get sourceDiscarded;
}

/// The browser wants a tap before it plays with sound. The video is ready and
/// only waits for the play button, so this is not a failure of the source.
class PlaybackNeedsTap implements Exception {
  const PlaybackNeedsTap();
}

enum PlayerEngineUiCommand { toggleFullscreen, exitFullscreen }

class PlayerSource {
  const PlayerSource({
    required this.url,
    this.headers = const <String, String>{},
    this.streamType = StreamType.unknown,
    this.disableProxy = false,
    this.protectedAddonMedia = false,
    this.allowDirectFallback = true,
  });

  final String url;
  final Map<String, String> headers;
  final StreamType streamType;

  /// Forces the backend to open the original URL directly instead of routing
  /// it through the local HLS/media proxy. Used as a playback fallback after a
  /// proxied attempt fails.
  final bool disableProxy;
  final bool protectedAddonMedia;

  /// Lets an engine retry the original URL internally after a proxied attempt.
  /// The playback controller disables this when it owns the ordered backend
  /// attempt plan, preventing hidden or duplicate fallback transitions.
  final bool allowDirectFallback;
}

class PlayerBufferedRange {
  const PlayerBufferedRange({required this.start, required this.end});

  final Duration start;
  final Duration end;

  @override
  bool operator ==(Object other) =>
      other is PlayerBufferedRange && start == other.start && end == other.end;

  @override
  int get hashCode => Object.hash(start, end);
}

double videoDisplayAspectRatio({
  required int codedWidth,
  required int codedHeight,
  double pixelAspectRatio = 1,
  int rotationDegrees = 0,
}) {
  if (codedWidth <= 0 || codedHeight <= 0) return 0;

  final double safePixelAspectRatio =
      pixelAspectRatio.isFinite && pixelAspectRatio > 0 ? pixelAspectRatio : 1;
  double ratio = codedWidth * safePixelAspectRatio / codedHeight;
  if (rotationDegrees.abs() % 180 == 90) {
    ratio = 1 / ratio;
  }
  return ratio.isFinite && ratio > 0 ? ratio : 0;
}

class PlayerEngineState {
  static const segmentAccessDenied = 'Media segment access denied or expired';

  /// Preserve the last playable position. A subsequent demuxer EOF after
  /// rejected segment reads is not evidence that the viewer reached the end.
  PlayerEngineState withSegmentAccessDenied() => copyWith(
    isPlaying: false,
    isBuffering: false,
    isCompleted: false,
    hasError: true,
    errorDescription: segmentAccessDenied,
  );

  const PlayerEngineState({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.volume = 1,
    this.playbackSpeed = 1,
    this.aspectRatio = 16 / 9,
    this.videoSize = Size.zero,
    this.buffered = const <PlayerBufferedRange>[],
    this.isInitialized = false,
    this.isPlaying = false,
    this.isBuffering = false,
    this.isCompleted = false,
    this.hasVideoSurface = false,
    this.hasError = false,
    this.errorDescription,
  });

  final Duration position;
  final Duration duration;
  final double volume;
  final double playbackSpeed;
  final double aspectRatio;
  final Size videoSize;
  final List<PlayerBufferedRange> buffered;
  final bool isInitialized;
  final bool isPlaying;
  final bool isBuffering;

  /// `true` once the backend reaches end-of-stream (playback finished). Used to
  /// reliably drive auto-progress / auto-next even when the final reported
  /// position does not land exactly on [duration].
  final bool isCompleted;
  final bool hasVideoSurface;
  final bool hasError;
  final String? errorDescription;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlayerEngineState &&
          position == other.position &&
          duration == other.duration &&
          volume == other.volume &&
          playbackSpeed == other.playbackSpeed &&
          aspectRatio == other.aspectRatio &&
          videoSize == other.videoSize &&
          listEquals(buffered, other.buffered) &&
          isInitialized == other.isInitialized &&
          isPlaying == other.isPlaying &&
          isBuffering == other.isBuffering &&
          isCompleted == other.isCompleted &&
          hasVideoSurface == other.hasVideoSurface &&
          hasError == other.hasError &&
          errorDescription == other.errorDescription;

  @override
  int get hashCode => Object.hash(
    position,
    duration,
    volume,
    playbackSpeed,
    aspectRatio,
    videoSize,
    Object.hashAll(buffered),
    isInitialized,
    isPlaying,
    isBuffering,
    isCompleted,
    hasVideoSurface,
    hasError,
    errorDescription,
  );

  PlayerEngineState copyWith({
    Duration? position,
    Duration? duration,
    double? volume,
    double? playbackSpeed,
    double? aspectRatio,
    Size? videoSize,
    List<PlayerBufferedRange>? buffered,
    bool? isInitialized,
    bool? isPlaying,
    bool? isBuffering,
    bool? isCompleted,
    bool? hasVideoSurface,
    bool? hasError,
    String? errorDescription,
    bool clearError = false,
  }) {
    return PlayerEngineState(
      position: position ?? this.position,
      duration: duration ?? this.duration,
      volume: volume ?? this.volume,
      playbackSpeed: playbackSpeed ?? this.playbackSpeed,
      aspectRatio: aspectRatio ?? this.aspectRatio,
      videoSize: videoSize ?? this.videoSize,
      buffered: buffered ?? this.buffered,
      isInitialized: isInitialized ?? this.isInitialized,
      isPlaying: isPlaying ?? this.isPlaying,
      isBuffering: isBuffering ?? this.isBuffering,
      isCompleted: isCompleted ?? this.isCompleted,
      hasVideoSurface: hasVideoSurface ?? this.hasVideoSurface,
      hasError: clearError ? false : hasError ?? this.hasError,
      errorDescription: clearError
          ? null
          : errorDescription ?? this.errorDescription,
    );
  }
}

abstract class PlayerEngine implements Listenable {
  ValueListenable<PlayerEngineState> get state;

  PlayerEngineState get value => state.value;

  List<VideoSegment> get embeddedSegments => const [];

  Stream<PlayerEngineUiCommand> get uiCommands =>
      const Stream<PlayerEngineUiCommand>.empty();

  /// Whether [open] owns applying its [startAt] value through completion.
  ///
  /// Engines that return true must not receive an independent startup-seek
  /// reinforcement from the playback controller.
  bool get managesInitialPosition => false;

  /// Whether the engine stages a requested speed until native startup is safe.
  ///
  /// The controller configures these engines before [open] and must not
  /// reapply the rate during startup, as doing so can stall native HLS/TS
  /// decoding before its first timestamps are ready.
  bool get managesStartupPlaybackSpeed => false;

  /// Whether small automatic speed changes can be made without interrupting
  /// playback. Explicit speed commands remain available on every backend.
  bool get supportsSeamlessRateChanges => true;

  /// The fastest rate that still plays as normal video. Requests above it are
  /// played at this rate, and the speed menu leaves them out.
  double get maxPlaybackSpeed => 3;

  /// Whether the backend has finished applying [open]'s `startAt` value.
  ///
  /// A backend may briefly expose frames from the beginning while its native
  /// demuxer becomes seekable. Automatic timeline actions must wait for this
  /// signal, otherwise they can race the startup seek and move playback twice.
  bool get initialPositionSettled => true;

  /// URL that native desktop PiP should use when taking over playback.
  ///
  /// Backends that proxy or transform the source can expose their effective
  /// playback URL here. The default keeps older engines on their original URL.
  String? get nativePlaybackUrl => null;

  Map<String, String> get nativePlaybackHeaders => const <String, String>{};

  Widget buildVideoSurface(BuildContext context);

  Future<void> open(PlayerSource source, {Duration? startAt, bool autoplay});
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<void> setPlaybackSpeed(double speed);

  /// Both edges of a hold. Backends may smooth these without changing how
  /// preferences, start-up and watch party corrections are applied.
  Future<void> setTemporaryPlaybackSpeed(double speed) =>
      setPlaybackSpeed(speed);

  Future<void> setVolume(double volume);
  Future<void> dispose();
}
