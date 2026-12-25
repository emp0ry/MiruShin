part of '../player_page.dart';

/// Picture in picture: the native one and the small window on Windows.
extension _PlayerPip on _PlayerPageState {
  void _handleNativePlayerEvent(NativePlayerEvent event) {
    if (!mounted || !_nativePipActive || _exitingPlayer) return;
    switch (event) {
      case NativePlayerDismissed(
        :final positionMs,
        :final durationMs,
        :final wasPlaying,
      ):
        _update(() => _nativePipActive = false);
        unawaited(
          _restoreFromNativeDismiss(
            positionMs: positionMs,
            durationMs: durationMs,
            wasPlaying: wasPlaying,
          ),
        );
      case NativePlayerCompleted(:final positionMs, :final durationMs):
        _update(() => _nativePipActive = false);
        unawaited(
          _handleNativePlayerCompleted(
            positionMs: positionMs,
            durationMs: durationMs,
          ),
        );
      case NativePlayerPipRestored(:final positionMs, :final durationMs):
        unawaited(
          _playbackNotifier.saveNativeProgress(
            positionMs: positionMs,
            durationMs: durationMs,
          ),
        );
    }
  }

  Future<void> _handleNativePlayerCompleted({
    required int positionMs,
    required int durationMs,
  }) async {
    final bool confirmed = _playbackNotifier
        .evaluateNativePlaybackEnd(
          positionMs: positionMs,
          durationMs: durationMs,
          backendCompleted: true,
        )
        .confirmedEnded;
    await _playbackNotifier.saveNativeProgress(
      positionMs: positionMs,
      durationMs: durationMs,
      completed: confirmed,
    );
    if (!mounted) return;
    if (confirmed) {
      if (!_playbackNotifier.allowsEpisodeNavigation) {
        await _restoreFullscreenAfterNativePip();
        return;
      }
      await _exitPlayer(playNext: true);
      return;
    }
    // Native PiP reported EOF before the authoritative duration. Restore the
    // existing Flutter player at the same position instead of advancing.
    await _playbackNotifier.skipTo(Duration(milliseconds: positionMs));
    if (!mounted) return;
    final PlayerEngine? engine = ref.read(playbackControllerProvider).engine;
    if (engine != null && !engine.state.value.isPlaying) {
      await _playbackNotifier.togglePlay();
    }
    await _restoreFullscreenAfterNativePip();
  }

  Future<void> _restoreFromNativeDismiss({
    required int positionMs,
    required int durationMs,
    required bool wasPlaying,
  }) async {
    await _playbackNotifier.saveNativeProgress(
      positionMs: positionMs,
      durationMs: durationMs,
    );
    // Seek the paused inline engine to where the native player left off.
    await _playbackNotifier.skipTo(Duration(milliseconds: positionMs));
    if (wasPlaying && mounted) {
      final PlayerEngine? engine = ref.read(playbackControllerProvider).engine;
      if (engine != null && !engine.state.value.isPlaying) {
        await _playbackNotifier.togglePlay();
      }
    }
    await _restoreFullscreenAfterNativePip();
  }

  Future<void> _restoreFullscreenAfterNativePip() async {
    final restore = _restoreEdgeFullscreenAfterPip;
    _restoreEdgeFullscreenAfterPip = false;
    if (!restore || !mounted || _exitingPlayer) return;
    await _setFullscreen(true);
    if (mounted && _fullscreenLayout.edgeToEdge) {
      _update(() => _edgeToEdgeVideoZoomed = _zoomBeforeNativePip);
    }
  }

  // Enter the Windows mini-player: the DesktopPipController shrinks the
  // main window and flips _inPipMode via pipModeStream. Playback keeps going
  // in the existing engine without handing playback to a second engine.
  Future<void> _enterWindowPip() async {
    // The next episode opens in the small window as well, over the pages.
    widget.session?.shrunk = true;
    final PlayerEngine? engine = ref.read(playbackControllerProvider).engine;
    final double aspectRatio = (engine?.value.aspectRatio ?? 0) > 0
        ? engine!.value.aspectRatio
        : 16 / 9;
    await ref
        .read(pipControllerProvider)
        .enter(
          aspectRatio: aspectRatio,
          isPlaying: engine?.value.isPlaying ?? true,
          hasNext:
              !(ref.read(playbackControllerProvider).item?.ignoreProgress ??
                  false) &&
              _playbackNotifier.allowsEpisodeNavigation,
        );
    if (mounted) await _syncFullscreenState();
  }

  // Restore the main window from the mini-player back to its previous size.
  Future<void> _exitWindowPip() async {
    await ref.read(pipControllerProvider).bringToForeground();
  }

  Future<void> _handOffToNativePip() async {
    if (NativePlayerService.isActive) return;
    final PlaybackState s = ref.read(playbackControllerProvider);
    final PlayerEngine? engine = s.engine;
    if (engine == null || !engine.state.value.isInitialized) return;

    final bool wasPlaying = s.desiredPlaying;
    final int posMs = engine.state.value.position.inMilliseconds;
    final double rate = engine.state.value.playbackSpeed;
    final double volume = engine.state.value.volume;

    final MediaServer? server = s.server;
    if (server == null) return;
    final StreamQuality? quality = s.quality;
    final String sourceUrl =
        quality != null && !quality.isAuto && quality.url.isNotEmpty
        ? quality.url
        : server.url;
    final Map<String, String> sourceHeaders =
        quality != null && quality.headers.isNotEmpty
        ? quality.headers
        : server.headers;
    final String url =
        !isLocalSegmentedPlaybackSource(sourceUrl) &&
            engine.nativePlaybackUrl?.isNotEmpty == true
        ? engine.nativePlaybackUrl!
        : sourceUrl;
    final Map<String, String> nativeHeaders = engine.nativePlaybackHeaders;
    final Map<String, String> headers = nativeHeaders.isNotEmpty
        ? nativeHeaders
        : sourceHeaders;

    final SkipMarkers markers = _effectiveSkipMarkers(
      ref.read(skipMarkersProvider).asData?.value,
      s.item?.skipMarkers ?? const SkipMarkers(),
    );
    final PlayerSettings settings =
        ref.read(playerSettingsProvider).value ?? const PlayerSettings();

    // Pause inline playback before handing it over to AVPlayer.
    if (_fullscreenLayout.edgeToEdge) {
      _restoreEdgeFullscreenAfterPip = true;
      _zoomBeforeNativePip = _edgeToEdgeVideoZoomed;
      await _setFullscreen(false);
      if (!mounted || _exitingPlayer) return;
    }
    await _playbackNotifier.pause();
    if (mounted) _update(() => _nativePipActive = true);

    try {
      await NativePlayerService.present(
        url: url,
        headers: headers,
        positionMs: posMs,
        playbackRate: rate,
        volume: volume,
        wasPlaying: wasPlaying,
        title: s.item?.title ?? '',
        openingStartMs: markers.openingStart?.inMilliseconds,
        openingEndMs: markers.openingEnd?.inMilliseconds,
        endingStartMs: markers.endingStart?.inMilliseconds,
        endingEndMs: markers.endingEnd?.inMilliseconds,
        autoSkipOpening: settings.autoSkipOpening,
        autoSkipEnding: settings.autoSkipEnding,
      );
    } on PlatformException {
      if (mounted) _update(() => _nativePipActive = false);
      if (wasPlaying && mounted) await _playbackNotifier.togglePlay();
      await _restoreFullscreenAfterNativePip();
    } on MissingPluginException {
      if (mounted) _update(() => _nativePipActive = false);
      if (wasPlaying && mounted) await _playbackNotifier.togglePlay();
      await _restoreFullscreenAfterNativePip();
    }
  }

  Future<void> _toggleBrowserPip() async {
    if (!await _browserDisplay.togglePip()) {
      _displayUnavailable('Picture in Picture');
    }
  }

  // Only consume P when there is a supported playback window.
  bool _enterPipIfSupported() {
    if (ref.read(playbackControllerProvider).engine is RemotePlayerEngine) {
      return false;
    }
    if (_browserDisplay.supportsPip) {
      unawaited(_toggleBrowserPip());
      return true;
    }
    if (_inWindowPip) {
      unawaited(_exitWindowPip());
      return true;
    }
    if (_nativePipActive || _inPipMode) return true;
    if (_nativePipSupported) {
      unawaited(_handOffToNativePip());
      return true;
    }
    if (_windowPipSupported) {
      unawaited(_enterWindowPip());
      return true;
    }
    return false;
  }
}

class _NativePipOverlay extends StatelessWidget {
  const _NativePipOverlay({required this.onCancel});
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: (_, _) => KeyEventResult.handled,
      child: AbsorbPointer(
        child: ColoredBox(
          color: Colors.black,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Icon(
                  Icons.picture_in_picture_alt_rounded,
                  color: Colors.white54,
                  size: 48,
                ),
                const SizedBox(height: 16),
                Text(
                  context.t('Playing in Picture-in-Picture'),
                  style: const TextStyle(color: Colors.white70, fontSize: 16),
                ),
                const SizedBox(height: 4),
                Text(
                  context.t('Close the PiP window to resume here'),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .4),
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
