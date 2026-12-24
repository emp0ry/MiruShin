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

enum _PipCorner { topLeft, topRight, bottomLeft, bottomRight }

// Mini-player controls for the Windows borderless PiP. Mirrors the main
// player's hover show/hide behaviour: an exit button in the top-left corner
// and a large play/pause button in the centre, both fading in/out together
// with `controlsVisible` (driven by the surrounding MouseRegion hover logic).
//
// Grabbing anywhere on the surface moves the window (macOS-style); the four
// corners are invisible resize handles (always active) that sit above the drag
// layer, and the buttons sit above everything so they never start a drag.
class _WindowPipOverlay extends StatelessWidget {
  const _WindowPipOverlay({
    required this.isPlaying,
    required this.controlsVisible,
    required this.aspectRatio,
    required this.onTogglePlay,
    required this.onExpand,
    required this.onMoveStart,
    required this.windowPhysicalRect,
    required this.setWindowPhysicalRect,
  });

  final bool isPlaying;
  final bool controlsVisible;
  final double aspectRatio;
  final VoidCallback onTogglePlay;
  final VoidCallback onExpand;
  final VoidCallback onMoveStart;
  final Future<({double x, double y, double width, double height})?> Function()
  windowPhysicalRect;
  final void Function(double x, double y, double width, double height)
  setWindowPhysicalRect;

  @override
  Widget build(BuildContext context) {
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    return Positioned.fill(
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // The entire surface acts as a drag handle for moving the window.
          Listener(
            onPointerDown: (_) => onMoveStart(),
            behavior: HitTestBehavior.translucent,
          ),
          // Invisible corner resize handles (always active, on top of drag).
          for (final _PipCorner corner in _PipCorner.values)
            _PipResizeHandle(
              corner: corner,
              aspectRatio: aspectRatio,
              devicePixelRatio: dpr,
              windowPhysicalRect: windowPhysicalRect,
              setWindowPhysicalRect: setWindowPhysicalRect,
            ),
          // Buttons + scrim, fading with hover. On top so taps never drag.
          AnimatedOpacity(
            opacity: controlsVisible ? 1 : 0,
            duration: const Duration(milliseconds: 180),
            child: IgnorePointer(
              ignoring: !controlsVisible,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // Dim scrim so the buttons stay legible over bright video.
                  const IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            Color(0x66000000),
                            Color(0x22000000),
                            Color(0x66000000),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // Place the PiP exit action in the top-left corner.
                  Positioned(
                    top: 8,
                    left: 8,
                    child: _MiniButton(
                      icon: Icons.close_rounded,
                      size: 20,
                      onPressed: onExpand,
                    ),
                  ),
                  // Center the play and pause action like the original player.
                  Center(
                    child: _MiniButton(
                      icon: isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 44,
                      onPressed: onTogglePlay,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniButton extends StatefulWidget {
  const _MiniButton({
    required this.icon,
    required this.onPressed,
    this.size = 20,
  });

  final IconData icon;
  final VoidCallback onPressed;
  final double size;

  @override
  State<_MiniButton> createState() => _MiniButtonState();
}

class _MiniButtonState extends State<_MiniButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final Color backgroundColor = _pressed
        ? Colors.white.withValues(alpha: 0.24)
        : _hovered
        ? Colors.white.withValues(alpha: 0.16)
        : Colors.transparent;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) {
        setState(() {
          _hovered = false;
          _pressed = false;
        });
      },
      child: GestureDetector(
        onTap: widget.onPressed,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOutCubic,
          width: widget.size >= 40 ? 72 : 36,
          height: widget.size >= 40 ? 72 : 36,
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(widget.size >= 40 ? 999 : 12),
          ),
          child: Center(
            child: Icon(
              widget.icon,
              color: Colors.white,
              size: widget.size,
              shadows: const <Shadow>[
                Shadow(color: Colors.black54, blurRadius: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Invisible corner resize handle for the borderless mini-player. Pans are
// applied as a new window rect anchored to the opposite corner, preserving the
// video aspect ratio. The resize cursor is the only visual indicator.
class _PipResizeHandle extends StatefulWidget {
  const _PipResizeHandle({
    required this.corner,
    required this.aspectRatio,
    required this.devicePixelRatio,
    required this.windowPhysicalRect,
    required this.setWindowPhysicalRect,
  });

  static const double _hitSize = 22;

  final _PipCorner corner;
  final double aspectRatio;
  final double devicePixelRatio;
  final Future<({double x, double y, double width, double height})?> Function()
  windowPhysicalRect;
  final void Function(double x, double y, double width, double height)
  setWindowPhysicalRect;

  @override
  State<_PipResizeHandle> createState() => _PipResizeHandleState();
}

class _PipResizeHandleState extends State<_PipResizeHandle> {
  // Fixed screen edge (physical px) the resize anchors to: the right edge for
  // left handles, the bottom edge for top handles, etc.
  double? _anchorX;
  double? _anchorY;
  // The window's current left edge in physical px, tracked across frames so the
  // pointer's true screen X can be reconstructed even while the window is moving
  // (left handles). Accumulating window-relative deltas instead feeds the
  // window's own movement back into the next delta -> jitter.
  double _curX = 0;

  bool get _isLeft =>
      widget.corner == _PipCorner.topLeft ||
      widget.corner == _PipCorner.bottomLeft;
  bool get _isTop =>
      widget.corner == _PipCorner.topLeft ||
      widget.corner == _PipCorner.topRight;

  Future<void> _onPanStart(DragStartDetails _) async {
    final ({double x, double y, double width, double height})? rect =
        await widget.windowPhysicalRect();
    if (rect == null) {
      _anchorX = null;
      _anchorY = null;
      return;
    }
    _curX = rect.x;
    _anchorX = _isLeft ? rect.x + rect.width : rect.x;
    _anchorY = _isTop ? rect.y + rect.height : rect.y;
  }

  void _onPanUpdate(DragUpdateDetails details) {
    final double? anchorX = _anchorX;
    final double? anchorY = _anchorY;
    if (anchorX == null || anchorY == null) return;
    final double dpr = widget.devicePixelRatio;
    final double ar = widget.aspectRatio > 0 ? widget.aspectRatio : 16 / 9;

    // Reconstruct the pointer's absolute screen X from the window's tracked
    // position (globalPosition is relative to the moving window's client area).
    final double pointerX = _curX + details.globalPosition.dx * dpr;

    final double rawWidth = _isLeft ? anchorX - pointerX : pointerX - anchorX;
    final double width = rawWidth.clamp(280.0, 1280.0);
    final double height = width / ar;

    final double x = _isLeft ? anchorX - width : anchorX;
    final double y = _isTop ? anchorY - height : anchorY;

    widget.setWindowPhysicalRect(x, y, width, height);
    _curX = x;
  }

  MouseCursor get _cursor =>
      _isLeft ==
          _isTop // topLeft / bottomRight
      ? SystemMouseCursors.resizeUpLeftDownRight
      : SystemMouseCursors.resizeUpRightDownLeft;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: _isLeft ? 0 : null,
      right: _isLeft ? null : 0,
      top: _isTop ? 0 : null,
      bottom: _isTop ? null : 0,
      width: _PipResizeHandle._hitSize,
      height: _PipResizeHandle._hitSize,
      child: MouseRegion(
        cursor: _cursor,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: _onPanStart,
          onPanUpdate: _onPanUpdate,
        ),
      ),
    );
  }
}
