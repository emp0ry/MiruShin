part of '../watch_page.dart';

/// Finds the episode after [snapshot], or the one named by [href], and a
/// stream for it. Null when there is none or [current] turns false meanwhile.
Future<_PreparedOnlineAdvance?> _prepareAdvance(
  ProviderContainer container,
  _OnlineAdvanceSnapshot snapshot, {
  required AppliedStreamSelection Function(NormalizedStreamBundle bundle)
  prefer,
  required bool Function() current,
  VoidCallback? onLast,
  String? href,
}) async {
  try {
    List<LegacyJsEpisode>? episodes;
    for (int attempt = 1; attempt <= 3 && episodes == null; attempt++) {
      try {
        final LegacyJsInstalledAddon? addon = container
            .read(legacyJsAddonsProvider)
            .byId(snapshot.source.addonId);
        if (addon == null) {
          throw const LegacyJsAddonException('Addon is no longer installed.');
        }
        episodes = await container
            .read(legacyJsRuntimeProvider)
            .extractEpisodes(addon: addon, result: snapshot.source);
      } on Object catch (error) {
        debugPrint(
          'OnlineNext: preparation generation=${snapshot.playbackGeneration} '
          'episodeListAttempt=$attempt failed=${error.runtimeType}',
        );
        if (attempt < 3) {
          await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
        }
      }
    }
    if (episodes == null || !current()) return null;

    final LegacyJsEpisode? rawNext;
    if (href == null) {
      final LegacyJsNextEpisodeLookup lookup = findNextLegacyJsEpisode(
        episodes: episodes,
        currentHref: snapshot.current.href,
        currentSeason: snapshot.currentSeason,
        currentNumber: snapshot.current.number,
      );
      rawNext = lookup.episode;
      if (rawNext == null) {
        onLast?.call();
        debugPrint(
          'OnlineNext: preparation generation=${snapshot.playbackGeneration} '
          'state=noNext reason=${lookup.reason} fallbackAtEnd=true',
        );
      }
    } else {
      final String wanted = normalizeEpisodeHref(href);
      rawNext = episodes
          .where(
            (LegacyJsEpisode episode) =>
                episode.href == href ||
                normalizeEpisodeHref(episode.href) == wanted,
          )
          .firstOrNull;
    }
    if (rawNext == null) return null;

    final AnimeEpisodeMetadata? metadata = await _metadataForAutoNext(
      container,
      snapshot.item,
      rawNext,
    );
    if (!current()) return null;
    final LegacyJsEpisode next = _episodeForPlayback(rawNext, metadata, null);
    final LegacyJsStreamRequest request = LegacyJsStreamRequest(
      addonId: snapshot.source.addonId,
      episode: next,
    );
    NormalizedStreamBundle? resolvedBundle;
    for (int attempt = 1; attempt <= 3 && resolvedBundle == null; attempt++) {
      try {
        container.invalidate(legacyJsStreamResolveProvider(request));
        container.invalidate(legacyJsStreamBundleProvider(request));
        final NormalizedStreamBundle candidate = await container.read(
          legacyJsStreamBundleProvider(request).future,
        );
        if (!sameLegacyJsPlaybackEpisode(next, candidate.episode)) {
          throw LegacyJsAddonException(
            'Resolved S${candidate.episode.season}'
            'E${candidate.episode.displayNumber} while requesting '
            'S${next.season}E${next.displayNumber}.',
          );
        }
        final AppliedStreamSelection preferred = prefer(candidate);
        if (preferred.bundle.activeUrl.trim().isEmpty) {
          throw const LegacyJsAddonException(
            'Next episode did not return a playable stream.',
          );
        }
        resolvedBundle = preferred.bundle;
      } on Object catch (error) {
        debugPrint(
          'OnlineNext: preparation generation=${snapshot.playbackGeneration} '
          'resolutionAttempt=$attempt failed=${error.runtimeType}',
        );
        if (attempt < 3) {
          await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
        }
      }
    }
    if (resolvedBundle == null || !current()) return null;
    debugPrint(
      'OnlineNext: preparation generation=${snapshot.playbackGeneration} '
      'next=S${next.season > 0 ? next.season : snapshot.currentSeason}'
      'E${next.displayNumber} state=ready',
    );
    return _PreparedOnlineAdvance(
      episodes: List<LegacyJsEpisode>.unmodifiable(episodes),
      nextEpisode: next,
      bundle: resolvedBundle,
    );
  } on Object catch (error) {
    debugPrint(
      'OnlineNext: preparation generation=${snapshot.playbackGeneration} '
      'state=failed reason=${error.runtimeType}',
    );
    return null;
  }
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
    final AnimeEpisodeMetadataBundle bundle = await container.read(
      animeEpisodeMetadataProvider(
        AnimeEpisodeMetadataRequest(
          anilistId: anilistId,
          languageCode: watchEpisodeMetadataLanguage(settings),
          loadNetwork: false,
        ),
      ).future,
    );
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
  ({LegacyJsEpisode after, Future<_PreparedOnlineAdvance?> next})? _prepared;

  _OnlineAdvanceSnapshot get _snapshot => _OnlineAdvanceSnapshot(
    source: source,
    current: episode,
    currentSeason: session.seasonNumber,
    item: item,
    currentKey: '',
    playbackGeneration: 0,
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
    final LegacyJsEpisode after = episode;
    _prepared ??= (
      after: after,
      next: _prepareAdvance(
        container,
        _snapshot,
        prefer: _prefer,
        current: () => identical(episode, after),
      ),
    );
  }

  Future<void> follow(Object? result) async {
    Object? wish = result;
    while (true) {
      final PlayerHandoff? handoff = playerHandoffOf(wish);
      if (handoff == null) return;
      try {
        wish = await _open(wish, handoff);
      } finally {
        // Nothing is left waiting for an episode that failed to open.
        container.read(playerHostProvider.notifier).abandon(handoff);
      }
    }
  }

  Future<Object?> _open(Object? wish, PlayerHandoff handoff) async {
    final PlayerHost host = container.read(playerHostProvider.notifier);
    _remember(wish);
    final ({LegacyJsEpisode after, Future<_PreparedOnlineAdvance?> next})?
    ready = _prepared;
    _prepared = null;
    final String? href = switch (wish) {
      PlayerEpisodeSelectionResult(:final episodeHref) => episodeHref,
      _ => null,
    };
    bool last = false;
    _PreparedOnlineAdvance? next =
        href == null && ready != null && identical(ready.after, episode)
        ? await ready.next
        : null;
    next ??= await _prepareAdvance(
      container,
      _snapshot,
      prefer: _prefer,
      current: () => host.isWaiting(handoff),
      onLast: () => last = true,
      href: href,
    );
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
