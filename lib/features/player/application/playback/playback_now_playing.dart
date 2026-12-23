part of '../playback_controller.dart';

/// Fills the media controls of the system and Discord.
extension _NowPlaying on PlaybackController {
  void _updateMediaSession() {
    final MediaPlaybackItem? item = _state.item;
    final PlayerEngine? engine = _state.engine;
    if (item == null || engine == null || !engine.state.value.isInitialized) {
      unawaited(MediaSessionService.clearNowPlaying());
      unawaited(
        _ignorePlaybackTeardownErrors(DiscordRpcService.clearActivity()),
      );
      return;
    }
    final PlayerEngineState es = engine.state.value;
    final bool externallyPlaying = _state.desiredPlaying || es.isPlaying;
    final String sub = item.subtitle.isNotEmpty
        ? item.subtitle
        : (item.episodeNumber > 0
              ? 'Episode ${item.episodeNumber.toInt()}'
              : '');
    unawaited(
      MediaSessionService.updateNowPlaying(
        title: _nowPlayingTitle(item),
        subtitle: sub,
        artworkUrl: item.posterUrl,
        position: es.position,
        duration: es.duration,
        isPlaying: externallyPlaying,
        playbackRate: es.playbackSpeed,
        hasNext: _nextEpisodeHandler != null,
      ),
    );
    unawaited(_updateDiscordRpc(item, es, isPlaying: externallyPlaying));
  }

  Future<void> _updateDiscordRpc(
    MediaPlaybackItem item,
    PlayerEngineState engineState, {
    required bool isPlaying,
  }) async {
    final revision = ++_discordRevision;
    if (!item.canShareOnDiscord) {
      await DiscordRpcService.clearActivity();
      return;
    }
    final SettingsState settings = _ref.read(settingsProvider);
    final PlayerSettings playerSettings =
        _ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    await DiscordRpcService.configure(
      appEnabled: settings.discordRpcEnabled,
      playerEnabled: playerSettings.discordRpcEnabled,
    );
    if (!settings.discordRpcEnabled ||
        !playerSettings.discordRpcEnabled ||
        !_ref.mounted ||
        revision != _discordRevision ||
        !identical(_state.item, item)) {
      return;
    }
    // Phones send the activity with the saved Discord sign-in.
    _ref.read(discordConnectionProvider);
    final String rpcTitle = _nowPlayingTitle(item);
    await DiscordRpcService.updatePresence(
      DiscordRpcPresence(
        title: rpcTitle,
        mediaType: item.mediaType,
        position: engineState.position,
        duration: engineState.duration,
        subtitle: item.subtitle,
        posterUrl: item.posterUrl,
        mediaUrl: _discordViewUrl(item),
        seasonNumber: item.seasonNumber,
        episodeNumber: item.episodeNumber,
        episodeCount: item.episodeCount,
        isPlaying: isPlaying,
      ),
    );
  }

  /// The series/movie title shown on the now-playing surfaces (Control Center,
  /// Android/Windows media session, Discord). Always the AniList/TMDB metadata
  /// title. The addon's source title is never used.
  ///
  /// AniList anime follow the AniList title-language setting
  /// (ROMAJI/ENGLISH/NATIVE/RUSSIAN) using the per-language titles carried in
  /// externalIds (`anilist_title_{romaji,english,native}`); RUSSIAN comes from
  /// Shikimori, fetched lazily and cached (see [_maybeResolveRussianTitle]).
  /// TMDB items already store [mirushin_metadata_title] localized to the chosen
  /// metadata language, so it is used directly.
  String _nowPlayingTitle(MediaPlaybackItem item) {
    final Map<String, String> ids = item.externalIds;
    final String english = (ids['anilist_title_english'] ?? '').trim();
    final String romaji = (ids['anilist_title_romaji'] ?? '').trim();
    final String native = (ids['anilist_title_native'] ?? '').trim();
    final String meta = (ids['mirushin_metadata_title'] ?? '').trim();
    final String original =
        (ids['mirushin_metadata_original_title'] ?? '').trim().isNotEmpty
        ? (ids['mirushin_metadata_original_title'] ?? '').trim()
        : item.originalTitle.trim();

    final bool isAnime =
        english.isNotEmpty || romaji.isNotEmpty || native.isNotEmpty;

    String chosen;
    if (isAnime) {
      // AniList content uses its own title-language preference, not the TMDB
      // metadata locale. AniList has no Russian, so it comes from Shikimori.
      final String titleLanguage = _ref.read(
        aniListEffectiveTitleLanguageProvider,
      );
      chosen = switch (titleLanguage) {
        'ROMAJI' => romaji,
        'NATIVE' => native,
        'RUSSIAN' => _russianTitleFor(item),
        _ => english,
      };
    } else {
      // TMDB's metadata title is already localized to the chosen language
      // (with TMDB's own fallback baked in).
      chosen = meta;
    }

    // `meta` is the app's own already-localized display title (for AniList it
    // honours the title-language setting, including the Russian injection), so
    // it must rank above the raw per-language candidates.
    for (final String candidate in <String>[
      chosen,
      meta,
      english,
      romaji,
      native,
      original,
    ]) {
      if (candidate.trim().isNotEmpty) {
        return candidate.trim();
      }
    }
    // Use the addon source title only as a last resort.
    return item.title;
  }

  /// Returns the cached Russian title for [item] and, if not yet available,
  /// kicks off a best-effort Shikimori lookup that refreshes the now-playing
  /// surfaces once it resolves. Returns '' until then so the fallback chain runs.
  String _russianTitleFor(MediaPlaybackItem item) {
    final String anilistId = (item.externalIds['anilist'] ?? '').trim();
    if (anilistId.isEmpty) return '';
    final String? cached = _russianTitleCache[anilistId];
    if (cached != null) return cached;
    unawaited(_maybeResolveRussianTitle(item, anilistId));
    return '';
  }

  Future<void> _maybeResolveRussianTitle(
    MediaPlaybackItem item,
    String anilistId,
  ) async {
    if (_russianTitleCache.containsKey(anilistId)) return;
    if (_russianTitleResolving == anilistId) return;
    _russianTitleResolving = anilistId;
    try {
      final AnimeTitles titles = await AnimeTitlesService.resolve(
        anilistId: anilistId,
        malId: (item.externalIds['mal'] ?? '').trim().isEmpty
            ? null
            : item.externalIds['mal'],
        titleCandidates: <String>[
          item.externalIds['anilist_title_romaji'] ?? '',
          item.externalIds['anilist_title_english'] ?? '',
          item.title,
        ].where((String s) => s.trim().isNotEmpty),
      );
      _russianTitleCache[anilistId] = titles.russian.trim();
    } on Object {
      // Best-effort: cache empty so we don't retry the same id every tick.
      _russianTitleCache[anilistId] = '';
    } finally {
      _russianTitleResolving = null;
    }
    // Refresh the surfaces now that the localized title (or its absence) is known.
    if (_state.item?.externalIds['anilist'] == anilistId) {
      _updateMediaSession();
    }
  }

  String _discordViewUrl(MediaPlaybackItem item) {
    final MiruShinMediaDeepLink? link = mirushinMediaLink(
      internalId: item.id,
      mediaType: item.mediaType,
      externalIds: item.externalIds,
    );
    return link?.shareUri.toString() ?? '';
  }
}
