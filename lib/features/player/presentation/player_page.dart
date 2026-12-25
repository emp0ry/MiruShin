import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_animations.dart';
import '../../../app/theme/app_fonts.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/editorial_theme.dart';
import '../../../core/platform/legacy_js_names.dart';
import '../../../core/platform/tv_platform.dart';
import '../../../core/responsive/browser_input.dart';
import '../../../core/utils/app_wakelock.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/compact_switch.dart';
import '../../../core/widgets/poster_image.dart';
import '../../../core/widgets/tv_focusable.dart';
import '../../../shared/models/media_item.dart' show MediaType;
import '../../addons/presentation/stream_ready_sheet.dart';
import '../../downloads/application/downloads_provider.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../settings/application/settings_state.dart';
import '../../watch/domain/stream_identity.dart';
import '../../watch_party/application/watch_party_controller.dart';
import '../../watch_party/domain/watch_party_models.dart';
import '../../watch_party/presentation/party_playback_controls.dart';
import '../application/playback_controller.dart';
import '../application/player_host.dart';
import '../application/player_settings.dart';
import '../application/skip_markers_provider.dart';
import '../application/tv_controller.dart';
import '../data/browser_display.dart';
import '../data/discord_rpc_service.dart';
import '../data/native_player_service.dart';
import '../data/pip_controller.dart';
import '../data/subtitle_loader.dart';
import '../domain/auto_skip.dart';
import '../domain/playback_attempt_plan.dart';
import '../domain/player_fullscreen_layout.dart';
import '../domain/player_models.dart';
import '../domain/player_volume_policy.dart';
import '../domain/remote_playback.dart';
import '../domain/tv_device.dart';
import '../domain/video_segments.dart';
import '../engine/player_engine.dart';
import '../engine/remote_player_engine.dart';
import '../engine/seek_thumbnail.dart';
import 'widgets/auto_next_overlay.dart';
import 'widgets/gesture_overlay.dart';
import 'widgets/player_diagnostics_controls.dart';
import 'widgets/player_episode_list.dart';
import 'widgets/player_shortcuts_view.dart';
import 'widgets/player_video_surface.dart';
import 'widgets/trailer_controls.dart';

part 'player_page/player_fullscreen.dart';
part 'player_page/player_keyboard.dart';
part 'player_page/player_pip.dart';
part 'player_page/player_chrome.dart';
part 'player_page/player_controls.dart';
part 'player_page/player_timeline.dart';
part 'player_page/player_skip_buttons.dart';
part 'player_page/player_overlays.dart';
part 'player_page/player_menus.dart';
part 'player_page/player_settings_tiles.dart';
part 'player_page/player_tv.dart';

Future<void> _ignorePlayerTeardownErrors(Future<void> future) async {
  try {
    await future;
  } on Object {
    // Native/player resources can already be gone while the app is exiting.
  }
}

@visibleForTesting
bool playerContinuationStartsFullscreen({
  required bool advancing,
  required bool isMobile,
  required bool currentFullscreen,
}) {
  return advancing && (isMobile || currentFullscreen);
}

class TimelineInteractionTracker {
  TimelineInteractionTracker(VoidCallback onActiveChanged)
    : _onActiveChanged = onActiveChanged;

  final Set<Object> _hoverOwners = <Object>{};
  final Set<Object> _dragOwners = <Object>{};
  VoidCallback? _onActiveChanged;

  bool get isHovered => _hoverOwners.isNotEmpty;
  bool get isDragging => _dragOwners.isNotEmpty;
  bool get isActive => isHovered || isDragging;

  void setHovered(Object owner, bool hovered) {
    _updateOwner(_hoverOwners, owner, hovered);
  }

  void setDragging(Object owner, bool dragging) {
    _updateOwner(_dragOwners, owner, dragging);
  }

  void release(Object owner) {
    final bool wasActive = isActive;
    _hoverOwners.remove(owner);
    _dragOwners.remove(owner);
    _notifyIfActiveChanged(wasActive);
  }

  void clearHovered() {
    if (_hoverOwners.isEmpty) return;
    final bool wasActive = isActive;
    _hoverOwners.clear();
    _notifyIfActiveChanged(wasActive);
  }

  void clear() {
    final bool wasActive = isActive;
    _hoverOwners.clear();
    _dragOwners.clear();
    _notifyIfActiveChanged(wasActive);
  }

  void detach() {
    _onActiveChanged = null;
    _hoverOwners.clear();
    _dragOwners.clear();
  }

  void _updateOwner(Set<Object> owners, Object owner, bool active) {
    final bool wasActive = isActive;
    if (active) {
      owners.add(owner);
    } else {
      owners.remove(owner);
    }
    _notifyIfActiveChanged(wasActive);
  }

  void _notifyIfActiveChanged(bool wasActive) {
    if (wasActive != isActive) _onActiveChanged?.call();
  }
}

@visibleForTesting
enum ArrowSeekKeyPhase { down, repeat, up }

/// Separates a short arrow-key tap from the operating system's key-repeat
/// sequence. A tap seeks once on release; a hold seeks only for repeats, so it
/// does not get an extra eager seek before the accumulated hold feedback.
@visibleForTesting
class ArrowSeekKeyTracker {
  int? _pressedDirection;
  bool _hasRepeated = false;

  int? handle(int direction, ArrowSeekKeyPhase phase) {
    assert(direction == -1 || direction == 1);

    switch (phase) {
      case ArrowSeekKeyPhase.down:
        _pressedDirection = direction;
        _hasRepeated = false;
        return null;
      case ArrowSeekKeyPhase.repeat:
        if (_pressedDirection != direction) {
          _pressedDirection = direction;
          _hasRepeated = false;
        }
        _hasRepeated = true;
        return direction;
      case ArrowSeekKeyPhase.up:
        if (_pressedDirection != direction) return null;
        final int? result = _hasRepeated ? null : direction;
        reset();
        return result;
    }
  }

  void reset() {
    _pressedDirection = null;
    _hasRepeated = false;
  }
}

class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({
    required this.item,
    this.startInFullscreen = false,
    this.onPrepareNextEpisode,
    this.preferredPlaybackRoute,
    this.session,
    this.small = false,
    super.key,
  });

  final MediaPlaybackItem item;
  final bool startInFullscreen;
  final ValueChanged<PlayerNextEpisodeResult>? onPrepareNextEpisode;
  final PlaybackRouteHint? preferredPlaybackRoute;

  /// Set when the player lives in the app's layer. Otherwise it is the content
  /// of a route and closes together with it.
  final PlayerSession? session;

  /// Drawn as the small window: the picture and subtitles only.
  final bool small;

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

const MethodChannel _windowChannel = MethodChannel('mirushin/window');
Object? _windowChannelHandlerOwner;

class _PlayerPageState extends ConsumerState<PlayerPage>
    with WidgetsBindingObserver
    implements PlayerHostPage {
  static const Duration _exitCleanupTimeout = Duration(seconds: 2);
  static const Duration _controlsHideDelay = Duration(seconds: 4);

  // For the part files: an extension cannot call the protected setState.
  void _update(VoidCallback change) => setState(change);

  Timer? _hideTimer;
  Timer? _autoNextTimer;
  Timer? _wakelockTimer;
  Timer? _spaceHoldTimer;
  StreamSubscription<bool>? _pipSub;
  StreamSubscription<NativePlayerEvent>? _nativePlayerSub;
  StreamSubscription<PlayerEngineUiCommand>? _trailerCommandSub;
  PlayerEngine? _trailerCommandEngine;
  bool _inPipMode = false;
  bool _nativePipActive = false;
  bool? _lastPipIsPlaying;
  late final bool _nativePipSupported;
  // Windows mini-player PiP (shrinks the main window, keeps the current
  // player engine running) instead of the native AVPlayer PiP used on iOS/macOS.
  late final bool _windowPipSupported;
  // skipTraversal keeps the full-screen surface node out of D-pad traversal on
  // TV (it would otherwise be a whole-screen "invisible" stop), while still
  // allowing requestFocus() to put keys back on the surface.
  final FocusNode _playerFocusNode = FocusNode(
    debugLabel: 'MiruShinPlayerFocus',
    skipTraversal: true,
  );
  // First chrome control the D-pad lands on (the centre play/pause button).
  final FocusNode _tvChromeSeedFocus = FocusNode(
    debugLabel: 'MiruShinTvChromeSeed',
  );
  final GestureOverlayController _gestureOverlayController =
      GestureOverlayController();
  final ArrowSeekKeyTracker _arrowSeekKeyTracker = ArrowSeekKeyTracker();
  bool _stoppedPlayback = false;
  bool _exitingPlayer = false;
  bool _allowRoutePop = false;
  bool _contentStopped = false;
  bool _awake = false;
  final _browserDisplay = BrowserDisplay();
  bool _isFullscreen = false;
  PlayerFullscreenLayout _fullscreenLayout = const PlayerFullscreenLayout(
    fullscreen: false,
    edgeToEdge: false,
  );
  bool _edgeToEdgeVideoZoomed = true;
  bool _restoreEdgeFullscreenAfterPip = false;
  bool _zoomBeforeNativePip = true;
  late final String _fullscreenSession;
  bool? _configuredMacEdgePreference;
  Future<void> _macConfiguration = Future.value();
  bool? _pendingFullscreenTarget;
  int _fullscreenRequestGeneration = 0;
  int _timelineHoverEpoch = 0;
  bool _preserveFullscreenForNextRoute = false;
  bool _spacePressed = false;
  bool _spaceTemporarySpeedActive = false;
  DateTime? _lastTrailerFullscreenShortcutAt;
  DateTime? _lastTrailerEscapeShortcutAt;
  late final bool _isMobile;
  late final bool _isTv;
  // Engine we are watching for play/pause transitions on Android TV, so we can
  // keep the controls up while paused and let the D-pad reach them.
  PlayerEngine? _tvObservedEngine;
  bool _tvWasPlaying = true;
  late final PlaybackController _playbackNotifier;
  late final TimelineInteractionTracker _timelineInteractions;
  late final Object _windowChannelOwner;

  @override
  void initState() {
    super.initState();
    widget.session?.page = this;
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addEarlyKeyEventHandler(_handlePlayerShortcutEvent);
    _keepAwake(true);
    // Refresh the wakelock every 60 seconds to guard against platform-level
    // release that the one-shot enable() might not survive (e.g. system sleep
    // assertion expiry on macOS or focus-change edge cases on Android).
    _wakelockTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (mounted) unawaited(AppWakelock.reassert());
    });
    _isMobile =
        browserTouch ||
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    if (kIsWeb) _browserDisplay.listen(_applyFullscreenState);
    _isTv = ref.read(isAndroidTvProvider);
    _nativePipSupported =
        NativePlayerService.isSupported &&
        !widget.item.hasRevocableContent &&
        !widget.item.servers.any((server) => server.addonMedia != null);
    _windowPipSupported =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
    _playbackNotifier = ref.read(playbackControllerProvider.notifier);
    ref.listenManual(metadataContentPolicyProvider, (_, policy) {
      if (!widget.item.allowedBy(policy)) _stopForContentPolicy();
    });
    _timelineInteractions = TimelineInteractionTracker(
      _handleTimelineInteractionChanged,
    );
    _windowChannelOwner = Object();
    _fullscreenSession =
        'player-${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(_windowChannelOwner)}';
    _windowChannelHandlerOwner = _windowChannelOwner;
    _windowChannel.setMethodCallHandler(_handleWindowMethodCall);
    _playbackNotifier.setNextEpisodeHandler(
      widget.item.ignoreProgress
          ? null
          : () => unawaited(_exitPlayer(playNext: true)),
    );
    _playbackNotifier.setPrepareNextEpisodeHandler(
      widget.onPrepareNextEpisode == null ? null : _prepareNextEpisode,
    );
    if (!kIsWeb) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          _shouldStartFullscreen
              ? SystemUiMode.immersiveSticky
              : SystemUiMode.edgeToEdge,
        ),
      );
    }
    if (_nativePipSupported) {
      NativePlayerService.init();
      _nativePlayerSub = NativePlayerService.events.listen(
        _handleNativePlayerEvent,
      );
    }
    _pipSub = ref.read(pipControllerProvider).pipModeStream.listen((inPip) {
      if (!mounted) return;
      setState(() => _inPipMode = inPip);
      if (inPip) {
        _hideControls();
      }
    });
    // Initialise from current PiP state in case we're opened while already in PiP.
    _inPipMode = ref.read(pipControllerProvider).isInPipMode;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!widget.item.allowedBy(ref.read(metadataContentPolicyProvider))) {
        _stopForContentPolicy();
        return;
      }
      unawaited(_prepareMacFullscreen());
      unawaited(_syncFullscreenState());
      if (_shouldStartFullscreen) {
        unawaited(_setFullscreen(true));
      }
      _requestPlayerFocus();
      _playbackNotifier.load(
        widget.item,
        preferredPlaybackRoute: widget.preferredPlaybackRoute,
      );
      _scheduleHide();
    });
  }

  @override
  void didUpdateWidget(PlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.small == widget.small) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_exitingPlayer) {
        widget.small ? _becomeSmall() : _becomeFull();
      }
    });
  }

  void _becomeSmall() {
    _cancelSpaceHold(restoreSpeed: true);
    _timelineInteractions.clear();
    _playbackNotifier.cancelSeekPreview();
    _hideControls();
    // From here on, full screen is about the app's window, not the player.
    _configuredMacEdgePreference = null;
    unawaited(_endMacFullscreenSession());
    if (!kIsWeb && _isMobile) unawaited(_setFullscreen(false));
  }

  void _becomeFull() {
    unawaited(_prepareMacFullscreen());
    if (!kIsWeb && _isMobile) unawaited(_setFullscreen(true));
    _showControls();
  }

  /// Says why the video came back from the TV. The list of TVs says it itself
  /// while it is open.
  void _showTvFailure(RemoteFailure? failure) {
    if (failure == null || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    (widget.small
          ? context.findRootAncestorStateOfType<ScaffoldMessengerState>()
          : ScaffoldMessenger.maybeOf(context))
      ?..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(context.t(failure.message)),
        ),
      );
  }

  /// A paused window must not keep the screen on while the user reads on.
  void _keepAwake(bool awake) {
    if (_awake == awake) return;
    _awake = awake;
    unawaited(awake ? AppWakelock.acquire(this) : AppWakelock.release(this));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_isMobile) {
      if (state == AppLifecycleState.resumed) {
        if (mounted) setState(() => _timelineHoverEpoch += 1);
      } else {
        _timelineInteractions.clear();
        _playbackNotifier.cancelSeekPreview();
      }
    }
    if (state == AppLifecycleState.detached) {
      _hideTimer?.cancel();
      _autoNextTimer?.cancel();
      _cancelSpaceHold(restoreSpeed: false);
      unawaited(_stopPlayback());
    }
  }

  @override
  void dispose() {
    if (identical(widget.session?.page, this)) widget.session?.page = null;
    WidgetsBinding.instance.removeObserver(this);
    _browserDisplay.dispose();
    if (kIsWeb && !_preserveFullscreenForNextRoute && _browserDisplay.active) {
      unawaited(_browserDisplay.setFullscreen(false));
    }
    FocusManager.instance.removeEarlyKeyEventHandler(
      _handlePlayerShortcutEvent,
    );
    _tvObservedEngine?.state.removeListener(_onTvPlaybackTick);
    _nativePlayerSub?.cancel();
    _trailerCommandSub?.cancel();
    _pipSub?.cancel();
    _wakelockTimer?.cancel();
    unawaited(AppWakelock.release(this));
    _hideTimer?.cancel();
    _autoNextTimer?.cancel();
    _timelineInteractions.detach();
    _arrowSeekKeyTracker.reset();
    if (identical(_windowChannelHandlerOwner, _windowChannelOwner)) {
      unawaited(_endMacFullscreenSession());
      _windowChannelHandlerOwner = null;
      _windowChannel.setMethodCallHandler(null);
    }
    _cancelSpaceHold(restoreSpeed: true);
    _playbackNotifier.setNextEpisodeHandler(null);
    _playbackNotifier.setPrepareNextEpisodeHandler(null);
    unawaited(_stopPlayback());
    _playerFocusNode.dispose();
    _tvChromeSeedFocus.dispose();
    if (!kIsWeb) {
      unawaited(
        _setSystemUiModeSafely(
          _preserveFullscreenForNextRoute
              ? SystemUiMode.immersiveSticky
              : SystemUiMode.edgeToEdge,
        ),
      );
    }
    super.dispose();
  }

  bool get _shouldStartFullscreen =>
      !kIsWeb && !widget.small && (_isMobile || widget.startInFullscreen);

  bool get _usesSystemVolumeOnly =>
      (kIsWeb && _isMobile) ||
      usesSystemVolumeOnly(
        isWeb: kIsWeb,
        platform: defaultTargetPlatform,
        isAndroidTv: _isTv,
      );

  KeyEventResult _handlePlayerShortcutEvent(KeyEvent event) {
    if (!mounted || _nativePipActive || widget.small) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent &&
        event is! KeyRepeatEvent &&
        event is! KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) {
      return KeyEventResult.ignored;
    }

    final PlaybackState state = ref.read(playbackControllerProvider);
    if (_isYoutubeTrailerPlayback(state, widget.item)) {
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      if (event.logicalKey == LogicalKeyboardKey.keyF) {
        _handleTrailerFullscreenShortcut();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        _handleTrailerEscapeShortcut();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (!_isPlayerShortcutKey(event.logicalKey) || _isEditableTextFocused()) {
      return KeyEventResult.ignored;
    }

    final PlayerSettings settings =
        ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    return _handlePlayerKeyEvent(event, state, settings);
  }

  void _requestPlayerFocus() {
    if (widget.small) return;
    if (ref.read(playbackControllerProvider).error != null) return;
    if (!_playerFocusNode.hasFocus && _playerFocusNode.canRequestFocus) {
      _playerFocusNode.requestFocus();
    }
  }

  // Android TV: watch the active engine so pausing keeps the controls on screen
  // (and the D-pad can reach them), while resuming hands keys back to the
  // playback surface and re-arms the auto-hide. No-op on every other platform.
  void _syncTvPlaybackObserver(PlayerEngine? engine) {
    if (!_isTv || identical(_tvObservedEngine, engine)) return;
    _tvObservedEngine?.state.removeListener(_onTvPlaybackTick);
    _tvObservedEngine = engine;
    _tvObservedEngine?.state.addListener(_onTvPlaybackTick);
    _tvWasPlaying = engine?.state.value.isPlaying ?? true;
  }

  void _onTvPlaybackTick() {
    if (!mounted) return;
    final PlayerEngine? engine = _tvObservedEngine;
    if (engine == null) return;
    final bool isPlaying = engine.state.value.isPlaying;
    if (isPlaying == _tvWasPlaying) return;
    _tvWasPlaying = isPlaying;
    final PlaybackController notifier = ref.read(
      playbackControllerProvider.notifier,
    );
    if (!isPlaying) {
      notifier.setControlsVisible(true);
      _hideTimer?.cancel();
      // Land the D-pad on the centre play/pause button right away, so the
      // chrome is navigable without a "dead" first key press.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final PlayerEngine? current = _tvObservedEngine;
        if (current == null || current.state.value.isPlaying) return;
        if (_tvChromeSeedFocus.context != null &&
            _tvChromeSeedFocus.canRequestFocus) {
          _tvChromeSeedFocus.requestFocus();
        }
      });
    } else {
      _requestPlayerFocus();
      _scheduleHide();
    }
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!mounted ||
        _isYoutubeTrailerPlayback(
          ref.read(playbackControllerProvider),
          widget.item,
        )) {
      return;
    }
    // Never auto-hide the player chrome while the pointer is over the position
    // slider or while the user is actively dragging it.
    if (_timelineInteractions.isActive) return;
    // There is no picture to cover here while a TV plays it.
    if (ref.read(playbackControllerProvider).engine is RemotePlayerEngine) {
      return;
    }
    // On Android TV keep the controls up while paused so the user can navigate
    // them with the D-pad; they only auto-hide again once playback resumes.
    if (_isTv && !(_tvObservedEngine?.state.value.isPlaying ?? true)) {
      return;
    }
    _hideTimer = Timer(_controlsHideDelay, () {
      if (!mounted) return;
      _hideControls(clearTransientChrome: false);
    });
  }

  void _maybeScheduleAutoNext(PlaybackState state, PlayerSettings settings) {
    final bool shouldAutoNext =
        !_exitingPlayer &&
        _playbackNotifier.allowsEpisodeNavigation &&
        isSamePlaybackRouteItem(state.item, widget.item) &&
        settings.autoplayNext &&
        state.autoNextVisible &&
        state.confirmedEnded;
    if (shouldAutoNext && _autoNextTimer == null) {
      final int playbackGeneration = _playbackNotifier.playbackGeneration;
      debugPrint(
        'AutoNext: generation=$playbackGeneration confirmed=true '
        'countdown=start',
      );
      debugPrint('[DEBUG] auto-next: scheduling advance in 5s');
      _autoNextTimer = Timer(const Duration(seconds: 5), () {
        if (!mounted || _exitingPlayer) return;
        final PlaybackController notifier = ref.read(
          playbackControllerProvider.notifier,
        );
        final PlaybackState currentState = ref.read(playbackControllerProvider);
        final PlayerSettings currentSettings =
            ref.read(playerSettingsProvider).value ?? const PlayerSettings();
        if (!identical(notifier, _playbackNotifier) ||
            notifier.playbackGeneration != playbackGeneration ||
            !currentSettings.autoplayNext ||
            !isSamePlaybackRouteItem(currentState.item, widget.item) ||
            !currentState.confirmedEnded ||
            !currentState.autoNextVisible) {
          _autoNextTimer?.cancel();
          _autoNextTimer = null;
          return;
        }
        _autoNextTimer?.cancel();
        _autoNextTimer = null;
        debugPrint(
          'AutoNext: generation=$playbackGeneration countdown=complete '
          'exit=requested',
        );
        debugPrint(
          '[DEBUG] auto-next: timer fired -> advancing to next episode',
        );
        notifier.dismissAutoNext();
        // Mark the finishing episode watched before advancing, so it is never
        // left unwatched when the next episode starts.
        unawaited(_finishScheduledAutoNext(notifier, playbackGeneration));
      });
    } else if (!shouldAutoNext && _autoNextTimer != null) {
      _autoNextTimer?.cancel();
      _autoNextTimer = null;
    }
  }

  Future<void> _finishScheduledAutoNext(
    PlaybackController notifier,
    int playbackGeneration,
  ) async {
    try {
      await notifier.markCurrentEpisodeWatched().timeout(_exitCleanupTimeout);
    } on Object {
      // Progress is also saved during player teardown. Persistence must not
      // strand a confirmed route transition forever.
    }
    if (!mounted ||
        _exitingPlayer ||
        !identical(notifier, _playbackNotifier) ||
        notifier.playbackGeneration != playbackGeneration ||
        !notifier.allowsEpisodeNavigation) {
      return;
    }
    final PlaybackState currentState = ref.read(playbackControllerProvider);
    final PlayerSettings currentSettings =
        ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    if (!currentSettings.autoplayNext ||
        !currentState.confirmedEnded ||
        !isSamePlaybackRouteItem(currentState.item, widget.item)) {
      return;
    }
    await _exitPlayer(playNext: true);
  }

  void _handleTimelineInteractionChanged() {
    if (!mounted) return;
    if (_timelineInteractions.isActive) {
      // Cancel any already-running hide timer immediately. Merely keeping the
      // pointer stationary over the timeline must keep the chrome visible.
      _hideTimer?.cancel();
      ref.read(playbackControllerProvider.notifier).setControlsVisible(true);
    } else {
      // Resume the normal auto-hide countdown once the pointer/finger leaves
      // the timeline or a drag finishes.
      _scheduleHide();
    }
  }

  void _showControls() {
    _requestPlayerFocus();
    ref.read(playbackControllerProvider.notifier).setControlsVisible(true);
    _scheduleHide();
  }

  void _attachTrailerCommands(PlayerEngine? engine) {
    if (_trailerCommandEngine == engine) return;
    unawaited(_trailerCommandSub?.cancel());
    _trailerCommandSub = null;
    _trailerCommandEngine = engine;
    if (engine != null) {
      _trailerCommandSub = engine.uiCommands.listen(_handleTrailerCommand);
    }
  }

  void _handleTrailerCommand(PlayerEngineUiCommand command) {
    if (!mounted) return;
    switch (command) {
      case PlayerEngineUiCommand.toggleFullscreen:
        _handleTrailerFullscreenShortcut();
        break;
      case PlayerEngineUiCommand.exitFullscreen:
        _handleTrailerEscapeShortcut();
        break;
    }
  }

  void _hideControls({bool clearTransientChrome = true}) {
    _hideTimer?.cancel();
    if (ref.read(playbackControllerProvider).error != null) return;
    ref
        .read(playbackControllerProvider.notifier)
        .hideControls(clearTransientChrome: clearTransientChrome);
    // Never leave keyboard/D-pad focus on a hidden chrome button or slider.
    _requestPlayerFocus();
  }

  void _toggleControls() {
    _requestPlayerFocus();
    if (ref.read(playbackControllerProvider).controlsVisible) {
      _hideControls();
    } else {
      _showControls();
    }
  }

  Future<void> _stopPlayback() async {
    if (_stoppedPlayback) return;
    _stoppedPlayback = true;
    try {
      await _playbackNotifier.stop().timeout(_exitCleanupTimeout);
    } catch (_) {
      // Native players can reject teardown while the window is already closing.
    }
  }

  void _stopForContentPolicy() {
    if (_contentStopped || !mounted) return;
    setState(() => _contentStopped = true);
    _autoNextTimer?.cancel();
    _hideTimer?.cancel();
    unawaited(
      Future.microtask(widget.small ? () => _exitPlayer() : _stopPlayback),
    );
  }

  @override
  bool get canShrink {
    final PlayerSettings settings =
        ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    // Back on a stream that never started closes it.
    return settings.shrinkOnBack &&
        (ref
                .read(playbackControllerProvider)
                .engine
                ?.state
                .value
                .isInitialized ??
            false) &&
        _canGoOn;
  }

  /// A stream that failed or is over leaves nothing to go on with in the small
  /// window. An episode about to follow is worth waiting for.
  bool get _canGoOn {
    if (widget.session == null ||
        _exitingPlayer ||
        _contentStopped ||
        _inPipMode ||
        _nativePipActive) {
      return false;
    }
    final PlaybackState state = ref.read(playbackControllerProvider);
    return state.error == null &&
        (!state.confirmedEnded || _autoNextTimer != null);
  }

  @override
  Future<void> close() => _exitPlayer();

  @override
  void playNext() => unawaited(_exitPlayer(playNext: true));

  @override
  void takeFocus() => _requestPlayerFocus();

  void _goBack() {
    if (canShrink) {
      unawaited(_shrink());
    } else {
      unawaited(_exitPlayer());
    }
  }

  /// Opens the page of what is playing, with the player small above it.
  Future<void> _openTitle(PlayerSession session) async {
    final PlayerHost host = ref.read(playerHostProvider.notifier);
    if (_canGoOn) {
      await _shrink();
      if (!mounted || !ref.read(playerHostProvider).small) return;
    } else {
      await _exitPlayer();
    }
    host.openTitle(session);
  }

  Future<void> _shrink() async {
    if (_isFullscreen && (kIsWeb || !_isMobile)) {
      await _setFullscreen(false);
      // The window can refuse to leave full screen. Stay as it is then.
      if (!mounted || (_isFullscreen && !kIsWeb)) return;
    }
    ref.read(playerHostProvider.notifier).shrink();
  }

  Future<void> _exitPlayer({
    bool playNext = false,
    String? selectEpisodeHref,
  }) async {
    final String exitReason = selectEpisodeHref != null
        ? 'episodeSelection'
        : playNext
        ? 'nextEpisode'
        : 'userClose';
    if (_exitingPlayer) {
      debugPrint('PlayerExit: reason=$exitReason duplicate=true');
      return;
    }
    final bool advancing = playNext || selectEpisodeHref != null;
    // When fully exiting the player (not advancing to the next episode) and the
    // local device is a GUEST in a watch party, leave the party automatically
    // and show a brief 2-second confirmation before the screen closes.
    // Hosts are intentionally excluded: the host stays in the party after
    // leaving the player so the session can continue when they re-open it.
    if (!advancing) {
      final WatchPartyRoomState party = ref.read(watchPartyProvider);
      if (party.isGuest) {
        unawaited(ref.read(watchPartyProvider.notifier).leave());
        if (mounted) {
          // The window has no room for a message, so the page shows it.
          (widget.small
                ? context.findRootAncestorStateOfType<ScaffoldMessengerState>()!
                : ScaffoldMessenger.of(context))
            ..clearSnackBars()
            ..showSnackBar(
              SnackBar(
                duration: const Duration(seconds: 2),
                content: Text(context.t('Left watch party')),
              ),
            );
        }
        if (!widget.small) {
          await Future<void>.delayed(const Duration(seconds: 2));
          if (!mounted) return;
        }
      }
    }
    final bool small = widget.small;
    final bool wasFullscreen =
        !small && (_isFullscreen || _restoreEdgeFullscreenAfterPip);
    _restoreEdgeFullscreenAfterPip = false;
    final int playbackGeneration = _playbackNotifier.playbackGeneration;
    final bool shouldStartNextFullscreen = playerContinuationStartsFullscreen(
      advancing: advancing,
      isMobile: !kIsWeb && _isMobile && !small,
      currentFullscreen: wasFullscreen,
    );
    final bool preserveFullscreenForNext =
        (_isMobile || kIsWeb) && shouldStartNextFullscreen;
    _preserveFullscreenForNextRoute = preserveFullscreenForNext;
    if (kDebugMode) {
      debugPrint(
        'PlayerFullscreen: platform=${defaultTargetPlatform.name} '
        'routeStartFullscreen=${widget.startInFullscreen} '
        'currentFullscreen=$wasFullscreen '
        'advancing=$advancing '
        'nextFullscreen=$shouldStartNextFullscreen '
        'preserveSystemUi=$preserveFullscreenForNext.',
      );
    }
    setState(() {
      _exitingPlayer = true;
    });
    _hideTimer?.cancel();
    _autoNextTimer?.cancel();

    // When leaving the player while in PiP, restore the window / bring the app
    // to the foreground first so the window is not stranded in its shrunken
    // always-on-top state and navigation opens normally.
    if (_inPipMode) {
      await Future.any(<Future<void>>[
        ref.read(pipControllerProvider).bringToForeground(),
        Future<void>.delayed(const Duration(milliseconds: 700)),
      ]);
      if (advancing) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }

    if (preserveFullscreenForNext) {
      if (!kIsWeb) {
        unawaited(
          SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
        );
      }
    } else if (!small) {
      await _setFullscreen(false);
      if (!mounted) return;
      if (!kIsWeb &&
          defaultTargetPlatform == TargetPlatform.macOS &&
          _isFullscreen) {
        // AppKit explicitly reported that the exit failed. Keep this route
        // alive so a later request can retry instead of opening the next player
        // while the native window is still full-screen.
        setState(() => _exitingPlayer = false);
        _scheduleHide();
        return;
      }
    }
    final PlaybackState playbackState = ref.read(playbackControllerProvider);
    final PlaybackRouteHint? playbackRoute =
        _playbackNotifier.provenPlaybackRoute;
    // Do not pop the route until the active engine session has been stopped.
    // This applies equally to online streams: letting route disposal race the
    // native player leaves audio/resources alive and can crash app shutdown.
    await _stopPlayback();
    if (!mounted) return;

    final PlayerSession? session = widget.session;
    final PlayerHost? host = session == null
        ? null
        : ref.read(playerHostProvider.notifier);
    final PlayerHandoff? handoff = advancing ? host?.handOff(session!) : null;
    final Object? result = selectEpisodeHref != null
        ? PlayerEpisodeSelectionResult(
            episodeHref: selectEpisodeHref,
            startInFullscreen: shouldStartNextFullscreen,
            serverId: playbackState.server?.id,
            serverTitle: playbackState.server?.name,
            qualityId: playbackState.quality?.id,
            qualityLabel: playbackState.quality?.label,
            handoff: handoff,
          )
        : playNext
        ? PlayerNextEpisodeResult(
            startInFullscreen: shouldStartNextFullscreen,
            serverId: playbackState.server?.id,
            serverTitle: playbackState.server?.name,
            qualityId: playbackState.quality?.id,
            qualityLabel: playbackState.quality?.label,
            voiceoverId: playbackState.voiceover?.id,
            voiceoverLabel: playbackState.voiceover?.label,
            playbackRouteHint: playbackRoute,
            handoff: handoff,
          )
        : null;

    debugPrint(
      'PlayerExit: reason=$exitReason resultType=${result.runtimeType} '
      'generation=$playbackGeneration '
      'startFullscreen=$shouldStartNextFullscreen '
      'currentEpisode=${widget.item.currentEpisodeId}',
    );

    if (host != null) {
      host.finish(session!, result);
      return;
    }
    setState(() {
      _allowRoutePop = true;
    });
    if (context.canPop()) {
      context.pop(result);
    } else {
      await Navigator.of(context).maybePop(result);
    }
  }

  void _prepareNextEpisode() {
    if (_exitingPlayer || widget.onPrepareNextEpisode == null) return;
    final PlaybackState playbackState = ref.read(playbackControllerProvider);
    if (!isSamePlaybackRouteItem(playbackState.item, widget.item)) return;
    widget.onPrepareNextEpisode!(
      PlayerNextEpisodeResult(
        serverId: playbackState.server?.id,
        serverTitle: playbackState.server?.name,
        qualityId: playbackState.quality?.id,
        qualityLabel: playbackState.quality?.label,
        voiceoverId: playbackState.voiceover?.id,
        voiceoverLabel: playbackState.voiceover?.label,
        playbackRouteHint: _playbackNotifier.provenPlaybackRoute,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_contentStopped ||
        !widget.item.allowedBy(ref.watch(metadataContentPolicyProvider))) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(context.t('Playback stopped due to content settings.')),
              TextButton(
                onPressed: () => unawaited(_exitPlayer()),
                child: Text(context.t('Back')),
              ),
            ],
          ),
        ),
      );
    }
    final PlaybackState state = ref.watch(playbackControllerProvider);
    _syncTvPlaybackObserver(state.engine);
    final PlayerEngine? engine = state.engine;
    final RemotePlayerEngine? tvEngine = engine is RemotePlayerEngine
        ? engine
        : null;
    final bool onTv = tvEngine != null;
    // The TV has the picture, so a phone may switch its screen off.
    _keepAwake(!(onTv && _isMobile) && (!widget.small || state.desiredPlaying));
    ref.listen<RemoteFailure?>(
      tvControllerProvider.select((TvState tv) => tv.failure),
      (_, RemoteFailure? failure) => _showTvFailure(failure),
    );
    final PlayerSettings settings =
        ref.watch(playerSettingsProvider).value ?? const PlayerSettings();
    ref.listen<bool?>(
      playerSettingsProvider.select(
        (value) => value.value?.macosEdgeToEdgeFullscreen,
      ),
      (_, enabled) {
        if (enabled != null) unawaited(_configureMacFullscreen(enabled));
      },
    );
    final SkipMarkers markers = _effectiveSkipMarkers(
      ref.watch(skipMarkersProvider).asData?.value,
      state.item?.skipMarkers ?? widget.item.skipMarkers,
    );
    final bool isYoutubeTrailer = _isYoutubeTrailerPlayback(state, widget.item);
    if (isYoutubeTrailer) {
      _attachTrailerCommands(state.engine);
      _autoNextTimer?.cancel();
      _autoNextTimer = null;
    } else {
      _attachTrailerCommands(null);
      _maybeScheduleAutoNext(state, settings);
    }

    // Opening a stream forces the controls visible (see _open). The one-shot
    // hide timer armed in initState races the source resolution and is already
    // spent by the time a slow stream finishes opening. On an
    // auto-advance leaves the chrome + cursor stranded because there is no user
    // interaction to re-arm it. Re-arm the hide whenever a stream finishes
    // opening (loading: true -> false).
    ref.listen<bool>(
      playbackControllerProvider.select((PlaybackState s) => s.loading),
      (bool? previous, bool next) {
        if (previous == true && !next && mounted) {
          _scheduleHide();
        }
      },
    );

    // The controls are all there is to see here while a TV has the picture.
    ref.listen<bool>(
      playbackControllerProvider.select(
        (PlaybackState s) => s.engine is RemotePlayerEngine,
      ),
      (_, bool onTv) {
        if (!mounted) return;
        if (onTv) _playbackNotifier.setControlsVisible(true);
        _scheduleHide();
      },
    );

    // Keep PiP overlay actions in sync with playback state changes.
    if (_inPipMode) {
      final bool nowPlaying = state.engine?.value.isPlaying ?? false;
      if (_lastPipIsPlaying != nowPlaying) {
        _lastPipIsPlaying = nowPlaying;
        unawaited(
          ref
              .read(pipControllerProvider)
              .updateParams(isPlaying: nowPlaying, hasNext: true),
        );
      }
    } else {
      _lastPipIsPlaying = null;
    }

    final bool tvPausedChromeNavigation =
        _isTv &&
        state.controlsVisible &&
        !state.locked &&
        !(state.engine?.state.value.isPlaying ?? false);
    final PlayerEngineState? engineValue = state.engine?.state.value;
    final bool forceChromeForLoading =
        state.loading &&
        (engineValue == null ||
            (!engineValue.isInitialized &&
                !engineValue.isPlaying &&
                engineValue.duration <= Duration.zero));
    final playerShortcuts = <ShortcutActivator, Intent>{
      const SingleActivator(LogicalKeyboardKey.space): _TogglePlayIntent(),
      if (!tvPausedChromeNavigation) ...const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.arrowLeft): _SeekIntent(
          backward: true,
        ),
        SingleActivator(LogicalKeyboardKey.arrowRight): _SeekIntent(
          backward: false,
        ),
      },
      if (!_isTv &&
          !_usesSystemVolumeOnly) ...const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.arrowUp): _VolumeIntent(up: true),
        SingleActivator(LogicalKeyboardKey.arrowDown): _VolumeIntent(up: false),
      },
      if (!_usesSystemVolumeOnly)
        const SingleActivator(LogicalKeyboardKey.keyM): _MuteIntent(),
      const SingleActivator(LogicalKeyboardKey.keyC): _SubtitlesIntent(),
      const SingleActivator(LogicalKeyboardKey.keyE): _EpisodesIntent(),
      const SingleActivator(LogicalKeyboardKey.keyQ): _QualityIntent(),
      const SingleActivator(LogicalKeyboardKey.keyF): _FullscreenIntent(),
      const SingleActivator(LogicalKeyboardKey.keyP, includeRepeats: false):
          _PipIntent(),
      const SingleActivator(LogicalKeyboardKey.keyV, includeRepeats: false):
          _SkipOrNextIntent(),
      const SingleActivator(LogicalKeyboardKey.keyZ, includeRepeats: false):
          _ZoomIntent(),
      const SingleActivator(LogicalKeyboardKey.escape): _BackIntent(),
    };

    return Shortcuts(
      shortcuts: state.error != null
          ? const <ShortcutActivator, Intent>{
              SingleActivator(LogicalKeyboardKey.escape): _BackIntent(),
            }
          : isYoutubeTrailer
          ? const <ShortcutActivator, Intent>{
              SingleActivator(LogicalKeyboardKey.keyF): _FullscreenIntent(),
              SingleActivator(LogicalKeyboardKey.escape): _BackIntent(),
            }
          : playerShortcuts,
      child: Actions(
        actions: <Type, Action<Intent>>{
          _TogglePlayIntent: CallbackAction<_TogglePlayIntent>(
            onInvoke: (_) {
              ref.read(playbackControllerProvider.notifier).togglePlay();
              return null;
            },
          ),
          _SeekIntent: CallbackAction<_SeekIntent>(
            onInvoke: (_SeekIntent intent) {
              _seekWithArrowFeedback(
                ref.read(playbackControllerProvider.notifier),
                intent.backward
                    ? -settings.seekInterval
                    : settings.seekInterval,
              );
              return null;
            },
          ),
          _VolumeIntent: CallbackAction<_VolumeIntent>(
            onInvoke: (_VolumeIntent intent) {
              final double current = state.engine?.value.volume ?? 1.0;
              final double next = (current + (intent.up ? 0.1 : -0.1)).clamp(
                0.0,
                1.0,
              );
              ref.read(playbackControllerProvider.notifier).setVolume(next);
              return null;
            },
          ),
          _MuteIntent: CallbackAction<_MuteIntent>(
            onInvoke: (_) {
              ref.read(playbackControllerProvider.notifier).toggleMute();
              return null;
            },
          ),
          _SubtitlesIntent: CallbackAction<_SubtitlesIntent>(
            onInvoke: (_) {
              ref
                  .read(playerSettingsProvider.notifier)
                  .setSubtitlesEnabled(!settings.subtitlesEnabled);
              return null;
            },
          ),
          _EpisodesIntent: CallbackAction<_EpisodesIntent>(
            onInvoke: (_) {
              _showEpisodes(
                context,
                state.item,
                onSelect: (String href) =>
                    unawaited(_exitPlayer(selectEpisodeHref: href)),
              );
              return null;
            },
          ),
          _QualityIntent: CallbackAction<_QualityIntent>(
            onInvoke: (_) {
              _showQualityMenu(context, ref);
              return null;
            },
          ),
          _BackIntent: CallbackAction<_BackIntent>(
            onInvoke: (_) {
              if (isYoutubeTrailer) {
                _handleTrailerEscapeShortcut();
              } else {
                _handleEscape();
              }
              return null;
            },
          ),
          _FullscreenIntent: CallbackAction<_FullscreenIntent>(
            onInvoke: (_) {
              if (isYoutubeTrailer) {
                _handleTrailerFullscreenShortcut();
              } else {
                _toggleFullscreen();
              }
              return null;
            },
          ),
          _PipIntent: CallbackAction<_PipIntent>(
            onInvoke: (_) {
              _enterPipIfSupported();
              return null;
            },
          ),
          _SkipOrNextIntent: CallbackAction<_SkipOrNextIntent>(
            onInvoke: (_) {
              _handleUniversalSkip();
              return null;
            },
          ),
          _ZoomIntent: CallbackAction<_ZoomIntent>(
            onInvoke: (_) {
              _setVideoZoomed(!_videoZoomed(settings));
              return null;
            },
          ),
          _NoopIntent: CallbackAction<_NoopIntent>(onInvoke: (_) => null),
        },
        child: PopScope<void>(
          canPop: _allowRoutePop,
          onPopInvokedWithResult: (bool didPop, Object? result) {
            if (didPop) {
              unawaited(_stopPlayback());
              return;
            }
            // Standard TV pattern: BACK first dismisses the on-screen chrome,
            // a second BACK exits. While loading or on error the chrome is
            // force-visible, so Back must still exit directly. Trailers
            // keep their single-BACK exit.
            final PlaybackState popState = ref.read(playbackControllerProvider);
            if (_isTv &&
                !_exitingPlayer &&
                !_isYoutubeTrailerPlayback(popState, widget.item) &&
                popState.controlsVisible &&
                !popState.loading &&
                popState.error == null) {
              _hideControls();
              return;
            }
            _goBack();
          },
          child: Focus(
            focusNode: _playerFocusNode,
            onFocusChange: (bool hasFocus) {
              if (!hasFocus) _cancelSpaceHold(restoreSpeed: true);
            },
            autofocus: !isYoutubeTrailer,
            canRequestFocus: !isYoutubeTrailer,
            onKeyEvent: (FocusNode node, KeyEvent event) {
              if (_nativePipActive) return KeyEventResult.handled;
              if (isYoutubeTrailer) {
                if (event is! KeyDownEvent) return KeyEventResult.ignored;
                if (event.logicalKey == LogicalKeyboardKey.keyF) {
                  _handleTrailerFullscreenShortcut();
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.escape) {
                  _handleTrailerEscapeShortcut();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              }
              return _handlePlayerKeyEvent(event, state, settings);
            },
            child: Scaffold(
              backgroundColor: Colors.black,
              body: _PlayerFullscreenViewport(
                layout: _fullscreenLayout,
                excludeSemantics: !isYoutubeTrailer,
                child: Stack(
                  children: <Widget>[
                    if (isYoutubeTrailer)
                      TrailerViewport(
                        onExit: () => unawaited(_exitPlayer()),
                        onToggleFullscreen: kIsWeb || _isMobile
                            ? null
                            : _toggleFullscreen,
                        isFullscreen: _isFullscreen,
                        child: state.error != null
                            ? _PlayerErrorOverlay(
                                error: state.error!,
                                onExit: () => unawaited(_exitPlayer()),
                              )
                            : state.loading && state.engine == null
                            ? const Center(child: _PlayerLoadingIndicator())
                            : PlayerVideoSurface(
                                controller: _exitingPlayer
                                    ? null
                                    : state.engine,
                                stretchVertical: false,
                                fillSurface: true,
                              ),
                      )
                    else
                      // The player and gesture layer remain present for native streams.
                      MouseRegion(
                        cursor: state.controlsVisible && !state.locked
                            ? SystemMouseCursors.basic
                            : SystemMouseCursors.none,
                        // Mobile WebKit can send hover before touch-down and
                        // again on release. Only the gesture overlay should
                        // toggle chrome for a tap (after the double-tap delay).
                        onHover: kIsWeb && _isMobile
                            ? null
                            : (_) => _showControls(),
                        onExit: (_) {
                          if (kIsWeb && _isMobile) return;
                          // Leaving the whole player proves that no nested
                          // timeline hover can still be valid, even if Flutter
                          // removed/rebuilt that MouseRegion without its exit.
                          // Active drag ownership remains separate.
                          _timelineInteractions.clearHovered();
                          if (_timelineInteractions.isDragging) {
                            _hideTimer?.cancel();
                            ref
                                .read(playbackControllerProvider.notifier)
                                .setControlsVisible(true);
                          } else {
                            _hideControls();
                          }
                        },
                        child: GestureOverlay(
                          controller: _gestureOverlayController,
                          onTap: _toggleControls,
                          onActivity: _showControls,
                          seekInterval: settings.seekInterval,
                          isMobile: _isMobile,
                          isZoomed: _videoZoomed(settings),
                          horizontalSwipeSeekEnabled:
                              settings.horizontalSwipeSeekEnabled,
                          enableGestures: !_inPipMode,
                          onToggleFullscreen: _toggleFullscreen,
                          onTogglePlay: () => ref
                              .read(playbackControllerProvider.notifier)
                              .togglePlay(),
                          onZoomChanged: (zoomed) =>
                              unawaited(_setVideoZoomed(zoomed)),
                          child: Stack(
                            fit: StackFit.expand,
                            children: <Widget>[
                              PlayerVideoSurface(
                                controller: _exitingPlayer
                                    ? null
                                    : state.engine,
                                stretchVertical: _videoZoomed(settings),
                              ),
                              if (state.error == null)
                                _TvScreen(small: widget.small || _inPipMode),
                              // Auto-skip always runs (logic widget, no UI).
                              _AutoSkipWorker(
                                state: state,
                                settings: settings,
                                markers: markers,
                              ),
                              // Hide the remaining controls in PiP because the window is too
                              // small to interact with and controls are via PiP actions.
                              if (!_inPipMode && !onTv)
                                _SubtitleOverlay(
                                  state: state,
                                  settings: widget.small
                                      ? _smallSubtitles(
                                          settings,
                                          MediaQuery.sizeOf(context).width,
                                        )
                                      : settings,
                                ),
                              if (!_inPipMode && !widget.small) ...<Widget>[
                                if (state.error == null)
                                  AnimatedOpacity(
                                    // Keep the chrome (incl. the back button)
                                    // visible & tappable while a stream is still
                                    // loading, so a stuck "00:00" load can always
                                    // be backed out of.
                                    opacity:
                                        (state.controlsVisible ||
                                                forceChromeForLoading) &&
                                            !state.locked
                                        ? 1
                                        : 0,
                                    duration: const Duration(milliseconds: 180),
                                    child: IgnorePointer(
                                      ignoring:
                                          (!state.controlsVisible &&
                                              !forceChromeForLoading) ||
                                          state.locked,
                                      child: _PlayerChrome(
                                        isZoomed: _videoZoomed(settings),
                                        onToggleZoom: () => unawaited(
                                          _setVideoZoomed(
                                            !_videoZoomed(settings),
                                          ),
                                        ),
                                        isFullscreen: _isFullscreen,
                                        isMobile: _isMobile,
                                        volumeControlsEnabled:
                                            tvEngine?.hasVolume ??
                                            !_usesSystemVolumeOnly,
                                        tvSeedFocusNode: _isTv
                                            ? _tvChromeSeedFocus
                                            : null,
                                        onExit: _goBack,
                                        opening: widget.item,
                                        onOpenTitle: switch (widget.session) {
                                          final PlayerSession session
                                              when session.hasTitlePage =>
                                            () =>
                                                unawaited(_openTitle(session)),
                                          _ => null,
                                        },
                                        onToggleFullscreen: _toggleFullscreen,
                                        timelineInteractions:
                                            _timelineInteractions,
                                        timelineHoverEpoch: _timelineHoverEpoch,
                                        onSelectEpisode: (String href) =>
                                            unawaited(
                                              _exitPlayer(
                                                selectEpisodeHref: href,
                                              ),
                                            ),
                                        onEnterNativePip: onTv
                                            ? null
                                            : _browserDisplay.supportsPip
                                            ? () =>
                                                  unawaited(_toggleBrowserPip())
                                            : _nativePipSupported
                                            ? () => unawaited(
                                                _handOffToNativePip(),
                                              )
                                            : _windowPipSupported
                                            ? () => unawaited(_enterWindowPip())
                                            : null,
                                      ),
                                    ),
                                  ),
                                if (state.temporarySpeedActive)
                                  _TemporarySpeedBadge(
                                    speed:
                                        state.engine?.value.playbackSpeed ??
                                        settings.playbackSpeed + 1,
                                    controlsVisible:
                                        state.controlsVisible && !state.locked,
                                  ),
                                if (state.error == null &&
                                    !state.locked &&
                                    state.seekPreviewPosition == null &&
                                    state.lastSkippedFrom == null)
                                  _SkipButtons(
                                    item: state.item ?? widget.item,
                                    controlsVisible: state.controlsVisible,
                                  ),
                                if (state.lastSkippedFrom != null)
                                  Positioned(
                                    right: 24,
                                    bottom: 116,
                                    child: FilledButton.icon(
                                      style: _overlayActionButtonStyle(),
                                      onPressed: ref
                                          .read(
                                            playbackControllerProvider.notifier,
                                          )
                                          .undoSkip,
                                      icon: const Icon(Icons.undo_rounded),
                                      label: Text(context.t('Undo skip')),
                                    ),
                                  ),
                                if (state.autoNextVisible &&
                                    state.confirmedEnded &&
                                    settings.showNextEpisodeButton &&
                                    !settings.autoplayNext)
                                  AutoNextOverlay(
                                    autoProceed: settings.autoplayNext,
                                    showButton: true,
                                    showCountdown: true,
                                    onProceed: () {
                                      final PlaybackState current = ref.read(
                                        playbackControllerProvider,
                                      );
                                      if (!current.confirmedEnded ||
                                          !current.autoNextVisible) {
                                        return;
                                      }
                                      ref
                                          .read(
                                            playbackControllerProvider.notifier,
                                          )
                                          .dismissAutoNext();
                                      unawaited(_exitPlayer(playNext: true));
                                    },
                                    onCancel: () => ref
                                        .read(
                                          playbackControllerProvider.notifier,
                                        )
                                        .dismissAutoNext(),
                                    onExpire: () {
                                      final PlaybackState current = ref.read(
                                        playbackControllerProvider,
                                      );
                                      if (!current.confirmedEnded ||
                                          !current.autoNextVisible) {
                                        return;
                                      }
                                      ref
                                          .read(
                                            playbackControllerProvider.notifier,
                                          )
                                          .dismissAutoNext();
                                      unawaited(_exitPlayer());
                                    },
                                  ),
                                if (state.error == null &&
                                    ref.watch(watchPartyProvider).isConnected)
                                  const Positioned(
                                    left: 16,
                                    right: 16,
                                    top: 78,
                                    child: SafeArea(
                                      child: Center(
                                        child: PartyWaitingBanner(
                                          inPlayer: true,
                                        ),
                                      ),
                                    ),
                                  ),
                                if (state.error != null)
                                  _PlayerErrorOverlay(
                                    error: state.error!,
                                    onExit: () => unawaited(_exitPlayer()),
                                  ),
                              ],
                              // Mini-player controls (Windows PiP): a small
                              // always-visible strip so the user can play/pause
                              // and restore the window from the shrunken state.
                              if (_inPipMode && _windowPipSupported)
                                _WindowPipOverlay(
                                  isPlaying:
                                      state.desiredPlaying ||
                                      (state.engine?.value.isPlaying ?? false),
                                  controlsVisible: state.controlsVisible,
                                  aspectRatio:
                                      state.engine?.value.aspectRatio ?? 16 / 9,
                                  onTogglePlay: () => ref
                                      .read(playbackControllerProvider.notifier)
                                      .togglePlay(),
                                  onExpand: () => unawaited(_exitWindowPip()),
                                  onMoveStart: () => unawaited(
                                    ref
                                        .read(pipControllerProvider)
                                        .startWindowMove(),
                                  ),
                                  windowPhysicalRect: () => ref
                                      .read(pipControllerProvider)
                                      .windowPhysicalRect(),
                                  setWindowPhysicalRect:
                                      (
                                        double x,
                                        double y,
                                        double w,
                                        double h,
                                      ) => ref
                                          .read(pipControllerProvider)
                                          .setWindowPhysicalRect(x, y, w, h),
                                ),
                            ],
                          ),
                        ),
                      ),
                    // Native PiP overlay sits OUTSIDE GestureOverlay so AbsorbPointer
                    // actually blocks mouse events before they reach it.
                    if (_nativePipActive)
                      Positioned.fill(
                        child: _NativePipOverlay(onCancel: () {}),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Subtitles for a window [width] wide. They grow with it up to their own size.
PlayerSettings _smallSubtitles(PlayerSettings settings, double width) {
  final double size = settings.subtitleFontSize;
  return settings.copyWith(
    subtitleFontSize: math.max(
      math.min(size, 11),
      size * math.min(width / 700, 1),
    ),
    subtitleBottomOffset: 8,
  );
}

bool _isYoutubeTrailerPlayback(PlaybackState state, MediaPlaybackItem item) {
  if (state.server?.id == 'youtube-trailer') return true;
  if (isYoutubeTrailerItem(item)) return true;
  return isSamePlaybackRouteItem(state.item, item) &&
      isYoutubeTrailerItem(state.item!);
}

class _QualityIntent extends Intent {
  const _QualityIntent();
}
