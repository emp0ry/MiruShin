part of '../playback_controller.dart';

const Duration _engineOpenTimeout = Duration(seconds: 20);
const Duration _tvOpenTimeout = Duration(seconds: 100);
const Duration _playbackStartupBudget = Duration(seconds: 45);

/// Opens a source and moves on to the next engine or route when one fails.
extension _PlaybackOpening on PlaybackController {
  Future<void> _open({
    required MediaPlaybackItem item,
    required MediaServer server,
    required StreamQuality quality,
    required Duration position,
    required bool autoplay,
    VoiceOverTrack? voiceover,
    bool clearVoiceover = false,
    SubtitleTrack? subtitle,
    double? preserveAspectRatio,
    PlayerBackend? backendOverride,
    List<PlaybackAttempt>? attemptPlan,
    PlaybackRouteHint? preferredPlaybackRoute,
    int attemptIndex = 0,
    List<String> attemptFailures = const <String>[],
    bool respectDesiredPlaying = false,
    bool continueStartupBudget = false,
  }) async {
    if (attemptIndex == 0) _failedTransportRoutes.clear();
    if (attemptIndex == 0 && !continueStartupBudget) {
      _startupDeadline = DateTime.now().add(_playbackStartupBudget);
    }
    _startupFrameTimer?.cancel();
    _streamRecoveryEpoch++;
    _streamRecovery = null;
    _retryPosition = position;
    _stopOfflineStallWatch();
    _playPauseIntentEpoch++;
    _pendingDesiredPlaying = null;
    _guestNeedsTap = null;
    _resumeStabilizeEpoch++;
    _progressTimer?.cancel();
    _undoTimer?.cancel();
    _autoNextOverlayTimer?.cancel();
    _reachedNearEnd = false;
    _durationEvidence.reset();
    _prematureEofRecoveryActive = false;
    _prematureEofRecoveryAttempts = 0;
    _prematureEofRecoveryNeedsProgressFrom = null;
    _resetManualSeekEofWindow();
    final int generation = ++_playbackGeneration;
    _provenPlaybackRoute = null;
    _clearInteractiveSeek();
    _cancelSeekThumbnailRequests();
    _resumeGuardPosition = position;
    _resumeGuardUntil = position > const Duration(seconds: 3)
        ? DateTime.now().add(_resumeSeekRetryTimeout)
        : null;
    final PlayerEngine? previous = _engineForDispose ?? _state.engine;
    if (identical(_engineForDispose, previous)) {
      _engineForDispose = null;
    }
    _state = _state.copyWith(
      item: item,
      clearEngine: true,
      server: server,
      quality: quality,
      voiceover: voiceover,
      clearVoiceover: clearVoiceover,
      subtitle: subtitle,
      clearSubtitle: subtitle == null,
      subtitleCues: subtitle == null ? const <SubtitleCue>[] : null,
      loading: true,
      phase: continueStartupBudget || attemptIndex > 0
          ? PlaybackPhase.recovering
          : PlaybackPhase.preparing,
      controlsVisible: true,
      autoNextVisible: false,
      confirmedEnded: false,
      clearError: true,
      clearLastSkippedFrom: true,
      clearSeekPreviewPosition: true,
      clearSeekPreviewThumbnail: true,
      temporarySpeedActive:
          _remoteTemporaryPlaybackSpeed != null || _temporarySpeedHolds > 0,
      desiredPlaying: autoplay,
      playPauseOperationInFlight: false,
      resumeStabilizing: false,
    );
    // Never keep two native video outputs alive during a source/backend swap.
    // Both MediaKit and FVP own native textures whose asynchronous teardown can
    // otherwise overlap the next backend and terminate the process.
    final Future<void>? teardown = previous == null
        ? _pendingEngineTeardown
        : _disposeEngineOnce(previous);
    if (teardown != null) {
      try {
        await teardown.timeout(_engineCommandTimeout);
      } on TimeoutException {
        if (generation == _playbackGeneration) {
          _state = _state.copyWith(
            loading: false,
            error: const PlayerError(
              title: 'Player is closing',
              message:
                  'The previous player is still releasing media. Try again.',
              canRetry: true,
            ),
          );
        }
        return;
      }
    }
    if (generation != _playbackGeneration) return;
    final subtitleIntent = ++_subtitleIntent;
    if (subtitle == null) {
      unawaited(_autoSelectSubtitle(server, generation, subtitleIntent));
    }

    final String url = quality.isAuto || quality.url.isEmpty
        ? server.url
        : quality.url;
    final StreamType streamType = _streamTypeForUrl(url, server.streamType);
    // Await the persisted settings rather than reading `.value`, which is null
    // on the first playback after launch while the async provider is still
    // loading. Reading `.value` there fell back to the defaults, so a saved
    // speed (e.g. 2x) was shown in the UI but the engine opened at 1x until the
    // user re-selected it. Awaiting guarantees the saved speed/volume/backend.
    final PlayerSettings settings = await _ref
        .read(playerSettingsProvider.future)
        .timeout(_engineCommandTimeout, onTimeout: PlayerSettings.new);
    if (generation != _playbackGeneration) return;
    final AddonMediaAccess? addonMedia = server.addonMedia;
    final bool youtubeEmbed = _isYoutubeTrailerServer(server);
    final RemoteTarget? tv = youtubeEmbed ? null : _tv;
    final List<PlaybackAttempt> routes = youtubeEmbed
        ? const <PlaybackAttempt>[]
        : tv != null
        // The TV has a single way to play. Only the local plan has choices.
        ? _buildPlaybackAttemptPlan(
            preference: settings.playerBackend,
            url: url,
            streamType: streamType,
          ).take(1).toList(growable: false)
        : attemptPlan ??
              prioritizePlaybackAttempt(
                _buildPlaybackAttemptPlan(
                  preference: backendOverride ?? settings.playerBackend,
                  url: url,
                  streamType: streamType,
                ),
                preferredPlaybackRoute,
              );
    final attempts = addonMedia == null
        ? routes
        : guardedPlaybackAttempts(routes);
    if (!youtubeEmbed &&
        (attempts.isEmpty ||
            attemptIndex < 0 ||
            attemptIndex >= attempts.length)) {
      _state = _state.copyWith(
        loading: false,
        error: const PlayerError(
          title: 'Stream failed',
          message: 'No compatible playback backend is available.',
        ),
      );
      return;
    }
    final PlaybackAttempt? attempt = youtubeEmbed
        ? null
        : attempts[attemptIndex];
    final PlayerBackend backend = attempt?.backend ?? PlayerBackend.auto;
    final PlayerBackend engineBackend = resolvePlayerEngineBackend(backend);
    final bool disableProxy =
        addonMedia != null || (attempt?.disableProxy ?? false);
    SeekThumbnailPlan? thumbnailPlan = addonMedia == null && !youtubeEmbed
        ? buildSeekThumbnailPlan(
            item: item,
            server: server,
            activeQuality: quality,
            preferDirectNetwork: disableProxy,
          )
        : null;
    final PlayerBackend thumbnailBackend = seekThumbnailExtractionBackend(
      engineBackend,
    );
    if (generation != _playbackGeneration) return;
    _seekThumbnailPlan = thumbnailPlan;
    _seekThumbnailBackend = thumbnailBackend;
    PlayerDiagnostics.instance.record('controller.open', {
      'backend': engineBackend.name,
      'route': disableProxy ? 'direct' : 'proxy',
      'attempt': attemptIndex + 1,
      'generation': generation,
    });
    if (attempt != null) {
      debugPrint(
        'Playback attempt ${attemptIndex + 1}/${attempts.length}: '
        '${attempt.label} for ${addonMedia?.isTorrent == true ? 'BitTorrent' : server.name}.',
      );
    }
    final PlayerEngine engine =
        tv?.createEngine(_tvDetails(item, server)) ??
        _ref.read(playerEngineBuilderProvider)(
          initialAspectRatio: _safeAspectRatio(preserveAspectRatio),
          backend: engineBackend,
          youtubeEmbed: youtubeEmbed,
        );
    // Own the engine from creation, not only after open(). Closing or replacing
    // a player during async initialization must still find and terminate it.
    _engineForDispose = engine;
    final double targetPlaybackSpeed = _effectivePlaybackSpeed(settings);

    try {
      String engineUrl = url;
      if (addonMedia != null) {
        if (addonMedia.isTorrent) {
          _state = _state.copyWith(phase: PlaybackPhase.connectingTorrent);
        }
        // The first managed range has its own useful-progress watchdog and
        // two-minute ceiling. Do not charge that wait to the decoder as well.
        // Backend retries and refreshes still share the original budget.
        final firstProbe =
            addonMedia.isTorrent &&
                addonMedia.managedTorrent &&
                attemptIndex == 0 &&
                !continueStartupBudget
            ? (Stopwatch()..start())
            : null;
        final request = AddonCancellation();
        _addonMediaRequests[engine] = request;
        final AddonMediaSession session;
        try {
          session = await addonMedia.open(
            cancellation: request,
            onProgress: (progress) {
              if (_ref.mounted &&
                  generation == _playbackGeneration &&
                  !request.isCancelled &&
                  _state.phase == PlaybackPhase.connectingTorrent) {
                _state = _state.copyWith(torrentProgress: progress);
              }
            },
          );
        } finally {
          _addonMediaRequests.remove(engine);
        }
        if (generation != _playbackGeneration) {
          await session.close();
          await _disposeEngineOnce(engine);
          return;
        }
        if (firstProbe != null) {
          final elapsed = firstProbe.elapsed;
          _startupDeadline = _startupDeadline?.add(elapsed);
          _resumeGuardUntil = _resumeGuardUntil?.add(elapsed);
        }
        _addonMediaSessions[engine] = session;
        engineUrl = session.uri.toString();
        // Stay inside the authorized playback session. Never fetch the
        // original addon URL separately, or open another torrent session.
        if (!addonMedia.isTorrent &&
            (session.uri.scheme == 'blob' ||
                (!kIsWeb && session.uri.host == '127.0.0.1'))) {
          final preview = PlayerSource(
            url: engineUrl,
            streamType: streamType,
            protectedAddonMedia: true,
            allowDirectFallback: false,
          );
          final key = seekThumbnailSourceFingerprint(preview);
          thumbnailPlan = SeekThumbnailPlan(
            sessionKey: key,
            isOffline: false,
            candidates: [
              SeekThumbnailSource(
                source: preview,
                sourceKey: key,
                decoderKey: seekThumbnailDecoderFingerprint(preview),
                isOffline: false,
                label: 'playback session',
                kind: streamType == StreamType.hls
                    ? SeekThumbnailSourceKind.networkHls
                    : SeekThumbnailSourceKind.networkDirect,
              ),
            ],
          );
          _seekThumbnailPlan = thumbnailPlan;
        }
      }
      if (engine.managesStartupPlaybackSpeed) {
        // FVP and MediaKit intentionally open native HLS/TS at 1x, then apply
        // the saved rate once their decoder has usable startup media.
        _diagnosticCommand('speed', 'startup', value: targetPlaybackSpeed);
        await engine
            .setPlaybackSpeed(targetPlaybackSpeed)
            .timeout(_engineCommandTimeout);
        if (generation != _playbackGeneration) {
          await _disposeEngineOnce(engine);
          return;
        }
      }
      _state = _state.copyWith(phase: PlaybackPhase.startingDecoder);
      if (tv != null) _showTvSubtitles(engine);
      await engine
          .open(
            PlayerSource(
              url: engineUrl,
              headers: addonMedia != null
                  ? const {}
                  : quality.headers.isNotEmpty
                  ? quality.headers
                  : server.headers,
              streamType: streamType,
              disableProxy: disableProxy,
              protectedAddonMedia: addonMedia != null,
              allowDirectFallback: youtubeEmbed,
            ),
            startAt: position,
            autoplay: false,
          )
          .timeout(
            // A TV reads the video itself and may have to wake up first.
            tv != null
                ? _tvOpenTimeout
                : _remainingStartupTime(
                    _isOfflineLocalServer(server)
                        ? const Duration(seconds: 8)
                        : _engineOpenTimeout,
                  ),
          );
      if (generation != _playbackGeneration) {
        await _disposeEngineOnce(engine);
        return;
      }
      if (!engine.managesStartupPlaybackSpeed) {
        _diagnosticCommand('speed', 'startup', value: targetPlaybackSpeed);
        await engine
            .setPlaybackSpeed(targetPlaybackSpeed)
            .timeout(_engineCommandTimeout);
      }
      if (generation != _playbackGeneration) {
        await _disposeEngineOnce(engine);
        return;
      }
      if (tv == null) {
        await engine
            .setVolume(
              effectivePlayerOutputVolume(
                configuredVolume: settings.volume,
                systemVolumeOnly: _usesSystemVolumeOnly,
              ),
            )
            .timeout(_engineCommandTimeout);
      }
      if (generation != _playbackGeneration) {
        await _disposeEngineOnce(engine);
        return;
      }
      bool effectiveAutoplay = _syncSink != null
          ? _state.desiredPlaying
          : autoplay && (!respectDesiredPlaying || _state.desiredPlaying);
      // Until the new engine is installed, room commands and browser
      // recovery taps can only change the desired state. Recheck after
      // both asynchronous calls before committing it.
      bool followIntent() =>
          _syncSink != null ||
          (respectDesiredPlaying && engine is BrowserResumeProbe);
      while (effectiveAutoplay) {
        _diagnosticCommand('play', 'startup.autoplay');
        try {
          await engine.play().timeout(
            tv != null
                ? _engineCommandTimeout
                : _remainingStartupTime(_engineCommandTimeout),
          );
        } on PlaybackNeedsTap {
          effectiveAutoplay = false;
        }
        if (generation != _playbackGeneration) {
          await _disposeEngineOnce(engine);
          return;
        }
        if (!effectiveAutoplay || !followIntent() || _state.desiredPlaying) {
          break;
        }
        await engine.pause().timeout(_engineCommandTimeout);
        if (generation != _playbackGeneration) {
          await _disposeEngineOnce(engine);
          return;
        }
        effectiveAutoplay = followIntent() && _state.desiredPlaying;
      }
      _engineForDispose = engine;
      _state = _state.copyWith(
        engine: engine,
        loading: false,
        clearError: true,
        desiredPlaying: effectiveAutoplay,
        playPauseOperationInFlight: false,
        resumeStabilizing: false,
      );
      _updateMediaSession();
      _startProgressSaver();
      _watchPlaybackProgress(engine, generation, attempt, position);
      if (!engine.managesStartupPlaybackSpeed) {
        _reinforcePlaybackSpeed(engine, generation);
      }
      if (!engine.managesInitialPosition) {
        _reinforceInitialSeek(engine, position, generation, _manualSeekEpoch);
      }
      if (engine is RemotePlayerEngine) _followTv(engine, generation);
      _watchEngineErrors(
        engine,
        generation,
        attempts,
        attemptIndex,
        attemptFailures,
        firstFrameTimeout: effectiveAutoplay && !youtubeEmbed && tv == null
            ? _remainingStartupTime(
                _isOfflineLocalServer(server)
                    ? const Duration(seconds: 6)
                    : _engineOpenTimeout,
              )
            : null,
      );
      if (generation != _playbackGeneration) return;
      if (tv != null) {
        // A choice made while the TV was loading.
        _showTvSubtitles();
      } else {
        _startOfflineStallWatch(item, server, engine, generation);
      }
      if (thumbnailPlan != null && _seekPreviewsEnabled()) {
        unawaited(
          _warmSeekThumbnailIndex(thumbnailPlan, thumbnailBackend, generation),
        );
      }
    } on Object catch (openError) {
      if (generation != _playbackGeneration) {
        await _disposeEngineOnce(engine);
        return;
      }
      // Transport failures can arrive while a native open is still pending.
      // A subsequent decoder error should not replay a refused playlist.
      final error =
          engine.state.value.errorDescription ==
              PlayerEngineState.segmentAccessDenied
          ? PlayerEngineState.segmentAccessDenied
          : openError;
      final Duration fallbackPosition = _fallbackPositionFor(
        engine,
        requestedPosition: position,
      );
      final bool fallbackAutoplay = _syncSink != null
          ? _state.desiredPlaying
          : (autoplay && (!respectDesiredPlaying || _state.desiredPlaying)) ||
                engine.state.value.isPlaying;
      final double? fallbackAspectRatio = _safeAspectRatio(
        engine.state.value.aspectRatio,
      );
      try {
        await _disposeEngineOnce(engine).timeout(_engineCommandTimeout);
      } on TimeoutException {
        if (generation == _playbackGeneration) {
          _state = _state.copyWith(
            loading: false,
            error: const PlayerError(
              title: 'Player is closing',
              message:
                  'The previous player is still releasing media. Try again.',
              canRetry: true,
            ),
          );
        }
        return;
      }
      if (generation != _playbackGeneration) return;
      if (youtubeEmbed) {
        _state = _state.copyWith(
          clearEngine: true,
          loading: false,
          error: const PlayerError(
            title: 'Trailer failed',
            message: 'The trailer failed to load.',
            canRetry: true,
          ),
        );
        return;
      }
      _retryPosition = fallbackPosition;
      if (tv != null && error is! TorrentFailure) {
        _engineForDispose = null;
        return _leaveTv(
          tv,
          error,
          position: fallbackPosition,
          autoplay: _syncSink != null ? fallbackAutoplay : autoplay,
        );
      }
      if (error is TorrentFailure) {
        _engineForDispose = null;
        _state = _state.copyWith(
          clearEngine: true,
          loading: false,
          error: PlayerError(
            title: 'Playback unavailable',
            message: error.message,
            diagnostics: [
              'BitTorrent / ${error.name}',
              switch (error) {
                TorrentFailure.noPeers => 'discovery',
                TorrentFailure.metadata => 'metadata',
                TorrentFailure.stalled => 'media range',
                TorrentFailure.file => 'file or media signature',
                TorrentFailure.busy => 'active streams',
                TorrentFailure.trackers => 'tracker lookup',
                TorrentFailure.invalidMetadata => 'invalid metadata',
                TorrentFailure.metadataLimit => 'piece or file count limit',
                TorrentFailure.unavailable => 'local engine or connection',
              },
              if (_state.torrentProgress case final sample?)
                'last sample: ${sample.peers} peers, ${sample.bytesPerSecond} B/s, ${sample.seconds}s'
                    '${sample.piecePercent == null ? "" : " · ${sample.piecePercent}%"}',
            ].join(' · '),
          ),
        );
        return;
      }
      final List<String> failures = _appendPlaybackFailure(
        attemptFailures,
        attempts[attemptIndex],
        error,
      );
      if (_recoverFailedAttempt(
        error: error,
        attempts: attempts,
        failedAttemptIndex: attemptIndex,
        failures: failures,
        position: fallbackPosition,
        autoplay: fallbackAutoplay,
        preserveAspectRatio: fallbackAspectRatio ?? preserveAspectRatio,
      )) {
        return;
      }
      _state = _state.copyWith(
        clearEngine: true,
        loading: false,
        error: PlayerError(
          title: 'Playback unavailable',
          message: PlaybackFailure.classify(error).message,
          diagnostics: [
            if (_syncSink != null) 'startup',
            ...failures,
          ].join('\n'),
        ),
      );
      _engineForDispose = null;
    }
  }

  double? _safeAspectRatio(double? value) {
    if (value == null || value <= 0 || value.isNaN || value.isInfinite) {
      return null;
    }
    // Keep only realistic video aspect ratios. This is mainly used during
    // quality switching so a low-quality variant with bad metadata does not
    // squeeze a normal 16:9 stream into a narrower frame.
    if (value < 1.2 || value > 2.4) return null;
    return value;
  }

  bool _isYoutubeTrailerServer(MediaServer server) {
    return server.id == 'youtube-trailer';
  }

  Duration _fallbackPositionFor(
    PlayerEngine? engine, {
    Duration requestedPosition = Duration.zero,
  }) {
    Duration position = _currentPositionFor(engine);
    if (position <= const Duration(seconds: 3) &&
        requestedPosition > position) {
      position = requestedPosition;
    }

    final DateTime? guardUntil = _resumeGuardUntil;
    if (guardUntil != null &&
        DateTime.now().isBefore(guardUntil) &&
        _resumeGuardPosition > position) {
      return _resumeGuardPosition;
    }

    return position;
  }

  List<PlaybackAttempt> _buildPlaybackAttemptPlan({
    required PlayerBackend preference,
    required String url,
    required StreamType streamType,
  }) {
    final bool inlineDash = LocalHlsProxy.isInlineDashUrl(url);
    final bool localSegmentedMedia = isLocalSegmentedPlaybackSource(url);
    if (localSegmentedMedia &&
        streamType == StreamType.hls &&
        !usesBrowserPlayerEngine) {
      return buildDownloadedHlsAttemptPlan(
        preference: preference,
        mpvAvailable: isPlayerEngineBackendAvailable(
          PlayerBackend.mpv,
          streamType: streamType,
        ),
        fvpAvailable: isPlayerEngineBackendAvailable(
          PlayerBackend.fvp,
          streamType: streamType,
        ),
      );
    }
    // A local HLS manifest remains proxy-eligible. FVP/MDK on Apple platforms
    // can reject a segmented `file://` source while accepting the same files
    // through the loopback HLS proxy.
    final bool proxyEligible = isPlaybackSourceProxyEligible(
      url: url,
      inlineDash: inlineDash,
      usesBrowserBackend: usesBrowserPlayerEngine,
    );
    final bool directEligible = !inlineDash;

    return buildPlaybackAttemptPlan(
      preference: preference,
      // Some stored segmented media retain non-zero or discontinuous source
      // timestamps. Keep the FVP policy for downloaded DASH represented as
      // fMP4 HLS. Regular downloaded HLS is planned separately above.
      mpvAvailable:
          !localSegmentedMedia &&
          isPlayerEngineBackendAvailable(
            PlayerBackend.mpv,
            streamType: streamType,
          ),
      fvpAvailable: isPlayerEngineBackendAvailable(
        PlayerBackend.fvp,
        streamType: streamType,
      ),
      proxyEligible: proxyEligible,
      // An inline DASH value contains the manifest itself, not a directly
      // playable URL, so only its local-proxy route is valid.
      directEligible: directEligible,
      mpvProxyEligible:
          proxyEligible &&
          isPlayerEngineRouteAvailable(
            PlayerBackend.mpv,
            PlaybackRoute.localProxy,
            streamType: streamType,
            dashUsesHlsContainer: localSegmentedMedia,
          ),
      mpvDirectEligible:
          directEligible &&
          isPlayerEngineRouteAvailable(
            PlayerBackend.mpv,
            PlaybackRoute.direct,
            streamType: streamType,
            dashUsesHlsContainer: localSegmentedMedia,
          ),
      fvpProxyEligible:
          proxyEligible &&
          isPlayerEngineRouteAvailable(
            PlayerBackend.fvp,
            PlaybackRoute.localProxy,
            streamType: streamType,
            dashUsesHlsContainer: localSegmentedMedia,
          ),
      fvpDirectEligible:
          directEligible &&
          isPlayerEngineRouteAvailable(
            PlayerBackend.fvp,
            PlaybackRoute.direct,
            streamType: streamType,
            dashUsesHlsContainer: localSegmentedMedia,
          ),
      usesBrowserBackend: usesBrowserPlayerEngine,
    );
  }

  Duration _remainingStartupTime(Duration maximum) {
    final deadline = _startupDeadline;
    if (deadline == null) return maximum;
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) return Duration.zero;
    return remaining < maximum ? remaining : maximum;
  }

  bool _recoverFailedAttempt({
    required Object error,
    required List<PlaybackAttempt> attempts,
    required int failedAttemptIndex,
    required List<String> failures,
    required Duration position,
    required bool autoplay,
    double? preserveAspectRatio,
  }) {
    bool next() => _tryNextPlaybackAttempt(
      attempts: attempts,
      failedAttemptIndex: failedAttemptIndex,
      failures: failures,
      position: position,
      autoplay: autoplay,
      preserveAspectRatio: preserveAspectRatio,
    );
    final starting = _startupDeadline != null;
    _startupDeadline ??= DateTime.now().add(_playbackStartupBudget);
    final denied = error == PlayerEngineState.segmentAccessDenied;
    final budget = _remainingStartupTime(
      denied ? const Duration(seconds: 20) : const Duration(seconds: 12),
    );
    if (budget == Duration.zero) return false;
    final failure = PlaybackFailure.classify(error);
    if (failure.stop) return false;
    if (usesBrowserPlayerEngine &&
        starting &&
        failure != PlaybackFailure.expired &&
        failure != PlaybackFailure.offline) {
      final server = _state.server;
      final current = _state.quality;
      final item = _state.item;
      if (server != null && current != null && item != null) {
        final lower = lowerWebMp4Quality(server, current);
        if (lower != null) {
          unawaited(
            _open(
              item: item,
              server: server,
              quality: lower,
              position: position,
              autoplay: autoplay,
              voiceover: _state.voiceover,
              subtitle: _state.subtitle,
              preserveAspectRatio: preserveAspectRatio,
              attemptFailures: failures,
              continueStartupBudget: true,
            ),
          );
          return true;
        }
      }
    }
    final unavailable = failure.transport;
    if (unavailable) {
      _failedTransportRoutes.add(attempts[failedAttemptIndex].route);
    }
    // Remember previous refusals across decoder boundaries. A proxy → direct
    // → proxy sequence would otherwise repeat the first failed request.
    bool alternateRoute() =>
        // A fresh playlist may work. Replaying a series of denied segment
        // requests directly can make a decoder report a false completion.
        !denied &&
        _state.server?.addonMedia == null &&
        failedAttemptIndex + 1 < attempts.length &&
        !_failedTransportRoutes.contains(
          attempts[failedAttemptIndex + 1].route,
        ) &&
        next();
    if (!unavailable && next()) return true;
    if (!_automaticStreamRefreshUsed &&
        _state.item?.refreshStreams != null &&
        failure.refresh) {
      _automaticStreamRefreshUsed = true;
      _retryPosition = position;
      unawaited(
        _retry(
          refreshBudget: budget,
          requireExactStream: denied,
          onRefreshFailure: unavailable ? alternateRoute : next,
        ),
      );
      return true;
    }
    return unavailable && alternateRoute();
  }

  bool _tryNextPlaybackAttempt({
    required List<PlaybackAttempt> attempts,
    required int failedAttemptIndex,
    required List<String> failures,
    required Duration position,
    required bool autoplay,
    double? preserveAspectRatio,
  }) {
    final int nextIndex = failedAttemptIndex + 1;
    if (nextIndex >= attempts.length) return false;

    final MediaPlaybackItem? item = _state.item;
    final MediaServer? server = _state.server;
    final StreamQuality? quality = _state.quality;
    if (item == null || server == null || quality == null) return false;

    debugPrint(
      'Playback fallback: ${attempts[failedAttemptIndex].label} failed; '
      'trying ${attempts[nextIndex].label} for ${server.name}.',
    );
    unawaited(
      _open(
        item: item,
        server: server,
        quality: quality,
        position: position,
        autoplay: autoplay,
        voiceover: _state.voiceover,
        subtitle: _state.subtitle,
        preserveAspectRatio: preserveAspectRatio,
        attemptPlan: attempts,
        attemptIndex: nextIndex,
        attemptFailures: failures,
        continueStartupBudget: true,
      ),
    );
    return true;
  }

  List<String> _appendPlaybackFailure(
    List<String> failures,
    PlaybackAttempt attempt,
    Object error,
  ) {
    debugPrint('Playback error, ${attempt.label}: $error');
    final reason = error is DecoderStartupFailure
        ? 'initialization / ${error.name}'
        : PlaybackFailure.classify(error).name;
    final route = _state.server?.addonMedia == null
        ? attempt.label
        : '${attempt.backend.name} / guarded media';
    return <String>[...failures, '$route / $reason'];
  }

  void _watchEngineErrors(
    PlayerEngine engine,
    int generation,
    List<PlaybackAttempt> attempts,
    int attemptIndex,
    List<String> attemptFailures, {
    Duration? firstFrameTimeout,
  }) {
    late void Function() listener;
    bool isCurrent() =>
        _ref.mounted &&
        generation == _playbackGeneration &&
        identical(_state.engine, engine);
    void fail(String? description) {
      _startupFrameTimer?.cancel();
      engine.removeListener(listener);
      final RemoteTarget? tv = _tv;
      if (tv != null && engine is RemotePlayerEngine) {
        return _leaveTv(
          tv,
          engine.failure ?? RemoteFailure.lost,
          position: _currentPositionFor(engine),
          autoplay: _state.desiredPlaying,
        );
      }
      if (attempts.isEmpty) {
        _state = _state.copyWith(
          error: const PlayerError(
            title: 'Trailer failed',
            message: 'The trailer failed to load.',
            canRetry: true,
          ),
        );
        return;
      }
      _retryPosition = _fallbackPositionFor(engine);
      final error = description ?? 'The stream failed to load.';
      final List<String> failures = _appendPlaybackFailure(
        attemptFailures,
        attempts[attemptIndex],
        error,
      );
      if (_recoverFailedAttempt(
        error: error,
        attempts: attempts,
        failedAttemptIndex: attemptIndex,
        failures: failures,
        position: _retryPosition,
        autoplay: _autoplayForSourceChange(engine),
        preserveAspectRatio: engine.state.value.aspectRatio,
      )) {
        return;
      }

      _playbackGeneration++;
      if (identical(_engineForDispose, engine)) _engineForDispose = null;
      _state = _state.copyWith(
        clearEngine: true,
        loading: false,
        error: PlayerError(
          title: 'Playback unavailable',
          message: PlaybackFailure.classify(error).message,
          diagnostics: [
            if (_syncSink != null) 'playback',
            ...failures,
          ].join('\n'),
          canRetry: true,
        ),
      );
      unawaited(_disposeEngineOnce(engine));
    }

    bool hasFrame() =>
        engine.state.value.isInitialized && engine.state.value.hasVideoSurface;
    listener = () {
      if (!isCurrent()) {
        engine.removeListener(listener);
        return;
      }
      if (hasFrame()) _startupFrameTimer?.cancel();
      if (engine.state.value.hasError && _state.error == null) {
        // An engine can publish its first error during listener setup.
        fail(engine.state.value.errorDescription);
      }
    };
    if (firstFrameTimeout != null && !hasFrame()) {
      _startupFrameTimer = Timer(firstFrameTimeout, () {
        if (isCurrent() &&
            _state.desiredPlaying &&
            !hasFrame() &&
            _state.error == null) {
          fail('Timed out waiting for the first video frame.');
        }
      });
    }
    engine.addListener(listener);
    listener();
  }

  StreamQuality _initialQuality(MediaServer server, {String? explicitId}) {
    final PlayerSettings settings =
        _ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    if (server.qualities.isEmpty) return StreamQuality.auto;
    if (server.id == 'youtube-trailer') {
      return server.qualities.firstWhere(
        (StreamQuality q) => q.isAuto,
        orElse: () => server.qualities.first,
      );
    }
    // A quality the user picked explicitly for this playback (e.g. from the
    // stream sheet) wins over the saved global preference.
    if (explicitId != null && explicitId.trim().isNotEmpty) {
      for (final StreamQuality quality in server.qualities) {
        if (quality.id == explicitId || quality.label == explicitId) {
          return quality;
        }
      }
    }
    for (final StreamQuality quality in server.qualities) {
      if (quality.id == settings.preferredQuality ||
          quality.label == settings.preferredQuality) {
        return quality;
      }
    }
    return server.qualities.firstWhere(
      (StreamQuality q) => q.isAuto,
      orElse: () => server.qualities.first,
    );
  }

  VoiceOverTrack? _voiceoverById(List<VoiceOverTrack> voiceovers, String? id) {
    final String cleanId = id?.trim() ?? '';
    if (cleanId.isEmpty) return null;
    for (final VoiceOverTrack voiceover in voiceovers) {
      if (voiceover.id.trim() == cleanId) return voiceover;
    }
    return null;
  }

  StreamType _streamTypeForUrl(String url, StreamType fallback) {
    return seekPreviewStreamTypeForUrl(url, fallback);
  }

  bool _autoplayForSourceChange(PlayerEngine? current) {
    return _state.desiredPlaying ||
        (_syncSink == null && (current?.state.value.isPlaying ?? false));
  }

  void _persistCurrentStreamSelection() {
    final MediaPlaybackItem? item = _state.item;
    final MediaServer? server = _state.server;
    if (item == null || server == null) return;
    final StreamQuality? quality = _state.quality;
    unawaited(
      _ref
          .read(streamSelectionPreferenceStoreProvider)
          .save(
            mediaType: item.mediaType,
            mediaId: item.id,
            preference: StreamSelectionPreference(
              addonId: item.externalIds[LegacyJsNames.addonId] ?? '',
              sourceId: item.externalIds[LegacyJsNames.sourceId] ?? '',
              serverId: server.id,
              serverTitle: server.name,
              voiceoverId: _state.voiceover?.id ?? '',
              voiceoverTitle: _state.voiceover?.label ?? '',
              qualityId: quality?.id ?? '',
              qualityLabel: quality?.label ?? '',
            ),
          )
          .catchError((Object _) {}),
    );
    _ref
        .read(resumeChoicesProvider)
        .updateStream(
          item.mediaType,
          item.id,
          source: server.sourceName,
          stream: server.name,
          voiceover: _state.voiceover?.label ?? '',
          quality: quality?.label ?? '',
          ids: item.externalIds,
        )
        .ignore();
  }

  Future<void> _autoSelectSubtitle(
    MediaServer server,
    int generation,
    int intent,
  ) async {
    final PlayerSettings settings =
        _ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    if (!settings.subtitlesEnabled) return;
    final List<SubtitleTrack> tracks = server.subtitles;
    if (tracks.isEmpty) return;
    final String preferred = settings.preferredSubtitleLanguage.trim();
    final bool hasLocalTracks = tracks.any(isLocalSubtitleTrack);
    if (preferred.isEmpty && !hasLocalTracks) return;

    SubtitleTrack? best;
    if (preferred.isNotEmpty) {
      for (final SubtitleTrack t in tracks) {
        if (t.language == preferred || t.label == preferred) {
          best = t;
          break;
        }
      }
    }
    best ??= tracks.first;

    final List<SubtitleCue> cues = await loadSubtitleCues(best);
    if (!_ref.mounted ||
        generation != _playbackGeneration ||
        intent != _subtitleIntent ||
        _state.subtitle != null) {
      return;
    }
    _state = _state.copyWith(subtitle: best, subtitleCues: cues);
    _showTvSubtitles();
  }

  Future<void> _retry({
    Duration? refreshBudget,
    bool requireExactStream = false,
    bool Function()? onRefreshFailure,
  }) {
    final pending = _streamRecovery;
    if (pending != null) return pending;
    final item = _state.item;
    final server = _state.server;
    final quality = _state.quality;
    if (item == null || server == null || quality == null) {
      return Future.value();
    }
    final engine = _engineForDispose ?? _state.engine;
    final position = engine == null
        ? _retryPosition
        : _fallbackPositionFor(engine, requestedPosition: _retryPosition);
    // Keep the last observed position even if refreshing the source fails
    // after releasing the engine. The alternate source can still resume.
    _retryPosition = position;
    final autoplay = _state.desiredPlaying;
    final subtitle = _state.subtitle;
    final voiceover = _state.voiceover;
    final epoch = ++_streamRecoveryEpoch;
    _playbackGeneration++;
    _stopOfflineStallWatch();
    _progressTimer?.cancel();
    bool cancelled() => !_ref.mounted || epoch != _streamRecoveryEpoch;
    late final Future<void> task;
    task =
        Future<void>.sync(() async {
          _state = _state.copyWith(
            loading: true,
            phase: PlaybackPhase.recovering,
            clearError: true,
            clearEngine: true,
          );
          if (identical(_engineForDispose, engine)) _engineForDispose = null;
          try {
            if (engine != null) {
              await _disposeEngineOnce(engine).timeout(_engineCommandTimeout);
            }
            if (cancelled()) return;
            var nextItem = item;
            var nextServer = server;
            var nextQuality = quality;
            SubtitleTrack? nextSubtitle = subtitle;
            VoiceOverTrack? nextVoiceover = voiceover;
            if (item.refreshStreams != null) {
              final fresh = await item.refreshStreams!(cancelled).timeout(
                refreshBudget ?? const Duration(seconds: 12),
              );
              if (cancelled()) return;
              final exact = exactStream(
                fresh,
                streamIdentity(
                  server.name,
                  server.voiceoverId ?? voiceover?.id,
                ),
              );
              if (requireExactStream && exact == null) {
                throw StateError(PlayerEngineState.segmentAccessDenied);
              }
              if (_syncSink != null && exact == null) {
                throw StateError('Selected stream unavailable');
              }
              final applied = applyStreamSelectionPreference(
                fresh,
                StreamSelectionPreference(
                  serverId: server.id,
                  serverTitle: server.name,
                  qualityId: quality.id,
                  qualityLabel: quality.label,
                  voiceoverId: voiceover?.id ?? item.initialVoiceoverId ?? '',
                  voiceoverTitle: voiceover?.label ?? '',
                ),
              );
              nextItem = item.withStreams(
                exact == null ? applied.bundle : fresh.withServer(exact),
              );
              if (nextItem.servers.isEmpty) {
                throw StateError('No playable streams returned.');
              }
              nextServer = nextItem.servers.first;
              nextQuality =
                  nextServer.qualities
                      .where(
                        (q) => q.id == quality.id || q.label == quality.label,
                      )
                      .firstOrNull ??
                  _initialQuality(nextServer);
              nextSubtitle = subtitle == null
                  ? null
                  : nextServer.subtitles
                            .where(
                              (track) =>
                                  track.id == subtitle.id ||
                                  (track.language == subtitle.language &&
                                      track.label == subtitle.label),
                            )
                            .firstOrNull ??
                        subtitle;
              nextVoiceover = voiceover == null
                  ? null
                  : nextServer.voiceovers
                        .where((track) => track.id == voiceover.id)
                        .firstOrNull;
            }
            if (cancelled()) return;
            await _open(
              item: nextItem,
              server: nextServer,
              quality: nextQuality,
              position: position,
              autoplay: autoplay,
              voiceover: nextVoiceover,
              subtitle: nextSubtitle,
              continueStartupBudget: refreshBudget != null,
            );
          } catch (error) {
            if (cancelled()) return;
            _streamRecoveryEpoch++; // Also cancels the timed-out extractor.
            if (onRefreshFailure?.call() == true) return;
            _state = _state.copyWith(
              loading: false,
              clearEngine: true,
              error: PlayerError(
                title: 'Stream failed',
                message: PlaybackFailure.classify(error).message,
                diagnostics:
                    'refresh / ${PlaybackFailure.classify(error).name}',
                canRetry: true,
              ),
            );
          }
        }).whenComplete(() {
          if (identical(_streamRecovery, task)) _streamRecovery = null;
        });
    _streamRecovery = task;
    return task;
  }
}
