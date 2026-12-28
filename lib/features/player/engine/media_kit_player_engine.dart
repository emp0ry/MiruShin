import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart' as mkv;

import '../../../core/diagnostics/player_diagnostics.dart';
import '../domain/playback_failure.dart';
import '../domain/player_models.dart';
import 'local_hls_metadata.dart';
import 'local_hls_proxy.dart';
import 'media_kit_runtime.dart';
import 'player_buffer_ranges.dart';
import 'player_engine.dart';
import 'startup_seek.dart';
import 'stream_url_policy.dart';

const Duration _openTimeout = Duration(seconds: 90);
const Duration _stateTick = Duration(milliseconds: 120);
const Duration _startupSettleTimeout = Duration(seconds: 60);
// When playing through the local proxy AND a direct fallback is still available,
// only give the proxy a short window to deliver the first frame. If it can't,
// we switch to direct immediately instead of stalling on the full 60s timeout
// (the proxy can fetch the playlist yet fail on segments from a different CDN
// host, which otherwise wastes a minute before falling back).
const Duration _proxyStartupSettleTimeout = Duration(seconds: 8);
const Duration _startupPollInterval = Duration(milliseconds: 250);
const Duration _startupActionDelay = Duration(milliseconds: 750);
const Duration _proxyStallFallbackDelay = Duration(seconds: 10);
const Duration _proxyNoVideoFallbackDelay = Duration(seconds: 6);
const Duration _noVideoErrorDelay = Duration(seconds: 12);
const Duration _proxyRepeatedErrorFallbackWindow = Duration(seconds: 10);
const int _proxyRepeatedErrorFallbackThreshold = 40;
const Duration _tinyHlsDurationLimit = Duration(seconds: 30);
const Duration _seekVerificationDelay = Duration(milliseconds: 180);
const Duration _seekAcceptanceTolerance = Duration(milliseconds: 1500);
const int _seekVerificationAttempts = 4;

// MPV buffer config mirrors FVP's _bufferConfigFor() logic.
// demuxer-max-bytes: bytes to keep cached; demuxer-readahead-secs: look-ahead.
({int maxBytes, int readaheadSecs}) _mpvBufferConfig({
  required bool isHls,
  required bool isNetwork,
  required double speed,
}) {
  if (!isNetwork) return (maxBytes: 32 * 1024 * 1024, readaheadSecs: 10);
  // readaheadSecs is the TARGET look-ahead, not the minimum-to-start.
  // Keep it moderate (<=30s) so MPV starts reporting buffer progress quickly
  // even on slow CDNs.  Larger maxBytes gives plenty of room once playing.
  if (isHls) {
    if (speed <= 1.0) return (maxBytes: 300 * 1024 * 1024, readaheadSecs: 15);
    if (speed <= 1.5) return (maxBytes: 400 * 1024 * 1024, readaheadSecs: 20);
    if (speed <= 2.0) return (maxBytes: 500 * 1024 * 1024, readaheadSecs: 25);
    return (maxBytes: 600 * 1024 * 1024, readaheadSecs: 30);
  }
  if (speed <= 1.0) return (maxBytes: 150 * 1024 * 1024, readaheadSecs: 15);
  if (speed <= 1.5) return (maxBytes: 200 * 1024 * 1024, readaheadSecs: 20);
  if (speed <= 2.0) return (maxBytes: 300 * 1024 * 1024, readaheadSecs: 25);
  return (maxBytes: 400 * 1024 * 1024, readaheadSecs: 30);
}

// media_kit maps this to initial demuxer forward/back cache limits, not an
// FFmpeg I/O buffer. The source-specific limits below supersede it before open.
int _initialDemuxerCacheBytes() {
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    return 128 * 1024 * 1024; // 128 MB
  }
  return 64 * 1024 * 1024; // 64 MB (Android / iOS)
}

/// MPV-like MediaKit implementation of MiruShin's PlayerEngine.
///
/// MediaKit is the default native backend. It keeps the same PlayerEngine
/// contract as the old FVP and VideoPlayer engines, so the existing MiruShin
/// player UI, subtitles, auto-next, RPC, skip markers, seek preview and
/// progress logic continue to work above it.
class MediaKitPlayerEngine extends PlayerEngine {
  MediaKitPlayerEngine({double? initialAspectRatio})
    : _initialAspectRatio = initialAspectRatio,
      _state = ValueNotifier<PlayerEngineState>(
        PlayerEngineState(
          aspectRatio: _usableAspectRatio(initialAspectRatio) ?? 16 / 9,
        ),
      );

  final double? _initialAspectRatio;
  final ValueNotifier<PlayerEngineState> _state;

  // Initialize mpv and MediaKit only when creating a player instead of at app
  // startup. `MediaKit.ensureInitialized()`
  // dlopens libmpv and runs mpv/ffmpeg's global init; doing that at startup
  // poisoned the flutter_js QuickJS addon runtime on Linux (deterministic
  // SIGSEGV while resolving streams, even when just browsing). Deferring it
  // keeps addon resolution in a clean process. mpv loads only after the
  // user actually plays, after the stream URL has already been resolved by the
  // addon JS.
  mk.Player? _player;
  mkv.VideoController? _videoController;
  Timer? _positionTimer;
  Timer? _openTimeoutTimer;
  Timer? _startupRetryTimer;
  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];

  // Local HTTP/HLS proxy for network playback. HLS playlists use /m3u8 and
  // direct media URLs use /media so headers, retries, and Range handling stay
  // consistent across providers. Seek thumbnails own a separate proxy.
  final LocalHlsProxy _proxy = LocalHlsProxy();

  bool _opening = false;
  bool _hasMedia = false;
  String? _lastError;
  double _volume = 1;
  double _playbackSpeed = 1;
  double _appliedPlaybackSpeed = 1;
  PlayerSource? _currentSource;
  String? _nativePlaybackUrl;
  Map<String, String> _nativePlaybackHeaders = const <String, String>{};
  String? _directPlaybackUrl;
  Map<String, String> _currentOpenHeaders = const <String, String>{};
  Duration _currentRequestedStartAt = Duration.zero;
  double _currentTargetPlaybackSpeed = 1;
  bool _currentAutoplay = true;
  bool _usingProxy = false;
  bool _directFallbackTried = false;
  bool _directFallbackInProgress = false;
  bool _requireVideoSurfaceDuringStartup = false;
  Duration _lastProxyProgressPosition = Duration.zero;
  DateTime? _proxyStallStartedAt;
  DateTime? _proxyNoVideoStartedAt;
  int _openGeneration = 0;
  int _seekEpoch = 0;
  bool _initialPositionSettled = true;
  bool _disposed = false;
  Size _lastVideoSize = Size.zero;
  Duration _lastReliableDuration = Duration.zero;
  Duration _knownSourceDuration = Duration.zero;
  List<PlayerBufferedRange> _lastBufferedRanges = const <PlayerBufferedRange>[];

  // Post-startup proxy error throttling. mpv can emit the same decode error
  // (e.g. "Error decoding audio") many times per second; we collapse the log to
  // one line per distinct error (then at most every 5s) with a repeat count,
  // instead of flooding the console.
  String? _lastProxyErrorText;
  DateTime? _lastProxyErrorLogAt;
  DateTime? _firstRepeatedProxyErrorAt;
  int _repeatedProxyErrorCount = 0;

  @override
  ValueListenable<PlayerEngineState> get state => _state;

  @override
  String? get nativePlaybackUrl => _nativePlaybackUrl;

  @override
  Map<String, String> get nativePlaybackHeaders => _nativePlaybackHeaders;

  @override
  bool get managesInitialPosition => true;

  @override
  bool get managesStartupPlaybackSpeed => true;

  @override
  bool get initialPositionSettled => _initialPositionSettled;

  @override
  void addListener(VoidCallback listener) => _state.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _state.removeListener(listener);

  @override
  Widget buildVideoSurface(BuildContext context) {
    final mkv.VideoController? controller = _videoController;
    if (controller == null) return const SizedBox.shrink();
    return mkv.Video(
      controller: controller,
      fit: BoxFit.contain,
      controls: null,
      wakelock: false,
      pauseUponEnteringBackgroundMode: false,
    );
  }

  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = true,
  }) async {
    if (_disposed) return;
    await _disposePlayerOnly();
    if (_disposed) return;
    final int openGeneration = ++_openGeneration;

    _currentSource = source;

    _volume = _state.value.volume;
    // Keep a speed staged by setPlaybackSpeed() before open. Restoring it from
    // the old public state here discarded the requested startup rate.
    _lastError = null;
    _lastVideoSize = Size.zero;
    _lastBufferedRanges = const <PlayerBufferedRange>[];
    _lastReliableDuration = Duration.zero;
    _knownSourceDuration = Duration.zero;

    MediaKitRuntime.ensureInitialized();

    final mk.Player player = mk.Player(
      configuration: mk.PlayerConfiguration(
        title: 'MiruShin',
        bufferSize: _initialDemuxerCacheBytes(),
        ready: () {
          _syncState();
        },
      ),
    );
    // media_kit's Direct3D/ANGLE texture can terminate the Windows process
    // below Dart's error boundary on some GPU/driver combinations. Software
    // output keeps MPV available as the first backend while ensuring a failed
    // stream can reach the controller's MPV -> FVP fallback state machine.
    final bool softwareVideoOutput = Platform.isWindows;
    final mkv.VideoController videoController = mkv.VideoController(
      player,
      configuration: mkv.VideoControllerConfiguration(
        hwdec: softwareVideoOutput ? 'no' : null,
        enableHardwareAcceleration: !softwareVideoOutput,
      ),
    );
    // VideoController waits on a post-frame callback before attaching its
    // native texture. It does not request a frame. In a quiet window the first
    // volume command can otherwise wait indefinitely for that attachment.
    WidgetsBinding.instance.scheduleFrame();
    _player = player;
    _videoController = videoController;

    _attachListeners(player);
    _startPositionTimer();
    _startOpenTimeout();

    try {
      _opening = true;
      _hasMedia = true;
      _setState(
        _state.value.copyWith(
          isBuffering: true,
          isInitialized: false,
          hasError: false,
          clearError: true,
        ),
      );

      final double targetPlaybackSpeed = _playbackSpeed;
      _currentRequestedStartAt = startAt ?? Duration.zero;
      final int startupSeekEpoch = ++_seekEpoch;
      _initialPositionSettled = _currentRequestedStartAt <= Duration.zero;
      _currentTargetPlaybackSpeed = targetPlaybackSpeed;
      _currentAutoplay = autoplay;
      _directFallbackTried = false;
      _directFallbackInProgress = false;
      _usingProxy = false;
      _lastProxyProgressPosition = Duration.zero;
      _proxyStallStartedAt = null;
      _proxyNoVideoStartedAt = null;
      _requireVideoSurfaceDuringStartup = false;
      _lastProxyErrorText = null;
      _lastProxyErrorLogAt = null;
      _firstRepeatedProxyErrorAt = null;
      _repeatedProxyErrorCount = 0;

      final start = PlayerDiagnostics.instance.begin();
      try {
        await videoController.platform.future.timeout(
          const Duration(seconds: 8),
        );
      } on Object {
        throw DecoderStartupFailure.videoAttachment;
      }
      if (!_isActivePlayer(player, openGeneration)) return;
      PlayerDiagnostics.instance.finish('mpv.videoAttached', start);
      try {
        await player
            .setVolume((_volume * 100).clamp(0.0, 100.0).toDouble())
            .timeout(const Duration(seconds: 5));
      } on Object {
        throw DecoderStartupFailure.initialVolume;
      }
      PlayerDiagnostics.instance.finish('mpv.volumeReady', start);
      if (!_isActivePlayer(player, openGeneration)) return;
      // Always start the native backend at 1.0x. Some HLS/TS streams
      // stall during startup if the demuxer/decoder is forced to begin at
      // 1.25x or higher before the first frames & timestamps are ready.
      await _setNativePlaybackSpeed(player, 1.0);
      if (!_isActivePlayer(player, openGeneration)) return;

      // Configure MPV buffer and network properties before opening.
      await _applyMpvProperties(player, source, _playbackSpeed);
      if (!_isActivePlayer(player, openGeneration)) return;

      final bool isInlineDash = LocalHlsProxy.isInlineDashUrl(source.url);
      final String inlineDashManifest = isInlineDash
          ? LocalHlsProxy.decodeInlineDashSourceUrl(source.url)
          : '';
      if (isInlineDash && inlineDashManifest.trim().isEmpty) {
        throw const FormatException('Invalid inline DASH manifest.');
      }
      final Uri remoteUri = isInlineDash
          ? Uri(scheme: 'http', host: InternetAddress.loopbackIPv4.address)
          : Uri.parse(source.url);
      final Map<String, String> headers = isInlineDash
          ? Map<String, String>.from(source.headers)
          : _normalizedHeaders(remoteUri, source.headers);
      _directPlaybackUrl = isInlineDash ? null : remoteUri.toString();
      _currentOpenHeaders = headers;

      // For network streams use the local proxy so MPV/FFmpeg always gets a
      // localhost URL while the proxy handles CDN headers, retries, Range, and
      // HLS playlist rewrites. Preview mode skips it to keep decoders cheap.
      final bool isNetwork = _isNetworkUrl(source.url);
      final bool isHls = _isHlsLikeSource(source);
      final bool isDash = _isDashLikeSource(source);
      final bool isLocalHls = remoteUri.scheme == 'file' && isHls;
      _knownSourceDuration = isLocalHls
          ? await readLocalHlsDuration(remoteUri)
          : Duration.zero;
      if (!_isActivePlayer(player, openGeneration)) return;
      final bool useProxy =
          !source.disableProxy && (isNetwork || isInlineDash || isLocalHls);
      if ((source.disableProxy && isNetwork) ||
          (useProxy && !source.allowDirectFallback)) {
        _requireVideoSurfaceDuringStartup = true;
      }

      String playbackUrl = remoteUri.toString();
      if (useProxy && isInlineDash) {
        try {
          await _proxy.stop();
          if (!_isActivePlayer(player, openGeneration)) return;
          await _proxy.start();
          if (!_isActivePlayer(player, openGeneration)) {
            await _proxy.stop();
            return;
          }
          playbackUrl = _proxy.inlineDashUrl(
            inlineDashManifest,
            headers: headers,
          );
          _usingProxy = true;
          debugPrint('MediaKit open inline DASH via proxy: $playbackUrl');
        } on Object catch (proxyErr) {
          debugPrint('MediaKit inline DASH proxy failed: $proxyErr');
          rethrow;
        }
      } else if (useProxy) {
        try {
          // Restart proxy on each open so stale CDN headers are not reused.
          await _proxy.stop();
          if (!_isActivePlayer(player, openGeneration)) return;
          await _proxy.start(
            onSegmentAccessDenied: isHls
                ? () {
                    if (!_isActivePlayer(player, openGeneration)) return;
                    _lastError = PlayerEngineState.segmentAccessDenied;
                    _setState(_state.value.withSegmentAccessDenied());
                  }
                : null,
          );
          if (!_isActivePlayer(player, openGeneration)) {
            await _proxy.stop();
            return;
          }
          playbackUrl = isHls
              ? _proxy.playlistUrl(remoteUri, headers: headers)
              : isDash
              ? _proxy.dashUrl(remoteUri, headers: headers)
              : _proxy.mediaUrl(remoteUri, headers: headers);
          _usingProxy = true;
          debugPrint('MediaKit open via proxy: ${mediaUrlForLog(playbackUrl)}');
        } on Object catch (proxyErr) {
          if (!source.allowDirectFallback) {
            debugPrint('MediaKit proxy start failed: $proxyErr');
            rethrow;
          }
          debugPrint(
            'MediaKit proxy start failed, falling back direct: $proxyErr',
          );
          playbackUrl = remoteUri.toString();
        }
      } else {
        // Stop any running proxy so it does not keep a stale HTTP server open.
        unawaited(_proxy.stop());
        debugPrint(
          source.disableProxy
              ? 'MediaKit open direct after proxy fallback: ${mediaUrlForLog(playbackUrl)}'
              : 'MediaKit open direct: ${mediaUrlForLog(playbackUrl)}',
        );
      }
      _nativePlaybackUrl = playbackUrl;
      _nativePlaybackHeaders = headers;

      if (!_isActivePlayer(player, openGeneration)) return;
      await player.open(
        mk.Media(playbackUrl, httpHeaders: headers),
        play: autoplay,
      );
      if (!_isActivePlayer(player, openGeneration)) return;

      unawaited(
        _finishStartupAfterOpen(
          player,
          openGeneration,
          requestedStartAt: startAt ?? Duration.zero,
          startupSeekEpoch: startupSeekEpoch,
        ),
      );

      if (!autoplay) {
        await player.pause();
      }
      _syncState();
    } on Object catch (error) {
      if (!_isActivePlayer(player, openGeneration)) return;
      if (_proxy.segmentAccessDenied) rethrow;
      _lastError = error.toString();
      _setState(
        _state.value.copyWith(
          isBuffering: false,
          hasError: true,
          errorDescription: _lastError,
        ),
      );
      rethrow;
    }
  }

  bool _isNetworkUrl(String url) {
    if (LocalHlsProxy.isInlineDashUrl(url)) return true;
    final Uri? uri = Uri.tryParse(url);
    return uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
  }

  bool _isHlsLikeSource(PlayerSource? source) {
    final String lower = (source?.url ?? '').toLowerCase();
    return source?.streamType == StreamType.hls ||
        lower.contains('.m3u8') ||
        lower.contains(':hls:') ||
        lower.contains('/hls/') ||
        lower.contains('manifest.m3u8') ||
        lower.contains('.mp4:hls:');
  }

  bool _isDashLikeSource(PlayerSource source) {
    final String lower = source.url.toLowerCase();
    return source.streamType == StreamType.dash ||
        lower.endsWith('.mpd') ||
        lower.contains('.mpd?');
  }

  // Applies MPV buffer, cache, and network properties.
  //
  // All critical properties are awaited in parallel via Future.wait so they are
  // guaranteed to be set before player.open() is called. Speed-dependent
  // properties (demuxer-max-bytes, demuxer-readahead-secs) are re-applied on
  // every setPlaybackSpeed() call so the buffer grows proportionally to the
  // playback rate.
  Future<void> _applyMpvProperties(
    mk.Player player,
    PlayerSource source,
    double speed, {
    bool bufferOnly = false,
  }) async {
    if (player.platform is! mk.NativePlayer) return;
    final mk.NativePlayer native = player.platform as mk.NativePlayer;

    final bool isNetwork = _isNetworkUrl(source.url);
    final bool isHls = _isHlsLikeSource(source);

    final (:int maxBytes, :int readaheadSecs) = _mpvBufferConfig(
      isHls: isHls,
      isNetwork: isNetwork,
      speed: speed,
    );

    // Only include confirmed MPV runtime-settable properties. Avoid:
    //   - demuxer-lavf-o / stream-lavf-o: key-value list options; MPV can
    //     emit async "Expected '=' and a value" errors on player.stream.error
    //     when the value format or option name is not recognised at runtime,
    //     which our catchError cannot intercept (MPV reports it after the call).
    //   - demuxer-lavf-analyzeduration / demuxer-lavf-probesize: init-time
    //     options only; not settable at runtime via mpv_set_property_string.
    //   - stream-timeout / vd-lavc-software-fallback: uncertain availability.
    final List<(String, String)> props = <(String, String)>[
      // Demuxer cache
      if (!bufferOnly) ...[
        ('cache', 'yes'),
        ('cache-secs', '30'),
        ('demuxer-seekable-cache', 'yes'),
        ('demuxer-max-back-bytes', '${64 * 1024 * 1024}'),
      ],

      // Speed-scaled forward buffer
      ('demuxer-max-bytes', '$maxBytes'),
      ('demuxer-readahead-secs', '$readaheadSecs'),

      // Seek policy. Frame dropping and A/V synchronization intentionally use
      // mpv's platform-tested defaults (`framedrop=vo`, `video-sync=audio`).
      // Forcing `framedrop=no` can leave the last video frame on screen while
      // the audio clock continues when decoding or rendering falls behind.
      if (!bufferOnly) ('hr-seek-framedrop', 'no'),
      if (!bufferOnly && source.protectedAddonMedia) ...[
        ('autoload-files', 'no'),
        ('load-unsafe-playlists', 'no'),
      ],

      // Hardware decoding
      if (!bufferOnly) ('hwdec', Platform.isWindows ? 'no' : 'auto-safe'),
    ];

    if (isNetwork && !bufferOnly) {
      props.add(('network-timeout', '15'));
    }

    // Apply all properties in parallel; ignore per-property errors so an
    // unsupported option on an older MPV build never blocks playback.
    await Future.wait(<Future<void>>[
      for (final (String prop, String val) in props)
        native
            .setProperty(prop, val)
            .catchError(
              (Object e) => debugPrint(
                'MediaKit: setProperty("$prop","$val") failed: $e',
              ),
            ),
    ]);
  }

  bool _isTinyUnreliableDuration(Duration duration) {
    if (duration <= Duration.zero) return false;
    if (!_isHlsLikeSource(_currentSource)) return false;
    // Local downloaded HLS can briefly expose only its first segment duration
    // (commonly about 6-10 seconds) while MPV is still reading the rewritten
    // playlist. Treat that pulse exactly like a network HLS duration so it
    // cannot become a false end-of-stream and stall offline playback.
    return duration < _tinyHlsDurationLimit;
  }

  bool _isReliableDuration(Duration duration) {
    if (duration <= Duration.zero) return false;
    if (_isTinyUnreliableDuration(duration)) return false;
    return true;
  }

  Duration _publicDuration(Duration nativeDuration) {
    Duration candidate = _knownSourceDuration;
    if (_isReliableDuration(nativeDuration)) {
      if (nativeDuration > candidate) candidate = nativeDuration;
    }
    if (candidate > _lastReliableDuration) _lastReliableDuration = candidate;
    return _lastReliableDuration;
  }

  bool _hasStartupContent(mk.PlayerState native) {
    final bool hasVideoSize =
        ((native.width ?? 0) > 0 && (native.height ?? 0) > 0);
    final bool hasClock = native.position > Duration.zero;
    final bool hasBuffer = native.buffer > Duration.zero;
    final bool hasReliableDuration = _isReliableDuration(native.duration);

    // Important: tiny HLS duration like 4-10 seconds is not startup success.
    // It is usually an early segment/window estimate and causes false complete,
    // wrong progress, and bad automatic source switching.
    return hasVideoSize || hasClock || hasBuffer || hasReliableDuration;
  }

  Future<void> _finishStartupAfterOpen(
    mk.Player player,
    int generation, {
    required Duration requestedStartAt,
    required int startupSeekEpoch,
  }) async {
    // If we can still bail to direct, only wait the short proxy window so a
    // segment-level proxy failure does not cost the full settle timeout.
    final bool retryDirectAvailable = _canRetryDirectAfterProxy(player);
    final bool requireVideoSurface =
        retryDirectAvailable || _requireVideoSurfaceDuringStartup;
    final Duration settleTimeout = retryDirectAvailable
        ? _proxyStartupSettleTimeout
        : _requireVideoSurfaceDuringStartup
        ? _noVideoErrorDelay
        : _startupSettleTimeout;
    final bool ready = await _waitForStableStartup(
      player,
      generation,
      timeout: settleTimeout,
      requireVideoSurface: requireVideoSurface,
    );
    if (!_isActivePlayer(player, generation)) return;

    if (!ready) {
      if (_canRetryDirectAfterProxy(player)) {
        await _retryDirectAfterProxyIssue(
          player,
          reason: retryDirectAvailable
              ? 'proxy stream did not produce video'
              : 'proxy stream did not settle',
          requireVideoSurface: retryDirectAvailable,
        );
        return;
      }
      if (_requireVideoSurfaceDuringStartup) {
        _lastError = 'Playback did not produce a video surface.';
        _syncState();
        return;
      }
      // Skip seeking on a slow CDN stream to avoid interrupting loading.
      // PlaybackController._reinforceInitialSeek retries once initialised.
      debugPrint(
        'MediaKit: startup did not settle within '
        '${_startupSettleTimeout.inSeconds}s — skipping startup seek.',
      );
      final double requestedSpeed = _currentTargetPlaybackSpeed;
      if (requestedSpeed != 1.0) {
        try {
          await _setNativePlaybackSpeed(player, requestedSpeed);
        } on Object catch (e) {
          debugPrint('MediaKit speed apply (no-settle) failed: $e');
        }
      }
      _markInitialPositionSettled(player, generation, startupSeekEpoch);
      return;
    }

    // The settled stream can safely accept seeks and speed changes.
    if (_requireVideoSurfaceDuringStartup) {
      _requireVideoSurfaceDuringStartup = false;
    }
    await Future<void>.delayed(_startupActionDelay);
    if (!_isActivePlayer(player, generation)) return;
    if (startupSeekEpoch != _seekEpoch) return;

    if (startupSeekNeeded(
      requested: requestedStartAt,
      current: player.state.position,
    )) {
      await _safeStartupSeek(player, requestedStartAt);
      if (!_isActivePlayer(player, generation)) return;
      if (startupSeekEpoch != _seekEpoch) return;
      await Future<void>.delayed(_startupActionDelay);
    }

    _markInitialPositionSettled(player, generation, startupSeekEpoch);

    if (!_isActivePlayer(player, generation)) return;
    final double requestedSpeed = _currentTargetPlaybackSpeed;
    if (requestedSpeed != 1.0) {
      try {
        await _setNativePlaybackSpeed(player, requestedSpeed);
      } on Object catch (error) {
        debugPrint('MediaKit delayed speed apply failed: $error');
      }
    }

    _syncState();
  }

  void _markInitialPositionSettled(
    mk.Player player,
    int generation,
    int startupSeekEpoch,
  ) {
    if (!_isActivePlayer(player, generation) ||
        startupSeekEpoch != _seekEpoch) {
      return;
    }
    _initialPositionSettled = true;
    _syncState();
  }

  Future<bool> _waitForStableStartup(
    mk.Player player,
    int generation, {
    Duration timeout = _startupSettleTimeout,
    required bool requireVideoSurface,
  }) async {
    final DateTime deadline = DateTime.now().add(timeout);
    Duration lastPosition = player.state.position;
    int stableTicks = 0;

    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(_startupPollInterval);
      if (!_isActivePlayer(player, generation)) return false;

      final mk.PlayerState native = player.state;
      final bool hasContent = _hasStartupContent(native);
      final bool moved =
          (native.position - lastPosition).abs() >
          const Duration(milliseconds: 450);
      final bool hasVideoSize =
          ((native.width ?? 0) > 0 && (native.height ?? 0) > 0);
      final bool ready = requireVideoSurface
          ? hasVideoSize
          : hasVideoSize || moved || hasContent;

      if (_isTinyUnreliableDuration(native.duration)) {
        debugPrint(
          'MediaKit ignored tiny HLS duration during startup: '
          '${native.duration.inSeconds}s',
        );
      }

      stableTicks = ready ? stableTicks + 1 : 0;
      lastPosition = native.position;

      // Require several consecutive ticks so a single fake duration or tiny
      // buffer pulse does not count as success.
      if (stableTicks >= 3) return true;
    }

    return false;
  }

  bool _isActivePlayer(mk.Player player, int generation) {
    return generation == _openGeneration && _player == player && _hasMedia;
  }

  bool _canRetryDirectAfterProxy(mk.Player player) {
    return _player == player &&
        _hasMedia &&
        _usingProxy &&
        !_proxy.segmentAccessDenied &&
        (_currentSource?.allowDirectFallback ?? true) &&
        !_directFallbackTried &&
        !_directFallbackInProgress &&
        !mediaUrlRequiresPinnedProxy(_directPlaybackUrl) &&
        (_directPlaybackUrl?.isNotEmpty ?? false);
  }

  bool _shouldRetryDirectAfterProxyError(mk.Player player) {
    if (!_canRetryDirectAfterProxy(player)) return false;

    final mk.PlayerState native = player.state;
    if (_hasStartupContent(native) ||
        _lastReliableDuration > Duration.zero ||
        _lastBufferedRanges.isNotEmpty) {
      return false;
    }

    return true;
  }

  Future<void> _retryDirectAfterProxyIssue(
    mk.Player player, {
    required String reason,
    bool requireVideoSurface = false,
  }) async {
    if (_disposed) return;
    if (!_canRetryDirectAfterProxy(player)) return;

    final String directUrl = _directPlaybackUrl!;
    final Map<String, String> headers = _currentOpenHeaders;
    final Duration requestedStartAt = player.state.position > Duration.zero
        ? player.state.position
        : _currentRequestedStartAt;
    final bool shouldPlay = player.state.playing || _currentAutoplay;

    _directFallbackTried = true;
    _directFallbackInProgress = true;
    _usingProxy = false;
    _proxyStallStartedAt = null;
    _proxyNoVideoStartedAt = null;
    _requireVideoSurfaceDuringStartup = requireVideoSurface;
    final int generation = ++_openGeneration;

    debugPrint('MediaKit: $reason; retrying direct before source fallback.');

    _lastError = null;
    _opening = true;
    _hasMedia = true;
    _setState(
      _state.value.copyWith(
        isBuffering: true,
        isInitialized: false,
        hasError: false,
        clearError: true,
      ),
    );
    _startOpenTimeout();

    try {
      await _proxy.stop();
      if (!_isActivePlayer(player, generation) || _disposed) return;
      _nativePlaybackUrl = directUrl;
      _nativePlaybackHeaders = headers;
      await _setNativePlaybackSpeed(player, 1.0);
      if (!_isActivePlayer(player, generation) || _disposed) return;
      await player.open(
        mk.Media(directUrl, httpHeaders: headers),
        play: shouldPlay,
      );
      if (!_isActivePlayer(player, generation) || _disposed) return;
      _directFallbackInProgress = false;

      unawaited(
        _finishStartupAfterOpen(
          player,
          generation,
          requestedStartAt: requestedStartAt,
          startupSeekEpoch: _seekEpoch,
        ),
      );
      _syncState();
    } on Object catch (error) {
      _directFallbackInProgress = false;
      if (!_isActivePlayer(player, generation)) return;
      _lastError = 'Direct retry failed after proxy issue: $error';
      _syncState();
    }
  }

  void _watchProxyStall(
    mk.Player player, {
    required mk.PlayerState native,
    required Duration position,
    required bool initialized,
  }) {
    final bool hasVideoSurface =
        ((native.width ?? 0) > 0 && (native.height ?? 0) > 0) ||
        _lastVideoSize != Size.zero;
    final bool missingVideo =
        _lastError == null &&
        initialized &&
        native.playing &&
        !hasVideoSurface &&
        position > const Duration(seconds: 2);
    if (missingVideo) {
      final DateTime now = DateTime.now();
      final DateTime startedAt = _proxyNoVideoStartedAt ?? now;
      _proxyNoVideoStartedAt = startedAt;
      if (_canRetryDirectAfterProxy(player) &&
          now.difference(startedAt) >= _proxyNoVideoFallbackDelay) {
        _proxyNoVideoStartedAt = null;
        unawaited(
          _retryDirectAfterProxyIssue(
            player,
            reason: 'proxy playback advanced without a video surface',
            requireVideoSurface: true,
          ),
        );
        return;
      }
      if (!_canRetryDirectAfterProxy(player) &&
          now.difference(startedAt) >= _noVideoErrorDelay) {
        _proxyNoVideoStartedAt = null;
        _lastError = 'Playback did not produce a video surface.';
        debugPrint('MediaKit: playback advanced without a video surface.');
        _syncState();
        return;
      }
    } else {
      _proxyNoVideoStartedAt = null;
    }

    if (_lastError != null || !_usingProxy) {
      _proxyStallStartedAt = null;
      _lastProxyProgressPosition = position;
      return;
    }

    final bool moved =
        (position - _lastProxyProgressPosition).abs() >
        const Duration(milliseconds: 500);
    if (moved) {
      _lastProxyProgressPosition = position;
      _proxyStallStartedAt = null;
      return;
    }

    if (!initialized || !native.playing || !native.buffering) {
      _lastProxyProgressPosition = position;
      _proxyStallStartedAt = null;
      return;
    }

    final DateTime now = DateTime.now();
    final DateTime startedAt = _proxyStallStartedAt ?? now;
    _proxyStallStartedAt = startedAt;
    if (now.difference(startedAt) >= _proxyStallFallbackDelay) {
      _proxyStallStartedAt = null;
      if (_canRetryDirectAfterProxy(player)) {
        unawaited(
          _retryDirectAfterProxyIssue(
            player,
            reason: 'proxy stalled while buffering',
          ),
        );
      } else {
        _lastError = 'Local proxy stalled while buffering.';
        _syncState();
      }
    }
  }

  Future<void> _safeStartupSeek(mk.Player player, Duration requested) async {
    if (requested <= Duration.zero) return;

    Duration target = requested;
    final Duration duration = _publicDuration(player.state.duration);
    if (duration > Duration.zero &&
        target > duration - const Duration(seconds: 10)) {
      target = duration - const Duration(seconds: 10);
    }
    if (target < Duration.zero) target = Duration.zero;

    try {
      debugPrint('MediaKit delayed startup seek: ${target.inSeconds}s');
      await player.seek(target);
    } on Object catch (error) {
      debugPrint('MediaKit delayed startup seek failed: $error');
    }
  }

  void _attachListeners(mk.Player player) {
    void listen<T>(Stream<T> stream) {
      _subscriptions.add(stream.listen((_) => _syncState()));
    }

    listen<bool>(player.stream.playing);
    listen<bool>(player.stream.buffering);
    listen<bool>(player.stream.completed);
    listen<Duration>(player.stream.position);
    listen<Duration>(player.stream.duration);
    listen<Duration>(player.stream.buffer);
    listen<double>(player.stream.volume);
    listen<double>(player.stream.rate);
    listen<int?>(player.stream.width);
    listen<int?>(player.stream.height);
    _subscriptions.add(
      player.stream.error.listen((String error) {
        if (_directFallbackInProgress || _proxy.segmentAccessDenied) return;
        if (_shouldRetryDirectAfterProxyError(player)) {
          unawaited(
            _retryDirectAfterProxyIssue(
              player,
              reason: 'proxy stream error: $error',
            ),
          );
          return;
        }
        if (_canRetryDirectAfterProxy(player)) {
          final DateTime now = DateTime.now();
          // Count consecutive repeats of the same error within a short window.
          if (error == _lastProxyErrorText &&
              _firstRepeatedProxyErrorAt != null &&
              now.difference(_firstRepeatedProxyErrorAt!) <
                  _proxyRepeatedErrorFallbackWindow) {
            _repeatedProxyErrorCount++;
          } else {
            _lastProxyErrorText = error;
            _firstRepeatedProxyErrorAt = now;
            _repeatedProxyErrorCount = 1;
          }

          if (_repeatedProxyErrorCount >=
              _proxyRepeatedErrorFallbackThreshold) {
            unawaited(
              _retryDirectAfterProxyIssue(
                player,
                reason:
                    'proxy emitted repeated stream errors '
                    '(x$_repeatedProxyErrorCount): $error',
              ),
            );
            return;
          }

          // Collapse the log: once per distinct error, then at most every 5s.
          if (_lastProxyErrorLogAt == null ||
              now.difference(_lastProxyErrorLogAt!) >
                  const Duration(seconds: 5)) {
            _lastProxyErrorLogAt = now;
            debugPrint(
              'MediaKit: proxy stream error after startup '
              '(x$_repeatedProxyErrorCount); keeping proxy active: $error',
            );
          }
          return;
        }
        _lastError = error;
        _syncState();
      }),
    );
  }

  @override
  Future<void> play() async {
    PlayerDiagnostics.instance.record('engine.command', {
      'backend': 'mpv',
      'command': 'play',
    });
    if (_disposed) return;
    final mk.Player? player = _player;
    if (player == null) return;
    await player.play();
    _syncState();
  }

  @override
  Future<void> pause() async {
    PlayerDiagnostics.instance.record('engine.command', {
      'backend': 'mpv',
      'command': 'pause',
    });
    if (_disposed) return;
    final mk.Player? player = _player;
    if (player == null) return;
    await player.pause();
    _syncState();
  }

  @override
  Future<void> seekTo(Duration position) async {
    PlayerDiagnostics.instance.record('engine.command', {
      'backend': 'mpv',
      'command': 'seek',
      'targetMs': position.inMilliseconds,
    });
    final mk.Player? player = _player;
    if (player == null) return;
    _seekEpoch += 1;
    try {
      final bool accepted = await _seekWithVerification(player, position);
      if (!accepted) {
        throw StateError(
          'MediaKit seek did not settle at ${position.inMilliseconds}ms.',
        );
      }
    } finally {
      if (_player == player && _hasMedia) {
        _initialPositionSettled = true;
        _syncState();
      }
    }
  }

  Future<bool> _seekWithVerification(
    mk.Player player,
    Duration position,
  ) async {
    final Duration target = position < Duration.zero ? Duration.zero : position;
    for (int attempt = 0; attempt < _seekVerificationAttempts; attempt += 1) {
      final mk.Player? active = _player;
      if (active == null || active != player || !_hasMedia) return false;

      final Duration before = active.state.position;
      _setState(_state.value.copyWith(position: target, isBuffering: true));
      await active.seek(target);
      await Future<void>.delayed(_seekVerificationDelay);

      final mk.Player? verifyPlayer = _player;
      if (verifyPlayer == null || verifyPlayer != player || !_hasMedia) {
        return false;
      }

      _syncState();
      if (_seekWasAccepted(
        before: before,
        actual: verifyPlayer.state.position,
        target: target,
      )) {
        return true;
      }
    }
    return false;
  }

  bool _seekWasAccepted({
    required Duration before,
    required Duration actual,
    required Duration target,
  }) {
    final int toleranceMs = _seekAcceptanceTolerance.inMilliseconds;
    final int beforeMs = before.inMilliseconds;
    final int actualMs = actual.inMilliseconds;
    final int targetMs = target.inMilliseconds;
    if ((actualMs - targetMs).abs() <= toleranceMs) {
      return true;
    }

    final bool seekingForward = targetMs >= beforeMs;
    if (seekingForward) {
      return actualMs >= targetMs - toleranceMs;
    }
    return actualMs <= targetMs + toleranceMs;
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    PlayerDiagnostics.instance.record('engine.command', {
      'backend': 'mpv',
      'command': 'speed',
      'speed': speed,
    });
    if (_disposed) return;
    _playbackSpeed = speed.clamp(0.25, 3.0).toDouble();
    _currentTargetPlaybackSpeed = _playbackSpeed;
    final mk.Player? player = _player;
    if (player != null) {
      await _setNativePlaybackSpeed(player, _playbackSpeed);
      // Change only speed-dependent limits. Reasserting hwdec/cache/seek
      // policy on a live source can disturb an otherwise stable decoder.
      final PlayerSource? source = _currentSource;
      if (source != null) {
        unawaited(
          _applyMpvProperties(player, source, _playbackSpeed, bufferOnly: true),
        );
      }
    }
    _syncState();
  }

  Future<void> _setNativePlaybackSpeed(mk.Player player, double speed) async {
    await player.setRate(speed);
    if (_disposed || !identical(_player, player) || !_hasMedia) return;
    // Publish only a rate whose native setter completed for the active player.
    // `_playbackSpeed` remains the selected target across startup/recovery,
    // while this value follows the currently effective engine rate.
    _appliedPlaybackSpeed = speed;
    _syncState();
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    _volume = volume.clamp(0.0, 1.0).toDouble();
    final mk.Player? player = _player;
    if (player != null) {
      await player.setVolume((_volume * 100).clamp(0.0, 100.0).toDouble());
    }
    _syncState();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _disposePlayerOnly();
    await _proxy.stop();
    _state.value = const PlayerEngineState();
    _state.dispose();
  }

  void _startPositionTimer() {
    _positionTimer?.cancel();
    _positionTimer = Timer.periodic(_stateTick, (_) => _syncState());
  }

  void _startOpenTimeout() {
    _openTimeoutTimer?.cancel();
    _openTimeoutTimer = Timer(_openTimeout, () {
      if (_disposed) return;
      if (!_opening) return;
      final PlayerEngineState current = _state.value;
      if (current.hasError) return;
      final mk.Player? player = _player;
      if (player != null && _canRetryDirectAfterProxy(player)) {
        unawaited(
          _retryDirectAfterProxyIssue(player, reason: 'proxy open timeout'),
        );
        return;
      }
      _lastError =
          'The stream did not start within 90 seconds. The source may be unavailable or require different headers.';
      _setState(
        current.copyWith(
          isBuffering: false,
          hasError: true,
          errorDescription: _lastError,
        ),
      );
    });
  }

  void _syncState() {
    if (_disposed || _proxy.segmentAccessDenied) return;
    final mk.Player? player = _player;
    if (player == null) return;

    final mk.PlayerState native = player.state;
    final Duration position = native.position;
    final Duration nativeDuration = native.duration;
    final Duration duration = _publicDuration(nativeDuration);
    final Duration buffer = native.buffer;
    final bool hasVideoSize =
        (native.width ?? 0) > 0 && (native.height ?? 0) > 0;
    final bool hasVideoSurface = hasVideoSize || _lastVideoSize != Size.zero;
    final bool hasContent = _hasStartupContent(native);

    if (hasVideoSize) {
      _lastVideoSize = Size(
        native.width!.toDouble(),
        native.height!.toDouble(),
      );
    }

    final bool startupRequirementSatisfied = _requireVideoSurfaceDuringStartup
        ? hasVideoSurface
        : hasContent;

    if (startupRequirementSatisfied || _lastError != null) {
      _opening = false;
      _openTimeoutTimer?.cancel();
      _openTimeoutTimer = null;
      _startupRetryTimer?.cancel();
      _startupRetryTimer = null;
    }

    final List<PlayerBufferedRange> buffered = rangesFromAbsoluteBufferEnd(
      position: position,
      bufferEnd: buffer,
      duration: duration,
    );
    _lastBufferedRanges = buffered;

    final bool initialized = _hasMedia && startupRequirementSatisfied;
    final bool hasError = _lastError != null;
    final double aspectRatio = _effectiveAspectRatio(_lastVideoSize);
    final bool completionDurationReliable =
        !_isHlsLikeSource(_currentSource) || duration >= _tinyHlsDurationLimit;

    _setState(
      PlayerEngineState(
        position: position,
        duration: duration,
        volume: _volume,
        playbackSpeed: _appliedPlaybackSpeed,
        aspectRatio: aspectRatio,
        videoSize: _lastVideoSize,
        buffered: buffered,
        isInitialized: initialized,
        isPlaying: native.playing,
        isBuffering: !initialized || native.buffering,
        isCompleted:
            native.completed && initialized && completionDurationReliable,
        hasVideoSurface: hasVideoSize,
        hasError: hasError,
        errorDescription: _lastError,
      ),
    );

    if (PlayerDiagnostics.instance.enabled) {
      PlayerDiagnostics.instance.nativeTransition(
        'mpv',
        '${native.playing}|${native.buffering}|${native.completed}',
        {
          'playing': native.playing,
          'buffering': native.buffering,
          'ended': native.completed,
          'positionMs': position.inMilliseconds,
        },
      );
    }

    _watchProxyStall(
      player,
      native: native,
      position: position,
      initialized: initialized,
    );
  }

  Map<String, String> _normalizedHeaders(
    Uri uri,
    Map<String, String> sourceHeaders,
  ) {
    final Map<String, String> headers = <String, String>{};
    for (final MapEntry<String, String> entry in sourceHeaders.entries) {
      final String name = entry.key.trim();
      final String value = entry.value.trim();
      if (name.isEmpty || value.isEmpty) continue;
      headers[_canonicalHeaderName(name)] = value;
    }

    headers.putIfAbsent(
      HttpHeaders.userAgentHeader,
      () =>
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36 MiruShin/1.0',
    );
    headers.putIfAbsent(HttpHeaders.acceptHeader, () => '*/*');

    final String? referer = headers[HttpHeaders.refererHeader];
    if (referer != null &&
        referer.isNotEmpty &&
        !headers.containsKey('Origin')) {
      final Uri? refUri = Uri.tryParse(referer);
      if (refUri != null && refUri.hasScheme && refUri.host.isNotEmpty) {
        headers['Origin'] = '${refUri.scheme}://${refUri.host}';
      }
    }

    return headers;
  }

  String _canonicalHeaderName(String name) {
    final String lower = name.toLowerCase();
    if (lower == 'user-agent') return HttpHeaders.userAgentHeader;
    if (lower == 'referer' || lower == 'referrer') {
      return HttpHeaders.refererHeader;
    }
    if (lower == 'origin') return 'Origin';
    if (lower == 'accept') return HttpHeaders.acceptHeader;
    if (lower == 'cookie') return HttpHeaders.cookieHeader;
    return name;
  }

  double _effectiveAspectRatio(Size videoSize) {
    if (videoSize.width > 0 && videoSize.height > 0) {
      final double reported = videoSize.width / videoSize.height;
      final double? usable = _usableAspectRatio(reported);
      if (usable != null) return usable;
    }
    return _usableAspectRatio(_state.value.aspectRatio) ??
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

  void _setState(PlayerEngineState value) {
    if (_disposed) return;
    if (PlayerDiagnostics.instance.enabled) {
      PlayerDiagnostics.instance.sampleEngine('mpv', {
        'route': _usingProxy ? 'proxy' : 'direct',
        'positionMs': value.position.inMilliseconds,
        'durationMs': value.duration.inMilliseconds,
        'speed': value.playbackSpeed,
        'playing': value.isPlaying,
        'buffering': value.isBuffering,
        'ended': value.isCompleted,
        'error': value.hasError,
        'bufferEndMs': value.buffered.isEmpty
            ? 0
            : value.buffered.last.end.inMilliseconds,
      });
    }
    _state.value = value;
  }

  Future<void> _disposePlayerOnly() async {
    _openGeneration += 1;
    _positionTimer?.cancel();
    _positionTimer = null;
    _openTimeoutTimer?.cancel();
    _openTimeoutTimer = null;
    _startupRetryTimer?.cancel();
    _startupRetryTimer = null;
    _opening = false;
    _hasMedia = false;
    _lastError = null;
    _currentSource = null;
    _nativePlaybackUrl = null;
    _nativePlaybackHeaders = const <String, String>{};
    _directPlaybackUrl = null;
    _currentOpenHeaders = const <String, String>{};
    _currentRequestedStartAt = Duration.zero;
    _seekEpoch += 1;
    _initialPositionSettled = true;
    _currentTargetPlaybackSpeed = 1;
    _appliedPlaybackSpeed = 1;
    _currentAutoplay = true;
    _usingProxy = false;
    _directFallbackTried = false;
    _directFallbackInProgress = false;
    _requireVideoSurfaceDuringStartup = false;
    _lastProxyProgressPosition = Duration.zero;
    _proxyStallStartedAt = null;
    _proxyNoVideoStartedAt = null;
    _lastBufferedRanges = const <PlayerBufferedRange>[];
    _lastVideoSize = Size.zero;
    _lastReliableDuration = Duration.zero;
    _knownSourceDuration = Duration.zero;

    // Detach and stop native playback before awaiting listener cleanup. This
    // makes close immediate even when a stream subscription is slow to cancel.
    final mk.Player? player = _player;
    _player = null;
    _videoController = null;
    if (player != null) {
      try {
        await player.stop();
      } on Object catch (error) {
        debugPrint('MediaKit stop during dispose ignored: $error');
      }
    }

    for (final StreamSubscription<dynamic> subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();

    if (player != null) {
      await player.dispose();
    }
  }
}
