part of '../player_page.dart';

const Duration _spaceHoldSpeedDelay = Duration(milliseconds: 260);

/// Keys, media buttons and the remote of a TV.
extension _PlayerKeyboard on _PlayerPageState {
  bool _isPlayerShortcutKey(LogicalKeyboardKey key) {
    if (_usesSystemVolumeOnly &&
        (key == LogicalKeyboardKey.arrowUp ||
            key == LogicalKeyboardKey.arrowDown ||
            key == LogicalKeyboardKey.keyM)) {
      return false;
    }
    return key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.keyM ||
        key == LogicalKeyboardKey.keyC ||
        key == LogicalKeyboardKey.keyD ||
        key == LogicalKeyboardKey.keyP ||
        key == LogicalKeyboardKey.keyV ||
        key == LogicalKeyboardKey.keyZ ||
        key == LogicalKeyboardKey.keyE ||
        key == LogicalKeyboardKey.keyQ ||
        key == LogicalKeyboardKey.keyF ||
        key == LogicalKeyboardKey.escape;
  }

  bool _isEditableTextFocused() {
    final BuildContext? focusContext =
        FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    return focusContext.widget is EditableText ||
        focusContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  void _handleTrailerFullscreenShortcut() {
    if (!_acceptTrailerShortcut(ref.read(playbackControllerProvider))) return;
    _toggleFullscreen();
  }

  void _handleTrailerEscapeShortcut() {
    if (!_acceptTrailerShortcut(
      ref.read(playbackControllerProvider),
      escape: true,
    )) {
      return;
    }
    if (_isFullscreen) {
      unawaited(_setFullscreen(false));
    } else {
      _handleEscape();
    }
  }

  bool _acceptTrailerShortcut(PlaybackState state, {bool escape = false}) {
    if (!_isYoutubeTrailerPlayback(state, widget.item)) return false;
    final DateTime now = DateTime.now();
    final DateTime? last = escape
        ? _lastTrailerEscapeShortcutAt
        : _lastTrailerFullscreenShortcutAt;
    if (last != null &&
        now.difference(last) < const Duration(milliseconds: 250)) {
      return false;
    }
    if (escape) {
      _lastTrailerEscapeShortcutAt = now;
    } else {
      _lastTrailerFullscreenShortcutAt = now;
    }
    return true;
  }

  // Escape priority: leave the Windows mini-player first, then drop out of
  // fullscreen, and only exit the player entirely when neither applies.
  void _handleEscape() {
    if (_inPipMode) {
      unawaited(_exitWindowPip());
      return;
    }
    // While the stream is still loading there is nothing to drop fullscreen out
    // to. Back must exit the player directly instead of being swallowed.
    final bool engineReady =
        ref.read(playbackControllerProvider).engine?.value.isInitialized ??
        false;
    if ((_isFullscreen || _pendingFullscreenTarget == true) && engineReady) {
      unawaited(_setFullscreen(false));
      return;
    }
    _goBack();
  }

  void _cancelSpaceHold({required bool restoreSpeed}) {
    _spaceHoldTimer?.cancel();
    _spaceHoldTimer = null;
    _spacePressed = false;
    final bool wasTemporarySpeed = _spaceTemporarySpeedActive;
    _spaceTemporarySpeedActive = false;
    if (restoreSpeed && wasTemporarySpeed) {
      unawaited(
        _ignorePlayerTeardownErrors(_playbackNotifier.endTemporarySpeed()),
      );
    }
  }

  KeyEventResult _handleSpaceKeyEvent(
    KeyEvent event,
    PlaybackController notifier,
  ) {
    if (event is KeyRepeatEvent) {
      return KeyEventResult.handled;
    }

    if (event is KeyDownEvent) {
      if (_spacePressed) return KeyEventResult.handled;
      _spacePressed = true;
      _spaceTemporarySpeedActive = false;
      _spaceHoldTimer?.cancel();
      _spaceHoldTimer = Timer(_spaceHoldSpeedDelay, () {
        if (!mounted || !_spacePressed) return;
        // Mark the hold synchronously: once the hold timer fires this press is a
        // speed-hold, not a tap. beginTemporarySpeed() is async, so a KeyUp that
        // races it must still see the flag set or it would treat the release as
        // a tap and toggle play (pausing). If the boost can't start (e.g. a
        // speed-locked guest) or the key is already released, undo it.
        _spaceTemporarySpeedActive = true;
        unawaited(
          notifier.beginTemporarySpeed().then((bool started) {
            if (!started) {
              _spaceTemporarySpeedActive = false;
              return;
            }
            if (!mounted || !_spacePressed) {
              _spaceTemporarySpeedActive = false;
              unawaited(notifier.endTemporarySpeed());
            }
          }),
        );
      });
      return KeyEventResult.handled;
    }

    if (event is KeyUpEvent) {
      final bool wasTemporarySpeed = _spaceTemporarySpeedActive;
      _cancelSpaceHold(restoreSpeed: wasTemporarySpeed);
      if (!wasTemporarySpeed) {
        unawaited(notifier.togglePlay());
      }
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  KeyEventResult _handlePlayerKeyEvent(
    KeyEvent event,
    PlaybackState state,
    PlayerSettings settings,
  ) {
    if (event is! KeyDownEvent &&
        event is! KeyRepeatEvent &&
        event is! KeyUpEvent) {
      return KeyEventResult.ignored;
    }

    final LogicalKeyboardKey key = event.logicalKey;
    // On the recovery overlay, leave D-pad, space and OK to its buttons.
    // A global seek must never consume navigation or start a failed engine.
    if (state.error != null && key != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyD) {
      return handlePlayerDiagnosticKeyEvent(
        event,
        enabled: settings.diagnosticsEnabled,
      );
    }
    // The small window has no room for a menu.
    if (_inWindowPip &&
        (key == LogicalKeyboardKey.keyE || key == LogicalKeyboardKey.keyQ)) {
      return KeyEventResult.handled;
    }
    final PlaybackController notifier = ref.read(
      playbackControllerProvider.notifier,
    );

    if (_isTv) {
      // D-pad centre / OK toggles play & pause from the video surface. If a
      // chrome control owns focus, leave activation to that control.
      if (key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter ||
          key == LogicalKeyboardKey.gameButtonA) {
        if (state.controlsVisible &&
            !state.locked &&
            FocusManager.instance.primaryFocus != _playerFocusNode) {
          return KeyEventResult.ignored;
        }
        if (event is! KeyDownEvent) return KeyEventResult.handled;
        unawaited(notifier.togglePlay());
        return KeyEventResult.handled;
      }
      final bool controlsVisible = state.controlsVisible && !state.locked;
      final bool isPlaying =
          state.desiredPlaying ||
          (state.engine?.state.value.isPlaying ?? false);
      final bool pausedChromeNavigation = controlsVisible && !isPlaying;
      // On Android TV, Up/Down are navigation, not volume. When the chrome is
      // visible, use them to move through controls; Left/Right keep seeking
      // during playback and only move focus while paused.
      if (key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown) {
        if (controlsVisible) {
          return _moveTvPlayerFocus(key, event);
        }
        if (!state.locked) {
          if (event is KeyDownEvent) _showControls();
          return KeyEventResult.handled;
        }
        return KeyEventResult.handled;
      }
      if (pausedChromeNavigation &&
          (key == LogicalKeyboardKey.arrowLeft ||
              key == LogicalKeyboardKey.arrowRight)) {
        return _moveTvPlayerFocus(key, event);
      }
    }

    if (key == LogicalKeyboardKey.space) {
      return _handleSpaceKeyEvent(event, notifier);
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      final int direction = key == LogicalKeyboardKey.arrowLeft ? -1 : 1;
      final ArrowSeekKeyPhase phase = event is KeyDownEvent
          ? ArrowSeekKeyPhase.down
          : event is KeyRepeatEvent
          ? ArrowSeekKeyPhase.repeat
          : ArrowSeekKeyPhase.up;
      final int? seekDirection = _arrowSeekKeyTracker.handle(direction, phase);
      if (seekDirection != null) {
        _seekWithArrowFeedback(
          notifier,
          seekDirection < 0 ? -settings.seekInterval : settings.seekInterval,
        );
      }
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.mediaPlayPause) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      unawaited(notifier.togglePlay());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      final double current = state.engine?.value.volume ?? 1.0;
      unawaited(notifier.setVolume((current + 0.1).clamp(0.0, 1.0)));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      final double current = state.engine?.value.volume ?? 1.0;
      unawaited(notifier.setVolume((current - 0.1).clamp(0.0, 1.0)));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      unawaited(notifier.toggleMute());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyC) {
      unawaited(
        ref
            .read(playerSettingsProvider.notifier)
            .setSubtitlesEnabled(!settings.subtitlesEnabled),
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyP) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      return _enterPipIfSupported()
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyV) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      return _handleUniversalSkip()
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyZ) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      unawaited(_setVideoZoomed(!settings.verticalStretch));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyE) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      _showEpisodes(
        context,
        state.item,
        onSelect: (String href) =>
            unawaited(_exitPlayer(selectEpisodeHref: href)),
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyQ) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      _showQualityMenu(context, ref);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      _toggleFullscreen();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      _handleEscape();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  void _seekWithArrowFeedback(PlaybackController notifier, Duration delta) {
    _gestureOverlayController.showSeekFeedback(delta);
    unawaited(notifier.seekBy(delta));
  }

  // Universal "do the on-screen action" key: triggers whichever contextual
  // prompt is currently offered: the next-episode overlay or the Skip
  // OP/ED action when the playhead is inside that marker. Returns false when
  // there is nothing to act on.
  bool _handleUniversalSkip() {
    final PlaybackState state = ref.read(playbackControllerProvider);
    final PlaybackController notifier = ref.read(
      playbackControllerProvider.notifier,
    );
    // 1. Next episode: the overlay appears only at the end, so it takes priority.
    if (state.autoNextVisible &&
        state.confirmedEnded &&
        notifier.allowsEpisodeNavigation) {
      notifier.dismissAutoNext();
      unawaited(_exitPlayer(playNext: true));
      return true;
    }
    final PlayerSettings settings =
        ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    final SkipMarkers markers = _effectiveSkipMarkers(
      ref.read(skipMarkersProvider).asData?.value,
      (state.item ?? widget.item).skipMarkers,
    );
    final Duration pos = state.engine?.state.value.position ?? Duration.zero;
    // 2) Skip ED when inside the ending marker.
    if (settings.showSkipEndingButton &&
        !settings.autoSkipEnding &&
        markers.hasEnding &&
        pos >= markers.endingStart! &&
        pos < markers.endingEnd!) {
      notifier.skipTo(markers.endingEnd!);
      return true;
    }
    // 3) Skip OP when inside the opening marker.
    if (settings.showSkipOpeningButton &&
        !settings.autoSkipOpening &&
        markers.hasOpening &&
        pos >= markers.openingStart! &&
        pos < markers.openingEnd!) {
      notifier.skipTo(markers.openingEnd!);
      return true;
    }
    return false;
  }

  KeyEventResult _moveTvPlayerFocus(LogicalKeyboardKey key, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.handled;
    // Keep the chrome up while navigating; _scheduleHide is a no-op while
    // paused and re-arms the auto-hide while playing.
    _scheduleHide();
    final FocusNode? primary = FocusManager.instance.primaryFocus;
    // From the bare video surface the first press seeds the chrome at the
    // centre play/pause button; after that the D-pad moves geometrically
    // (up/down between rows, left/right along a row).
    if (primary == null ||
        primary == _playerFocusNode ||
        primary is FocusScopeNode) {
      if (_tvChromeSeedFocus.context != null &&
          _tvChromeSeedFocus.canRequestFocus) {
        _tvChromeSeedFocus.requestFocus();
      } else {
        _playerFocusNode.nextFocus();
      }
      return KeyEventResult.handled;
    }
    final TraversalDirection direction = switch (key) {
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
      _ => TraversalDirection.right,
    };
    primary.focusInDirection(direction);
    return KeyEventResult.handled;
  }
}

class _TogglePlayIntent extends Intent {
  const _TogglePlayIntent();
}

class _BackIntent extends Intent {
  const _BackIntent();
}

class _FullscreenIntent extends Intent {
  const _FullscreenIntent();
}

class _PipIntent extends Intent {
  const _PipIntent();
}

class _SkipOrNextIntent extends Intent {
  const _SkipOrNextIntent();
}

class _ZoomIntent extends Intent {
  const _ZoomIntent();
}

class _NoopIntent extends Intent {
  const _NoopIntent();
}

class _SeekIntent extends Intent {
  const _SeekIntent({required this.backward});
  final bool backward;
}

class _VolumeIntent extends Intent {
  const _VolumeIntent({required this.up});
  final bool up;
}

class _MuteIntent extends Intent {
  const _MuteIntent();
}

class _SubtitlesIntent extends Intent {
  const _SubtitlesIntent();
}

class _EpisodesIntent extends Intent {
  const _EpisodesIntent();
}
