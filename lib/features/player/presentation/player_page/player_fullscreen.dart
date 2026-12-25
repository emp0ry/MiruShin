part of '../player_page.dart';

/// Fullscreen, the zoom of the edge-to-edge mode and the system bars.
extension _PlayerFullscreen on _PlayerPageState {
  Future<void> _syncFullscreenState() async {
    if (kIsWeb) {
      _applyFullscreenState(_browserDisplay.active);
      return;
    }
    try {
      final bool? fullscreen = await _windowChannel.invokeMethod<bool>(
        'isFullscreen',
      );
      if (fullscreen != null) _applyFullscreenState(fullscreen);
      await _syncMacFullscreenLayout();
    } on MissingPluginException {
      // Non-desktop platforms do not need a native window toggle.
    } on PlatformException {
      // Keep the Flutter-side toggle usable if the native window rejects this.
    }
  }

  Future<void> _handleWindowMethodCall(MethodCall call) async {
    if (call.method == 'fullscreenChanged' && call.arguments is bool) {
      _applyFullscreenState(call.arguments! as bool);
    }
    if (call.method == 'fullscreenLayoutChanged') {
      _applyFullscreenLayout(call.arguments);
    }
  }

  bool get _isMacOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  Future<void> _syncMacFullscreenLayout() async {
    if (!_isMacOS) return;
    try {
      _applyFullscreenLayout(
        await _windowChannel.invokeMethod<Object?>('getFullscreenLayout'),
      );
    } on MissingPluginException {
      // Standard fullscreen still works with an older native host.
    } on PlatformException {
      // A closing window has no additional layout to report.
    }
  }

  Future<void> _prepareMacFullscreen() async {
    if (!_isMacOS || !mounted) return;
    final settings = await ref.read(playerSettingsProvider.future);
    if (mounted) {
      await _configureMacFullscreen(settings.macosEdgeToEdgeFullscreen);
    }
  }

  Future<void> _configureMacFullscreen(bool enabled) {
    if (!_isMacOS || !mounted) return Future.value();
    if (_configuredMacEdgePreference == enabled) return _macConfiguration;
    _configuredMacEdgePreference = enabled;
    return _macConfiguration = _macConfiguration.then((_) async {
      if (!mounted ||
          !identical(_windowChannelHandlerOwner, _windowChannelOwner)) {
        return;
      }
      try {
        _applyFullscreenLayout(
          await _windowChannel.invokeMethod<Object?>(
            'configurePlayerFullscreen',
            {'session': _fullscreenSession, 'enabled': enabled},
          ),
        );
      } on MissingPluginException {
        _configuredMacEdgePreference = null;
      } on PlatformException {
        _configuredMacEdgePreference = null;
      }
    });
  }

  Future<void> _endMacFullscreenSession() async {
    if (!_isMacOS) return;
    try {
      await _windowChannel.invokeMethod<Object?>('endPlayerFullscreen', {
        'session': _fullscreenSession,
      });
    } on MissingPluginException {
      // Older/non-native hosts keep their standard fullscreen behavior.
    } on PlatformException {
      // The window may already be closing.
    }
  }

  void _applyFullscreenLayout(Object? value) {
    final layout = PlayerFullscreenLayout.fromNative(value);
    if (!mounted || layout == null) return;
    _applyFullscreenState(layout.fullscreen);
    if (_fullscreenLayout.edgeToEdge != layout.edgeToEdge ||
        _fullscreenLayout.safeInsets != layout.safeInsets) {
      _update(() {
        if (!_fullscreenLayout.edgeToEdge && layout.edgeToEdge) {
          _edgeToEdgeVideoZoomed = true;
        }
        _fullscreenLayout = layout;
        _timelineHoverEpoch++;
      });
    }
  }

  bool _videoZoomed(PlayerSettings settings) => _fullscreenLayout.edgeToEdge
      ? _edgeToEdgeVideoZoomed
      : settings.verticalStretch;

  Future<void> _setVideoZoomed(bool zoomed) async {
    if (_fullscreenLayout.edgeToEdge) {
      _update(() => _edgeToEdgeVideoZoomed = zoomed);
    } else {
      await ref
          .read(playerSettingsProvider.notifier)
          .setVerticalStretch(zoomed);
    }
  }

  void _applyFullscreenState(bool fullscreen) {
    if (!mounted) return;
    if (_isFullscreen != fullscreen) {
      _timelineInteractions.clear();
      _playbackNotifier.cancelSeekPreview();
      _update(() {
        _isFullscreen = fullscreen;
        if (!fullscreen) {
          _fullscreenLayout = const PlayerFullscreenLayout(
            fullscreen: false,
            edgeToEdge: false,
          );
        }
        // A macOS full-screen transition changes coordinate spaces. Recreate
        // only the hover region so MouseTracker establishes fresh ownership at
        // the pointer's real post-transition position.
        _timelineHoverEpoch += 1;
      });
    }
  }

  void _toggleFullscreen() {
    if (_isMobile && !kIsWeb) return;
    if (_inWindowPip) {
      unawaited(_exitWindowPip());
      return;
    }
    unawaited(_setFullscreen(!(_pendingFullscreenTarget ?? _isFullscreen)));
  }

  Future<void> _setFullscreen(bool fullscreen) async {
    final int requestGeneration = ++_fullscreenRequestGeneration;
    _pendingFullscreenTarget = fullscreen;
    if (kIsWeb) {
      // Invoke synchronously within the click/key event, before any awaits.
      final actual = await _browserDisplay.setFullscreen(fullscreen);
      if (!mounted || requestGeneration != _fullscreenRequestGeneration) return;
      _pendingFullscreenTarget = null;
      _applyFullscreenState(actual);
      if (fullscreen && !actual) _displayUnavailable('Fullscreen');
      return;
    }
    if (fullscreen && _isMacOS) {
      await _prepareMacFullscreen();
      if (!mounted || requestGeneration != _fullscreenRequestGeneration) return;
    }
    await SystemChrome.setEnabledSystemUIMode(
      fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    if (fullscreen && _isMobile) {
      _scheduleFullscreenSystemUiReassert();
    }
    bool? actualFullscreen;
    try {
      actualFullscreen = await _windowChannel.invokeMethod<bool>(
        'setFullscreen',
        fullscreen,
      );
    } on MissingPluginException {
      // Mobile can still use SystemChrome above and have no native window
      // state to confirm separately.
      actualFullscreen = fullscreen;
    } on PlatformException {
      // A native failure is a completed request, not a reason to guess the
      // requested state. Re-read the last confirmed window state instead.
      await _syncFullscreenState();
    }
    if (actualFullscreen != null) {
      _applyFullscreenState(actualFullscreen);
    }
    await _syncMacFullscreenLayout();
    if (requestGeneration == _fullscreenRequestGeneration) {
      _pendingFullscreenTarget = null;
    }
  }

  void _scheduleFullscreenSystemUiReassert() {
    for (final Duration delay in <Duration>[
      const Duration(milliseconds: 250),
      const Duration(milliseconds: 900),
    ]) {
      unawaited(
        Future<void>.delayed(delay, () async {
          if (!mounted || !_isFullscreen) return;
          await SystemChrome.setEnabledSystemUIMode(
            SystemUiMode.immersiveSticky,
          );
        }),
      );
    }
  }

  void _displayUnavailable(String label) {
    if (!mounted || _exitingPlayer) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          context.tf('This browser could not open {mode}.', {
            'mode': context.t(label),
          }),
        ),
      ),
    );
  }
}

Future<void> _setSystemUiModeSafely(SystemUiMode mode) async {
  try {
    await SystemChrome.setEnabledSystemUIMode(mode);
  } on Object {
    // Ignore shutdown-time platform channel failures.
  }
}

class _PlayerFullscreenViewport extends StatelessWidget {
  const _PlayerFullscreenViewport({
    required this.layout,
    required this.child,
    required this.excludeSemantics,
  });
  final bool excludeSemantics;
  final PlayerFullscreenLayout layout;
  final Widget child;
  @override
  Widget build(BuildContext context) => MediaQuery(
    data: layout.applyTo(MediaQuery.of(context)),
    child: ExcludeSemantics(excluding: excludeSemantics, child: child),
  );
}
