part of '../playback_controller.dart';

// Keys that are actual unique identifiers (not metadata like type or URLs).
const Set<String> _identifierKeys = <String>{
  'anilist',
  'mal',
  'shikimori',
  'tmdb',
  'imdb',
  'kitsu',
  'anidb',
};

/// Loads and saves the position and tells the trackers.
extension _PlaybackProgress on PlaybackController {
  Future<EpisodeProgress?> _loadProgressForItem(MediaPlaybackItem item) async {
    final LocalLibraryController library = _ref.read(
      localLibraryProvider.notifier,
    );
    // The media checkpoint is authoritative, including an intentional 0:00
    // reset. Source/old alias checkpoints are only a migration fallback.
    final EpisodeProgress? shared = await library.loadEpisodeProgress(
      item.id,
      item.seasonNumber,
      item.episodeNumber,
    );
    if (shared != null) return shared;
    EpisodeProgress? best;

    final List<String> ids = _progressMediaIds(item);
    debugPrint(
      '[DEBUG] _loadProgressForItem: ids=$ids S${item.seasonNumber}E${item.episodeNumber}',
    );

    for (final String mediaId in ids) {
      if (mediaId == item.id) continue;
      final EpisodeProgress? progress = await library.loadEpisodeProgress(
        mediaId,
        item.seasonNumber,
        item.episodeNumber,
      );

      debugPrint(
        '[DEBUG]   mediaId=$mediaId => ${progress == null ? 'null' : 'pos=${progress.positionSeconds}s completed=${progress.completed}'}',
      );

      if (progress == null) continue;

      if (!mediaId.startsWith(LegacyJsNames.mediaPrefix) &&
          !mediaId.startsWith('external:')) {
        best = progress;
        break;
      }

      if (best == null || progress.updatedAt.isAfter(best.updatedAt)) {
        best = progress;
      }
    }

    debugPrint(
      '[DEBUG] _loadProgressForItem: best=${best == null ? 'null' : 'pos=${best.positionSeconds}s'}',
    );
    if (best != null && _ref.mounted) {
      await library.saveEpisodeProgress(
        mediaId: item.id,
        season: item.seasonNumber,
        episode: item.episodeNumber,
        positionSeconds: best.positionSeconds,
        durationSeconds: best.durationSeconds,
        completed: best.completed,
        mediaItem: _trackingMediaItem(item),
        copiedFrom: best.updatedAt,
      );
    }
    return best;
  }

  Duration _safeResumePosition(
    MediaPlaybackItem item,
    EpisodeProgress? progress,
  ) {
    switch (item.startPolicy) {
      case PlaybackStartPolicy.forceBeginning:
        debugPrint('[DEBUG] _safeResumePosition: forceBeginning -> 0');
        return Duration.zero;
      case PlaybackStartPolicy.explicitPosition:
        debugPrint(
          '[DEBUG] _safeResumePosition: explicitPosition '
          '-> ${item.startPosition}',
        );
        return item.startPosition;
      case PlaybackStartPolicy.resumeSaved:
        break;
    }
    if (!item.ignoreProgress && _ref.mounted) {
      final point = _ref
          .read(mirushinIdProvider)
          ?.resumePoint(resumeKey(item.mediaType, item.externalIds));
      if (point != null &&
          point.season == item.seasonNumber &&
          point.part == item.episodeNumber) {
        return Duration(seconds: point.offset);
      }
    }
    final int savedSeconds = progress?.positionSeconds ?? 0;
    // A finished episode is reset to 0:00 on save, so it restarts fresh. But an
    // episode marked watched early at 85% keeps its real position. Reopen in the
    // final stretch instead of jumping back to the beginning.
    if (progress?.completed == true && savedSeconds <= 0) {
      debugPrint('[DEBUG] _safeResumePosition: completed=true -> 0');
      return Duration.zero;
    }
    final Duration saved = savedSeconds > 0
        ? Duration(seconds: savedSeconds)
        : Duration.zero;
    final Duration start = progress != null ? saved : item.startPosition;

    debugPrint(
      '[DEBUG] _safeResumePosition: savedSeconds=$savedSeconds item.startPosition=${item.startPosition} -> start=$start',
    );

    return start;
  }

  List<String> _progressMediaIds(MediaPlaybackItem item) {
    final LinkedHashSet<String> ids = LinkedHashSet<String>();

    void add(String value) {
      final String trimmed = value.trim();
      if (trimmed.isNotEmpty) {
        ids.add(trimmed);
      }
    }

    add(item.id);
    // Check verified media identities before legacy source/alias values.
    item.externalIds.forEach((String key, String value) {
      final String cleanKey = key.trim().toLowerCase();
      final String cleanValue = value.trim();
      if (<String>{'anilist', 'mal', 'shikimori'}.contains(cleanKey) &&
          cleanValue.isNotEmpty) {
        add('$cleanKey:$cleanValue');
      }
    });
    item.externalIds.forEach((String key, String value) {
      final String cleanKey = key.trim().toLowerCase();
      final String cleanValue = value.trim();
      if (_identifierKeys.contains(cleanKey) && cleanValue.isNotEmpty) {
        add('external:$cleanKey:$cleanValue');
      }
    });
    final String? legacyJsMediaId = legacyJsEpisodeProgressMediaId(
      addonId: item.externalIds[LegacyJsNames.addonId] ?? '',
      episodeHref: item.externalIds[LegacyJsNames.episodeHref] ?? '',
    );
    if (legacyJsMediaId != null) add(legacyJsMediaId);

    return ids.toList(growable: false);
  }

  Future<void> _markCurrentCompleted({required bool showNext}) async {
    final MediaPlaybackItem? item = _state.item;
    final PlayerEngine? engine = _state.engine;
    if (item == null || engine == null || item.ignoreProgress) return;
    await _saveProgress(item, engine);
    if (!showNext || _suppressGuestGlobalControl) return;
    final PlayerSettings settings =
        _ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    if ((settings.autoplayNext || settings.showNextEpisodeButton) &&
        _state.confirmedEnded &&
        !_state.autoNextVisible) {
      _state = _state.copyWith(autoNextVisible: true);
    }
  }

  void _startProgressSaver() {
    _progressTimer?.cancel();
    _progressTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      final MediaPlaybackItem? item = _state.item;
      final PlayerEngine? engine = _state.engine;
      if (item == null || engine == null || !engine.state.value.isInitialized) {
        return;
      }
      // Keep the high-water mark fresh even if the engine listener stopped
      // emitting, so completion is validated correctly on this fallback path.
      _trackMaxObservedPosition(engine);
      if (!item.ignoreProgress) {
        await _saveProgress(item, engine);
      }
      _updateMediaSession();
      if (item.ignoreProgress || _suppressGuestGlobalControl) {
        return;
      }
      // Fallback path. The engine listener (_watchPlaybackProgress) is the
      // primary, near-instant trigger; this keeps the overlay correct if a
      // backend stops emitting state changes after reaching the end.
      _evaluateAutoNextOverlay(engine);
    });
  }

  // Records the furthest point playback has genuinely reached. A lower reading
  // never lowers the mark, so an end-of-stream snap-back to 0:00 is ignored; a
  // glitchy overshoot past the reported duration is dropped too. The mark is the
  // evidence used by the shared completion oracle to tell a real end from a
  // premature EOF.
  void _trackMaxObservedPosition(PlayerEngine engine) {
    final PlayerEngineState es = engine.state.value;
    if (!es.isInitialized) return;
    final bool durationGrew = _durationEvidence.observe(es.duration);
    if (durationGrew) {
      _invalidateConfirmedEnd('authoritative duration grew');
    }
    if (_manualSeekRejectedBackendEofEpoch == _manualSeekEpoch &&
        !es.isCompleted) {
      _manualSeekRejectedBackendEofEpoch = null;
    }
    final Duration pos = es.position;
    final Duration dur = es.duration;
    if (pos > _maxObservedPosition &&
        !(dur > Duration.zero && pos > dur + const Duration(seconds: 5))) {
      _maxObservedPosition = pos;
    }
    final Duration? recoveryPosition = _prematureEofRecoveryNeedsProgressFrom;
    if (recoveryPosition != null &&
        _maxObservedPosition >= recoveryPosition + const Duration(seconds: 1)) {
      _prematureEofRecoveryAttempts = 0;
      _prematureEofRecoveryNeedsProgressFrom = null;
    }
  }

  PlaybackMediaKind _mediaKindForCurrentSource() {
    final MediaServer? server = _state.server;
    if (server == null) return PlaybackMediaKind.direct;
    final StreamQuality? quality = _state.quality;
    final String url = quality == null || quality.isAuto || quality.url.isEmpty
        ? server.url
        : quality.url;
    final StreamType type = _streamTypeForUrl(url, server.streamType);
    return type == StreamType.hls || type == StreamType.dash
        ? PlaybackMediaKind.segmented
        : PlaybackMediaKind.direct;
  }

  Future<void> _saveProgress(
    MediaPlaybackItem item,
    PlayerEngine engine, {
    bool finalCheckpoint = false,
  }) {
    if (_preparingForExit && !finalCheckpoint) return Future<void>.value();
    late final Future<void> save;
    save = _saveProgressNow(
      item,
      engine,
    ).whenComplete(() => _progressSaves.remove(save));
    _progressSaves.add(save);
    return save;
  }

  Future<void> _saveProgressNow(
    MediaPlaybackItem item,
    PlayerEngine engine,
  ) async {
    final diagnosticStart = PlayerDiagnostics.instance.begin();
    try {
      if (item.ignoreProgress || !_ref.mounted) return;

      final PlayerEngineState engineState = engine.state.value;
      final savedSource =
          identical(_state.item, item) && identical(_state.engine, engine)
          ? _state.server?.portableSourceHint
          : null;
      final accountAtSave = _ref.read(mirushinIdProvider);
      final ownerAtSave = accountAtSave?.user?.id;
      _trackMaxObservedPosition(engine);
      final bool hasPendingSeekTarget =
          (_queuedSeekEngine == engine && _queuedSeekTarget != null) ||
          (_settlingSeekEngine == engine && _settlingSeekTarget != null);
      Duration position = _currentPositionFor(engine);
      if (!hasPendingSeekTarget &&
          position <= const Duration(seconds: 1) &&
          _maxObservedPosition > position) {
        position = _maxObservedPosition;
      }
      if (!engineState.isInitialized &&
          position <= const Duration(seconds: 1) &&
          !_reachedNearEnd &&
          !_autoProgressMarked) {
        return;
      }

      final PlaybackEndEvaluation end = _playbackEndEvaluation(engine);
      // A watched mark at 85% is intentionally not completion. Resume resets to
      // zero only after the strict end decision was latched for this generation.
      final bool engineCompleted = end.confirmedEnded && _reachedNearEnd;
      final DateTime? guardUntil = _resumeGuardUntil;
      if (!engineCompleted &&
          guardUntil != null &&
          DateTime.now().isBefore(guardUntil)) {
        if (position + const Duration(seconds: 2) < _resumeGuardPosition) {
          return;
        }
        _resumeGuardUntil = null;
      }

      // When the backend signals end-of-stream the reported position can snap
      // back to 0:00, so don't bail out on the early-position guard in that case.
      if (!engineCompleted && position <= const Duration(seconds: 1)) {
        return;
      }

      final int? durationSeconds = end.authoritativeDuration?.inSeconds;

      // The episode counts as watched once playback crosses 85% (the common
      // anime convention) or the backend reports end-of-stream. Latched in
      // [_autoProgressMarked] so a later periodic save can never clear it back to
      // unwatched while the final 15% (ED/credits) is still playing.
      final bool reachedWatchedFraction = end.watchedThresholdReached;
      final bool watched =
          engineCompleted || reachedWatchedFraction || _autoProgressMarked;

      // Only snap the resume point back to 0:00 once the stream is essentially
      // finished. When we mark "watched" early (at 85%) the real position is kept
      // so reopening resumes in the final stretch instead of restarting.
      final bool resetToStart = engineCompleted;
      final int savePosition = resetToStart ? 0 : position.inSeconds;
      final int? savedDurationSeconds = durationSeconds;
      final bool syncEnabled =
          (_ref.read(playerSettingsProvider).value ?? const PlayerSettings())
              .autoAnilistSync;

      final bool atomicCheckpointCommitted = watched && syncEnabled
          ? await _trySyncTrackers(
              item,
              item.episodeNumber.round(),
              syncToProviders: syncEnabled,
              checkpoint: TrackingEpisodeCheckpoint(
                mediaId: item.id,
                season: item.seasonNumber,
                episode: item.episodeNumber,
                positionSeconds: savePosition,
                durationSeconds: savedDurationSeconds,
                completed: true,
              ),
            )
          : false;

      if (!_ref.mounted) return;
      await _ref
          .read(localLibraryProvider.notifier)
          .saveEpisodeProgress(
            mediaId: item.id,
            season: item.seasonNumber,
            episode: item.episodeNumber,
            positionSeconds: savePosition,
            durationSeconds: savedDurationSeconds,
            completed: watched,
            mediaItem: _trackingMediaItem(item),
            persistCanonical: !atomicCheckpointCommitted,
          );
      if (_ref.mounted &&
          ownerAtSave != null &&
          accountAtSave?.user?.id == ownerAtSave &&
          identical(_ref.read(mirushinIdProvider), accountAtSave)) {
        await accountAtSave?.recordPoint(
          resumeKey(item.mediaType, item.externalIds),
          engineCompleted
              ? null
              : (
                  season: item.seasonNumber,
                  part: item.episodeNumber,
                  offset: savePosition,
                ),
          sourceHint: savedSource,
          place: (
            season: item.seasonNumber,
            number: item.episodeNumber,
            progress: engineCompleted
                ? 1
                : durationSeconds == null || durationSeconds <= 0
                ? 0
                : savePosition / durationSeconds,
          ),
        );
      }

      if (!_ref.mounted || !syncEnabled) return;
      await _ref
          .read(localLibraryProvider.notifier)
          .updateWatchProgress(
            mediaId: item.id,
            seasonNumber: item.seasonNumber,
            episodeNumber: item.episodeNumber,
            positionFraction: watched
                ? 1.0
                : (durationSeconds != null && durationSeconds > 0
                      ? position.inSeconds / durationSeconds
                      : null),
          );
    } finally {
      PlayerDiagnostics.instance.finish('checkpoint.saved', diagnosticStart);
    }
  }

  Future<bool> _trySyncTrackers(
    MediaPlaybackItem item,
    int episodeNumber, {
    required bool syncToProviders,
    TrackingEpisodeCheckpoint? checkpoint,
  }) async {
    // Empty provider targets still mutate the canonical library in the
    // coordinator. Auto Progress off must bypass the mutation itself.
    if (!_ref.mounted ||
        !syncToProviders ||
        !(_ref.read(playerSettingsProvider).value ?? const PlayerSettings())
            .autoAnilistSync) {
      return false;
    }
    final String workspace = _ref
        .read(libraryWorkspaceScopeProvider)
        .workspaceId;
    final String key =
        '$workspace:${item.id}:${item.seasonNumber}:$episodeNumber';
    if (!_syncedTrackerProgress.add(key)) return false;
    if (!_ref.mounted) {
      _syncedTrackerProgress.remove(key);
      return false;
    }
    final MediaItem trackingItem = _trackingMediaItem(item);
    final TrackerEpisodeProgress update = normalizeTrackerEpisodeProgress(
      episode: episodeNumber,
      total: trackingItem.episodeCount,
      mediaStatus: trackingItem.statusLabel,
    );
    try {
      await _ref
          .read(trackerSyncCoordinatorProvider)
          .pushEpisodeProgress(
            externalIds: item.externalIds,
            mediaId: item.id,
            mediaTitle: item.title,
            mediaItem: trackingItem,
            episode: episodeNumber,
            total: trackingItem.episodeCount,
            episodeCheckpoint: checkpoint,
          );
      if (!_ref.mounted) return true;
      _ref
          .read(trackerLibraryOptimisticMutationsProvider.notifier)
          .updateProgress(
            mediaItem: trackingItem,
            progress: update.progress,
            status: update.status,
          );
      _ref.invalidate(trackerLocalAnimeLibraryProvider);
      return true;
    } on Object catch (error) {
      // A journal/storage failure is different from an offline provider (which
      // is safely queued by the coordinator). Allow the next save tick/end
      // signal to retry instead of permanently suppressing this episode.
      _syncedTrackerProgress.remove(key);
      if (!_ref.mounted) return false;
      debugPrint(
        'TrackerSync: progress retry scheduled (${error.runtimeType})',
      );
      return false;
    }
  }
}

MediaItem _trackingMediaItem(MediaPlaybackItem item) {
  return MediaItem(
    id: item.id,
    title: item.title,
    originalTitle: item.originalTitle,
    overview: '',
    type: item.mediaType,
    year: 0,
    posterUrl: item.posterUrl,
    backdropUrl: item.backdropUrl,
    rating: 0,
    genres: const <String>[],
    sourceProvider: 'MiruShin Local',
    externalIds: <String, String>{
      for (final MapEntry<String, String> entry in item.externalIds.entries)
        if (!entry.key.startsWith(LegacyJsNames.itemPrefix))
          entry.key: entry.value,
    },
    episodeCount: item.episodeCount,
    statusLabel: item.mediaStatusLabel,
  );
}
