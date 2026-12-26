part of '../watch_page.dart';

// The visible wait includes a prefetch already in progress, retries and the
// episode list. Give the whole transition one native addon execution budget.
const _advanceTimeout = Duration(seconds: 45);

/// One preparation follows its player even when it changes between full
/// screen and the small window. Closing or replacing it revokes the lookup.
class _AdvancePreparation {
  final _cache = OnlineNextPreparationCache<_PreparedOnlineAdvance>();
  bool Function()? _waiting;

  void start(
    ProviderContainer container,
    _OnlineAdvanceSnapshot snapshot,
    List<LegacyJsEpisode>? episodes,
    AppliedStreamSelection Function(NormalizedStreamBundle) prefer,
  ) {
    final key = snapshot.currentKey;
    final generation = snapshot.playbackGeneration;
    unawaited(
      _cache.begin(
        currentKey: key,
        playbackGeneration: generation,
        resolve: () => _prepareAdvance(
          container,
          snapshot,
          knownEpisodes: episodes,
          prefer: prefer,
          current: () =>
              _cache.isFor(currentKey: key, playbackGeneration: generation) &&
              (_waiting?.call() ?? true),
          attempts: 1,
        ),
      ),
    );
  }

  Future<_PreparedOnlineAdvance?> take(
    _OnlineAdvanceSnapshot snapshot,
    bool Function() current,
  ) {
    _waiting = current;
    return _cache.resultFor(
      currentKey: snapshot.currentKey,
      playbackGeneration: snapshot.playbackGeneration,
    );
  }

  void clear() {
    _waiting = null;
    _cache.clear();
  }
}

Future<_PreparedOnlineAdvance?> _resolveAdvance(
  ProviderContainer container,
  _OnlineAdvanceSnapshot snapshot, {
  required _AdvancePreparation? preparation,
  required List<LegacyJsEpisode>? knownEpisodes,
  required AppliedStreamSelection Function(NormalizedStreamBundle) prefer,
  required bool Function() current,
  required VoidCallback onLast,
  ValueChanged<LegacyJsEpisode>? onTarget,
  String? href,
  LegacyJsEpisode? forcedNext,
}) async {
  bool finished = false;
  bool wanted() => !finished && current();

  Future<_PreparedOnlineAdvance?> resolve() async {
    if (href == null && forcedNext == null && preparation != null) {
      final ready = await preparation.take(snapshot, wanted);
      if (!wanted() || ready != null) return ready;
    }
    if (!wanted()) return null;
    return _prepareAdvance(
      container,
      snapshot,
      knownEpisodes: knownEpisodes,
      prefer: prefer,
      current: wanted,
      onLast: onLast,
      onTarget: onTarget,
      href: href,
      forcedNext: forcedNext,
    );
  }

  try {
    final pending = resolve();
    return await pending.timeout(
      _advanceTimeout,
      onTimeout: () {
        // A visible security check has its own three-minute limit. Leave
        // time for the user to complete it, as the Apple runtime does.
        if (wanted() && CloudflareChallengeService.instance.hasActiveSolve) {
          return pending.timeout(const Duration(minutes: 3));
        }
        throw TimeoutException('Next episode');
      },
    );
  } on TimeoutException {
    debugPrint('OnlineNext: timed out waiting for the addon');
    return null;
  } finally {
    finished = true;
    preparation?.clear();
  }
}

/// Resolve fresh media URLs. The current playlist can already contain all
/// the information needed for the next episode. Refresh it if the episode
/// isn't there, or the first attempt failed with an expired entry.
Future<_PreparedOnlineAdvance?> _prepareAdvance(
  ProviderContainer container,
  _OnlineAdvanceSnapshot snapshot, {
  required List<LegacyJsEpisode>? knownEpisodes,
  required AppliedStreamSelection Function(NormalizedStreamBundle bundle)
  prefer,
  required bool Function() current,
  VoidCallback? onLast,
  ValueChanged<LegacyJsEpisode>? onTarget,
  String? href,
  LegacyJsEpisode? forcedNext,
  int attempts = 3,
}) async {
  LegacyJsEpisode? find(List<LegacyJsEpisode> episodes) {
    if (href != null) {
      final wanted = normalizeEpisodeHref(href);
      return episodes
          .where(
            (episode) =>
                episode.href == href ||
                normalizeEpisodeHref(episode.href) == wanted,
          )
          .firstOrNull;
    }
    return findNextLegacyJsEpisode(
      episodes: episodes,
      currentHref: snapshot.current.href,
      currentSeason: snapshot.currentSeason,
      currentNumber: snapshot.current.number,
    ).episode;
  }

  final addonId = snapshot.source.addonId;
  List<LegacyJsEpisode>? episodes = knownEpisodes;
  LegacyJsEpisode? target =
      forcedNext ?? (episodes == null ? null : find(episodes));
  LegacyJsEpisode? refresh;
  for (int attempt = 1; attempt <= attempts && current(); attempt++) {
    try {
      if (target == null) {
        final addon = container.read(legacyJsAddonsProvider).byId(addonId);
        if (addon == null || !addon.enabled) return null;
        episodes = await container
            .read(legacyJsRuntimeProvider)
            .extractEpisodes(
              addon: addon,
              result: snapshot.source,
              shouldCancel: () => !current(),
            );
        if (!current()) return null;
        // A retry must not skip to a different episode if the playlist
        // changed, or report the previous episode as the end of the series.
        target = refresh == null
            ? find(episodes)
            : refreshedLegacyJsEpisode(refresh, episodes);
        if (target == null) {
          if (href == null && refresh == null) onLast?.call();
          return null;
        }
      }

      final rawNext = target;
      onTarget?.call(rawNext);
      final metadata = await _metadataForAutoNext(
        container,
        snapshot.item,
        rawNext,
      );
      if (!current()) return null;
      final next = _episodeForPlayback(rawNext, metadata, null);
      final candidate = await resolveNextLegacyJsStream(
        container,
        LegacyJsStreamRequest(addonId: addonId, episode: next),
        isCancelled: () => !current(),
      );
      if (!current()) return null;
      if (!sameLegacyJsPlaybackEpisode(next, candidate.episode)) {
        throw const LegacyJsAddonException('Resolved a different episode.');
      }
      final preferred = prefer(candidate);
      if (preferred.bundle.activeUrl.trim().isEmpty) {
        throw const LegacyJsAddonException('No playable streams returned.');
      }
      return _PreparedOnlineAdvance(
        episodes: List<LegacyJsEpisode>.unmodifiable(episodes ?? [rawNext]),
        nextEpisode: next,
        bundle: preferred.bundle,
      );
    } on Object catch (error) {
      if (!current()) return null;
      debugPrint(
        'OnlineNext: generation=${snapshot.playbackGeneration} '
        'attempt=$attempt failed=${error.runtimeType}',
      );
      if (attempt < attempts) {
        if (target != null && identical(episodes, knownEpisodes)) {
          refresh = target;
          target = null;
        }
        await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
      }
    }
  }
  return null;
}

Future<AnimeEpisodeMetadata?> _metadataForAutoNext(
  ProviderContainer container,
  MediaItem item,
  LegacyJsEpisode episode,
) async {
  final int? anilistId = _animeAnilistId(item);
  if (anilistId == null) return null;

  final SettingsState settings = container.read(settingsProvider);
  try {
    final AnimeEpisodeMetadataBundle bundle = await container
        .read(
          animeEpisodeMetadataProvider(
            AnimeEpisodeMetadataRequest(
              anilistId: anilistId,
              languageCode: watchEpisodeMetadataLanguage(settings),
              loadNetwork: false,
            ),
          ).future,
        )
        .timeout(const Duration(seconds: 1));
    return bundle.forNumber(episode.number);
  } on Object {
    return null;
  }
}

AppliedStreamSelection _preferStream(
  NormalizedStreamBundle bundle,
  StreamSelectionPreference preference, {
  required String? voiceoverId,
  required String? voiceoverLabel,
}) {
  final AppliedStreamSelection applied = applyStreamSelectionPreference(
    bundle,
    preference,
  );
  final NormalizedVoiceOver? voiceover =
      bundle.availableVoiceOvers
          .where((NormalizedVoiceOver vo) => vo.id == voiceoverId)
          .firstOrNull ??
      bundle.availableVoiceOvers
          .where((NormalizedVoiceOver vo) => vo.label == voiceoverLabel)
          .firstOrNull;
  return AppliedStreamSelection(
    bundle: voiceover == null
        ? applied.bundle
        : applied.bundle.withVoiceOver(voiceover),
    initialQualityLabel: applied.initialQualityLabel,
  );
}

void _saveResumeChoice(
  ProviderContainer container, {
  required MediaItem item,
  required LegacyJsSearchResult source,
  required int season,
  required NormalizedStreamBundle bundle,
  required String? quality,
}) {
  container
      .read(resumeChoicesProvider)
      .save(
        item.type,
        item.id,
        ResumeChoice(
          addon: source.addonId,
          addonName: source.addonName,
          match: source,
          season: season,
          number: bundle.episode.number,
          entry: legacyJsEntryKey(bundle.episode.href),
          label: bundle.episode.number > 0 ? '' : bundle.episode.title,
          stream: bundle.selectedServer.title,
          voiceover: bundle.selectedVoiceOver?.label ?? '',
          quality: quality ?? '',
        ),
        ids: item.externalIds,
      )
      .ignore();
}

void _saveStreamPreference(
  ProviderContainer container,
  MediaItem item,
  StreamSelectionPreference preference,
) {
  unawaited(
    container
        .read(streamSelectionPreferenceStoreProvider)
        .save(mediaType: item.type, mediaId: item.id, preference: preference)
        .catchError((Object _) {}),
  );
}

Object _legacyPlayerTag(LegacyJsSearchResult source, LegacyJsEpisode episode) =>
    ('legacy', source.addonId, normalizeEpisodeHref(episode.href));

/// Opens the episodes that follow in a player the user has made small. By then
/// the page that opened it can be closed, or show something else.
class _PlayerFollower {
  _PlayerFollower({
    required this.container,
    required this.source,
    required this.item,
    required this.session,
    required this.episode,
    required this.seasons,
    required this.episodes,
    required this.playbackGeneration,
    required this.preference,
    required this.voiceoverId,
    required this.voiceoverLabel,
    required this.onEpisode,
  });

  final ProviderContainer container;
  final LegacyJsSearchResult source;
  final MediaItem item;
  final List<Season> seasons;
  final void Function(
    LegacyJsEpisode previous,
    LegacyJsEpisode episode,
    int? season,
  )
  onEpisode;
  WatchSession session;
  LegacyJsEpisode episode;
  StreamSelectionPreference preference;
  String? voiceoverId;
  String? voiceoverLabel;
  List<LegacyJsEpisode>? episodes;
  int playbackGeneration;
  final preparation = _AdvancePreparation();

  _OnlineAdvanceSnapshot get _snapshot => _OnlineAdvanceSnapshot(
    source: source,
    current: episode,
    currentSeason: session.seasonNumber,
    item: item,
    playbackGeneration: playbackGeneration,
    startPolicy: PlaybackStartPolicy.forceBeginning,
    startInFullscreen: false,
  );

  AppliedStreamSelection _prefer(NormalizedStreamBundle bundle) =>
      _preferStream(
        bundle,
        preference,
        voiceoverId: voiceoverId,
        voiceoverLabel: voiceoverLabel,
      );

  void prepare(PlayerNextEpisodeResult playing) {
    _remember(playing);
    preparation.start(container, _snapshot, episodes, _prefer);
  }

  Future<void> follow(Object? result) async {
    Object? wish = result;
    while (true) {
      final PlayerHandoff? handoff = playerHandoffOf(wish);
      if (handoff == null) {
        preparation.clear();
        return;
      }
      final host = container.read(playerHostProvider.notifier);
      try {
        wish = await _open(host, wish, handoff);
      } finally {
        // Nothing is left waiting for an episode that failed to open.
        host.abandon(handoff);
      }
    }
  }

  Future<Object?> _open(
    PlayerHost host,
    Object? wish,
    PlayerHandoff handoff,
  ) async {
    _remember(wish);
    final String? href = switch (wish) {
      PlayerEpisodeSelectionResult(:final episodeHref) => episodeHref,
      _ => null,
    };
    if (href != null) preparation.clear();
    bool last = false;
    final next = await _resolveAdvance(
      container,
      _snapshot,
      preparation: preparation,
      knownEpisodes: episodes,
      prefer: _prefer,
      current: () => host.isWaiting(handoff),
      onLast: () => last = true,
      href: href,
    );
    if (!host.isWaiting(handoff)) return null;
    if (next == null ||
        !container.read(metadataContentPolicyProvider).allowsSources(item)) {
      host.abandon(handoff, failed: !last);
      return null;
    }

    final LegacyJsEpisode previous = episode;
    final AppliedStreamSelection applied = _prefer(next.bundle);
    final int? season =
        _usesSourceSeasonFlow(item) && next.nextEpisode.season > 0
        ? next.nextEpisode.season
        : null;
    playbackGeneration++;
    episodes = next.episodes;
    episode = next.nextEpisode;
    session = session.copyWith(episode: episode, seasonNumber: season);
    if (host.isWaiting(handoff)) {
      _saveResumeChoice(
        container,
        item: item,
        source: source,
        season: session.seasonNumber,
        bundle: applied.bundle,
        quality: applied.initialQualityLabel,
      );
      onEpisode(previous, episode, season);
    }
    return host.open(
      PlayerRouteArgs(
        bundle: applied.bundle,
        item: _playerRouteItem(item, session),
        seasonNumber: session.seasonNumber,
        startInFullscreen: switch (wish) {
          PlayerNextEpisodeResult(:final startInFullscreen) ||
          PlayerEpisodeSelectionResult(
            :final startInFullscreen,
          ) => startInFullscreen,
          _ => false,
        },
        startPolicy: href == null
            ? PlaybackStartPolicy.forceBeginning
            : PlaybackStartPolicy.resumeSaved,
        initialQualityId: applied.initialQualityLabel,
        episodeSeasons: seasons,
        onPrepareNextEpisode: prepare,
        preferredPlaybackRoute: switch (wish) {
          PlayerNextEpisodeResult(:final playbackRouteHint) =>
            playbackRouteHint,
          _ => null,
        },
      ),
      tag: _legacyPlayerTag(source, episode),
      handoff: handoff,
    );
  }

  /// The stream may have been changed in the player.
  void _remember(Object? playing) {
    final (
      String? server,
      String? title,
      String? quality,
      String? label,
    ) = switch (playing) {
      PlayerNextEpisodeResult() => (
        playing.serverId,
        playing.serverTitle,
        playing.qualityId,
        playing.qualityLabel,
      ),
      PlayerEpisodeSelectionResult() => (
        playing.serverId,
        playing.serverTitle,
        playing.qualityId,
        playing.qualityLabel,
      ),
      _ => (null, null, null, null),
    };
    if (_nonEmpty(server) != null || _nonEmpty(title) != null) {
      preference = StreamSelectionPreference(
        serverId: server?.trim() ?? '',
        serverTitle: title?.trim() ?? '',
        qualityId: quality?.trim() ?? '',
        qualityLabel: label?.trim() ?? '',
      );
      _saveStreamPreference(container, item, preference);
    }
    if (playing is PlayerNextEpisodeResult) {
      voiceoverId = _nonEmpty(playing.voiceoverId) ?? voiceoverId;
      voiceoverLabel = _nonEmpty(playing.voiceoverLabel) ?? voiceoverLabel;
    }
  }
}

String? _nonEmpty(String? value) {
  final String clean = value?.trim() ?? '';
  return clean.isEmpty ? null : clean;
}
