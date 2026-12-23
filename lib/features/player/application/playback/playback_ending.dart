part of '../playback_controller.dart';

// Grace period between an episode finishing and the manual next-episode button
// overlay appearing, so it eases in instead of popping up the instant the
// stream ends. Auto-play mode advances immediately (no overlay), so this only
// affects the button overlay.
const Duration _autoNextOverlayDelay = Duration(seconds: 2);

/// Decides that an episode ended and offers the next one.
extension _PlaybackEnding on PlaybackController {
  // Drives 85% auto-progress and end-of-stream auto-next directly off engine
  // state changes (~every 120ms) instead of the 5-second periodic saver, so a
  // seek to the end, a paused-on-completion backend, or one that snaps the final
  // position back to 0:00 can't make completion slip through the poll gap.
  void _watchPlaybackProgress(
    PlayerEngine engine,
    int generation,
    PlaybackAttempt? attempt,
    Duration openedAt,
  ) {
    late void Function() listener;
    listener = () {
      if (generation != _playbackGeneration ||
          !identical(_state.engine, engine)) {
        engine.removeListener(listener);
        return;
      }
      final PlayerEngineState playback = engine.state.value;
      if (_provenPlaybackRoute == null &&
          attempt != null &&
          engine.initialPositionSettled &&
          playback.isInitialized &&
          playback.hasVideoSurface &&
          playback.isPlaying &&
          !playback.isBuffering &&
          !playback.hasError &&
          playback.position >= openedAt + const Duration(seconds: 1)) {
        _startupDeadline = null;
        _provenPlaybackRoute = PlaybackRouteHint(
          backend: attempt.backend,
          direct: attempt.disableProxy,
        );
      }
      _engineStateEventEpoch++;
      _evaluatePlaybackProgress(engine);
      _maybeStartProgressiveSeekPreviews();
    };
    engine.addListener(listener);
    _evaluatePlaybackProgress(engine);
    _maybeStartProgressiveSeekPreviews();
  }

  PlaybackEndEvaluation _playbackEndEvaluation(PlayerEngine engine) {
    final PlayerEngineState es = engine.state.value;
    final MediaServer? server = _state.server;
    final PlaybackMediaKind mediaKind = _mediaKindForCurrentSource();
    final bool isOffline = server != null && _isOfflineLocalServer(server);
    return evaluatePlaybackEnd(
      backendCompleted: es.isCompleted,
      durationIsAuthoritative: _durationEvidence.isAuthoritative(
        isOffline: isOffline,
        mediaKind: mediaKind,
      ),
      mediaKind: mediaKind,
      position: es.position,
      maxObservedPosition: _maxObservedPosition,
      duration: _durationEvidence.maximum,
      watchedFraction: _watchedFraction,
    );
  }

  String _playbackEndSourceLabel() {
    final MediaServer? server = _state.server;
    final bool offline = server != null && _isOfflineLocalServer(server);
    final StreamQuality? quality = _state.quality;
    final String url = server == null
        ? ''
        : quality == null || quality.isAuto || quality.url.isEmpty
        ? server.url
        : quality.url;
    final StreamType type = server == null
        ? StreamType.unknown
        : _streamTypeForUrl(url, server.streamType);
    final String kind = switch (type) {
      StreamType.hls => 'hls',
      StreamType.dash => 'dash',
      _ => 'direct',
    };
    return '${offline ? 'offline' : 'online'}-$kind';
  }

  void _logPlaybackEnd(PlayerEngine engine, PlaybackEndEvaluation evaluation) {
    final int? durationSeconds = evaluation.authoritativeDuration?.inSeconds;
    final int? remainingSeconds = durationSeconds == null
        ? null
        : (durationSeconds - evaluation.observedPosition.inSeconds)
              .clamp(0, durationSeconds)
              .toInt();
    debugPrint(
      'PlaybackEnd: source=${_playbackEndSourceLabel()} '
      'backendCompleted=${engine.state.value.isCompleted} '
      'position=${engine.state.value.position.inSeconds}s '
      'maxObserved=${_maxObservedPosition.inSeconds}s '
      'duration=${durationSeconds == null ? 'unknown' : '${durationSeconds}s'} '
      'remaining=${remainingSeconds == null ? 'unknown' : '${remainingSeconds}s'} '
      'decision=${evaluation.decision.name}',
    );
  }

  void _invalidateConfirmedEnd(String reason) {
    final bool hadEndState =
        _reachedNearEnd || _state.confirmedEnded || _state.autoNextVisible;
    _reachedNearEnd = false;
    _autoNextOverlayTimer?.cancel();
    _autoNextOverlayTimer = null;
    if (_state.confirmedEnded || _state.autoNextVisible) {
      _state = _state.copyWith(confirmedEnded: false, autoNextVisible: false);
    }
    if (hadEndState) {
      debugPrint('[DEBUG] auto-next: confirmed end invalidated ($reason)');
    }
  }

  void _handlePrematureBackendEof(
    PlayerEngine engine,
    PlaybackEndEvaluation evaluation,
  ) {
    _invalidateConfirmedEnd(evaluation.decision.name);
    if (_manualSeekOwnsBackendEof(engine)) {
      _handleManualSeekBackendEof(engine, evaluation);
      return;
    }
    if (_manualSeekRejectedBackendEofEpoch == _manualSeekEpoch) {
      // The bounded manual-seek quarantine already classified this still-
      // latched END as stale. Do not turn it into a target rollback or source
      // reopen. A cleared backend END, a newer seek, or strict final-position
      // evidence re-arms the normal completion path.
      return;
    }
    if (_prematureEofRecoveryActive || _prematureEofRecoveryAttempts >= 1) {
      return;
    }
    unawaited(_recoverPrematureBackendEof(engine, evaluation));
  }

  void _handleManualSeekBackendEof(
    PlayerEngine engine,
    PlaybackEndEvaluation evaluation,
  ) {
    // Native END may remain asserted while a seek is pending or settling. It is
    // deliberately non-actionable: the requested target stays authoritative,
    // and no fallback seek, source reopen, or origin rollback is permitted.
    final String phase = _manualSeekOperationActive || _seekInFlight
        ? 'inFlight'
        : _settlingSeekEngine == engine
        ? 'settling'
        : 'quarantine';
    final String logKey =
        '$_manualSeekEpoch|$phase|${evaluation.decision.name}';
    if (kDebugMode && logKey != _lastManualSeekEofLogKey) {
      _lastManualSeekEofLogKey = logKey;
      debugPrint(
        'SeekEOF: epoch=$_manualSeekEpoch state=$phase '
        'target=${_manualSeekEofTarget?.inSeconds}s '
        'backendEnd=${engine.state.value.isCompleted} action=suppress '
        'decision=${evaluation.decision.name}',
      );
    }
    if (_state.confirmedEnded || _state.autoNextVisible) {
      _state = _state.copyWith(confirmedEnded: false, autoNextVisible: false);
    }
  }

  bool _manualSeekHasPostSettleEndEvidence(PlayerEngine engine) {
    final int? settledAfter = _manualSeekSettledAfterEngineEvent;
    return identical(_state.engine, engine) &&
        _manualSeekEofEpoch == _manualSeekEpoch &&
        settledAfter != null &&
        _engineStateEventEpoch > settledAfter;
  }

  bool _isCurrentEofRecovery(
    PlayerEngine engine,
    int generation,
    int manualSeekEpoch,
  ) {
    return generation == _playbackGeneration &&
        manualSeekEpoch == _manualSeekEpoch &&
        identical(_state.engine, engine) &&
        _state.desiredPlaying;
  }

  Future<void> _recoverPrematureBackendEof(
    PlayerEngine engine,
    PlaybackEndEvaluation evaluation,
  ) async {
    if (_prematureEofRecoveryActive ||
        !identical(_state.engine, engine) ||
        !_state.desiredPlaying) {
      return;
    }
    _prematureEofRecoveryActive = true;
    final int generation = _playbackGeneration;
    final int manualSeekEpoch = _manualSeekEpoch;
    _prematureEofRecoveryAttempts = 1;
    // Re-assert the last authoritative position exactly. Recovery must never
    // move playback behind the user's latest target (the old target-minus-
    // several-seconds fallback looked like a seek rollback in real playback).
    final Duration resumeAt = evaluation.observedPosition;
    bool recoveryOperationFailed = false;
    _logPlaybackEnd(engine, evaluation);
    try {
      _diagnosticCommand('pause', 'existing.prematureEofRecovery');
      await engine.pause();
      if (!_isCurrentEofRecovery(engine, generation, manualSeekEpoch)) return;
      _diagnosticCommand(
        'seek',
        'existing.prematureEofRecovery',
        value: resumeAt.inMilliseconds,
      );
      await engine.seekTo(resumeAt);
      if (!_isCurrentEofRecovery(engine, generation, manualSeekEpoch)) return;
      _diagnosticCommand('play', 'existing.prematureEofRecovery');
      await engine.play();
      if (_isCurrentEofRecovery(engine, generation, manualSeekEpoch)) {
        _state = _state.copyWith(
          desiredPlaying: true,
          clearError: true,
          confirmedEnded: false,
          autoNextVisible: false,
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 700));
    } on Object catch (error) {
      recoveryOperationFailed = true;
      if (kDebugMode) {
        debugPrint(
          'PlaybackRecovery: reason=premature-eof attempt=1/1 '
          'resume=${resumeAt.inSeconds}s success=false '
          'error=${error.runtimeType}',
        );
      }
    } finally {
      if (generation == _playbackGeneration &&
          identical(_state.engine, engine)) {
        _prematureEofRecoveryActive = false;
        final bool stillCurrentSeek = manualSeekEpoch == _manualSeekEpoch;
        final PlayerEngineState value = engine.state.value;
        if (stillCurrentSeek && !recoveryOperationFailed && !value.hasError) {
          debugPrint(
            'PlaybackRecovery: reason=premature-eof attempt=1/1 '
            'resume=${resumeAt.inSeconds}s success=${!value.isCompleted}',
          );
        }
        if (stillCurrentSeek && !value.isCompleted && !value.hasError) {
          _prematureEofRecoveryNeedsProgressFrom = evaluation.observedPosition;
        }
        if (_queuedSeekTarget != null) {
          unawaited(_flushInteractiveSeek());
        } else if (!stillCurrentSeek && value.isCompleted) {
          _evaluatePlaybackProgress(engine);
        }
      }
    }
  }

  void _evaluatePlaybackProgress(PlayerEngine engine) {
    final MediaPlaybackItem? item = _state.item;
    if (item == null || item.ignoreProgress) return;
    final PlayerEngineState es = engine.state.value;
    if (!es.isInitialized) return;

    _trackMaxObservedPosition(engine);
    final PlaybackEndEvaluation end = _playbackEndEvaluation(engine);
    _expireManualSeekEofQuarantineIfDue(engine, end);
    // (1) Auto-progress: mark the episode watched the instant playback crosses
    // 85%, independent of ever reaching the very end. This is what makes the
    // watched mark + AniList sync fire mid-playback instead of only on exit.
    if (end.watchedThresholdReached && !_autoProgressMarked) {
      _autoProgressMarked = true;
      debugPrint(
        '[DEBUG] auto-progress: 85% reached at '
        '${end.observedPosition.inSeconds}s/'
        '${end.authoritativeDuration?.inSeconds}s -> marking watched',
      );
      if (!_suppressGuestGlobalControl) {
        try {
          _prepareNextEpisodeHandler?.call();
        } on Object catch (error) {
          debugPrint(
            'OnlineNext: preparation callback failed: ${error.runtimeType}',
          );
        }
      }
      unawaited(_saveProgress(item, engine));
    }

    // (2) End-of-stream latch: the moment the backend reports completion (or the
    // position crosses into the final seconds) persist the episode as watched so
    // a seek-to-end or a 0:00 position-snap can never hide completion. The
    // completion signal is validated against real progress so a premature EOF on
    // a bad/reloaded stream can't latch the end minutes early.
    if (_manualSeekOwnsBackendEof(engine)) {
      if (end.confirmedEnded && _manualSeekHasPostSettleEndEvidence(engine)) {
        // This is a later backend event after the accepted seek settled. The
        // native engine or strict position oracle has re-armed completion, so
        // end evaluation may now proceed normally.
        _resetManualSeekEofWindow();
      } else if (es.isCompleted || end.confirmedEnded) {
        _handleManualSeekBackendEof(engine, end);
        return;
      }
    }
    if ((end.decision == PlaybackEndDecision.prematureBackendEof ||
            end.decision == PlaybackEndDecision.durationUnreliable) &&
        es.isCompleted) {
      _handlePrematureBackendEof(engine, end);
      return;
    }
    if (end.confirmedEnded && !_reachedNearEnd) {
      _reachedNearEnd = true;
      _prematureEofRecoveryAttempts = 0;
      _state = _state.copyWith(confirmedEnded: true);
      _logPlaybackEnd(engine, end);
      debugPrint(
        '[DEBUG] auto-next: end latched (isCompleted=${es.isCompleted} '
        'pos=${es.position.inSeconds}s max=${_maxObservedPosition.inSeconds}s '
        'dur=${end.authoritativeDuration?.inSeconds}s)',
      );
      unawaited(_saveProgress(item, engine));
    }

    // (3) Surface the auto-next overlay using the configured thresholds.
    _evaluateAutoNextOverlay(engine);
  }

  // Shows / hides the auto-next overlay based on the current settings and how
  // close playback is to the end. Shared by the engine listener and the
  // periodic saver so both paths stay in lockstep.
  void _evaluateAutoNextOverlay(PlayerEngine engine) {
    final MediaPlaybackItem? item = _state.item;
    if (item == null || item.ignoreProgress) return;
    if (_suppressGuestGlobalControl) {
      _autoNextOverlayTimer?.cancel();
      _autoNextOverlayTimer = null;
      if (_state.autoNextVisible) {
        _state = _state.copyWith(autoNextVisible: false);
      }
      return;
    }
    final PlayerSettings settings =
        _ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    final bool showNextOverlay =
        settings.autoplayNext || settings.showNextEpisodeButton;
    if (showNextOverlay && !_state.autoNextVisible && !_autoNextDismissed) {
      final bool shouldShow = _state.confirmedEnded && _reachedNearEnd;
      if (shouldShow) {
        debugPrint('AutoNext: confirmedEnd=true overlay=eligible');
        debugPrint(
          '[DEBUG] auto-next: trigger reached (confirmed=true '
          'autoplay=${settings.autoplayNext})',
        );
        if (settings.autoplayNext) {
          // Auto-play advances on its own 5s timer (no visible overlay), so
          // Surface the state immediately because there is nothing to ease in.
          _showAutoNextOverlay();
        } else {
          // Button mode: let the ending breathe, then ease the overlay in.
          _scheduleAutoNextOverlay();
        }
      } else {
        // The end condition no longer holds (e.g. the user sought back before
        // the delayed overlay appeared). Drop the pending appearance.
        _autoNextOverlayTimer?.cancel();
        _autoNextOverlayTimer = null;
      }
    } else if (!showNextOverlay) {
      _autoNextOverlayTimer?.cancel();
      _autoNextOverlayTimer = null;
      if (_state.autoNextVisible) {
        _state = _state.copyWith(autoNextVisible: false);
      }
    }
  }

  // Surfaces the auto-next overlay now, unless it was already dismissed for this
  // episode. Clears any pending delayed appearance.
  void _showAutoNextOverlay() {
    _autoNextOverlayTimer?.cancel();
    _autoNextOverlayTimer = null;
    if (_suppressGuestGlobalControl ||
        _autoNextDismissed ||
        _state.autoNextVisible ||
        !_state.confirmedEnded) {
      return;
    }
    debugPrint('[DEBUG] auto-next: overlay shown');
    _state = _state.copyWith(autoNextVisible: true);
  }

  // Surfaces the auto-next overlay after [_autoNextOverlayDelay]. Idempotent:
  // repeated calls while the timer is pending (every engine tick) are no-ops.
  void _scheduleAutoNextOverlay() {
    if (_suppressGuestGlobalControl ||
        _autoNextOverlayTimer != null ||
        _autoNextDismissed ||
        _state.autoNextVisible ||
        !_state.confirmedEnded) {
      return;
    }
    final int generation = _playbackGeneration;
    _autoNextOverlayTimer = Timer(_autoNextOverlayDelay, () {
      _autoNextOverlayTimer = null;
      if (generation != _playbackGeneration || !_state.confirmedEnded) return;
      _showAutoNextOverlay();
    });
  }
}
