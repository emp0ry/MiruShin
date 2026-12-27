part of '../playback_controller.dart';

const Duration _resumeSeekRetryInterval = Duration(milliseconds: 650);
const Duration _resumeStabilityTick = Duration(milliseconds: 260);
const Duration _resumeRecoverySettleTimeout = Duration(milliseconds: 3200);
const Duration _offlineStallTick = Duration(milliseconds: 500);
const Duration _offlineStallKickDelay = Duration(milliseconds: 90);
const List<Duration> _startupSpeedReapplyDelays = <Duration>[
  Duration(milliseconds: 500),
  Duration(milliseconds: 1500),
  Duration(seconds: 3),
  Duration(seconds: 6),
];

/// Returns to the saved position and keeps an online or offline stream moving.
extension _PlaybackResume on PlaybackController {
  void _reinforceInitialSeek(
    PlayerEngine engine,
    Duration position,
    int generation,
    int manualSeekEpoch,
  ) {
    if (position <= const Duration(seconds: 3)) return;
    unawaited(
      _reinforceInitialSeekUntilAccepted(
        engine,
        position,
        generation,
        manualSeekEpoch,
      ),
    );
  }

  Future<void> _reinforceInitialSeekUntilAccepted(
    PlayerEngine engine,
    Duration position,
    int generation,
    int manualSeekEpoch,
  ) async {
    final DateTime deadline = DateTime.now().add(_resumeSeekRetryTimeout);
    bool attemptedSeek = false;

    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(_resumeSeekRetryInterval);
      if (generation != _playbackGeneration ||
          manualSeekEpoch != _manualSeekEpoch ||
          _state.engine != engine) {
        return;
      }

      if (_initialSeekAccepted(engine, position)) {
        _clearResumeGuard();
        return;
      }

      final PlayerEngineState value = engine.state.value;
      if (!value.isInitialized) continue;
      // One seek has already selected the target fragment. Reissuing the same
      // request while that fragment is buffering causes native seek/download
      // storms on long-segment DASH-to-HLS streams.
      if (attemptedSeek && value.isBuffering) continue;

      try {
        await _seekEngineTo(engine, position, reason: 'Resume seek');
        attemptedSeek = true;
      } on Object {
        // Some native backends reject an early startup seek. Later loop ticks
        // can retry if the stream is still behind the saved resume point.
      }
      _state = _state.copyWith();
    }

    if (_state.engine == engine &&
        generation == _playbackGeneration &&
        manualSeekEpoch == _manualSeekEpoch &&
        !_initialSeekAccepted(engine, position) &&
        kDebugMode) {
      debugPrint(
        'Resume seek was not accepted after '
        '${_resumeSeekRetryTimeout.inSeconds}s '
        '(target=${position.inSeconds}s, '
        'position=${engine.state.value.position.inSeconds}s, '
        'attempted=$attemptedSeek).',
      );
    }
  }

  bool _initialSeekAccepted(PlayerEngine engine, Duration position) {
    final PlayerEngineState value = engine.state.value;
    if (!value.isInitialized) return false;
    return value.position + const Duration(seconds: 3) >= position;
  }

  void _clearResumeGuard() {
    _resumeGuardPosition = Duration.zero;
    _resumeGuardUntil = null;
  }

  void _reinforcePlaybackSpeed(PlayerEngine engine, int generation) {
    unawaited(_reinforcePlaybackSpeedAfterStartup(engine, generation));
  }

  Future<void> _reinforcePlaybackSpeedAfterStartup(
    PlayerEngine engine,
    int generation,
  ) async {
    for (final Duration delay in _startupSpeedReapplyDelays) {
      await Future<void>.delayed(delay);
      if (generation != _playbackGeneration || _state.engine != engine) {
        return;
      }

      final double speed = engine.state.value.playbackSpeed
          .clamp(0.25, 3.0)
          .toDouble();
      if (speed == 1.0) continue;

      try {
        _diagnosticCommand('speed', 'startup.reapplySpeed', value: speed);
        await engine.setPlaybackSpeed(speed);
      } on Object {
        return;
      }
      _state = _state.copyWith();
      _updateMediaSession();
    }
  }

  bool _isOfflineLocalServer(MediaServer server) {
    if (server.id != 'offline') return false;
    return Uri.tryParse(server.url)?.scheme.toLowerCase() == 'file';
  }

  void _startOfflineStallWatch(
    MediaPlaybackItem item,
    MediaServer server,
    PlayerEngine engine,
    int generation,
  ) {
    _stopOfflineStallWatch();
    if (!_isOfflineLocalServer(server)) return;

    final int watchEpoch = _offlineStallWatchEpoch;
    _offlineStallObservedPosition = engine.state.value.position;
    _offlineStallObservedAt = DateTime.now();
    _offlineStallTimer = Timer.periodic(_offlineStallTick, (_) {
      if (watchEpoch != _offlineStallWatchEpoch ||
          generation != _playbackGeneration ||
          _state.engine != engine ||
          _state.item != item ||
          _state.server != server) {
        _stopOfflineStallWatch();
        return;
      }
      _checkOfflinePlaybackStall(item, server, engine, generation, watchEpoch);
    });
  }

  void _stopOfflineStallWatch() {
    _offlineStallWatchEpoch++;
    _offlineStallTimer?.cancel();
    _offlineStallTimer = null;
    _offlineStallRecoveryActive = false;
    _offlineStallObservedPosition = Duration.zero;
    _offlineStallObservedAt = null;
  }

  void _checkOfflinePlaybackStall(
    MediaPlaybackItem item,
    MediaServer server,
    PlayerEngine engine,
    int generation,
    int watchEpoch,
  ) {
    final DateTime now = DateTime.now();
    final PlayerEngineState value = engine.state.value;
    final DateTime observedAt = _offlineStallObservedAt ?? now;
    // Completion is decided before the stall state machine sees an inactive
    // backend. A raw completed flag at 1194/1246 is premature EOF and remains
    // recoverable; only a confirmed real end suppresses stall recovery.
    _evaluatePlaybackProgress(engine);
    final bool confirmedEnded = _state.confirmedEnded;
    final bool interactionInProgress =
        _offlineStallRecoveryActive ||
        _prematureEofRecoveryActive ||
        (value.isCompleted && !confirmedEnded) ||
        _state.loading ||
        _state.playPauseOperationInFlight ||
        _state.resumeStabilizing ||
        _seekInFlight ||
        _queuedSeekEngine == engine ||
        _settlingSeekEngine == engine;
    final OfflinePlaybackStallDecision decision = offlinePlaybackStallDecision(
      desiredPlaying: _state.desiredPlaying,
      isInitialized: value.isInitialized,
      isCompleted: confirmedEnded,
      hasError: value.hasError,
      interactionInProgress: interactionInProgress,
      isNearEnd: confirmedEnded,
      position: value.position,
      observedPosition: _offlineStallObservedPosition,
      stalledFor: now.difference(observedAt),
    );

    switch (decision) {
      case OfflinePlaybackStallDecision.progressed:
        _offlineKickUsed = false;
        _offlineStallObservedPosition = value.position;
        _offlineStallObservedAt = now;
        return;
      case OfflinePlaybackStallDecision.inactive:
        _offlineStallObservedPosition = value.position;
        _offlineStallObservedAt = now;
        return;
      case OfflinePlaybackStallDecision.waiting:
        _offlineStallObservedAt ??= now;
        return;
      case OfflinePlaybackStallDecision.recover:
        _offlineStallObservedPosition = value.position;
        _offlineStallObservedAt = now;
        unawaited(
          _kickOfflinePlayback(
            item,
            server,
            engine,
            generation,
            watchEpoch,
            value.position,
          ),
        );
        return;
    }
  }

  bool _isActiveOfflineStallRecovery(
    MediaPlaybackItem item,
    MediaServer server,
    PlayerEngine engine,
    int generation,
    int watchEpoch,
  ) {
    return watchEpoch == _offlineStallWatchEpoch &&
        generation == _playbackGeneration &&
        _state.item == item &&
        _state.server == server &&
        _state.engine == engine &&
        _state.desiredPlaying;
  }

  Future<void> _kickOfflinePlayback(
    MediaPlaybackItem item,
    MediaServer server,
    PlayerEngine engine,
    int generation,
    int watchEpoch,
    Duration stalledPosition,
  ) async {
    if (_offlineStallRecoveryActive ||
        !_isActiveOfflineStallRecovery(
          item,
          server,
          engine,
          generation,
          watchEpoch,
        )) {
      return;
    }
    if (_offlineKickUsed) {
      if (!_offlineReopenUsed) {
        _offlineReopenUsed = true;
        await retry();
      } else {
        _stopOfflineStallWatch();
        _state = _state.copyWith(
          error: const PlayerError(
            title: 'Offline playback stalled',
            message:
                'Retry playback. If it stops at the same point, repair the download.',
            canRetry: true,
          ),
        );
      }
      return;
    }
    _offlineKickUsed = true;
    _offlineStallRecoveryActive = true;
    final int manualSeekEpoch = _manualSeekEpoch;
    try {
      debugPrint(
        'Offline playback stalled at ${stalledPosition.inMilliseconds}ms; '
        'kicking the local player.',
      );
      _diagnosticCommand('pause', 'existing.offlineRecovery');
      await engine.pause().timeout(_engineCommandTimeout);
      await Future<void>.delayed(_offlineStallKickDelay);
      if (!_isActiveOfflineStallRecovery(
        item,
        server,
        engine,
        generation,
        watchEpoch,
      )) {
        return;
      }
      _diagnosticCommand('play', 'existing.offlineRecovery');
      await engine.play().timeout(_engineCommandTimeout);
      if (!_isActiveOfflineStallRecovery(
        item,
        server,
        engine,
        generation,
        watchEpoch,
      )) {
        return;
      }
      if (manualSeekEpoch == _manualSeekEpoch) {
        _state = _state.copyWith(resumeStabilizing: true);
        _startResumeStabilityWatch(engine, stalledPosition);
      }
    } on Object catch (error) {
      if (kDebugMode) {
        debugPrint('Offline playback kick failed: $error');
      }
    } finally {
      if (watchEpoch == _offlineStallWatchEpoch) {
        _offlineStallRecoveryActive = false;
      }
    }
  }

  Duration _resumePositionFor(PlayerEngine engine) {
    final Duration current = _currentPositionFor(engine);
    final Duration paused = _lastStablePausePosition;
    if (paused <= Duration.zero) return current;
    if (resumePositionNeedsCorrection(position: current, resumeFrom: paused)) {
      return paused;
    }
    return current > paused ? current : paused;
  }

  Future<void> _playForResume(PlayerEngine engine) async {
    if (engine is! BrowserResumeProbe) {
      return engine.play();
    }
    // HTMLMediaElement.play() can remain pending after WebKit discards
    // buffered media. Let a tap rejection reach the UI, but don't hold the
    // intent queue or prevent the progress check from running indefinitely.
    try {
      await engine.play().timeout(const Duration(milliseconds: 750));
    } on PlaybackNeedsTap {
      rethrow;
    } on Object {
      // The existing stability check can seek and reopen once if necessary.
    }
  }

  void _startResumeStabilityWatch(
    PlayerEngine engine,
    Duration resumePosition,
  ) {
    final int token = ++_resumeStabilizeEpoch;
    unawaited(_verifyResumeStability(engine, resumePosition, token));
  }

  bool _isActiveResumeWatch(PlayerEngine engine, int token) {
    return token == _resumeStabilizeEpoch &&
        _state.engine == engine &&
        _state.desiredPlaying;
  }

  Future<void> _verifyResumeStability(
    PlayerEngine engine,
    Duration resumePosition,
    int token,
  ) async {
    final bool stable = await _waitForResumeStability(
      engine,
      resumePosition,
      token,
    );
    if (stable) return;
    if (!_isActiveResumeWatch(engine, token)) return;

    try {
      await _seekEngineTo(
        engine,
        resumePosition,
        reason: 'Resume recovery seek',
      );
      if (_isActiveResumeWatch(engine, token) &&
          !engine.state.value.isPlaying) {
        _diagnosticCommand('play', 'existing.resumeRecovery');
        await _playForResume(engine);
      }
    } on Object catch (error) {
      if (kDebugMode) {
        debugPrint('Resume recovery seek ignored: $error');
      }
    }

    final bool recovered = await _waitForResumeStability(
      engine,
      resumePosition,
      token,
      recoveryTimeout: _resumeRecoverySettleTimeout,
    );
    if (recovered) return;
    if (!_isActiveResumeWatch(engine, token)) return;

    await _reopenForResumeRecovery(engine, resumePosition, token);
  }

  Future<bool> _waitForResumeStability(
    PlayerEngine engine,
    Duration resumePosition,
    int token, {
    Duration? recoveryTimeout,
  }) async {
    final DateTime startedAt = DateTime.now();
    while (_isActiveResumeWatch(engine, token)) {
      await Future<void>.delayed(_resumeStabilityTick);
      if (!_isActiveResumeWatch(engine, token)) return false;

      final PlayerEngineState value = engine.state.value;
      final Duration elapsed = DateTime.now().difference(startedAt);
      final Duration bufferedAhead = bufferedAheadForPosition(
        value.buffered,
        value.position,
      );
      final ResumeStabilityDecision decision = resumeStabilityDecision(
        desiredPlaying: _state.desiredPlaying,
        isInitialized: value.isInitialized,
        isBuffering: value.isBuffering,
        hasError: value.hasError,
        position: value.position,
        resumeFrom: resumePosition,
        bufferedAhead: bufferedAhead,
        elapsed: elapsed,
        normalTimeout: recoveryTimeout ?? const Duration(milliseconds: 2600),
        bufferedTimeout: recoveryTimeout ?? const Duration(milliseconds: 5200),
      );

      switch (decision) {
        case ResumeStabilityDecision.stable:
          if (_isActiveResumeWatch(engine, token)) {
            _state = _state.copyWith(resumeStabilizing: false);
            _updateMediaSession();
          }
          return true;
        case ResumeStabilityDecision.waiting:
          continue;
        case ResumeStabilityDecision.recover:
        case ResumeStabilityDecision.canceled:
          return false;
      }
    }
    return false;
  }

  Future<void> _reopenForResumeRecovery(
    PlayerEngine engine,
    Duration resumePosition,
    int token,
  ) async {
    if (!_isActiveResumeWatch(engine, token)) return;
    final MediaPlaybackItem? item = _state.item;
    final MediaServer? server = _state.server;
    final StreamQuality? quality = _state.quality;
    if (item == null || server == null || quality == null) {
      _state = _state.copyWith(resumeStabilizing: false);
      return;
    }

    final Duration position = _clampSeekPosition(
      resumePosition,
      engine.state.value.duration,
    );
    final double? aspectRatio = _safeAspectRatio(
      engine.state.value.aspectRatio,
    );
    await _open(
      item: item,
      server: server,
      quality: quality,
      position: position,
      autoplay: true,
      voiceover: _state.voiceover,
      subtitle: _state.subtitle,
      preserveAspectRatio: aspectRatio,
      respectDesiredPlaying: true,
    );
  }
}
