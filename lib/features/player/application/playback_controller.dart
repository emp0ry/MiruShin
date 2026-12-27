import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/deep_links/mirushin_deep_link.dart';
import '../../../core/diagnostics/player_diagnostics.dart';
import '../../../core/platform/legacy_js_names.dart';
import '../../../core/platform/tv_platform.dart';
import '../../../shared/models/media_item.dart';
import '../../addons/data/addon_media_session.dart';
import '../../addons/data/addon_transport.dart';
import '../../addons/data/anime_titles_service.dart';
import '../../library/application/canonical_library_repository.dart';
import '../../library/application/local_library_provider.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../../mirushin_id/application/portable_journal.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../../tracking/application/tracker_sync_coordinator.dart';
import '../../tracking/data/tracking_sync_store.dart';
import '../../watch/application/resume_choice.dart';
import '../../watch/application/stream_selection_preferences.dart';
import '../../watch/domain/normalized_models.dart';
import '../../watch/domain/stream_identity.dart';
import '../data/discord_rpc_service.dart';
import '../data/media_session_service.dart';
import '../data/subtitle_loader.dart';
import '../domain/offline_stall_recovery.dart';
import '../domain/playback_attempt_plan.dart';
import '../domain/playback_end_decision.dart';
import '../domain/playback_failure.dart';
import '../domain/player_models.dart';
import '../domain/player_volume_policy.dart';
import '../domain/remote_playback.dart';
import '../domain/seek_settle.dart';
import '../engine/local_hls_proxy.dart';
import '../engine/player_engine.dart';
import '../engine/player_engine_factory.dart';
import '../engine/remote_player_engine.dart';
import '../engine/seek_thumbnail.dart';
import '../engine/seek_thumbnail_extractor.dart';
import '../engine/seek_thumbnail_source.dart';
import 'discord_connection.dart';
import 'playback_activity.dart';
import 'player_settings.dart';
import 'resume_stability.dart';

export '../domain/playback_failure.dart';

part 'playback/playback_opening.dart';
part 'playback/playback_resume.dart';
part 'playback/playback_seeking.dart';
part 'playback/playback_seek_previews.dart';
part 'playback/playback_progress.dart';
part 'playback/playback_ending.dart';
part 'playback/playback_now_playing.dart';
part 'playback/playback_tv.dart';

/// Hook the watch-party host uses to broadcast its global playback changes to
/// guests. Implemented by the watch-party controller and registered via
/// [PlaybackController.setPlaybackSyncSink]. Kept in the player layer so the
/// player never depends on the watch-party feature (no import cycle).
abstract interface class PlaybackSyncSink {
  void onHostPlay(Duration position, double speed);
  void onHostPause(Duration position, double speed);
  void onHostSeek(Duration position, double speed, bool playing);
  void onHostSpeed(
    double speed,
    Duration position,
    bool playing, {
    bool temporary = false,
  });
  void onHostSourceChanged({required bool userInitiated});
}

final playbackControllerProvider =
    NotifierProvider<PlaybackController, PlaybackState>(PlaybackController.new);

typedef PlayerEngineBuilder =
    PlayerEngine Function({
      double? initialAspectRatio,
      required PlayerBackend backend,
      required bool youtubeEmbed,
    });

final playerEngineBuilderProvider = Provider<PlayerEngineBuilder>(
  (_) => createPlayerEngine,
);

Future<void> _ignorePlaybackTeardownErrors(Future<void> future) async {
  try {
    await future;
  } on Object {
    // Native/player resources can already be gone while the app is exiting.
  }
}

double displayedPlaybackSpeed(PlaybackState playback, PlayerSettings settings) {
  final PlayerEngine? engine = playback.engine;
  if (engine != null) {
    return engine.state.value.playbackSpeed.clamp(0.25, 3.0).toDouble();
  }
  // While a native engine is still being created, no non-default rate has
  // been accepted yet. Do not present the persisted target as already active.
  return playback.loading ? 1.0 : settings.playbackSpeed;
}

enum PlaybackPhase { preparing, connectingTorrent, startingDecoder, recovering }

class PlaybackState {
  const PlaybackState({
    this.item,
    this.engine,
    this.server,
    this.quality,
    this.voiceover,
    this.subtitle,
    this.subtitleCues = const <SubtitleCue>[],
    this.loading = false,
    this.phase = PlaybackPhase.preparing,
    this.torrentProgress,
    this.controlsVisible = true,
    this.locked = false,
    this.error,
    this.lastSkippedFrom,
    this.autoNextVisible = false,
    this.confirmedEnded = false,
    this.seekPreviewPosition,
    this.seekPreviewBufferedEnd,
    this.seekPreviewThumbnail,
    this.seekPreviewLoading = false,
    this.seekPreviewImageSurface = false,
    this.temporarySpeedActive = false,
    this.desiredPlaying = false,
    this.playPauseOperationInFlight = false,
    this.resumeStabilizing = false,
  });

  final MediaPlaybackItem? item;
  final PlayerEngine? engine;
  final MediaServer? server;
  final StreamQuality? quality;
  final VoiceOverTrack? voiceover;
  final SubtitleTrack? subtitle;
  final List<SubtitleCue> subtitleCues;
  final bool loading;
  final PlaybackPhase phase;
  final TorrentProgress? torrentProgress;
  final bool controlsVisible;
  final bool locked;
  final PlayerError? error;
  final Duration? lastSkippedFrom;
  final bool autoNextVisible;
  final bool confirmedEnded;
  final Duration? seekPreviewPosition;
  final Duration? seekPreviewBufferedEnd;
  final SeekThumbnail? seekPreviewThumbnail;
  final bool seekPreviewLoading;
  final bool seekPreviewImageSurface;
  final bool temporarySpeedActive;
  final bool desiredPlaying;
  final bool playPauseOperationInFlight;
  final bool resumeStabilizing;

  PlaybackState copyWith({
    MediaPlaybackItem? item,
    PlayerEngine? engine,
    bool clearEngine = false,
    MediaServer? server,
    StreamQuality? quality,
    VoiceOverTrack? voiceover,
    bool clearVoiceover = false,
    SubtitleTrack? subtitle,
    bool clearSubtitle = false,
    List<SubtitleCue>? subtitleCues,
    bool? loading,
    PlaybackPhase? phase,
    TorrentProgress? torrentProgress,
    bool? controlsVisible,
    bool? locked,
    PlayerError? error,
    bool clearError = false,
    Duration? lastSkippedFrom,
    bool clearLastSkippedFrom = false,
    bool? autoNextVisible,
    bool? confirmedEnded,
    Duration? seekPreviewPosition,
    Duration? seekPreviewBufferedEnd,
    SeekThumbnail? seekPreviewThumbnail,
    bool? seekPreviewLoading,
    bool? seekPreviewImageSurface,
    bool clearSeekPreviewPosition = false,
    bool clearSeekPreviewBufferedEnd = false,
    bool clearSeekPreviewThumbnail = false,
    bool? temporarySpeedActive,
    bool? desiredPlaying,
    bool? playPauseOperationInFlight,
    bool? resumeStabilizing,
  }) {
    return PlaybackState(
      item: item ?? this.item,
      engine: clearEngine ? null : engine ?? this.engine,
      server: server ?? this.server,
      quality: quality ?? this.quality,
      voiceover: clearVoiceover ? null : voiceover ?? this.voiceover,
      subtitle: clearSubtitle ? null : subtitle ?? this.subtitle,
      subtitleCues: subtitleCues ?? this.subtitleCues,
      loading: loading ?? this.loading,
      phase: phase ?? this.phase,
      torrentProgress: phase == null
          ? torrentProgress ?? this.torrentProgress
          : null,
      controlsVisible: controlsVisible ?? this.controlsVisible,
      locked: locked ?? this.locked,
      error: clearError ? null : error ?? this.error,
      lastSkippedFrom: clearLastSkippedFrom
          ? null
          : lastSkippedFrom ?? this.lastSkippedFrom,
      autoNextVisible: autoNextVisible ?? this.autoNextVisible,
      confirmedEnded: confirmedEnded ?? this.confirmedEnded,
      seekPreviewPosition: clearSeekPreviewPosition
          ? null
          : seekPreviewPosition ?? this.seekPreviewPosition,
      seekPreviewBufferedEnd:
          clearSeekPreviewPosition || clearSeekPreviewBufferedEnd
          ? null
          : seekPreviewBufferedEnd ?? this.seekPreviewBufferedEnd,
      seekPreviewThumbnail:
          clearSeekPreviewPosition || clearSeekPreviewThumbnail
          ? null
          : seekPreviewThumbnail ?? this.seekPreviewThumbnail,
      seekPreviewLoading: clearSeekPreviewPosition || clearSeekPreviewThumbnail
          ? false
          : seekPreviewLoading ?? this.seekPreviewLoading,
      seekPreviewImageSurface: clearSeekPreviewPosition
          ? false
          : seekPreviewImageSurface ?? this.seekPreviewImageSurface,
      temporarySpeedActive: temporarySpeedActive ?? this.temporarySpeedActive,
      desiredPlaying: desiredPlaying ?? this.desiredPlaying,
      playPauseOperationInFlight:
          playPauseOperationInFlight ?? this.playPauseOperationInFlight,
      resumeStabilizing: resumeStabilizing ?? this.resumeStabilizing,
    );
  }
}

const Duration _resumeSeekRetryTimeout = Duration(seconds: 75);
const Duration _engineCommandTimeout = Duration(seconds: 5);
// Fraction of an episode that counts as "watched". Matches the common anime
// convention where the last ~15% is the ED/credits + next-episode preview, so
// progress is committed before the stream actually reaches the end.
const double _watchedFraction = 0.85;

class PlaybackController extends Notifier<PlaybackState> {
  static const Duration _interactiveSeekDelay = Duration(milliseconds: 180);

  static const Duration _exitResourceTimeout = Duration(milliseconds: 700);

  static const double _temporaryPlaybackSpeedBoost = 1.0;

  bool get _usesSystemVolumeOnly => usesSystemVolumeOnly(
    isWeb: kIsWeb,
    platform: defaultTargetPlatform,
    isAndroidTv: TvPlatform.isAndroidTv,
  );

  // For the part files: an extension cannot use protected members.
  PlaybackState get _state => state;
  set _state(PlaybackState value) => state = value;
  Ref get _ref => ref;

  Timer? _progressTimer;
  Timer? _offlineStallTimer;
  Timer? _startupFrameTimer;
  Future<void>? _pendingEngineTeardown;
  DateTime? _startupDeadline;
  bool _offlineKickUsed = false;
  bool _offlineReopenUsed = false;
  int _subtitleIntent = 0;
  Timer? _undoTimer;
  // Pending appearance of the delayed next-episode button overlay (button mode).
  Timer? _autoNextOverlayTimer;
  // Latched when the user seeks to (or plays past) the very end of a reliable
  // stream. Some backends snap the reported position back to 0:00 at
  // end-of-stream, which would otherwise hide completion from both the progress
  // saver (episode never marked watched) and the auto-next trigger.
  bool _reachedNearEnd = false;
  // Highest playback position actually observed for the current episode. Used to
  // validate a backend completion signal: real playback reaches ~the duration
  // before completing, so a "completed" report while this high-water mark is
  // still far from the end is a spurious EOF (bad/reloaded stream) and must be
  // ignored. Survives an end-of-stream snap-back to 0:00.
  Duration _maxObservedPosition = Duration.zero;
  final PlaybackDurationEvidence _durationEvidence = PlaybackDurationEvidence();
  bool _prematureEofRecoveryActive = false;
  int _prematureEofRecoveryAttempts = 0;
  Duration? _prematureEofRecoveryNeedsProgressFrom;
  // Latched once the current episode crosses the watched threshold (85%). The
  // engine listener fires on every position tick, so this guarantees the
  // watched mark + AniList sync run exactly once and can't be cleared by a
  // later periodic save.
  bool _autoProgressMarked = false;
  // Latched once the auto-next overlay has been dismissed for the current
  // episode (countdown expired, cancelled, or advanced). Without it the
  // end-of-stream evaluators would re-show the overlay on the very next tick,
  // looping the countdown endlessly. Reset when a new episode loads.
  bool _autoNextDismissed = false;
  Timer? _interactiveSeekTimer;
  Timer? _seekPreviewTimer;
  Timer? _seekSettleTimer;
  Timer? _manualSeekEofQuarantineTimer;
  int _playbackGeneration = 0;
  int _discordRevision = 0;
  int _playbackActivityEpoch = 0;
  PlaybackRouteHint? _provenPlaybackRoute;
  int _seekPreviewGeneration = 0;
  int _manualSeekEpoch = 0;
  int? _manualSeekEofEpoch;
  Duration? _manualSeekEofTarget;
  int _engineStateEventEpoch = 0;
  int _streamRecoveryEpoch = 0;
  Future<void>? _streamRecovery;
  bool _automaticStreamRefreshUsed = false;
  Duration _retryPosition = Duration.zero;
  final _failedTransportRoutes = <PlaybackRoute>{};
  int? _manualSeekSettledAfterEngineEvent;
  DateTime? _manualSeekEofQuarantineUntil;
  int? _manualSeekRejectedBackendEofEpoch;
  bool _manualSeekOperationActive = false;
  String? _lastManualSeekEofLogKey;
  Duration _resumeGuardPosition = Duration.zero;
  DateTime? _resumeGuardUntil;
  PlayerEngine? _queuedSeekEngine;
  Duration? _queuedSeekTarget;
  bool _seekInFlight = false;
  Duration? _pendingSeekPreviewTarget;
  bool _seekPreviewInFlight = false;
  bool _playPauseOperationActive = false;
  ({bool playing, bool remote})? _pendingDesiredPlaying;
  Completer<void>? _playPauseDrainCompleter;
  int _playPauseIntentEpoch = 0;
  int _resumeStabilizeEpoch = 0;
  int _offlineStallWatchEpoch = 0;
  bool _offlineStallRecoveryActive = false;
  Duration _offlineStallObservedPosition = Duration.zero;
  DateTime? _offlineStallObservedAt;
  Duration _lastStablePausePosition = Duration.zero;
  PlayerEngine? _engineForDispose;
  final Expando<Future<void>> _engineDisposeFutures = Expando<Future<void>>(
    'playbackEngineDispose',
  );
  Future<void>? _finalProgressSaveBarrier;
  final Set<Future<void>> _progressSaves = {};
  _ProgressSession _progressSession = _ProgressSession();
  bool _preparingForExit = false;
  final SeekThumbnailRequestTracker _seekThumbnailRequests =
      SeekThumbnailRequestTracker();
  final SeekThumbnailService _seekThumbnailService = SeekThumbnailService(
    extractorFactory: createSeekThumbnailExtractor,
    // Browsers seek through a separate media element. Slow hardware and
    // cold HLS manifests also need room for the first native decode.
    extractionTimeout: kIsWeb
        ? const Duration(seconds: 5)
        : const Duration(milliseconds: 2400),
    onlineRequestTimeout: kIsWeb
        ? const Duration(seconds: 6)
        : const Duration(seconds: 4),
    offlineRequestTimeout: const Duration(milliseconds: 1800),
    // A typical episode needs roughly 240 entries at five-to-six-second
    // coverage. Keep enough room for long movies without making the cache
    // unbounded for unusually long streams.
    maxCacheEntries: 2400,
    maxCacheBytes: 96 * 1024 * 1024,
  );
  SeekThumbnailPlan? _seekThumbnailPlan;
  PlayerBackend _seekThumbnailBackend = PlayerBackend.auto;
  int _progressiveSeekPreviewGeneration = 0;
  int? _progressiveSeekPreviewActiveRequest;
  String? _progressiveSeekPreviewSession;
  PlayerEngine? _settlingSeekEngine;
  Duration? _settlingSeekTarget;
  Duration? _settlingSeekFrom;
  DateTime? _settlingSeekUntil;
  DateTime? _settlingSeekEarliestClear;
  int _temporarySpeedHolds = 0;

  /// The TV that takes the videos, for as long as it stays connected.
  RemoteTarget? _tv;
  void Function(RemoteTarget target, RemoteFailure failure)? _tvFailed;

  final Set<String> _syncedTrackerProgress = <String>{};

  // Cache of Russian (Shikimori) titles resolved on demand for the now-playing
  // surfaces, keyed by AniList id. Lets the media session / Discord show the
  // localized title without blocking playback while Shikimori is fetched.
  final Map<String, String> _russianTitleCache = <String, String>{};
  String? _russianTitleResolving;

  void Function()? _nextEpisodeHandler;
  void Function()? _prepareNextEpisodeHandler;

  // Remote commands carry their own origin. While a decoder is busy, local
  // controls must still respect guest permissions and reach the room.
  PlaybackSyncSink? _syncSink;
  bool _guestLocked = false;
  PlayerEngine? _guestNeedsTap;
  bool _guestCanControlPlayback = false;
  bool _guestCanSeek = false;
  bool _guestCanChangeSpeed = false;
  bool _guestCanChangeStream = false;
  Completer<bool>? _partySeek;
  bool lastPartySeekConfirmed = true;

  void _completePartySeek(bool confirmed) {
    final pending = _partySeek;
    if (pending == null) return;
    _partySeek = null;
    lastPartySeekConfirmed = confirmed;
    pending.complete(confirmed);
  }

  // Room commands must never change the personal speed saved by MiruShin ID.
  double? _roomPlaybackSpeed;
  double? _remoteTemporaryPlaybackSpeed;
  double? _driftBaseSpeed;
  double? _driftRate;
  PlayerEngine? _driftEngine;
  bool get partySeeking =>
      _partySeek != null ||
      _manualSeekOperationActive ||
      _seekInFlight ||
      _queuedSeekTarget != null;

  // A drift adjustment is local to the current engine. It must not update
  // user settings, be sent to other participants, or replace a speed hold.
  void correctPartyDrift(double factor) {
    final engine = state.engine;
    if (engine != _driftEngine) {
      _driftEngine = engine;
      _driftBaseSpeed = null;
      _driftRate = null;
    }
    // A TV changes its speed too slowly for small steps.
    if (engine == null ||
        engine is RemotePlayerEngine ||
        state.temporarySpeedActive ||
        _temporarySpeedHolds > 0) {
      return;
    }
    if (factor == 1 && _driftBaseSpeed == null) return;
    final base = _driftBaseSpeed ?? currentPlaybackSpeed;
    final rate = (base * factor).clamp(0.25, 3.0).toDouble();
    if (_driftRate == rate && factor != 1) return;
    _driftBaseSpeed = factor == 1 ? null : base;
    _driftRate = factor == 1 ? null : rate;
    unawaited(_ignorePlaybackTeardownErrors(engine.setPlaybackSpeed(rate)));
  }

  void setPlaybackSyncSink(PlaybackSyncSink? sink) {
    if (_syncSink != sink) _completePartySeek(false);
    _syncSink = sink;
    if (sink == null) {
      correctPartyDrift(1);
      _driftEngine = null;
      _clearRoomSpeed();
    }
  }

  void setGuestLocked(bool locked) {
    _guestLocked = locked;
    if (locked) {
      _autoNextOverlayTimer?.cancel();
      _autoNextOverlayTimer = null;
      if (state.autoNextVisible) {
        state = state.copyWith(autoNextVisible: false);
      }
    }
    if (!locked) {
      _clearRoomSpeed();
      _guestNeedsTap = null;
      _guestCanControlPlayback = false;
      _guestCanSeek = false;
      _guestCanChangeSpeed = false;
      _guestCanChangeStream = false;
    }
  }

  void setCurrentItemProgressIgnored(bool ignored) {
    final MediaPlaybackItem? item = state.item;
    if (item == null || item.ignoreProgress == ignored) return;
    state = state.copyWith(item: item.withIgnoreProgress(ignored));
    final PlayerEngine? engine = state.engine;
    if (!ignored && engine != null) {
      _evaluatePlaybackProgress(engine);
    }
  }

  void setGuestPermissions({
    required bool canControlPlayback,
    required bool canSeek,
    required bool canChangeSpeed,
    required bool canChangeStream,
  }) {
    _guestCanControlPlayback = canControlPlayback;
    _guestCanSeek = canSeek;
    _guestCanChangeSpeed = canChangeSpeed;
    _guestCanChangeStream = canChangeStream;
  }

  bool get _suppressPlaybackControl =>
      _guestLocked && !_guestCanControlPlayback;
  bool get _suppressSeekControl => _guestLocked && !_guestCanSeek;
  bool get _suppressSpeedControl => _guestLocked && !_guestCanChangeSpeed;
  bool get _suppressStreamControl => _guestLocked && !_guestCanChangeStream;
  bool get _suppressGuestGlobalControl => _guestLocked;
  bool get allowsEpisodeNavigation => !_suppressGuestGlobalControl;

  /// Current engine position, for the host heartbeat and guest drift checks.
  Duration get currentEnginePosition => _currentPositionFor(state.engine);
  // The native playing flag can lag a tap in either direction. Room
  // snapshots, buffering decisions and commands must agree on the intent.
  bool get wantsPlayback => state.desiredPlaying;
  bool get needsGuestTap =>
      _guestNeedsTap != null && _guestNeedsTap == state.engine;
  double get currentPlaybackSpeed {
    if (state.engine == _driftEngine && _driftBaseSpeed != null) {
      return _driftBaseSpeed!;
    }
    final PlayerSettings settings =
        ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    final double? remoteTemporarySpeed = _remoteTemporaryPlaybackSpeed;
    if (_temporarySpeedHolds <= 0 &&
        remoteTemporarySpeed != null &&
        state.temporarySpeedActive) {
      return remoteTemporarySpeed;
    }
    final PlayerEngine? engine = state.engine;
    if (engine != null) {
      return engine.state.value.playbackSpeed.clamp(0.25, 3.0).toDouble();
    }
    return _effectivePlaybackSpeed(settings);
  }

  final Map<PlayerEngine, AddonMediaSession> _addonMediaSessions = {};
  final Map<PlayerEngine, AddonCancellation> _addonMediaRequests = {};

  Future<void> _disposeEngineOnce(PlayerEngine engine) {
    final Future<void>? existing = _engineDisposeFutures[engine];
    if (existing != null) return existing;
    final AddonMediaSession? media = _addonMediaSessions.remove(engine);
    _addonMediaRequests.remove(engine)?.cancel();
    final Future<void> disposal = _ignorePlaybackTeardownErrors(
      _ignorePlaybackTeardownErrors(
        engine.dispose(),
      ).whenComplete(() => media?.close()),
    );
    _engineDisposeFutures[engine] = disposal;
    _pendingEngineTeardown = disposal;
    unawaited(
      disposal.whenComplete(() {
        if (identical(_pendingEngineTeardown, disposal)) {
          _pendingEngineTeardown = null;
        }
      }),
    );
    return disposal;
  }

  void _broadcastPlayState() {
    final PlaybackSyncSink? sink = _syncSink;
    if (sink == null || _suppressPlaybackControl) return;
    final Duration pos = currentEnginePosition;
    final double speed = currentPlaybackSpeed;
    if (state.desiredPlaying) {
      sink.onHostPlay(pos, speed);
    } else {
      sink.onHostPause(pos, speed);
    }
  }

  void _broadcastSeek(Duration target) {
    _syncSink?.onHostSeek(target, currentPlaybackSpeed, state.desiredPlaying);
  }

  void _broadcastSpeed(double speed, {bool temporary = false}) {
    // Guests follow the rate that really plays here.
    _syncSink?.onHostSpeed(
      math.min(speed, _maxPlaybackSpeed),
      currentEnginePosition,
      state.desiredPlaying,
      temporary: temporary,
    );
  }

  void _broadcastSourceChanged({required bool userInitiated}) {
    _syncSink?.onHostSourceChanged(userInitiated: userInitiated);
  }

  Future<void> applyRemotePlay() => _setDesiredPlaying(true, remote: true);

  Future<void> applyRemotePause() => _setDesiredPlaying(false, remote: true);

  Future<void> applyRemoteSeek(Duration position) async {
    // Do not unlock guest controls for the lifetime of an asynchronous seek.
    final engine = state.engine;
    if (engine == null || !engine.state.value.isInitialized) {
      lastPartySeekConfirmed = false;
      return;
    }
    final target = _clampSeekPosition(position, engine.state.value.duration);
    _clearResumeGuard();
    _notePausedResumeTarget(engine, target);
    _queueInteractiveSeek(engine, target, delay: Duration.zero, remote: true);
    await _partySeek?.future;
  }

  Future<void> applyRemoteSpeed(double speed, {bool temporary = false}) async {
    correctPartyDrift(1);
    if (temporary) {
      _remoteTemporaryPlaybackSpeed = speed;
      _diagnosticCommand('speed', 'watchParty.temporary', value: speed);
      await state.engine?.setPlaybackSpeed(speed);
      if (!ref.mounted || _remoteTemporaryPlaybackSpeed != speed) return;
      state = state.copyWith(temporarySpeedActive: true);
      _updateMediaSession();
    } else {
      await _setSpeed(speed, remote: true);
    }
  }

  void _clearRoomSpeed() {
    if (_remoteTemporaryPlaybackSpeed == null && _roomPlaybackSpeed == null) {
      return;
    }
    _roomPlaybackSpeed = null;
    _remoteTemporaryPlaybackSpeed = null;
    if (_temporarySpeedHolds > 0) return;
    final PlayerSettings settings =
        ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    _diagnosticCommand(
      'speed',
      'watchParty.restoreSpeed',
      value: settings.playbackSpeed,
    );
    unawaited(state.engine?.setPlaybackSpeed(settings.playbackSpeed));
    state = state.copyWith(temporarySpeedActive: false);
    _updateMediaSession();
  }

  void _diagnosticCommand(String command, String reason, {num? value}) {
    PlayerDiagnostics.instance.record('controller.command', {
      'command': command,
      'reason': reason,
      'value': ?value,
    });
  }

  @override
  PlaybackState build() {
    final activity = ref.read(playbackActivityProvider.notifier);
    void pauseFromSystem() {
      final PlayerEngine? e = state.engine;
      if (e != null && (state.desiredPlaying || e.state.value.isPlaying)) {
        unawaited(pause());
      }
    }

    MediaSessionService.init(
      onPlay: () {
        final PlayerEngine? e = state.engine;
        if (e != null && !state.desiredPlaying) {
          unawaited(_setDesiredPlaying(true));
        }
      },
      onPause: pauseFromSystem,
      onAudioLost: () {
        // Headphones and calls here do not concern the sound of the TV.
        if (state.engine is! RemotePlayerEngine) pauseFromSystem();
      },
      onTogglePlay: () => unawaited(togglePlay()),
      onNext: () {
        if (!_suppressGuestGlobalControl) _nextEpisodeHandler?.call();
      },
      onSeekTo: (Duration pos) => unawaited(seekTo(pos)),
    );
    ref.listen<SettingsState>(settingsProvider, (previous, next) {
      _updateMediaSession();
    });
    ref.listen<AsyncValue<PlayerSettings>>(playerSettingsProvider, (
      previous,
      next,
    ) {
      _updateMediaSession();
      final PlayerSettings? previousSettings = previous?.value;
      final PlayerSettings? nextSettings = next.value;
      if (nextSettings == null) return;
      if (previousSettings?.subtitlesEnabled != nextSettings.subtitlesEnabled ||
          previousSettings?.subtitleDelay != nextSettings.subtitleDelay) {
        _showTvSubtitles();
      }
      if (previousSettings?.seekPreviewsEnabled !=
          nextSettings.seekPreviewsEnabled) {
        if (nextSettings.seekPreviewsEnabled) {
          _enableSeekPreviewsForCurrentPlayback();
        } else {
          _disableSeekPreviews();
        }
        return;
      }
      final SeekPreviewMode? previousMode = previousSettings?.seekPreviewMode;
      final SeekPreviewMode nextMode = nextSettings.seekPreviewMode;
      if (previousMode != nextMode) {
        if (nextSettings.seekPreviewsEnabled &&
            nextMode == SeekPreviewMode.progressive) {
          _maybeStartProgressiveSeekPreviews();
        } else {
          _cancelProgressiveSeekPreviews(cancelActiveRequest: true);
        }
      }
    });
    ref.onDispose(() {
      _startupFrameTimer?.cancel();
      // Do not mutate another provider while Riverpod is tearing this one down.
      scheduleMicrotask(() => activity.setActive(false));
      _streamRecoveryEpoch++;
      _playbackGeneration++;
      _playPauseIntentEpoch++;
      _resumeStabilizeEpoch++;
      _progressTimer?.cancel();
      _stopOfflineStallWatch();
      _undoTimer?.cancel();
      _autoNextOverlayTimer?.cancel();
      _interactiveSeekTimer?.cancel();
      _seekPreviewTimer?.cancel();
      _seekSettleTimer?.cancel();
      _manualSeekEofQuarantineTimer?.cancel();
      unawaited(_ignorePlaybackTeardownErrors(DiscordRpcService.dispose()));
      unawaited(_ignorePlaybackTeardownErrors(_seekThumbnailService.dispose()));
      final PlayerEngine? engine = _engineForDispose;
      _engineForDispose = null;
      if (engine != null) {
        unawaited(_disposeEngineOnce(engine));
      }
    });
    return const PlaybackState();
  }

  void setNextEpisodeHandler(void Function()? handler) {
    _nextEpisodeHandler = handler;
  }

  void setPrepareNextEpisodeHandler(void Function()? handler) {
    _prepareNextEpisodeHandler = handler;
  }

  int get playbackGeneration => _playbackGeneration;

  /// Only a route that rendered video and advanced in real playback may guide
  /// the next episode. A successful open() alone is not enough.
  PlaybackRouteHint? get provenPlaybackRoute => _provenPlaybackRoute;

  @visibleForTesting
  void debugSetPlaybackState(PlaybackState value) {
    _engineForDispose = value.engine;
    state = value;
  }

  @visibleForTesting
  void debugSetMaxObservedPosition(Duration value) {
    _maxObservedPosition = value;
  }

  @visibleForTesting
  void debugEvaluatePlaybackProgress(PlayerEngine engine) {
    _engineStateEventEpoch++;
    _evaluatePlaybackProgress(engine);
  }

  @visibleForTesting
  bool debugManualSeekOwnsBackendEof(PlayerEngine engine) {
    return _manualSeekOwnsBackendEof(engine);
  }

  @visibleForTesting
  Duration debugSafeResumePosition(
    MediaPlaybackItem item,
    EpisodeProgress? progress,
  ) {
    return _safeResumePosition(item, progress);
  }

  Future<void> load(
    MediaPlaybackItem item, {
    PlaybackRouteHint? preferredPlaybackRoute,
  }) async {
    // Clear the previous title and any queued update even if opening fails.
    if (!item.canShareOnDiscord) {
      _discordRevision++;
      unawaited(
        _ignorePlaybackTeardownErrors(DiscordRpcService.clearActivity()),
      );
    }
    final loadEpoch = ++_streamRecoveryEpoch;
    _streamRecovery = null;
    _automaticStreamRefreshUsed = false;
    _offlineKickUsed = false;
    _offlineReopenUsed = false;
    _retryPosition = item.startPosition;
    _playbackActivityEpoch++;
    ref.read(playbackActivityProvider.notifier).setActive(true);
    debugPrint(
      '[DEBUG] load: S${item.seasonNumber}E${item.episodeNumber} ignoreProgress=${item.ignoreProgress}',
    );
    await waitForFinalProgressSave();
    if (!ref.mounted || loadEpoch != _streamRecoveryEpoch) return;
    // Invalidate listeners and EOF recovery immediately when a new item starts
    // loading. Resolution/progress lookup can await before _open creates the
    // replacement engine, so waiting until _open would leave a stale recovery
    // free to mutate the outgoing session during that gap.
    _playbackGeneration++;
    _provenPlaybackRoute = null;
    _stopOfflineStallWatch();
    _progressTimer?.cancel();
    _undoTimer?.cancel();
    _autoNextOverlayTimer?.cancel();
    _reachedNearEnd = false;
    _maxObservedPosition = Duration.zero;
    _durationEvidence.reset();
    _prematureEofRecoveryActive = false;
    _prematureEofRecoveryAttempts = 0;
    _prematureEofRecoveryNeedsProgressFrom = null;
    _resetManualSeekEofWindow();
    _autoProgressMarked = false;
    _autoNextDismissed = false;
    _playPauseIntentEpoch++;
    _resumeStabilizeEpoch++;
    _pendingDesiredPlaying = null;
    _lastStablePausePosition = Duration.zero;
    _clearInteractiveSeek();
    if (state.autoNextVisible ||
        state.confirmedEnded ||
        state.lastSkippedFrom != null ||
        state.seekPreviewPosition != null ||
        state.seekPreviewThumbnail != null) {
      state = state.copyWith(
        autoNextVisible: false,
        confirmedEnded: false,
        clearLastSkippedFrom: true,
        clearSeekPreviewPosition: true,
        clearSeekPreviewThumbnail: true,
        desiredPlaying: false,
        playPauseOperationInFlight: false,
        resumeStabilizing: false,
      );
    }
    if (item.servers.isEmpty) {
      final PlayerEngine? previous = _engineForDispose ?? state.engine;
      _engineForDispose = null;
      state = PlaybackState(
        item: item,
        error: const PlayerError(
          title: 'No stream',
          message: 'No playable server was provided.',
        ),
      );
      if (previous != null) await _disposeEngineOnce(previous);
      return;
    }
    final MediaServer server = item.servers.first;
    final StreamQuality quality = _initialQuality(
      server,
      explicitId: item.initialQualityId,
    );
    final VoiceOverTrack? voiceover = _voiceoverById(
      server.voiceovers,
      server.voiceoverId ?? item.initialVoiceoverId,
    );
    // A guest already has the host's exact position. A busy local library
    // must not delay opening the player, even when we save progress later.
    final EpisodeProgress? prog =
        !item.ignoreProgress &&
            item.startPolicy == PlaybackStartPolicy.resumeSaved
        ? await _loadProgressForItem(item)
        : null;
    if (!ref.mounted || loadEpoch != _streamRecoveryEpoch) return;
    _progressSession = _ProgressSession();
    final Duration startPos = _safeResumePosition(
      item,
      prog,
      session: _progressSession,
    );
    await _open(
      item: item,
      server: server,
      quality: quality,
      position: startPos,
      // The guest resolver starts playback after aligning to the latest
      // host state. Do not briefly play a paused episode while it loads.
      autoplay: !_guestLocked || _syncSink == null,
      voiceover: voiceover,
      clearVoiceover: voiceover == null,
      preferredPlaybackRoute: preferredPlaybackRoute,
    );
    // A host load is a global source/episode change. Guest loads caused by
    // synchronization are marked non-user-initiated and ignored by the party
    // controller, so they cannot loop back as stream-change requests.
    if (ref.mounted && identical(state.item, item)) {
      _broadcastSourceChanged(userInitiated: false);
    }
  }

  /// Waits for the outgoing playback checkpoint even if route cleanup timed out.
  Future<void> waitForFinalProgressSave() async {
    final Future<void>? pending = _finalProgressSaveBarrier;
    if (pending == null) return;
    try {
      await pending;
    } catch (_) {
      // The barrier is best-effort; failed persistence should not block opening.
    }
  }

  Future<void> prepareForExit() async {
    _preparingForExit = true;
    try {
      await stop();
    } finally {
      if (ref.mounted && ref.exists(mirushinIdProvider)) {
        await ref.read(mirushinIdProvider)?.flushPending();
      }
    }
  }

  Future<void> stop() async {
    _startupFrameTimer?.cancel();
    _streamRecoveryEpoch++;
    _streamRecovery = null;
    final int activityEpoch = _playbackActivityEpoch;
    unawaited(MediaSessionService.clearNowPlaying());
    unawaited(_ignorePlaybackTeardownErrors(DiscordRpcService.clearActivity()));
    final MediaPlaybackItem? item = state.item;
    final PlayerEngine? engine = _engineForDispose ?? state.engine;
    Future<void>? finalProgressSave;
    if (item != null && engine != null && !item.ignoreProgress) {
      late final Future<void> barrier;
      barrier = _saveProgress(item, engine, finalCheckpoint: true)
          .catchError((Object _) {
            // Exiting should still release the native player if persistence is busy.
          })
          .whenComplete(() {
            if (identical(_finalProgressSaveBarrier, barrier)) {
              _finalProgressSaveBarrier = null;
            }
          });
      _finalProgressSaveBarrier = barrier;
      finalProgressSave = barrier;
    }
    _playbackGeneration++;
    _playPauseIntentEpoch++;
    _resumeStabilizeEpoch++;
    _pendingDesiredPlaying = null;
    _temporarySpeedHolds = 0;
    _progressTimer?.cancel();
    _stopOfflineStallWatch();
    _undoTimer?.cancel();
    _autoNextOverlayTimer?.cancel();
    _clearInteractiveSeek();
    _cancelSeekThumbnailRequests();
    _prematureEofRecoveryActive = false;
    _prematureEofRecoveryAttempts = 0;
    _prematureEofRecoveryNeedsProgressFrom = null;
    _resetManualSeekEofWindow();
    _engineForDispose = null;
    state = const PlaybackState();

    // Engine disposal starts before preview cleanup or progress persistence.
    // Both can perform I/O; neither may keep native playback audible after the
    // route is gone.
    final Future<void>? engineDisposal = engine == null
        ? null
        : _disposeEngineOnce(engine);
    final pendingTeardown = engineDisposal ?? _pendingEngineTeardown;
    final previewTeardown = _ignorePlaybackTeardownErrors(
      _seekThumbnailService.reset().then((_) {
        _seekThumbnailPlan = null;
        _seekThumbnailBackend = PlayerBackend.auto;
      }),
    );
    try {
      if (_preparingForExit) {
        final elapsed = Stopwatch()..start();
        // Decoder teardown can wait on a seek or a remote media read. Only
        // resources which cannot write to the library share this deadline.
        final resources = Future.wait<void>([previewTeardown, ?pendingTeardown])
            .timeout(
              _exitResourceTimeout,
              onTimeout: () {
                debugPrint(
                  'MiruShin shutdown: player resources reached the deadline.',
                );
                return [];
              },
            );
        // Older timer checkpoints may still be writing. Drain them all even
        // when decoder teardown reached its deadline.
        final checkpoints =
            Future.wait<void>([
              ..._progressSaves,
              ?finalProgressSave,
            ]).whenComplete(() {
              debugPrint(
                'MiruShin shutdown: player checkpoints settled in ${elapsed.elapsedMilliseconds}ms.',
              );
            });
        await Future.wait<void>([
          resources.then((_) {}),
          checkpoints.then((_) {}),
        ]);
      } else {
        await previewTeardown.timeout(_engineCommandTimeout, onTimeout: () {});
        await pendingTeardown?.timeout(_engineCommandTimeout, onTimeout: () {});
      }
    } finally {
      if (!_preparingForExit) await finalProgressSave;
      _resumeGuardPosition = Duration.zero;
      _resumeGuardUntil = null;
      // Loading can still be awaiting progress with state.item == null. Only
      // this captured session may release the gate, even after teardown fails.
      if (ref.mounted &&
          activityEpoch == _playbackActivityEpoch &&
          state.item == null) {
        ref.read(playbackActivityProvider.notifier).setActive(false);
      }
    }
  }

  Future<void> pause() => _setDesiredPlaying(false);

  Future<void> _setDesiredPlaying(
    bool desiredPlaying, {
    bool remote = false,
  }) async {
    if (!remote && _suppressPlaybackControl) return;
    _guestNeedsTap = null;
    final PlayerEngine? engine = state.engine;
    if (engine == null) {
      state = state.copyWith(
        desiredPlaying: desiredPlaying,
        playPauseOperationInFlight: false,
        resumeStabilizing: false,
      );
      if (!remote && state.loading) _broadcastPlayState();
      return;
    }

    final bool alreadyDesired = state.desiredPlaying == desiredPlaying;
    final bool nativeMatches = desiredPlaying
        ? engine.state.value.isPlaying || state.resumeStabilizing
        : !engine.state.value.isPlaying && !state.resumeStabilizing;
    if (alreadyDesired && (nativeMatches || _playPauseOperationActive)) {
      // A manual pause during a buffering wait cancels automatic resume even
      // when the decoder is already paused.
      if (!remote && !desiredPlaying) _broadcastPlayState();
      return _playPauseDrainCompleter?.future;
    }

    _pendingDesiredPlaying = (playing: desiredPlaying, remote: remote);
    state = state.copyWith(
      desiredPlaying: desiredPlaying,
      playPauseOperationInFlight: true,
      resumeStabilizing: desiredPlaying ? state.resumeStabilizing : false,
    );

    final Completer<void> completer = _playPauseDrainCompleter ??=
        Completer<void>();
    // Announce the accepted intent now. The decoder may report the old
    // state even after its Future completes, or a newer tap may supersede it.
    if (!remote) _broadcastPlayState();
    if (!_playPauseOperationActive) {
      unawaited(_drainPlayPauseIntents());
    }
    return completer.future;
  }

  Future<void> _drainPlayPauseIntents() async {
    if (_playPauseOperationActive) return;
    _playPauseOperationActive = true;
    Object? failure;
    StackTrace? failureStack;

    try {
      while (_pendingDesiredPlaying != null) {
        final intent = _pendingDesiredPlaying!;
        _pendingDesiredPlaying = null;
        final int epoch = ++_playPauseIntentEpoch;
        await _applyDesiredPlaying(
          intent.playing,
          epoch,
          remote: intent.remote,
        );
      }
    } on Object catch (error, stackTrace) {
      failure = error;
      failureStack = stackTrace;
      if (kDebugMode) {
        debugPrint('Play/pause intent failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
    } finally {
      _playPauseOperationActive = false;
      state = state.copyWith(playPauseOperationInFlight: false);
      final Completer<void>? completer = _playPauseDrainCompleter;
      _playPauseDrainCompleter = null;
      if (completer != null && !completer.isCompleted) {
        if (failure == null) {
          completer.complete();
        } else {
          completer.completeError(failure, failureStack);
        }
      }
      if (_pendingDesiredPlaying != null) {
        unawaited(_drainPlayPauseIntents());
      }
    }
  }

  Future<void> _applyDesiredPlaying(
    bool desiredPlaying,
    int epoch, {
    required bool remote,
  }) async {
    PlayerDiagnostics.instance.record('controller.playIntent', {
      'playing': desiredPlaying,
      'epoch': epoch,
      'reason': remote ? 'watchParty' : 'localIntent',
    });
    final PlayerEngine? engine = state.engine;
    if (engine == null) return;
    if (desiredPlaying) {
      await _applyPlayIntent(engine, epoch);
    } else {
      await _applyPauseIntent(engine, epoch);
    }
  }

  Future<void> _applyPauseIntent(PlayerEngine engine, int epoch) async {
    _resumeStabilizeEpoch++;
    final Duration pausePosition = _currentPositionFor(engine);
    _lastStablePausePosition = pausePosition;
    state = state.copyWith(desiredPlaying: false, resumeStabilizing: false);

    if (state.engine != engine || epoch != _playPauseIntentEpoch) return;
    if (_syncSink != null ||
        engine is BrowserResumeProbe ||
        engine.state.value.isPlaying ||
        engine.state.value.isBuffering) {
      _diagnosticCommand('pause', 'playPauseIntent');
      await engine.pause();
    }
    if (state.engine != engine || epoch != _playPauseIntentEpoch) return;

    _lastStablePausePosition = _currentPositionFor(engine);
    _updateMediaSession();
    final item = state.item;
    if (item != null &&
        !item.ignoreProgress &&
        ref.read(mirushinIdProvider)?.portableEnabled == true) {
      // Remember the pause before a later pull can replace the journal.
      // The regular timer and shutdown will skip this same position.
      unawaited(_saveProgress(item, engine).catchError((Object _) {}));
    }
  }

  Future<void> _applyPlayIntent(PlayerEngine engine, int epoch) async {
    final Duration resumePosition = _resumePositionFor(engine);
    state = state.copyWith(desiredPlaying: true, resumeStabilizing: true);

    if (engine case BrowserResumeProbe(sourceDiscarded: true)) {
      // Neither a seek nor a play can restore an empty HTML media element.
      unawaited(
        _reopenForResumeRecovery(
          engine,
          resumePosition,
          ++_resumeStabilizeEpoch,
        ),
      );
      return;
    }
    final resumeEpoch = _resumeStabilizeEpoch;
    final PlayerEngineState before = engine.state.value;
    if (resumePositionNeedsCorrection(
      position: before.position,
      resumeFrom: resumePosition,
    )) {
      try {
        await _seekEngineTo(
          engine,
          resumePosition,
          reason: 'Resume correction seek',
        );
      } on Object catch (error) {
        if (kDebugMode) {
          debugPrint('Resume correction seek ignored: $error');
        }
      }
    }

    if (state.engine != engine ||
        epoch != _playPauseIntentEpoch ||
        !state.desiredPlaying) {
      return;
    }
    if (_syncSink != null || !engine.state.value.isPlaying) {
      _diagnosticCommand('play', 'playPauseIntent');
      try {
        await _playForResume(engine);
      } on PlaybackNeedsTap {
        if (state.engine == engine &&
            epoch == _playPauseIntentEpoch &&
            state.desiredPlaying &&
            _pendingDesiredPlaying == null) {
          if (_guestLocked) _guestNeedsTap = engine;
          state = state.copyWith(
            desiredPlaying: false,
            resumeStabilizing: false,
          );
          _updateMediaSession();
          if (!_guestLocked) _broadcastPlayState();
        }
        return;
      }
    }
    if (state.engine != engine ||
        epoch != _playPauseIntentEpoch ||
        !state.desiredPlaying) {
      return;
    }

    // A newer interactive seek owns the resume target.
    if (engine is BrowserResumeProbe && resumeEpoch != _resumeStabilizeEpoch) {
      return;
    }
    state = state.copyWith(desiredPlaying: true, resumeStabilizing: true);
    _updateMediaSession();
    _startResumeStabilityWatch(engine, resumePosition);
  }

  // Save progress from the native player (position is known, engine is paused).
  // Bypasses the FVP engine position entirely.
  Future<void> saveNativeProgress({
    required int positionMs,
    required int durationMs,
    bool completed = false,
  }) {
    if (_preparingForExit) return Future<void>.value();
    return _trackProgressSave(
      _saveNativeProgressNow(positionMs, durationMs, completed),
    );
  }

  Future<void> _saveNativeProgressNow(
    int positionMs,
    int durationMs,
    bool completed,
  ) async {
    final MediaPlaybackItem? item = state.item;
    if (item == null) return;
    if (item.ignoreProgress) return;

    final session = _progressSession;
    final account = ref.read(mirushinIdProvider);
    final source = state.server?.portableSourceHint;
    final int positionSeconds = positionMs ~/ 1000;
    final int durationSeconds = durationMs ~/ 1000;
    final PlaybackEndEvaluation end = evaluateNativePlaybackEnd(
      positionMs: positionMs,
      durationMs: durationMs,
      backendCompleted: completed,
    );
    final bool resetToStart = end.confirmedEnded;
    final int savePosition = resetToStart ? 0 : positionSeconds;
    final bool saveCompleted =
        end.confirmedEnded || end.watchedThresholdReached;

    // Latch the watched mark so a later FVP save can't clear it. Only latch
    // end-of-stream only when genuinely finished. At 85% there is still about 15% left,
    // and _reachedNearEnd would otherwise pop the auto-next overlay on restore.
    if (saveCompleted) {
      _autoProgressMarked = true;
      session.localWatched = true;
    }
    // The inline engine stays paused behind the native player. Do not let
    // its timer or teardown replace the native position before it seeks.
    session.inlineAtHandoff = (
      _playbackGeneration,
      _manualSeekEpoch,
      currentEnginePosition.inSeconds,
    );
    final publish = session.observe(
      savePosition,
      _manualSeekEpoch,
      completed: resetToStart,
    );
    await Future.wait<void>([
      if (publish)
        _recordPlayerPosition(
          account,
          item,
          offset: savePosition,
          duration: durationSeconds,
          completed: resetToStart,
          source: source,
        ),
      _persistNativeProgress(
        item,
        offset: savePosition,
        duration: durationSeconds,
        watched: saveCompleted,
        completed: resetToStart,
      ),
    ]);
  }

  Future<void> _persistNativeProgress(
    MediaPlaybackItem item, {
    required int offset,
    required int duration,
    required bool watched,
    required bool completed,
  }) async {
    if (completed) {
      _reachedNearEnd = true;
      state = state.copyWith(confirmedEnded: true);
    }

    final bool syncEnabled =
        (ref.read(playerSettingsProvider).value ?? const PlayerSettings())
            .autoAnilistSync;
    await ref
        .read(localLibraryProvider.notifier)
        .saveEpisodeProgress(
          mediaId: item.id,
          season: item.seasonNumber,
          episode: item.episodeNumber,
          positionSeconds: offset,
          durationSeconds: duration > 0 ? duration : null,
          completed: watched,
          mediaItem: _trackingMediaItem(item),
        );
    if (!ref.mounted) return;
    if (syncEnabled) {
      await ref
          .read(localLibraryProvider.notifier)
          .updateWatchProgress(
            mediaId: item.id,
            seasonNumber: item.seasonNumber,
            episodeNumber: item.episodeNumber,
            positionFraction: watched
                ? 1.0
                : (duration > 0 ? offset / duration : null),
          );
    }

    if (watched && syncEnabled) {
      await _trySyncTrackers(
        item,
        item.episodeNumber.round(),
        syncToProviders: syncEnabled,
      );
    }
  }

  Future<void> togglePlay() async {
    // A browser may require a gesture to start the host's video. That tap
    // only unlocks this decoder, even when the guest cannot control the room.
    if (needsGuestTap) return applyRemotePlay();
    if (_suppressPlaybackControl) return;
    final PlayerEngine? engine = state.engine;
    if (engine == null) return;
    if (_queuedSeekEngine == engine && _queuedSeekTarget != null) {
      unawaited(_flushInteractiveSeek());
    }
    final bool effectivePlaying =
        _syncSink != null ||
            state.playPauseOperationInFlight ||
            state.resumeStabilizing
        ? state.desiredPlaying
        : engine.state.value.isPlaying;
    await _setDesiredPlaying(!effectivePlaying);
  }

  Future<void> seekBy(Duration offset, {Duration? flushDelay}) async {
    if (_suppressSeekControl) return;
    final PlayerEngine? engine = state.engine;
    if (engine == null || !engine.state.value.isInitialized) return;
    final Duration duration = engine.state.value.duration;
    final Duration target = _clampSeekPosition(
      _seekBaseFor(engine) + offset,
      duration,
    );
    _clearResumeGuard();
    _notePausedResumeTarget(engine, target);
    _queueInteractiveSeek(
      engine,
      target,
      delay: flushDelay ?? _interactiveSeekDelay,
    );
  }

  Future<void> seekTo(Duration position) async {
    if (_suppressSeekControl) return;
    final PlayerEngine? engine = state.engine;
    if (engine == null || !engine.state.value.isInitialized) return;
    final Duration duration = engine.state.value.duration;
    final Duration target = _clampSeekPosition(position, duration);
    _clearResumeGuard();
    _notePausedResumeTarget(engine, target);
    _queueInteractiveSeek(engine, target, delay: Duration.zero);
  }

  /// Persist the current episode as watched immediately, bypassing the periodic
  /// saver. Used before auto-advancing and on seek-to-end so the episode is
  /// never left unwatched when the next one starts.
  Future<void> markCurrentEpisodeWatched() async {
    if (!state.confirmedEnded || !_reachedNearEnd) return;
    await _markCurrentCompleted(showNext: false);
  }

  void previewSeekTo(Duration position) {
    final PlayerEngine? engine = state.engine;
    if (engine == null || !engine.state.value.isInitialized) return;
    final Duration duration = engine.state.value.duration;
    final Duration clamped = _clampSeekPosition(position, duration);
    _cancelSeekSettle(clearPreview: false);
    _setSeekPreview(engine, clamped);

    final SeekThumbnailPlan? plan = _seekThumbnailPlan;
    final bool imageSurface =
        _seekPreviewsEnabled() &&
        seekThumbnailExtractionSupported &&
        plan != null &&
        plan.candidates.isNotEmpty;
    final bool progressiveTimeline =
        imageSurface && _progressiveSeekPreviewsEnabled(plan);
    final SeekThumbnail? cached = imageSurface
        ? _seekThumbnailService.cachedFor(plan, clamped, duration: duration)
        : null;
    final SeekThumbnail? visibleThumbnail = progressiveTimeline
        ? cached ??
              _seekThumbnailService.nearestCachedFor(
                plan,
                clamped,
                duration: duration,
                maxDistance: duration,
                preferLaterOnTie: true,
              ) ??
              state.seekPreviewThumbnail
        : cached ??
              (imageSurface
                  ? state.seekPreviewThumbnail ??
                        _seekThumbnailService.nearestCachedFor(
                          plan,
                          clamped,
                          duration: duration,
                        )
                  : null);
    state = state.copyWith(
      seekPreviewThumbnail: visibleThumbnail,
      clearSeekPreviewThumbnail: !imageSurface,
      seekPreviewLoading: progressiveTimeline && visibleThumbnail == null,
      seekPreviewImageSurface: visibleThumbnail != null,
    );
    if (cached != null) {
      _seekPreviewTimer?.cancel();
      _pendingSeekPreviewTarget = null;
      return;
    }
    if (progressiveTimeline) {
      _maybeStartProgressiveSeekPreviews();
    } else if (imageSurface) {
      _queueSeekPreviewFrame(clamped);
    }
  }

  /// Starts a hover/drag preview session without mutating the main engine.
  void beginSeekPreview() {
    _seekPreviewGeneration++;
    _seekPreviewTimer?.cancel();
    _seekPreviewTimer = null;
    _pendingSeekPreviewTarget = null;
    _seekThumbnailRequests.invalidate();
    final SeekThumbnailPlan? plan = _seekThumbnailPlan;
    if (plan == null || !_progressiveSeekPreviewsEnabled(plan)) {
      _seekThumbnailService.cancelPending();
    }
  }

  /// Ends slider interaction. The committed seek remains a separate operation.
  void endSeekPreview() {
    _seekPreviewGeneration++;
    _seekPreviewTimer?.cancel();
    _seekPreviewTimer = null;
    _pendingSeekPreviewTarget = null;
    _seekThumbnailRequests.invalidate();
    final SeekThumbnailPlan? plan = _seekThumbnailPlan;
    if (plan == null || !_progressiveSeekPreviewsEnabled(plan)) {
      _seekThumbnailService.cancelPending();
    }
    if (state.seekPreviewLoading) {
      state = state.copyWith(seekPreviewLoading: false);
    }
    _maybeStartProgressiveSeekPreviews();
  }

  /// Ends a desktop hover preview without committing a seek.
  void cancelSeekPreview() {
    endSeekPreview();
    if (state.seekPreviewPosition != null ||
        state.seekPreviewThumbnail != null ||
        state.seekPreviewImageSurface) {
      state = state.copyWith(
        clearSeekPreviewPosition: true,
        clearSeekPreviewThumbnail: true,
        seekPreviewImageSurface: false,
      );
    }
  }

  Future<void> setSpeed(double speed) => _setSpeed(speed, remote: false);

  Future<void> _setSpeed(double speed, {required bool remote}) async {
    if (!remote && _suppressSpeedControl) return;
    correctPartyDrift(1);
    _remoteTemporaryPlaybackSpeed = null;
    if (remote || _guestLocked) {
      _roomPlaybackSpeed = speed;
    } else {
      _roomPlaybackSpeed = null;
      await ref.read(playerSettingsProvider.notifier).setSpeed(speed);
      if (!ref.mounted) return;
    }
    final PlayerSettings settings =
        ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    _diagnosticCommand(
      'speed',
      remote ? 'watchParty' : 'user.speedSetting',
      value: _effectivePlaybackSpeed(settings),
    );
    await state.engine?.setPlaybackSpeed(_effectivePlaybackSpeed(settings));
    state = state.copyWith(temporarySpeedActive: _temporarySpeedHolds > 0);
    _updateMediaSession();
    if (!remote) _broadcastSpeed(speed);
  }

  Future<bool> beginTemporarySpeed() async {
    if (_suppressSpeedControl) return false;
    correctPartyDrift(1);
    final PlayerEngine? engine = state.engine;
    if (engine == null) return false;
    _remoteTemporaryPlaybackSpeed = null;
    _temporarySpeedHolds += 1;
    final PlayerSettings settings =
        ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    final double temporarySpeed = _effectivePlaybackSpeed(settings);
    _diagnosticCommand('speed', 'user.temporarySpeed', value: temporarySpeed);
    await engine.setTemporaryPlaybackSpeed(temporarySpeed);
    state = state.copyWith(temporarySpeedActive: true);
    _updateMediaSession();
    _broadcastSpeed(temporarySpeed, temporary: true);
    return true;
  }

  Future<void> endTemporarySpeed() async {
    if (_temporarySpeedHolds <= 0) return;
    _temporarySpeedHolds -= 1;
    if (_temporarySpeedHolds > 0) return;
    _remoteTemporaryPlaybackSpeed = null;
    final PlayerSettings settings =
        ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    final speed = _effectivePlaybackSpeed(settings);
    _diagnosticCommand('speed', 'user.restoreSpeed', value: speed);
    await state.engine?.setTemporaryPlaybackSpeed(speed);
    state = state.copyWith(temporarySpeedActive: false);
    _updateMediaSession();
    _broadcastSpeed(speed);
  }

  double get _maxPlaybackSpeed =>
      state.engine?.maxPlaybackSpeed ?? playerPlaybackSpeedOptions.last;

  double _effectivePlaybackSpeed(PlayerSettings settings) {
    final base = _roomPlaybackSpeed ?? settings.playbackSpeed;
    if (_temporarySpeedHolds <= 0) return _remoteTemporaryPlaybackSpeed ?? base;
    return math.min(base + _temporaryPlaybackSpeedBoost, _maxPlaybackSpeed);
  }

  Future<void> setVolume(double volume) async {
    // The volume of the TV is its own and not a setting of this app.
    if (state.engine case final RemotePlayerEngine tv) {
      await tv.setVolume(volume.clamp(0, 1));
      return;
    }
    final double effective = effectivePlayerOutputVolume(
      configuredVolume: volume,
      systemVolumeOnly: _usesSystemVolumeOnly,
    );
    await state.engine?.setVolume(effective);
    await ref.read(playerSettingsProvider.notifier).setVolume(effective);
    state = state.copyWith();
  }

  Future<void> toggleMute() async {
    if (state.engine case final RemotePlayerEngine tv) {
      return setVolume(tv.value.volume > 0 ? 0 : tv.audibleVolume);
    }
    final PlayerSettings settings = await ref.read(
      playerSettingsProvider.future,
    );
    final double current = (state.engine?.value.volume ?? settings.volume)
        .clamp(0.0, 1.0)
        .toDouble();
    await setVolume(current > 0 ? 0 : settings.lastAudibleVolume);
  }

  Future<void> switchServer(MediaServer server) async {
    if (_suppressStreamControl) return;
    final MediaPlaybackItem? item = state.item;
    final PlayerEngine? current = state.engine;
    if (item == null) return;
    _automaticStreamRefreshUsed = false;
    await _open(
      item: item,
      server: server,
      quality: _initialQuality(server),
      position: _positionToKeep(current),
      autoplay: _autoplayForSourceChange(current),
      voiceover: _voiceoverById(server.voiceovers, server.voiceoverId),
      clearVoiceover: server.voiceoverId == null,
    );
    if (!ref.mounted ||
        !identical(state.item, item) ||
        !identical(state.server, server) ||
        state.error != null) {
      return;
    }
    _persistCurrentStreamSelection();
    _broadcastSourceChanged(userInitiated: true);
  }

  Future<void> switchQuality(StreamQuality quality) async {
    final MediaPlaybackItem? item = state.item;
    final MediaServer? server = state.server;
    final PlayerEngine? current = state.engine;
    if (item == null || server == null) return;
    await _open(
      item: item,
      server: server,
      quality: quality,
      position: _positionToKeep(current),
      autoplay: _autoplayForSourceChange(current),
      voiceover: state.voiceover,
      subtitle: state.subtitle,
      preserveAspectRatio: current?.state.value.aspectRatio,
    );
    if (!ref.mounted ||
        !identical(state.item, item) ||
        !identical(state.server, server) ||
        state.error != null) {
      return;
    }
    _persistCurrentStreamSelection();
  }

  /// Moves playback to a TV, or back to this device with null. Without
  /// [resume] the video waits there.
  Future<void> playOn(RemoteTarget? target, {bool resume = true}) async {
    if (identical(_tv, target)) return;
    final PlayerEngine? current = state.engine;
    await _moveTo(
      target,
      position: _positionToKeep(current),
      autoplay: resume && _autoplayForSourceChange(current),
    );
  }

  /// Where the current video comes from, for a TV that needs to see it before
  /// it can be chosen.
  PlayerSource? get currentSource {
    final MediaServer? server = state.server;
    final PlayerEngine? engine = state.engine;
    if (server == null || engine == null || _isYoutubeTrailerServer(server)) {
      return null;
    }
    final StreamQuality? quality = state.quality;
    final Uri? opened = _addonMediaSessions[engine]?.uri;
    if (server.addonMedia != null && opened == null) return null;
    final String url =
        opened?.toString() ??
        (quality == null || quality.isAuto || quality.url.isEmpty
            ? server.url
            : quality.url);
    return PlayerSource(
      url: url,
      headers: opened != null
          ? const <String, String>{}
          : quality?.headers.isNotEmpty == true
          ? quality!.headers
          : server.headers,
      streamType: _streamTypeForUrl(url, server.streamType),
      protectedAddonMedia: opened != null,
    );
  }

  /// Calls [handler] when playback had to come back from the TV by itself.
  void setTvFailureHandler(
    void Function(RemoteTarget target, RemoteFailure failure)? handler,
  ) => _tvFailed = handler;

  Future<void> reloadWithBackend(PlayerBackend backend) async {
    await ref.read(playerSettingsProvider.notifier).setPlayerBackend(backend);

    final MediaPlaybackItem? item = state.item;
    final MediaServer? server = state.server;
    final StreamQuality? quality = state.quality;
    final PlayerEngine? current = state.engine;
    if (item == null || server == null || quality == null) {
      return;
    }

    await _open(
      item: item,
      server: server,
      quality: quality,
      position: _positionToKeep(current),
      autoplay: _autoplayForSourceChange(current),
      voiceover: state.voiceover,
      subtitle: state.subtitle,
      preserveAspectRatio: current?.state.value.aspectRatio,
      backendOverride: backend,
    );
  }

  Future<void> switchVoiceover(VoiceOverTrack voiceover) async {
    if (_suppressStreamControl) return;
    final MediaPlaybackItem? item = state.item;
    final MediaServer? currentServer = state.server;
    final PlayerEngine? current = state.engine;
    final String? voiceUrl = voiceover.url?.trim();
    if (item != null &&
        (voiceUrl == null || voiceUrl.isEmpty) &&
        item.servers.any((s) => s.voiceoverId != null)) {
      final matches = item.servers.where((s) => s.voiceoverId == voiceover.id);
      final selected =
          matches.where((s) => s.name == currentServer?.name).firstOrNull ??
          matches.firstOrNull;
      if (selected != null) await switchServer(selected);
      return;
    }
    if (item == null ||
        currentServer == null ||
        voiceUrl == null ||
        voiceUrl.isEmpty) {
      state = state.copyWith(voiceover: voiceover);
      _broadcastSourceChanged(userInitiated: true);
      return;
    }

    final MediaServer voiceServer = MediaServer(
      id: currentServer.id,
      portableSourceHint: currentServer.portableSourceHint,
      name: currentServer.name,
      sourceName: currentServer.sourceName,
      url: voiceUrl,
      headers: voiceover.headers.isNotEmpty
          ? voiceover.headers
          : currentServer.headers,
      streamType: voiceover.streamType == StreamType.unknown
          ? currentServer.streamType
          : voiceover.streamType,
      qualities: voiceover.qualities.isNotEmpty
          ? voiceover.qualities
          : currentServer.qualities,
      voiceovers: currentServer.voiceovers,
      subtitles: voiceover.subtitles.isNotEmpty
          ? voiceover.subtitles
          : currentServer.subtitles,
    );
    await _open(
      item: item,
      server: voiceServer,
      quality: _initialQuality(voiceServer),
      position: _positionToKeep(current),
      autoplay: _autoplayForSourceChange(current),
      voiceover: voiceover,
      subtitle: state.subtitle,
    );
    if (!ref.mounted ||
        !identical(state.item, item) ||
        !identical(state.server, voiceServer) ||
        state.error != null) {
      return;
    }
    _broadcastSourceChanged(userInitiated: true);
  }

  Future<void> selectSubtitle(
    SubtitleTrack? subtitle,
    List<SubtitleCue> cues,
  ) async {
    _subtitleIntent++;
    state = state.copyWith(
      subtitle: subtitle,
      clearSubtitle: subtitle == null,
      subtitleCues: subtitle == null ? <SubtitleCue>[] : cues,
    );
    _showTvSubtitles();
  }

  Future<void> retry() => _retry();

  Future<bool> skipTo(Duration target) async {
    if (_suppressSeekControl) return false;
    final PlayerEngine? engine = state.engine;
    if (engine == null) return false;
    final Duration from = _currentPositionFor(engine);
    final Duration duration = engine.state.value.duration;
    final Duration clampedTarget = _clampSeekPosition(target, duration);
    _clearResumeGuard();
    _clearInteractiveSeek();
    _beginManualSeekEofWindow(engine, clampedTarget);
    final int manualSeekEpoch = _manualSeekEpoch;
    // Skip jumps (notably the auto ED-skip, which lands on the episode end) must
    // feed completion detection like slider and gesture seeks do. Otherwise, jumping
    // past the end leaves the episode unwatched and never triggers auto-next.
    _setSeekPreview(engine, clampedTarget);
    bool seekCompleted = false;
    try {
      seekCompleted = await _seekEngineTo(
        engine,
        clampedTarget,
        reason: 'Skip seek',
      );
    } on Object catch (error) {
      // Native backends may reject stale skip targets during stream changes.
      if (kDebugMode) debugPrint('Skip seek failed: $error');
    }
    if (manualSeekEpoch == _manualSeekEpoch) {
      _manualSeekOperationActive = false;
    }
    if (!seekCompleted || state.engine != engine) {
      if (state.engine == engine && manualSeekEpoch == _manualSeekEpoch) {
        _resetManualSeekEofWindow();
      }
      if (state.engine == engine &&
          state.seekPreviewPosition == clampedTarget) {
        state = state.copyWith(clearSeekPreviewPosition: true);
      }
      return false;
    }
    _noteManualSeekTarget(clampedTarget, duration);
    _notePausedResumeTarget(engine, clampedTarget);
    _beginSeekSettle(engine, clampedTarget, from: from);
    if (engine.state.value.isCompleted) {
      _evaluatePlaybackProgress(engine);
    }
    state = state.copyWith(lastSkippedFrom: from);
    _undoTimer?.cancel();
    _undoTimer = Timer(
      const Duration(seconds: 5),
      () => state = state.copyWith(clearLastSkippedFrom: true),
    );
    _broadcastSeek(clampedTarget);
    return true;
  }

  Future<void> undoSkip() async {
    if (_suppressSeekControl) return;
    final Duration? from = state.lastSkippedFrom;
    if (from == null) return;
    final PlayerEngine? engine = state.engine;
    if (engine == null) return;
    final Duration fromPosition = _currentPositionFor(engine);
    final Duration target = _clampSeekPosition(
      from,
      engine.state.value.duration,
    );
    _clearResumeGuard();
    _clearInteractiveSeek();
    _beginManualSeekEofWindow(engine, target);
    _notePausedResumeTarget(engine, target);
    _setSeekPreview(engine, target);
    bool seekCompleted = false;
    try {
      seekCompleted = await _seekEngineTo(engine, target, reason: 'Undo seek');
    } on Object catch (error) {
      // Ignore stale undo seeks while the player is being replaced.
      if (kDebugMode) debugPrint('Undo seek failed: $error');
    }
    if (!seekCompleted || state.engine != engine) {
      if (state.engine == engine && state.seekPreviewPosition == target) {
        state = state.copyWith(clearSeekPreviewPosition: true);
      }
      return;
    }
    _beginSeekSettle(engine, target, from: fromPosition);
    state = state.copyWith(clearLastSkippedFrom: true);
    _broadcastSeek(target);
  }

  void setControlsVisible(bool visible) =>
      state = state.copyWith(controlsVisible: visible);
  void hideControls({bool clearTransientChrome = false}) {
    if (clearTransientChrome) {
      _cancelSeekSettle(clearPreview: true);
    }
    state = state.copyWith(
      controlsVisible: false,
      clearSeekPreviewPosition: clearTransientChrome,
    );
  }

  void setLocked(bool locked) => state = state.copyWith(locked: locked);

  PlaybackEndEvaluation evaluateNativePlaybackEnd({
    required int positionMs,
    required int durationMs,
    required bool backendCompleted,
  }) {
    final Duration position = Duration(milliseconds: positionMs);
    final Duration duration = Duration(milliseconds: durationMs);
    if (position > _maxObservedPosition) {
      _maxObservedPosition = position;
    }
    return evaluatePlaybackEnd(
      backendCompleted: backendCompleted,
      durationIsAuthoritative: duration >= const Duration(seconds: 30),
      mediaKind: _mediaKindForCurrentSource(),
      position: position,
      maxObservedPosition: _maxObservedPosition,
      duration: duration,
      watchedFraction: _watchedFraction,
    );
  }

  void dismissAutoNext() {
    _autoNextDismissed = true;
    _autoNextOverlayTimer?.cancel();
    _autoNextOverlayTimer = null;
    state = state.copyWith(autoNextVisible: false);
  }
}
