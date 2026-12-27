part of '../playback_controller.dart';

const Duration _seekSettleTick = Duration(milliseconds: 80);
const Duration _seekSettleMinHold = Duration(milliseconds: 700);
const Duration _seekSettleTimeout = Duration(seconds: 12);
const Duration _seekSettleTolerance = Duration(milliseconds: 1200);
const Duration _seekSettleForwardTolerance = Duration(milliseconds: 2500);
const Duration _manualSeekEofQuarantine = Duration(milliseconds: 700);
const Duration _engineSeekTimeout = Duration(seconds: 30);

/// Sends seeks to the engine and tells a real end from one that a seek caused.
extension _PlaybackSeeking on PlaybackController {
  void _notePausedResumeTarget(PlayerEngine engine, Duration target) {
    if (_state.desiredPlaying || engine.state.value.isPlaying) return;
    _lastStablePausePosition = target;
  }

  // A user-selected target is intent, not end-of-stream evidence. Completion
  // remains disarmed until the native seek settles and a later engine event
  // reports a credible strict end.
  void _noteManualSeekTarget(Duration target, Duration duration) {
    _durationEvidence.observe(duration);
    _invalidateConfirmedEnd('manual seek target accepted');
    // A backward seek starts a new completion-evidence window. Progress from
    // before the seek must not validate a stale completed callback afterward.
    if (_maxObservedPosition > target) _maxObservedPosition = target;
  }

  Duration _seekBaseFor(PlayerEngine engine) {
    if (_queuedSeekEngine == engine && _queuedSeekTarget != null) {
      return _queuedSeekTarget!;
    }
    if (_settlingSeekEngine == engine && _settlingSeekTarget != null) {
      return _settlingSeekTarget!;
    }
    return engine.state.value.position;
  }

  Duration _currentPositionFor(PlayerEngine? engine) {
    if (engine == null) return Duration.zero;
    if (_queuedSeekEngine == engine && _queuedSeekTarget != null) {
      return _queuedSeekTarget!;
    }
    if (_settlingSeekEngine == engine && _settlingSeekTarget != null) {
      return _settlingSeekTarget!;
    }
    return engine.state.value.position;
  }

  /// Where another source goes on. A video that has not started counts from
  /// where it was meant to start.
  Duration _positionToKeep(PlayerEngine? current) {
    final PlayerEngineState? value = current?.state.value;
    final bool started =
        value != null &&
        (value.position > Duration.zero || value.duration > Duration.zero);
    return started ? _currentPositionFor(current) : _retryPosition;
  }

  Duration _clampSeekPosition(Duration position, Duration duration) {
    if (position < Duration.zero) return Duration.zero;
    if (duration > Duration.zero && position > duration) return duration;
    return position;
  }

  Future<bool> _seekEngineTo(
    PlayerEngine engine,
    Duration target, {
    String reason = 'seek',
  }) async {
    PlayerDiagnostics.instance.record('controller.seek', {
      'reason': reason,
      'targetMs': target.inMilliseconds,
    });
    try {
      await engine.seekTo(target).timeout(_engineSeekTimeout);
      return true;
    } on TimeoutException catch (error) {
      if (kDebugMode) {
        debugPrint(
          '$reason timed out after ${_engineSeekTimeout.inSeconds}s '
          '(target=${target.inMilliseconds}ms): $error',
        );
      }
      return false;
    }
  }

  void _queueInteractiveSeek(
    PlayerEngine engine,
    Duration target, {
    required Duration delay,
    bool remote = false,
  }) {
    _completePartySeek(false);
    final sink = _syncSink;
    if (sink != null || remote) {
      final confirmation = _partySeek = Completer<bool>();
      lastPartySeekConfirmed = false;
      if (!remote && sink != null) {
        unawaited(
          confirmation.future.then((ok) {
            if (ok &&
                _ref.mounted &&
                _state.engine == engine &&
                _syncSink == sink &&
                _partySeek == null) {
              sink.onHostSeek(
                engine.state.value.position,
                currentPlaybackSpeed,
                _state.desiredPlaying,
              );
            }
          }),
        );
      }
    }
    _beginManualSeekEofWindow(engine, target);
    if (engine is BrowserResumeProbe &&
        _state.resumeStabilizing &&
        _state.desiredPlaying) {
      _startResumeStabilityWatch(engine, target);
    }
    _cancelSeekSettle(clearPreview: false);
    _queuedSeekEngine = engine;
    _queuedSeekTarget = target;
    _interactiveSeekTimer?.cancel();
    _setSeekPreview(engine, target);

    if (delay <= Duration.zero) {
      unawaited(_flushInteractiveSeek());
      return;
    }

    _interactiveSeekTimer = Timer(
      delay,
      () => unawaited(_flushInteractiveSeek()),
    );
  }

  Future<void> _flushInteractiveSeek() async {
    if (_seekInFlight || _prematureEofRecoveryActive) return;
    final PlayerEngine? engine = _queuedSeekEngine;
    final Duration? target = _queuedSeekTarget;
    if (engine == null || target == null || _state.engine != engine) {
      _clearInteractiveSeek();
      return;
    }

    _interactiveSeekTimer?.cancel();
    _interactiveSeekTimer = null;
    _queuedSeekTarget = null;
    _seekInFlight = true;
    final int manualSeekEpoch = _manualSeekEpoch;
    final Duration from = engine.state.value.position;
    bool seekCompleted = false;

    try {
      seekCompleted = await _seekEngineTo(
        engine,
        target,
        reason: 'Interactive seek',
      );
    } on Object {
      // Keep rapid seek gestures from surfacing as uncaught async errors if
      // the native player rejects a stale target during stream transitions.
    } finally {
      _seekInFlight = false;
      if (manualSeekEpoch == _manualSeekEpoch) {
        _manualSeekOperationActive = false;
      }
      if (_queuedSeekTarget != null) {
        unawaited(_flushInteractiveSeek());
      } else if (_state.engine == engine) {
        _queuedSeekEngine = null;
        if (seekCompleted) {
          _noteManualSeekTarget(target, engine.state.value.duration);
          _beginSeekSettle(engine, target, from: from);
          if (engine.state.value.isCompleted) {
            _evaluatePlaybackProgress(engine);
          }
        } else {
          _completePartySeek(false);
          _cancelSeekSettle(clearPreview: true);
          _resetManualSeekEofWindow();
        }
      } else if (_queuedSeekEngine == engine) {
        _clearInteractiveSeek();
      }
    }
  }

  void _beginSeekSettle(
    PlayerEngine engine,
    Duration target, {
    required Duration from,
  }) {
    _cancelSeekSettle(clearPreview: false);
    if (_state.engine != engine) return;
    _settlingSeekEngine = engine;
    _settlingSeekTarget = target;
    _settlingSeekFrom = from;
    final DateTime now = DateTime.now();
    _settlingSeekUntil = now.add(_seekSettleTimeout);
    _settlingSeekEarliestClear = now.add(_seekSettleMinHold);
    _setSeekPreview(engine, target, preserveBufferedEnd: true);
    _settleSeekPreview();
    _seekSettleTimer = Timer.periodic(
      _seekSettleTick,
      (_) => _settleSeekPreview(),
    );
  }

  void _beginManualSeekEofWindow(PlayerEngine engine, Duration target) {
    if (!identical(_state.engine, engine)) return;
    _resetManualSeekEofWindow();
    _manualSeekEpoch++;
    _manualSeekEofEpoch = _manualSeekEpoch;
    _manualSeekEofTarget = target;
    _manualSeekSettledAfterEngineEvent = null;
    _manualSeekOperationActive = true;
    _manualSeekRejectedBackendEofEpoch = null;
    _lastManualSeekEofLogKey = null;
    _prematureEofRecoveryAttempts = 0;
    _prematureEofRecoveryNeedsProgressFrom = null;

    _invalidateConfirmedEnd('manual seek started');
    if (_maxObservedPosition > target) {
      _maxObservedPosition = target;
    }
  }

  bool _manualSeekOwnsBackendEof(PlayerEngine engine) {
    final DateTime? quarantineUntil = _manualSeekEofQuarantineUntil;
    final bool quarantineActive =
        quarantineUntil != null && DateTime.now().isBefore(quarantineUntil);
    return identical(_state.engine, engine) &&
        _manualSeekEofEpoch == _manualSeekEpoch &&
        (_manualSeekOperationActive ||
            _seekInFlight ||
            (_queuedSeekEngine == engine && _queuedSeekTarget != null) ||
            _settlingSeekEngine == engine ||
            quarantineActive);
  }

  void _resetManualSeekEofWindow({bool clearRejectedBackendEof = true}) {
    _manualSeekEofQuarantineTimer?.cancel();
    _manualSeekEofQuarantineTimer = null;
    _manualSeekEofEpoch = null;
    _manualSeekEofTarget = null;
    _manualSeekSettledAfterEngineEvent = null;
    _manualSeekEofQuarantineUntil = null;
    _manualSeekOperationActive = false;
    _lastManualSeekEofLogKey = null;
    if (clearRejectedBackendEof) {
      _manualSeekRejectedBackendEofEpoch = null;
    }
  }

  void _settleSeekPreview() {
    final PlayerEngine? engine = _settlingSeekEngine;
    final Duration? target = _settlingSeekTarget;
    final Duration? from = _settlingSeekFrom;
    final DateTime? until = _settlingSeekUntil;
    final DateTime? earliestClear = _settlingSeekEarliestClear;
    if (engine == null || target == null || until == null) {
      _cancelSeekSettle(clearPreview: false);
      return;
    }
    if (_state.engine != engine) {
      _completePartySeek(false);
      _cancelSeekSettle(clearPreview: true);
      return;
    }
    if (_seekInFlight || _queuedSeekTarget != null) {
      return;
    }

    final DateTime now = DateTime.now();
    final Duration position = engine.state.value.position;
    final bool settled = _isSeekSettled(position, target, from: from);
    final bool timedOut = now.isAfter(until);
    final bool heldLongEnough =
        earliestClear == null || !now.isBefore(earliestClear);
    final bool liveTargetBuffered = _bufferedEndFor(engine, target) != null;
    final bool hasRememberedBuffer = _state.seekPreviewBufferedEnd != null;
    final bool nativeStillBuffering =
        engine.state.value.isBuffering && !liveTargetBuffered;
    final bool canClearRememberedBuffer =
        !hasRememberedBuffer || !nativeStillBuffering;

    // Confirm the actual position independently of playback readiness.
    // The room buffer monitor handles waiting for media at that position.
    if (settled || timedOut) _completePartySeek(settled);
    if (timedOut && !settled) {
      if (kDebugMode) {
        debugPrint(
          'Seek did not settle at ${target.inMilliseconds}ms after '
          '${_seekSettleTimeout.inSeconds}s; '
          'actual=${position.inMilliseconds}ms.',
        );
      }
      _cancelSeekSettle(clearPreview: true);
      if (engine.state.value.isCompleted) {
        _armManualSeekEofQuarantine(engine, delay: Duration.zero);
      } else {
        _resetManualSeekEofWindow();
      }
      return;
    }

    if (!timedOut &&
        (!settled || !heldLongEnough || !canClearRememberedBuffer)) {
      return;
    }

    if (!engine.state.value.isCompleted) {
      _resetManualSeekEofWindow();
      debugPrint(
        'SeekEOF: epoch=$_manualSeekEpoch state=settled '
        'backendEnd=false action=quarantine-ended',
      );
    } else {
      // A target near duration is not proof of EOF. Only a later engine event
      // or the bounded quarantine deadline may confirm completion after this
      // seek has actually settled.
      _armManualSeekEofQuarantine(engine);
    }

    final bool shouldClear = _state.seekPreviewPosition == target;
    _cancelSeekSettle(clearPreview: false);
    if (shouldClear && _state.engine == engine) {
      _state = _state.copyWith(clearSeekPreviewPosition: true);
    }
    if (!engine.state.value.isCompleted && _state.engine == engine) {
      _evaluatePlaybackProgress(engine);
    }
  }

  void _armManualSeekEofQuarantine(
    PlayerEngine engine, {
    Duration delay = _manualSeekEofQuarantine,
  }) {
    if (!identical(_state.engine, engine) ||
        _manualSeekEofEpoch != _manualSeekEpoch) {
      return;
    }
    final int generation = _playbackGeneration;
    final int manualSeekEpoch = _manualSeekEpoch;
    _manualSeekOperationActive = false;
    _manualSeekSettledAfterEngineEvent = _engineStateEventEpoch;
    _manualSeekEofQuarantineUntil = DateTime.now().add(delay);
    _manualSeekEofQuarantineTimer?.cancel();
    debugPrint(
      'SeekEOF: epoch=$manualSeekEpoch state=settled '
      'target=${_manualSeekEofTarget?.inSeconds}s '
      'backendEnd=${engine.state.value.isCompleted} '
      'action=quarantine-start',
    );
    _manualSeekEofQuarantineTimer = Timer(delay, () {
      if (generation != _playbackGeneration ||
          manualSeekEpoch != _manualSeekEpoch ||
          !identical(_state.engine, engine)) {
        return;
      }
      _evaluatePlaybackProgress(engine);
    });
  }

  void _expireManualSeekEofQuarantineIfDue(
    PlayerEngine engine,
    PlaybackEndEvaluation evaluation,
  ) {
    final DateTime? until = _manualSeekEofQuarantineUntil;
    if (_manualSeekEofEpoch != _manualSeekEpoch ||
        until == null ||
        DateTime.now().isBefore(until)) {
      return;
    }
    final int manualSeekEpoch = _manualSeekEpoch;
    final Duration? target = _manualSeekEofTarget;
    final bool rejectedStaleBackendEof =
        engine.state.value.isCompleted && !evaluation.confirmedEnded;
    _resetManualSeekEofWindow(clearRejectedBackendEof: false);
    _manualSeekRejectedBackendEofEpoch = rejectedStaleBackendEof
        ? manualSeekEpoch
        : null;
    debugPrint(
      'SeekEOF: epoch=$manualSeekEpoch state=settled '
      'target=${target?.inSeconds}s action=quarantine-ended '
      'decision=${evaluation.decision.name}',
    );
  }

  bool _isSeekSettled(
    Duration position,
    Duration target, {
    required Duration? from,
  }) {
    return seekHasSettled(
      position: position,
      target: target,
      from: from,
      tolerance: _seekSettleTolerance,
      forwardTolerance: _seekSettleForwardTolerance,
    );
  }

  void _cancelSeekSettle({required bool clearPreview}) {
    _seekSettleTimer?.cancel();
    _seekSettleTimer = null;
    _settlingSeekEngine = null;
    _settlingSeekTarget = null;
    _settlingSeekFrom = null;
    _settlingSeekUntil = null;
    _settlingSeekEarliestClear = null;
    if (clearPreview && _state.seekPreviewPosition != null) {
      _state = _state.copyWith(clearSeekPreviewPosition: true);
    }
  }

  void _clearInteractiveSeek() {
    _completePartySeek(false);
    _interactiveSeekTimer?.cancel();
    _interactiveSeekTimer = null;
    _cancelSeekSettle(clearPreview: false);
    _queuedSeekEngine = null;
    _queuedSeekTarget = null;
    _seekInFlight = false;
    _resetManualSeekEofWindow();
    if (_state.seekPreviewPosition != null) {
      _state = _state.copyWith(clearSeekPreviewPosition: true);
    }
  }
}
