part of '../playback_controller.dart';

const Duration _offlineSeekPreviewDebounce = Duration(milliseconds: 30);
const Duration _onlineSeekPreviewDebounce = Duration(milliseconds: 100);
const Duration _progressiveSeekPreviewYield = Duration(milliseconds: 40);

/// Shows and prepares the pictures above the timeline.
extension _SeekPreviews on PlaybackController {
  Future<void> _warmSeekThumbnailIndex(
    SeekThumbnailPlan plan,
    PlayerBackend backend,
    int generation,
  ) async {
    if (!_seekPreviewsEnabled()) return;
    // Local downloads can be indexed immediately. Online warmup yields to the
    // main player so its initial manifest/segment requests are never competing
    // with preview traffic during startup.
    if (!plan.isOffline) {
      await Future<void>.delayed(const Duration(milliseconds: 800));
    }
    if (generation != _playbackGeneration ||
        _seekThumbnailPlan?.sessionKey != plan.sessionKey ||
        _state.engine == null ||
        !_state.engine!.state.value.isInitialized ||
        !_seekPreviewsEnabled()) {
      return;
    }
    await _seekThumbnailService.warm(plan, backend);
    if (generation == _playbackGeneration && _seekPreviewsEnabled()) {
      _maybeStartProgressiveSeekPreviews();
    }
  }

  bool _seekPreviewsEnabled({PlayerSettings? settings}) {
    return (settings ??
            _ref.read(playerSettingsProvider).value ??
            const PlayerSettings())
        .seekPreviewsEnabled;
  }

  void _enableSeekPreviewsForCurrentPlayback() {
    final SeekThumbnailPlan? plan = _seekThumbnailPlan;
    final PlayerEngine? engine = _state.engine;
    if (plan == null ||
        engine == null ||
        !engine.state.value.isInitialized ||
        !_seekPreviewsEnabled()) {
      return;
    }
    unawaited(
      _warmSeekThumbnailIndex(plan, _seekThumbnailBackend, _playbackGeneration),
    );
  }

  void _disableSeekPreviews() {
    _cancelSeekThumbnailRequests();
    if (_state.seekPreviewThumbnail != null ||
        _state.seekPreviewLoading ||
        _state.seekPreviewImageSurface) {
      _state = _state.copyWith(
        clearSeekPreviewThumbnail: true,
        seekPreviewImageSurface: false,
      );
    }
  }

  void _maybeStartProgressiveSeekPreviews() {
    final PlayerEngine? engine = _state.engine;
    final SeekThumbnailPlan? plan = _seekThumbnailPlan;
    if (!seekThumbnailExtractionSupported ||
        engine == null ||
        !engine.state.value.isInitialized ||
        plan == null) {
      return;
    }
    final PlayerSettings settings =
        _ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    if (!_progressiveSeekPreviewsEnabled(plan, settings: settings)) {
      _cancelProgressiveSeekPreviews(cancelActiveRequest: true);
      return;
    }
    final Duration duration = engine.state.value.duration;
    if (duration <= Duration.zero) return;

    final String session = '${plan.sessionKey}|${duration.inMilliseconds}';
    if (_progressiveSeekPreviewSession == session) return;
    _cancelProgressiveSeekPreviews(cancelActiveRequest: true);
    _progressiveSeekPreviewSession = session;
    final int generation = ++_progressiveSeekPreviewGeneration;
    unawaited(
      _refineSeekPreviewsAcrossTimeline(
        engine: engine,
        plan: plan,
        duration: duration,
        generation: generation,
      ),
    );
  }

  Future<void> _refineSeekPreviewsAcrossTimeline({
    required PlayerEngine engine,
    required SeekThumbnailPlan plan,
    required Duration duration,
    required int generation,
  }) async {
    int consecutiveMisses = 0;
    for (final Duration target in progressiveSeekThumbnailPositions(duration)) {
      if (!_isProgressiveSeekPreviewCurrent(generation, engine, plan)) return;
      if (_seekThumbnailService.cachedFor(plan, target, duration: duration) !=
          null) {
        consecutiveMisses = 0;
        continue;
      }
      _progressiveSeekPreviewActiveRequest = generation;
      final diagnosticStart = PlayerDiagnostics.instance.begin();
      SeekThumbnail? thumbnail;
      try {
        thumbnail = await _seekThumbnailService.request(
          plan: plan,
          backend: _seekThumbnailBackend,
          position: target,
          duration: duration,
        );
      } on Object {
        // Background refinement is opportunistic. An interactive request can
        // retry the same bucket and remains independent from playback.
      } finally {
        PlayerDiagnostics.instance.finish(
          'preview.backgroundRequest',
          diagnosticStart,
          {'targetMs': target.inMilliseconds, 'found': thumbnail != null},
        );
        if (_progressiveSeekPreviewActiveRequest == generation) {
          _progressiveSeekPreviewActiveRequest = null;
        }
      }
      if (!_isProgressiveSeekPreviewCurrent(generation, engine, plan)) return;
      if (thumbnail != null) {
        consecutiveMisses = 0;
        _refreshVisibleProgressiveSeekPreview(plan, duration);
      } else {
        consecutiveMisses += 1;
        if (shouldStopProgressiveSeekThumbnailRefinement(
          isOffline: plan.isOffline,
          consecutiveMisses: consecutiveMisses,
        )) {
          if (kDebugMode) {
            debugPrint(
              'SeekPreview: stopping offline background refinement after '
              '$consecutiveMisses consecutive misses; interactive requests '
              'remain available.',
            );
          }
          return;
        }
      }
      await Future<void>.delayed(_progressiveSeekPreviewYield);
    }
  }

  bool _isProgressiveSeekPreviewCurrent(
    int generation,
    PlayerEngine engine,
    SeekThumbnailPlan plan,
  ) {
    final PlayerSettings settings =
        _ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    return generation == _progressiveSeekPreviewGeneration &&
        identical(_state.engine, engine) &&
        _seekThumbnailPlan?.sessionKey == plan.sessionKey &&
        _progressiveSeekPreviewsEnabled(plan, settings: settings);
  }

  bool _progressiveSeekPreviewsEnabled(
    SeekThumbnailPlan plan, {
    PlayerSettings? settings,
  }) {
    // A hidden video or guarded relay should only fetch on demand.
    if (kIsWeb ||
        plan.candidates.any((source) => source.source.protectedAddonMedia)) {
      return false;
    }
    final PlayerSettings effectiveSettings =
        settings ??
        _ref.read(playerSettingsProvider).value ??
        const PlayerSettings();
    return shouldProgressivelyGenerateSeekThumbnails(
      enabled: effectiveSettings.seekPreviewsEnabled,
      mode: effectiveSettings.seekPreviewMode,
      plan: plan,
    );
  }

  void _refreshVisibleProgressiveSeekPreview(
    SeekThumbnailPlan plan,
    Duration duration,
  ) {
    final Duration? visiblePosition = _state.seekPreviewPosition;
    if (visiblePosition == null || !_progressiveSeekPreviewsEnabled(plan)) {
      return;
    }
    final SeekThumbnail? nearest = _seekThumbnailService.nearestCachedFor(
      plan,
      visiblePosition,
      duration: duration,
      maxDistance: duration,
      preferLaterOnTie: true,
    );
    if (nearest == null) return;
    _state = _state.copyWith(
      seekPreviewThumbnail: nearest,
      seekPreviewLoading: false,
      seekPreviewImageSurface: true,
    );
  }

  void _cancelProgressiveSeekPreviews({required bool cancelActiveRequest}) {
    _progressiveSeekPreviewGeneration++;
    _progressiveSeekPreviewSession = null;
    if (cancelActiveRequest && _progressiveSeekPreviewActiveRequest != null) {
      _seekThumbnailService.cancelPending();
    }
  }

  void _queueSeekPreviewFrame(Duration target) {
    _pendingSeekPreviewTarget = target;
    if (_seekPreviewInFlight) _seekThumbnailService.cancelPending();
    _seekPreviewTimer?.cancel();
    _seekPreviewTimer = Timer(
      (_seekThumbnailPlan?.isOffline ?? false)
          ? _offlineSeekPreviewDebounce
          : _onlineSeekPreviewDebounce,
      () => unawaited(_flushSeekPreviewFrame()),
    );
  }

  Future<void> _flushSeekPreviewFrame() async {
    if (_seekPreviewInFlight) return;
    final Duration? target = _pendingSeekPreviewTarget;
    final PlayerEngine? engine = _state.engine;
    final SeekThumbnailPlan? plan = _seekThumbnailPlan;
    if (target == null ||
        engine == null ||
        !engine.state.value.isInitialized ||
        plan == null ||
        plan.candidates.isEmpty ||
        !_seekPreviewsEnabled() ||
        !seekThumbnailExtractionSupported) {
      _pendingSeekPreviewTarget = null;
      return;
    }

    final Duration duration = engine.state.value.duration;
    final Duration bucket = quantizeSeekThumbnailPosition(
      target,
      duration: duration,
    );
    final SeekThumbnail? cached = _seekThumbnailService.cachedFor(
      plan,
      target,
      duration: duration,
    );
    if (cached != null) {
      _pendingSeekPreviewTarget = null;
      _state = _state.copyWith(
        seekPreviewThumbnail: cached,
        seekPreviewLoading: false,
        seekPreviewImageSurface: true,
      );
      return;
    }

    _seekPreviewTimer?.cancel();
    _seekPreviewTimer = null;
    _pendingSeekPreviewTarget = null;
    _seekPreviewInFlight = true;
    final int generation = _seekPreviewGeneration;
    final int request = _seekThumbnailRequests.begin(plan.sessionKey, bucket);
    _state = _state.copyWith(
      seekPreviewLoading: true,
      seekPreviewImageSurface: _state.seekPreviewThumbnail != null,
    );
    if (kDebugMode) {
      debugPrint(
        'SeekPreview: extracting @ ${bucket.inSeconds}s '
        'from candidate 1/${plan.candidates.length}.',
      );
    }

    try {
      final SeekThumbnail? thumbnail = await _seekThumbnailService.request(
        plan: plan,
        backend: _seekThumbnailBackend,
        position: target,
        duration: duration,
      );
      final Duration? visiblePosition = _state.seekPreviewPosition;
      final bool currentBucket =
          visiblePosition != null &&
          quantizeSeekThumbnailPosition(visiblePosition, duration: duration) ==
              bucket;
      if (generation != _seekPreviewGeneration ||
          _state.engine != engine ||
          _seekThumbnailPlan?.sessionKey != plan.sessionKey ||
          !_seekPreviewsEnabled() ||
          !_seekThumbnailRequests.accepts(request, plan.sessionKey, bucket) ||
          !currentBucket) {
        if (kDebugMode) debugPrint('SeekPreview: request superseded.');
        return;
      }
      _state = _state.copyWith(
        seekPreviewThumbnail: thumbnail,
        seekPreviewLoading: false,
        seekPreviewImageSurface:
            thumbnail != null || _state.seekPreviewThumbnail != null,
      );
    } on Object {
      if (generation == _seekPreviewGeneration && _state.engine == engine) {
        _state = _state.copyWith(
          seekPreviewLoading: false,
          seekPreviewImageSurface: _state.seekPreviewThumbnail != null,
        );
      }
    } finally {
      _seekPreviewInFlight = false;
      final Duration? pending = _pendingSeekPreviewTarget;
      if (!_seekPreviewsEnabled()) {
        _pendingSeekPreviewTarget = null;
      } else if (pending != null) {
        _queueSeekPreviewFrame(pending);
      } else {
        _maybeStartProgressiveSeekPreviews();
      }
    }
  }

  void _cancelSeekThumbnailRequests() {
    _cancelProgressiveSeekPreviews(cancelActiveRequest: false);
    _seekPreviewGeneration++;
    _seekPreviewTimer?.cancel();
    _seekPreviewTimer = null;
    _pendingSeekPreviewTarget = null;
    _seekThumbnailRequests.invalidate();
    _seekThumbnailService.cancelPending();
  }

  void _setSeekPreview(
    PlayerEngine engine,
    Duration target, {
    bool preserveBufferedEnd = false,
  }) {
    final Duration? preservedEnd =
        preserveBufferedEnd && _state.seekPreviewPosition == target
        ? _state.seekPreviewBufferedEnd
        : null;
    final Duration? bufferedEnd =
        preservedEnd ?? _bufferedEndFor(engine, target);
    _state = _state.copyWith(
      seekPreviewPosition: target,
      seekPreviewBufferedEnd: bufferedEnd,
      clearSeekPreviewBufferedEnd: bufferedEnd == null,
    );
  }

  Duration? _bufferedEndFor(PlayerEngine engine, Duration position) {
    final Duration duration = engine.state.value.duration;
    final int totalMs = duration.inMilliseconds;
    if (totalMs <= 0) return null;

    final int positionMs = position.inMilliseconds.clamp(0, totalMs).toInt();
    final int toleranceMs = const Duration(milliseconds: 1200).inMilliseconds;
    int? bufferedEndMs;
    for (final PlayerBufferedRange range in engine.state.value.buffered) {
      final int startMs = range.start.inMilliseconds.clamp(0, totalMs).toInt();
      final int endMs = range.end.inMilliseconds.clamp(0, totalMs).toInt();
      if (endMs <= startMs) continue;
      final bool containsTarget =
          positionMs >= startMs - toleranceMs &&
          positionMs <= endMs + toleranceMs;
      if (containsTarget && (bufferedEndMs == null || endMs > bufferedEndMs)) {
        bufferedEndMs = endMs;
      }
    }
    return bufferedEndMs == null ? null : Duration(milliseconds: bufferedEndMs);
  }
}
