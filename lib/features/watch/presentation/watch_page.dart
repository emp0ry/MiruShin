import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show
        MethodChannel,
        MissingPluginException,
        PlatformException,
        SystemChrome,
        SystemUiMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/router.dart' show PlayerRouteArgs;
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/platform/legacy_js_names.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/glass_card.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/section_header.dart';
import '../../../core/widgets/skeleton_box.dart';
import '../../../core/widgets/tv_focusable.dart';
import '../../../shared/models/media_item.dart';
import '../../addons/application/addon_capabilities.dart';
import '../../addons/application/addon_display_priority.dart';
import '../../addons/application/legacy_addon_access.dart';
import '../../addons/application/legacy_js_addons_provider.dart';
import '../../addons/application/legacy_js_source_providers.dart';
import '../../addons/application/library_addon_identity.dart';
import '../../addons/application/universal_addons.dart';
import '../../addons/data/legacy_js_bridge.dart' show legacyJsRequest;
import '../../addons/domain/legacy_js_models.dart';
import '../../addons/domain/legacy_js_parsers.dart';
import '../../addons/presentation/addon_catalog_shelf.dart';
import '../../addons/presentation/addon_help.dart';
import '../../addons/presentation/legacy_js_message.dart';
import '../../addons/presentation/legacy_js_source_widgets.dart';
import '../../addons/presentation/library_addon_sources_page.dart';
import '../../addons/presentation/network_source_row.dart';
import '../../addons/presentation/source_artwork_stub.dart'
    if (dart.library.js_interop) '../../addons/presentation/source_artwork_web.dart'
    show sourceArtworkLayer;
import '../../addons/presentation/source_selection_widgets.dart';
import '../../addons/presentation/stream_ready_sheet.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../catalog/application/catalog_repository.dart';
import '../../downloads/application/download_episode_availability.dart';
import '../../downloads/application/downloads_provider.dart';
import '../../downloads/domain/download_models.dart';
import '../../library/application/episode_progress_provider.dart';
import '../../library/application/local_library_provider.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../metadata/domain/anime_episode_metadata.dart';
import '../../metadata/domain/tmdb_episode_metadata.dart';
import '../../player/domain/player_models.dart';
import '../../settings/application/settings_state.dart';
import '../application/episode_resume.dart';
import '../application/resume_choice.dart';
import '../application/stream_selection_preferences.dart';
import '../application/watch_session.dart';
import '../domain/normalized_models.dart';
import 'direct_playback_dialog.dart';
import 'resume_sheet.dart';
import 'resume_title.dart';
import 'watch_episode_tile.dart';

// Title-based fallback provider
// When a stored item has a stale/wrong TVDB ID (returns 404), this searches
// by title and loads full details for the best matching result.

@immutable
class _TitleFallbackQuery {
  const _TitleFallbackQuery({required this.title, this.type});
  final String title;
  final MediaType? type;

  @override
  bool operator ==(Object other) =>
      other is _TitleFallbackQuery &&
      other.title == title &&
      other.type == type;

  @override
  int get hashCode => Object.hash(title, type);
}

final _titleFallbackDetailsProvider =
    FutureProvider.family<MediaItem?, _TitleFallbackQuery>((
      Ref ref,
      _TitleFallbackQuery query,
    ) async {
      if (query.title.isEmpty) return null;
      final CatalogRepository? repository = ref.watch(
        activeCatalogRepositoryProvider,
      );
      if (repository == null) return null;
      try {
        final List<MediaItem> results = await repository.discover(
          search: query.title,
          type: query.type,
          filter: 'Trending',
          page: 1,
        );
        if (results.isEmpty) return null;
        final String normalized = query.title.toLowerCase().trim();
        MediaItem? best;
        for (final MediaItem result in results) {
          if (query.type != null && result.type != query.type) continue;
          if (result.title.toLowerCase().trim() == normalized ||
              result.originalTitle.toLowerCase().trim() == normalized) {
            best = result;
            break;
          }
        }
        if (best == null) {
          for (final MediaItem result in results) {
            if (query.type == null || result.type == query.type) {
              best = result;
              break;
            }
          }
        }
        if (best == null) return null;
        debugPrint(
          '[WatchFallback] resolved "${query.title}" via search -> ${best.id} "${best.title}"',
        );
        return repository.details(best.id);
      } catch (_) {
        return null;
      }
    });

const String _nextEpisodeSignal = 'next_episode';
const String _nextEpisodeFullscreenSignal = 'next_episode_fullscreen';

class _OnlineAdvanceSnapshot {
  const _OnlineAdvanceSnapshot({
    required this.source,
    required this.current,
    required this.currentSeason,
    required this.item,
    required this.currentKey,
    required this.playbackGeneration,
    required this.startPolicy,
    required this.startInFullscreen,
  });

  final LegacyJsSearchResult source;
  final LegacyJsEpisode current;
  final int currentSeason;
  final MediaItem item;
  final String currentKey;
  final int playbackGeneration;
  final PlaybackStartPolicy startPolicy;
  final bool startInFullscreen;
}

class _PreparedOnlineAdvance {
  const _PreparedOnlineAdvance({
    required this.episodes,
    required this.nextEpisode,
    required this.bundle,
  });

  final List<LegacyJsEpisode> episodes;
  final LegacyJsEpisode nextEpisode;
  final NormalizedStreamBundle bundle;
}

class WatchPage extends ConsumerStatefulWidget {
  const WatchPage({required this.id, this.initialItem, super.key});

  final String id;
  final MediaItem? initialItem;

  @override
  ConsumerState<WatchPage> createState() => _WatchPageState();
}

class _WatchPageState extends ConsumerState<WatchPage> {
  static const MethodChannel _windowChannel = MethodChannel('mirushin/window');

  WatchSession? _session;
  MediaItem? _lastItem;
  String? _lastWatchDebugSignature;
  String? _activePlayerEpisodeKey;
  bool _playerRouteInFlight = false;
  int _playerPlaybackGeneration = 0;
  int? _activePlayerPlaybackGeneration;
  bool _nextEpisodeInFullscreen = false;
  final AutoNextStreamResolutionState _streamResolutionState =
      AutoNextStreamResolutionState();
  final EpisodeAdvanceCoordinator _advanceCoordinator =
      EpisodeAdvanceCoordinator();
  _OnlineAdvanceSnapshot? _pendingAdvance;
  LegacyJsEpisode? _pendingAdvanceTarget;
  final OnlineNextResolutionUiState _onlineNextResolutionUi =
      OnlineNextResolutionUiState();
  final OnlineNextPreparationCache<_PreparedOnlineAdvance>
  _onlineNextPreparation = OnlineNextPreparationCache<_PreparedOnlineAdvance>();
  VoidCallback? _retryPendingAdvance;
  String? _preferredServerId;
  String? _preferredServerTitle;
  String? _preferredQualityId;
  String? _preferredQualityLabel;
  String? _preferredVoiceOverId;
  String? _preferredVoiceOverLabel;
  PlaybackRouteHint? _preferredPlaybackRoute;
  String? _streamPreferenceScope;
  Future<void>? _streamPreferenceLoad;
  int _streamPreferenceRevision = 0;
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _sourceKey = GlobalKey();
  final GlobalKey _episodeKey = GlobalKey();
  final GlobalKey _streamKey = GlobalKey();
  final GlobalKey _streamErrorKey = GlobalKey();
  int _visibleTab = 0; // 0 = Find Sources, 1 = Choose Episode
  LegacyJsEpisode? _continueEpisode;
  ({int episode, VoidCallback play})? _networkContinue;
  AnimeEpisodeMetadata? _continueEpisodeMeta;
  TmdbEpisodeMetadata? _continueTmdbEpisodeMeta;
  int _continueDisplayNum = 0;
  bool _episodeDownloadMode = false;
  Future<List<LegacyJsEpisode>>? _sourceEpisodesFuture;
  List<LegacyJsEpisode>? _sourceEpisodes;

  // No source is searched until the offer to continue has been answered.
  bool _resumePending = false;
  bool _resumeSearching = false;
  int _resumeRevision = 0;
  ({String requestKey, ResumeChoice choice})? _resumed;

  @override
  void didUpdateWidget(covariant WatchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id == widget.id) {
      return;
    }
    _session = null;
    _networkSource = null;
    _resumePending = false;
    _resumeSearching = false;
    _resumeRevision++;
    _resumed = null;
    _lastItem = null;
    _lastWatchDebugSignature = null;
    _sourceEpisodesFuture = null;
    _sourceEpisodes = null;
    _continueEpisode = null;
    _continueEpisodeMeta = null;
    _playerPlaybackGeneration++;
    _activePlayerPlaybackGeneration = null;
    _playerRouteInFlight = false;
    _activePlayerEpisodeKey = null;
    _advanceCoordinator.reset();
    _continueTmdbEpisodeMeta = null;
    _continueDisplayNum = 0;
    _episodeDownloadMode = false;
    _advanceCoordinator.reset();
    _pendingAdvance = null;
    _pendingAdvanceTarget = null;
    _onlineNextResolutionUi.reset();
    _onlineNextPreparation.clear();
    _retryPendingAdvance = null;
    _resetStreamPreferences();
  }

  @override
  void dispose() {
    _onlineNextPreparation.clear();
    _scrollController.dispose();
    super.dispose();
  }

  void _initSession(MediaItem item) {
    _lastItem = item;
    _session ??= WatchSession.initial(item);
    unawaited(_ensureStreamPreferenceLoaded(item));
    unawaited(_offerResume(item));
  }

  Future<void> _offerResume(MediaItem item) async {
    final int revision = ++_resumeRevision;
    _resumePending = true;
    ResumeOffer? offer;
    try {
      offer = await findVideoResume(
        ref,
        item,
      ).timeout(const Duration(seconds: 4));
    } on Object {
      // A damaged record or a slow addon list must not hold up the page.
    }
    if (!mounted || _resumeRevision != revision) return;
    bool accepted = false;
    if (offer != null) {
      final ResumeChoice choice = offer.choice;
      accepted = await showResumeSheet(
        context,
        item: item,
        choice: choice,
        label: resumeEpisodeLabel(
          context,
          number: item.type == MediaType.movie ? 0 : offer.number,
          name: item.type == MediaType.movie
              ? context.t('Movie')
              : offer.number > 0
              ? ''
              : choice.label,
          season: item.type == MediaType.movie || item.type == MediaType.anime
              ? null
              : choice.season,
          progress: offer.progress,
        ),
        progress: offer.progress?.fraction,
      );
      if (!mounted || _resumeRevision != revision) return;
      if (accepted && choice.titleMissing) {
        setState(() => _resumeSearching = true);
        final ResumeChoice? found = await findResumeTitle(
          ref,
          choice,
          choice.legacy
              ? _seasonSearchItem(
                  item,
                  _session!.copyWith(seasonNumber: choice.season),
                )
              : item,
        );
        if (!mounted || _resumeRevision != revision) return;
        if (found == null) showResumeTitleMissing(context, choice);
        offer = found == null
            ? null
            : ResumeOffer(
                found,
                number: offer.number,
                progress: offer.progress,
              );
      }
    }
    setState(() {
      _resumePending = false;
      _resumeSearching = false;
    });
    if (accepted &&
        offer != null &&
        ref.read(metadataContentPolicyProvider).allowsSources(item)) {
      await _continueWith(offer);
    }
  }

  /// Takes the same steps as a user would. Whatever no longer works leaves the
  /// page at that step, where the choice goes on by hand.
  Future<void> _continueWith(ResumeOffer offer) async {
    final ResumeChoice choice = offer.choice;
    _session = _session!.copyWith(
      step: WatchStep.pickSource,
      seasonNumber: choice.season,
      seasonPicked: true,
    );
    final LegacyJsSearchResult? source = choice.match;
    if (source == null) {
      final NetworkAddon? addon = ref
          .read(universalAddonsProvider)
          .value
          ?.where((NetworkAddon addon) => addon.key == choice.addon)
          .firstOrNull;
      if (addon == null) return;
      _pickNetworkSource(
        LibraryVideoSource(
          choice.addon,
          match: choice.title == null
              ? null
              : (addon: addon, media: choice.title!, extended: choice.extended),
          resume: offer,
        ),
      );
      return;
    }

    _preferredServerId = null;
    _preferredServerTitle = _nonEmpty(choice.stream);
    _preferredQualityId = null;
    _preferredQualityLabel = _nonEmpty(choice.quality);
    _preferredVoiceOverId = null;
    _preferredVoiceOverLabel = _nonEmpty(choice.voiceover);
    _streamPreferenceRevision++;
    _pickSource(source);
    final Future<List<LegacyJsEpisode>> future = _sourceEpisodesFuture!;
    bool current() =>
        mounted &&
        identical(_sourceEpisodesFuture, future) &&
        identical(_session?.source, source) &&
        _networkSource == null &&
        _session?.episode == null;
    final List<LegacyJsEpisode> episodes;
    try {
      episodes = await future;
    } on Object {
      return; // The episode picker already reports failures of this future.
    }
    if (!current()) return;
    final List<LegacyJsSeasonGroup> groups = _usesSourceSeasonFlow(_lastItem)
        ? groupLegacyJsEpisodesIntoSeasons(episodes)
        : const <LegacyJsSeasonGroup>[];
    final LegacyJsEpisode? episode = resumedLegacyJsEpisode(
      groups.length > 1
          ? groups
                    .where(
                      (LegacyJsSeasonGroup group) =>
                          group.season == choice.season,
                    )
                    .firstOrNull
                    ?.episodes ??
                const <LegacyJsEpisode>[]
          : episodes,
      number: offer.number,
      entry: offer.entry,
    );
    if (episode == null) return;
    if (_session!.step == WatchStep.pickSourceSeason) {
      _pickSourceSeason(choice.season);
    }
    final AnimeEpisodeMetadata? metadata = await _metadataForAutoNext(
      _lastItem!,
      episode,
    );
    if (!current()) return;
    final LegacyJsEpisode selected = _episodeForPlayback(
      episode,
      metadata,
      null,
    );
    _resumed = (
      requestKey: _streamRequestKey(source, selected)!,
      choice: choice,
    );
    _pickEpisode(selected);
  }

  void _rememberResumeChoice(
    NormalizedStreamBundle bundle,
    String? qualityLabel,
  ) {
    final MediaItem? item = _lastItem;
    final LegacyJsSearchResult? source = _session?.source;
    if (item == null || source == null) return;
    ref
        .read(resumeChoicesProvider)
        .save(
          item.type,
          item.id,
          ResumeChoice(
            addon: source.addonId,
            addonName: source.addonName,
            match: source,
            season: _session!.seasonNumber,
            number: bundle.episode.number,
            entry: legacyJsEntryKey(bundle.episode.href),
            label: bundle.episode.number > 0 ? '' : bundle.episode.title,
            stream: bundle.selectedServer.title,
            voiceover: bundle.selectedVoiceOver?.label ?? '',
            quality: qualityLabel ?? '',
          ),
          ids: item.externalIds,
        )
        .ignore();
  }

  void _resetStreamPreferences() {
    _preferredServerId = null;
    _preferredServerTitle = null;
    _preferredQualityId = null;
    _preferredQualityLabel = null;
    _preferredVoiceOverId = null;
    _preferredVoiceOverLabel = null;
    _preferredPlaybackRoute = null;
    _streamPreferenceScope = null;
    _streamPreferenceLoad = null;
    _streamPreferenceRevision++;
  }

  Future<void> _ensureStreamPreferenceLoaded(MediaItem item) {
    final String scope = '${item.type.name}:${item.id.trim()}';
    if (_streamPreferenceScope == scope) {
      return _streamPreferenceLoad ?? Future<void>.value();
    }

    _streamPreferenceScope = scope;
    _preferredServerId = null;
    _preferredServerTitle = null;
    _preferredQualityId = null;
    _preferredQualityLabel = null;
    final int revision = ++_streamPreferenceRevision;
    final Future<void> load = ref
        .read(streamSelectionPreferenceStoreProvider)
        .read(mediaType: item.type, mediaId: item.id)
        .then((StreamSelectionPreference? preference) {
          if (!mounted ||
              _streamPreferenceScope != scope ||
              _streamPreferenceRevision != revision ||
              preference == null) {
            return;
          }
          _preferredServerId = _nonEmpty(preference.serverId);
          _preferredServerTitle = _nonEmpty(preference.serverTitle);
          _preferredQualityId = _nonEmpty(preference.qualityId);
          _preferredQualityLabel = _nonEmpty(preference.qualityLabel);
        })
        .catchError((Object _) {});
    _streamPreferenceLoad = load;
    return load;
  }

  void _syncSessionForItem(MediaItem item) {
    _lastItem = item;
    final WatchSession? current = _session;
    if (current == null) {
      _session = WatchSession.initial(item);
      return;
    }
    final WatchSession realSession = current.resyncForItem(item);
    if (!identical(current, realSession)) {
      debugPrint(
        '[WatchSeason] resync session id=${item.id} '
        'from=${current.step.name}/s${current.seasonNumber} '
        'to=${realSession.step.name}/s${realSession.seasonNumber} '
        'seasons=${_seasonDebugSummary(item.seasons)}',
      );
      _session = realSession;
    }
  }

  void _pickSeason(int seasonNumber) {
    MediaSeason? picked;
    final MediaItem? item = _lastItem;
    if (item != null) {
      for (final MediaSeason season in item.seasons) {
        if (season.seasonNumber == seasonNumber) {
          picked = season;
          break;
        }
      }
    }
    debugPrint(
      '[WatchSeason] picked id=${item?.id ?? widget.id} '
      'season=$seasonNumber name="${picked?.name ?? ''}" '
      'all=${item == null ? '<none>' : _seasonDebugSummary(item.seasons)}',
    );
    setState(() {
      _visibleTab = 0;
      _episodeDownloadMode = false;
      _session = _session!.copyWith(
        step: WatchStep.pickSource,
        seasonNumber: seasonNumber,
        clearSource: true,
        clearEpisode: true,
        clearCandidate: true,
        clearError: true,
        seasonPicked: true,
      );
    });
    _scrollToKey(_sourceKey);
  }

  LibraryVideoSource? _networkSource;

  void _pickNetworkSource(LibraryVideoSource source) {
    cancelAllLegacyJsSearches(ref.read(legacyJsRuntimeProvider));
    setState(() {
      _networkSource = source;
      _networkContinue = null;
      _visibleTab = 1;
      _episodeDownloadMode = false;
    });
    _scrollToKey(_episodeKey);
  }

  void _pickSource(LegacyJsSearchResult result) {
    // Synchronously bump the epoch so every in-flight search loop sees a stale
    // epoch on its next await and exits without restarting providers.
    cancelAllLegacyJsSearches(ref.read(legacyJsRuntimeProvider));
    final bool sourceSeasonFlow = _usesSourceSeasonFlow(_lastItem);
    final LegacyJsSourceRequest request = LegacyJsSourceRequest(
      addonId: result.addonId,
      result: result,
    );
    final Future<List<LegacyJsEpisode>> episodesFuture = _loadSourceEpisodes(
      request,
    );
    setState(() {
      _networkSource = null;
      _visibleTab = sourceSeasonFlow ? 0 : 1;
      _continueEpisode = null;
      _continueEpisodeMeta = null;
      _continueTmdbEpisodeMeta = null;
      _continueDisplayNum = 0;
      _episodeDownloadMode = false;
      _sourceEpisodesFuture = episodesFuture;
      _sourceEpisodes = null;
      _streamResolutionState.clear();
      _advanceCoordinator.reset();
      _pendingAdvance = null;
      _pendingAdvanceTarget = null;
      _onlineNextResolutionUi.reset();
      _onlineNextPreparation.clear();
      _retryPendingAdvance = null;
      _session = _session!.copyWith(
        step: sourceSeasonFlow
            ? WatchStep.pickSourceSeason
            : WatchStep.pickEpisode,
        source: result,
        clearEpisode: true,
        clearCandidate: true,
        clearError: true,
      );
    });
    _watchSourceEpisodeLoad(episodesFuture, sourceSeasonFlow);
    _scrollToKey(sourceSeasonFlow ? _episodeKey : _sourceKey);
  }

  void _onContinueResolved(
    LegacyJsEpisode? ep,
    AnimeEpisodeMetadata? meta,
    TmdbEpisodeMetadata? tmdbMeta,
    int effectiveContinued,
  ) {
    final int displayNum = effectiveContinued > 0 ? effectiveContinued + 1 : 0;
    if (_continueEpisode?.href == ep?.href &&
        _continueDisplayNum == displayNum &&
        _continueTmdbEpisodeMeta?.imageUrl == tmdbMeta?.imageUrl &&
        _continueTmdbEpisodeMeta?.title == tmdbMeta?.title) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _continueEpisode = ep;
      _continueEpisodeMeta = meta;
      _continueTmdbEpisodeMeta = tmdbMeta;
      _continueDisplayNum = displayNum;
    });
  }

  Future<List<LegacyJsEpisode>> _loadSourceEpisodes(
    LegacyJsSourceRequest request,
  ) async {
    final LegacyJsInstalledAddon? addon = ref
        .read(legacyJsAddonsProvider)
        .byId(request.addonId);
    if (addon == null) {
      throw const LegacyJsAddonException('Addon is no longer installed.');
    }
    return ref
        .read(legacyJsRuntimeProvider)
        .extractEpisodes(addon: addon, result: request.result);
  }

  void _watchSourceEpisodeLoad(
    Future<List<LegacyJsEpisode>> future,
    bool sourceSeasonFlow,
  ) {
    unawaited(
      future
          .then((List<LegacyJsEpisode> episodes) {
            if (!mounted || !identical(_sourceEpisodesFuture, future)) return;
            final List<LegacyJsSeasonGroup> groups =
                groupLegacyJsEpisodesIntoSeasons(episodes);
            setState(() {
              _sourceEpisodes = episodes;
              if (sourceSeasonFlow &&
                  groups.length <= 1 &&
                  _session?.step == WatchStep.pickSourceSeason) {
                _visibleTab = 1;
                _session = _session?.copyWith(
                  step: WatchStep.pickEpisode,
                  seasonNumber: groups.isEmpty ? 1 : groups.first.season,
                  clearEpisode: true,
                  clearCandidate: true,
                  clearError: true,
                  seasonPicked: true,
                );
              }
            });
            if (sourceSeasonFlow && groups.length <= 1) {
              _scrollToKey(_episodeKey);
            }
          })
          .catchError((Object _) {
            if (!mounted || !identical(_sourceEpisodesFuture, future)) return;
            setState(() {
              _sourceEpisodes = const <LegacyJsEpisode>[];
            });
          }),
    );
  }

  void _returnToSourceSearch() {
    setState(() {
      _sourceEpisodesFuture = null;
      _sourceEpisodes = null;
      _visibleTab = 0;
      _session = _session!.copyWith(
        step: WatchStep.pickSource,
        clearSource: true,
        clearEpisode: true,
        clearCandidate: true,
        clearError: true,
      );
    });
    _scrollToKey(_sourceKey);
  }

  void _pickSourceSeason(int seasonNumber) {
    setState(() {
      _visibleTab = 1;
      _continueEpisode = null;
      _continueEpisodeMeta = null;
      _continueTmdbEpisodeMeta = null;
      _continueDisplayNum = 0;
      _episodeDownloadMode = false;
      _session = _session!.copyWith(
        step: WatchStep.pickEpisode,
        seasonNumber: seasonNumber,
        clearEpisode: true,
        clearCandidate: true,
        clearError: true,
        seasonPicked: true,
      );
    });
    _scrollToKey(_episodeKey);
  }

  void _pickEpisode(
    LegacyJsEpisode episode, {
    bool isAutoNext = false,
    int? transitionId,
    int resolutionAttempt = 1,
  }) {
    if (!isAutoNext) {
      _retryPendingAdvance = null;
      _pendingAdvanceTarget = null;
      _onlineNextResolutionUi.reset();
    }
    final String? requestKey = _streamRequestKey(_session?.source, episode);
    if (requestKey != null) {
      _streamResolutionState.begin(
        requestKey,
        autoNext: isAutoNext,
        transitionId: transitionId,
        resolutionAttempt: resolutionAttempt,
      );
    }
    // In the TMDB source-season flow, follow the addon's own season for the
    // picked episode so progress is saved under the correct season. This matters
    // when auto-next crosses a season boundary (the next episode belongs to a
    // later season). Other flows (anime/AniList) keep their session season.
    final bool useAddonSeason =
        _usesSourceSeasonFlow(_lastItem) && episode.season > 0;
    setState(() {
      _session = _session!.copyWith(
        step: WatchStep.resolveStream,
        episode: episode,
        seasonNumber: useAddonSeason ? episode.season : null,
        clearCandidate: true,
        clearError: true,
        isResolving: true,
      );
    });
    _scrollToKey(_streamKey);
  }

  void _onStreamResolved(String requestKey, NormalizedStreamBundle bundle) {
    unawaited(_handleStreamResolved(requestKey, bundle));
  }

  Future<void> _handleStreamResolved(
    String requestKey,
    NormalizedStreamBundle bundle,
  ) async {
    final MediaItem? item = _lastItem;
    if (item != null) {
      // An optional preference read must not hold a playable URL indefinitely.
      await _ensureStreamPreferenceLoaded(
        item,
      ).timeout(const Duration(seconds: 1), onTimeout: () {});
    }
    if (!mounted ||
        _session?.isResolving != true ||
        !_streamResolutionState.isCurrent(requestKey)) {
      _streamResolutionState.forget(requestKey);
      return;
    }

    final AutoNextStreamResolutionClaim? claim = _streamResolutionState.take(
      requestKey,
    );
    if (claim == null) return;
    final bool isAutoNext = claim.isAutoNext;
    if (isAutoNext && !_isCurrentAdvance(claim.transitionId)) {
      debugPrint(
        'OnlineNext: transition=${claim.transitionId} state=cancelled '
        'reason=stale-stream-resolution',
      );
      return;
    }

    final ResumeChoice? resumed = _resumed?.requestKey == requestKey
        ? _resumed!.choice
        : null;
    _resumed = null;
    if (resumed != null && resumed.stream.isEmpty) {
      // Another device sent only a hash of the server's name.
      _preferredServerTitle =
          bundle.availableServers
              .where((server) => resumed.isStream(server.title))
              .firstOrNull
              ?.title ??
          _preferredServerTitle;
    }
    final AppliedStreamSelection applied = _applyStreamPreferences(bundle);
    final NormalizedStreamBundle resolvedBundle = applied.bundle;

    final bool canAutoPlay =
        resolvedBundle.activeUrl.trim().isNotEmpty &&
        (isAutoNext ||
            !_bundleRequiresManualChoice(resolvedBundle) ||
            (resumed != null && resumed.matches(resolvedBundle)));
    if (isAutoNext && !canAutoPlay) {
      _failOnlineAdvance(
        claim.transitionId!,
        'resolved-stream-requires-manual-choice',
      );
      return;
    }

    setState(() {
      _session = _session!.copyWith(
        step: WatchStep.streamReady,
        clearCandidate: true,
        isResolving: false,
      );
    });

    if (canAutoPlay) {
      _playResolvedBundle(
        resolvedBundle,
        startPolicy: isAutoNext
            ? PlaybackStartPolicy.forceBeginning
            : PlaybackStartPolicy.resumeSaved,
        explicitQualityLabel: applied.initialQualityLabel,
        transitionId: claim.transitionId,
      );
    } else {
      _showStreamSheet(resolvedBundle);
    }
  }

  void _onStreamError(String requestKey, Object error) {
    if (!mounted) {
      return;
    }
    if (!_streamResolutionState.isCurrent(requestKey)) {
      _streamResolutionState.forget(requestKey);
      return;
    }
    final AutoNextStreamResolutionClaim? claim = _streamResolutionState.take(
      requestKey,
    );
    final bool wasAutoNext = claim?.isAutoNext ?? false;
    if (wasAutoNext && claim?.transitionId != null) {
      _retryOnlineStreamResolution(claim!, error);
      return;
    }
    final LegacyJsEpisode? failedEpisode = _session?.episode;
    final LegacyJsSearchResult? failedSource = _session?.source;
    _retryPendingAdvance = failedEpisode == null || failedSource == null
        ? null
        : () {
            invalidateLegacyJsStreamCaches(
              ref.invalidate,
              LegacyJsStreamRequest(
                addonId: failedSource.addonId,
                episode: failedEpisode,
              ),
            );
            if (error is LegacyJsUnverifiedVideoLink) {
              unawaited(_retryWithFreshPlaylist(failedSource, failedEpisode));
              return;
            }
            _pickEpisode(failedEpisode);
          };
    setState(() {
      _session = _session!.copyWith(
        // On auto-next failures keep streamReady so the user stays on the
        // watch page instead of being dropped to the episode picker.
        step: wasAutoNext ? WatchStep.streamReady : WatchStep.pickEpisode,
        isResolving: false,
        error: error is LegacyJsAddonException
            ? error.message
            : 'Stream resolution failed',
      );
    });
    final host = error is LegacyJsAddonException ? error.directHost : null;
    if (legacyWebAvailable &&
        host != null &&
        failedSource != null &&
        failedEpisode != null &&
        _visibleTab == 1 &&
        _networkSource == null &&
        ModalRoute.of(context)?.isCurrent == true) {
      unawaited(_offerDirectPlayback(failedSource, host));
    } else {
      _scrollToKey(_streamErrorKey);
    }
  }

  Future<void> _retryWithFreshPlaylist(
    LegacyJsSearchResult source,
    LegacyJsEpisode previous,
  ) async {
    // Re-run the local addon. Retrying an opaque episode alone cannot
    // restore the browser's expired proof of the original media URL.
    _retryPendingAdvance = null;
    _pickSource(source);
    final future = _sourceEpisodesFuture!;
    final List<LegacyJsEpisode> episodes;
    try {
      episodes = await future;
    } on Object {
      return; // The episode picker already reports failures of this future.
    }
    if (!mounted ||
        _sourceEpisodesFuture != future ||
        _session?.source != source ||
        _networkSource != null ||
        _session?.episode != null ||
        _session?.step != WatchStep.pickEpisode ||
        _visibleTab != 1) {
      return;
    }
    final fresh = refreshedLegacyJsEpisode(previous, episodes);
    if (fresh == null) return;
    invalidateLegacyJsStreamCaches(
      ref.invalidate,
      LegacyJsStreamRequest(addonId: source.addonId, episode: fresh),
    );
    _pickEpisode(fresh);
  }

  Future<void> _offerDirectPlayback(
    LegacyJsSearchResult source,
    String host,
  ) async {
    final retry = _retryPendingAdvance;
    final addon = ref.read(legacyJsAddonsProvider).byId(source.addonId);
    if (retry == null || addon == null || !addon.enabled) return;
    final permission = await showDirectPlaybackDialog(
      context,
      addon: addon.manifest.sourceName,
      host: host,
    );
    bool current() =>
        mounted &&
        _retryPendingAdvance == retry &&
        _visibleTab == 1 &&
        _networkSource == null &&
        _session?.source == source &&
        ref.read(legacyJsAddonsProvider).byId(source.addonId) == addon &&
        ref.read(legacyAddonAccessProvider).value?.allows(source.addonId) ==
            true &&
        _lastItem != null &&
        ref.read(metadataContentPolicyProvider).allowsSources(_lastItem!);
    if (!current()) return;
    if (permission != null) {
      try {
        final ok = await legacyJsRequest('allowDirect', {
          'id': source.addonId,
          'host': host,
          'remember': permission == DirectPlaybackPermission.always,
        });
        if (ok == true && current()) {
          retry();
          return;
        }
      } on LegacyJsAddonException catch (error) {
        if (mounted && current()) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(legacyJsMessage(context, error.message))),
          );
        }
      }
    }
    if (current()) _scrollToKey(_streamErrorKey);
  }

  void _retryOnlineStreamResolution(
    AutoNextStreamResolutionClaim claim,
    Object error,
  ) {
    final int transitionId = claim.transitionId!;
    final EpisodeAdvanceOperation? active = _advanceCoordinator.active;
    final LegacyJsEpisode? target = _session?.episode;
    final LegacyJsSearchResult? source = _session?.source;
    if (active == null || !_isCurrentAdvance(transitionId) || target == null) {
      debugPrint(
        'OnlineNext: transition=$transitionId state=cancelled '
        'reason=stale-stream-error',
      );
      return;
    }
    if (claim.resolutionAttempt >= 3 || source == null) {
      _failOnlineAdvance(transitionId, 'stream-resolution: $error');
      return;
    }

    final int nextAttempt = claim.resolutionAttempt + 1;
    _advanceCoordinator.move(transitionId, EpisodeAdvanceState.resolvingNext);
    debugPrint(
      'OnlineNext: transition=$transitionId state=resolvingNext '
      'resolutionAttempt=$nextAttempt previousFailure=${error.runtimeType} ',
    );
    Future<void>.delayed(
      Duration(milliseconds: 300 * claim.resolutionAttempt),
      () {
        if (!mounted || !_isCurrentAdvance(transitionId)) {
          return;
        }
        invalidateLegacyJsStreamCaches(
          ref.invalidate,
          LegacyJsStreamRequest(addonId: source.addonId, episode: target),
        );
        _pickEpisode(
          target,
          isAutoNext: true,
          transitionId: transitionId,
          resolutionAttempt: nextAttempt,
        );
      },
    );
  }

  void _failOnlineAdvance(int transitionId, String reason) {
    final _OnlineAdvanceSnapshot? snapshot = _pendingAdvance;
    final LegacyJsEpisode? target = _pendingAdvanceTarget;
    if (!_advanceCoordinator.fail(transitionId)) return;
    _onlineNextResolutionUi.fail();
    final bool retryAllowed = snapshot != null;
    final String safeReason = reason.split(':').first.trim();
    debugPrint(
      'OnlineNext: transition=$transitionId state=failed reason=$safeReason '
      'retryAllowed=$retryAllowed',
    );
    _clearAutoNextFullscreen();
    _retryPendingAdvance = snapshot == null
        ? null
        : () => _requestOnlineAdvance(
            snapshot,
            reason: 'retry',
            forcedNext: target,
          );
    if (!mounted) return;
    setState(() {
      _session = _session?.copyWith(
        step: WatchStep.resolveStream,
        isResolving: false,
        error: 'Next episode failed: $reason',
      );
    });
  }

  bool _isCurrentAdvance(int? transitionId) {
    final EpisodeAdvanceOperation? active = _advanceCoordinator.active;
    return transitionId != null &&
        active?.id == transitionId &&
        active?.playbackGeneration == _activePlayerPlaybackGeneration;
  }

  AppliedStreamSelection _applyStreamPreferences(
    NormalizedStreamBundle bundle,
  ) {
    final AppliedStreamSelection applied = applyStreamSelectionPreference(
      bundle,
      StreamSelectionPreference(
        serverId: _preferredServerId ?? '',
        serverTitle: _preferredServerTitle ?? '',
        qualityId: _preferredQualityId ?? '',
        qualityLabel: _preferredQualityLabel ?? '',
      ),
    );
    NormalizedStreamBundle result = applied.bundle;

    bool matchedVoiceOverPreference = false;
    final String? voId = _preferredVoiceOverId;
    if (voId != null) {
      for (final NormalizedVoiceOver vo in bundle.availableVoiceOvers) {
        if (vo.id == voId) {
          result = result.withVoiceOver(vo);
          matchedVoiceOverPreference = true;
          break;
        }
      }
    }

    final String? voLabel = _preferredVoiceOverLabel;
    if (!matchedVoiceOverPreference && voLabel != null) {
      for (final NormalizedVoiceOver vo in bundle.availableVoiceOvers) {
        if (vo.label == voLabel) {
          result = result.withVoiceOver(vo);
          break;
        }
      }
    }

    return AppliedStreamSelection(
      bundle: result,
      initialQualityLabel: applied.initialQualityLabel,
    );
  }

  Future<void> _exitFullscreen() async {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await _windowChannel.invokeMethod<bool>('setFullscreen', false);
    } on MissingPluginException {
      // Not on desktop.
    } on PlatformException {
      // The window may already have left fullscreen mode.
    }
  }

  void _clearAutoNextFullscreen() {
    if (!_nextEpisodeInFullscreen) return;
    _nextEpisodeInFullscreen = false;
    unawaited(_exitFullscreen());
  }

  void _scrollToKey(GlobalKey key) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final BuildContext? ctx = key.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          alignment: 0.04,
        );
      }
    });
  }

  bool _bundleRequiresManualChoice(NormalizedStreamBundle bundle) {
    return bundle.availableServers.length > 1 ||
        bundle.availableVoiceOvers.length > 1;
  }

  void _playResolvedBundle(
    NormalizedStreamBundle bundle, {
    PlaybackStartPolicy startPolicy = PlaybackStartPolicy.resumeSaved,
    String? explicitQualityLabel,
    int? transitionId,
    bool rememberSelection = false,
  }) {
    final bool isAutoNext = startPolicy == PlaybackStartPolicy.forceBeginning;
    _rememberStreamSelection(
      serverId: bundle.selectedServer.id,
      serverTitle: bundle.selectedServer.title,
      qualityId: explicitQualityLabel,
      qualityLabel: explicitQualityLabel,
      persist: rememberSelection,
    );
    _preferredVoiceOverId = bundle.selectedVoiceOver?.id;
    _preferredVoiceOverLabel = bundle.selectedVoiceOver?.label;

    // The controller waits for the previous final save and reads the shared
    // media checkpoint. A source-specific UI prefill could override a reset.
    const Duration startPosition = Duration.zero;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _lastItem == null ||
          _session == null ||
          !ref.read(metadataContentPolicyProvider).allowsSources(_lastItem!)) {
        if (transitionId != null) {
          _failOnlineAdvance(transitionId, 'route-context-unavailable');
        }
        return;
      }
      if (transitionId != null && !_isCurrentAdvance(transitionId)) {
        return;
      }
      final String episodeKey = '${bundle.addonId}:${bundle.episode.href}';
      if (_playerRouteInFlight && _activePlayerEpisodeKey == episodeKey) {
        if (transitionId != null) {
          debugPrint(
            'OnlineNext: transition=$transitionId state=openingNext '
            'duplicateRoute=true',
          );
        }
        return;
      }
      _playerRouteInFlight = true;
      _activePlayerEpisodeKey = episodeKey;
      final int playbackGeneration = ++_playerPlaybackGeneration;
      _activePlayerPlaybackGeneration = playbackGeneration;
      final bool startFs = _nextEpisodeInFullscreen;
      _nextEpisodeInFullscreen = false;
      _rememberResumeChoice(bundle, explicitQualityLabel);
      if (transitionId != null) {
        _advanceCoordinator.move(transitionId, EpisodeAdvanceState.openingNext);
        debugPrint(
          'OnlineNext: transition=$transitionId state=openingNext '
          'fullscreen=$startFs pushNext=true',
        );
      }
      final Future<Object?> route = context.push(
        AppRoutes.watchPlay,
        extra: PlayerRouteArgs(
          bundle: bundle,
          item: _playerRouteItem(_lastItem!, _session!),
          seasonNumber: _session!.seasonNumber,
          startInFullscreen: startFs,
          startPosition: startPosition,
          startPolicy: startPolicy,
          initialQualityId: explicitQualityLabel,
          // Auto-loaded episodes are real playback the user is watching:
          // they must track progress and be able to chain the next auto-next.
          ignoreProgress: false,
          episodeSeasons: _playerEpisodeSeasons(),
          onPrepareNextEpisode: (PlayerNextEpisodeResult preferences) {
            _prepareNextOnlineEpisode(
              playbackGeneration: playbackGeneration,
              preferences: preferences,
            );
          },
          preferredPlaybackRoute: isAutoNext ? _preferredPlaybackRoute : null,
        ),
      );
      if (transitionId != null) {
        _advanceCoordinator.complete(transitionId);
        _pendingAdvance = null;
        _pendingAdvanceTarget = null;
        _onlineNextResolutionUi.reset();
        _retryPendingAdvance = null;
        debugPrint(
          'OnlineNext: transition=$transitionId state=completed '
          'streamResolved=true pushNext=true',
        );
      }
      route.then(
        (Object? result) {
          if (!mounted ||
              _activePlayerPlaybackGeneration != playbackGeneration) {
            return;
          }
          _playerRouteInFlight = false;
          _activePlayerEpisodeKey = null;
          setState(() {});
          if (result is PlayerEpisodeSelectionResult) {
            _rememberPlayerEpisodeSelectionPreferences(result);
            _onlineNextPreparation.clear();
            _nextEpisodeInFullscreen = result.startInFullscreen;
            unawaited(_playEpisodeFromPlayer(result.episodeHref));
            return;
          }
          final PlayerNextEpisodeResult? nextResult = _nextEpisodeResultFrom(
            result,
          );
          if (nextResult != null) {
            _rememberPlayerStreamPreferences(nextResult);
            _nextEpisodeInFullscreen = nextResult.startInFullscreen;
            final _OnlineAdvanceSnapshot? snapshot =
                _captureOnlineAdvanceSnapshot(
                  playbackGeneration: playbackGeneration,
                  startPolicy: nextResult.startPolicy,
                );
            if (snapshot == null) {
              debugPrint(
                'OnlineNext: transition=none state=failed '
                'reason=current-snapshot-unavailable retryAllowed=false',
              );
              _clearAutoNextFullscreen();
              return;
            }
            unawaited(_requestOnlineAdvance(snapshot, reason: 'player-next'));
            return;
          }
          _onlineNextPreparation.clear();
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!mounted ||
              _activePlayerPlaybackGeneration != playbackGeneration) {
            return;
          }
          _playerRouteInFlight = false;
          _activePlayerEpisodeKey = null;
          debugPrint('Player route failed after launch: $error');
          setState(() {
            _session = _session?.copyWith(
              step: WatchStep.streamReady,
              isResolving: false,
              error: 'Player route failed: $error',
            );
          });
        },
      );
    });
  }

  PlayerNextEpisodeResult? _nextEpisodeResultFrom(Object? result) {
    if (result is PlayerNextEpisodeResult) {
      return result;
    }
    if (result == _nextEpisodeSignal) {
      return const PlayerNextEpisodeResult();
    }
    if (result == _nextEpisodeFullscreenSignal) {
      return const PlayerNextEpisodeResult(startInFullscreen: true);
    }
    return null;
  }

  void _rememberPlayerStreamPreferences(PlayerNextEpisodeResult result) {
    _preferredPlaybackRoute = result.playbackRouteHint;
    _rememberStreamSelection(
      serverId: result.serverId,
      serverTitle: result.serverTitle,
      qualityId: result.qualityId,
      qualityLabel: result.qualityLabel,
    );
    final String? voiceoverId = result.voiceoverId?.trim();
    if (voiceoverId != null && voiceoverId.isNotEmpty) {
      _preferredVoiceOverId = voiceoverId;
    }
    final String? voiceoverLabel = result.voiceoverLabel?.trim();
    if (voiceoverLabel != null && voiceoverLabel.isNotEmpty) {
      _preferredVoiceOverLabel = voiceoverLabel;
    }
  }

  void _rememberPlayerEpisodeSelectionPreferences(
    PlayerEpisodeSelectionResult result,
  ) {
    _rememberStreamSelection(
      serverId: result.serverId,
      serverTitle: result.serverTitle,
      qualityId: result.qualityId,
      qualityLabel: result.qualityLabel,
    );
  }

  void _rememberStreamSelection({
    String? serverId,
    String? serverTitle,
    String? qualityId,
    String? qualityLabel,
    bool persist = true,
  }) {
    final String? cleanServerId = _nonEmpty(serverId);
    final String? cleanServerTitle = _nonEmpty(serverTitle);
    if (cleanServerId == null && cleanServerTitle == null) return;

    _preferredServerId = cleanServerId;
    _preferredServerTitle = cleanServerTitle;
    _preferredQualityId = _nonEmpty(qualityId);
    _preferredQualityLabel = _nonEmpty(qualityLabel);
    _streamPreferenceRevision++;
    if (!persist) return;

    final MediaItem? item = _lastItem;
    if (item == null) return;
    unawaited(
      ref
          .read(streamSelectionPreferenceStoreProvider)
          .save(
            mediaType: item.type,
            mediaId: item.id,
            preference: StreamSelectionPreference(
              serverId: cleanServerId ?? '',
              serverTitle: cleanServerTitle ?? '',
              qualityId: _preferredQualityId ?? '',
              qualityLabel: _preferredQualityLabel ?? '',
            ),
          )
          .catchError((Object _) {}),
    );
  }

  String? _nonEmpty(String? value) {
    final String clean = value?.trim() ?? '';
    return clean.isEmpty ? null : clean;
  }

  void _prepareNextOnlineEpisode({
    required int playbackGeneration,
    required PlayerNextEpisodeResult preferences,
  }) {
    if (!mounted ||
        !_playerRouteInFlight ||
        _activePlayerPlaybackGeneration != playbackGeneration) {
      return;
    }
    _rememberPlayerStreamPreferences(preferences);
    final _OnlineAdvanceSnapshot? snapshot = _captureOnlineAdvanceSnapshot(
      playbackGeneration: playbackGeneration,
      startPolicy: PlaybackStartPolicy.forceBeginning,
    );
    if (snapshot == null) return;

    debugPrint(
      'OnlineNext: preparation generation=$playbackGeneration '
      'current=S${snapshot.currentSeason}E${snapshot.current.displayNumber} '
      'state=resolving',
    );
    unawaited(
      _onlineNextPreparation
          .begin(
            currentKey: snapshot.currentKey,
            playbackGeneration: playbackGeneration,
            resolve: () => _resolveNextOnlineEpisodeInBackground(snapshot),
          )
          .then((_) {}),
    );
  }

  Future<_PreparedOnlineAdvance?> _resolveNextOnlineEpisodeInBackground(
    _OnlineAdvanceSnapshot snapshot,
  ) async {
    try {
      List<LegacyJsEpisode>? episodes;
      for (int attempt = 1; attempt <= 3 && episodes == null; attempt++) {
        try {
          final LegacyJsInstalledAddon? addon = ref
              .read(legacyJsAddonsProvider)
              .byId(snapshot.source.addonId);
          if (addon == null) {
            throw const LegacyJsAddonException('Addon is no longer installed.');
          }
          episodes = await ref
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
      if (episodes == null ||
          !mounted ||
          _activePlayerPlaybackGeneration != snapshot.playbackGeneration) {
        return null;
      }

      final LegacyJsNextEpisodeLookup lookup = findNextLegacyJsEpisode(
        episodes: episodes,
        currentHref: snapshot.current.href,
        currentSeason: snapshot.currentSeason,
        currentNumber: snapshot.current.number,
      );
      final LegacyJsEpisode? rawNext = lookup.episode;
      if (rawNext == null) {
        debugPrint(
          'OnlineNext: preparation generation=${snapshot.playbackGeneration} '
          'state=noNext reason=${lookup.reason} fallbackAtEnd=true',
        );
        return null;
      }

      final AnimeEpisodeMetadata? metadata = await _metadataForAutoNext(
        snapshot.item,
        rawNext,
      );
      if (!mounted ||
          _activePlayerPlaybackGeneration != snapshot.playbackGeneration) {
        return null;
      }
      final LegacyJsEpisode next = _episodeForPlayback(rawNext, metadata, null);
      final LegacyJsStreamRequest request = LegacyJsStreamRequest(
        addonId: snapshot.source.addonId,
        episode: next,
      );
      NormalizedStreamBundle? resolvedBundle;
      for (int attempt = 1; attempt <= 3 && resolvedBundle == null; attempt++) {
        try {
          ref.invalidate(legacyJsStreamResolveProvider(request));
          ref.invalidate(legacyJsStreamBundleProvider(request));
          final NormalizedStreamBundle candidate = await ref.read(
            legacyJsStreamBundleProvider(request).future,
          );
          if (!sameLegacyJsPlaybackEpisode(next, candidate.episode)) {
            throw LegacyJsAddonException(
              'Resolved S${candidate.episode.season}'
              'E${candidate.episode.displayNumber} while requesting '
              'S${next.season}E${next.displayNumber}.',
            );
          }
          final AppliedStreamSelection preferred = _applyStreamPreferences(
            candidate,
          );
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
      if (resolvedBundle == null ||
          !mounted ||
          _activePlayerPlaybackGeneration != snapshot.playbackGeneration) {
        return null;
      }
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

  _OnlineAdvanceSnapshot? _captureOnlineAdvanceSnapshot({
    required int playbackGeneration,
    required PlaybackStartPolicy startPolicy,
  }) {
    final WatchSession? session = _session;
    final MediaItem? item = _lastItem;
    final LegacyJsSearchResult? source = session?.source;
    final LegacyJsEpisode? current = session?.episode;
    if (session == null || item == null || source == null || current == null) {
      return null;
    }
    final String currentKey = <String>[
      source.addonId,
      item.id,
      normalizeEpisodeHref(current.href),
      session.seasonNumber.toString(),
      current.number.toString(),
    ].join('|');
    return _OnlineAdvanceSnapshot(
      source: source,
      current: current,
      currentSeason: session.seasonNumber,
      item: item,
      currentKey: currentKey,
      playbackGeneration: playbackGeneration,
      startPolicy: startPolicy,
      startInFullscreen: _nextEpisodeInFullscreen,
    );
  }

  Future<void> _requestOnlineAdvance(
    _OnlineAdvanceSnapshot snapshot, {
    required String reason,
    LegacyJsEpisode? forcedNext,
  }) async {
    if (_activePlayerPlaybackGeneration != snapshot.playbackGeneration) {
      debugPrint(
        'OnlineNext: transition=none state=cancelled '
        'reason=stale-player-generation',
      );
      return;
    }
    final EpisodeAdvanceOperation? operation = _advanceCoordinator.begin(
      currentKey: snapshot.currentKey,
      playbackGeneration: snapshot.playbackGeneration,
      reason: reason,
    );
    if (operation == null) {
      debugPrint(
        'OnlineNext: transition=${_advanceCoordinator.active?.id} '
        'state=duplicate current=S${snapshot.currentSeason}'
        'E${snapshot.current.displayNumber}',
      );
      return;
    }
    _pendingAdvance = snapshot;
    _pendingAdvanceTarget = forcedNext;
    _onlineNextResolutionUi.begin();
    _retryPendingAdvance = null;
    _nextEpisodeInFullscreen = snapshot.startInFullscreen;
    _advanceCoordinator.move(operation.id, EpisodeAdvanceState.findingNext);
    setState(() {
      _session = _session?.copyWith(
        step: WatchStep.resolveStream,
        episode: forcedNext,
        clearCandidate: true,
        clearError: true,
        isResolving: true,
      );
    });
    debugPrint(
      'OnlineNext: transition=${operation.id} '
      'current=S${snapshot.currentSeason}E${snapshot.current.displayNumber} '
      'state=findingNext',
    );

    final _PreparedOnlineAdvance? prepared = await _onlineNextPreparation
        .resultFor(
          currentKey: snapshot.currentKey,
          playbackGeneration: snapshot.playbackGeneration,
        );
    if (!mounted || !_isCurrentAdvance(operation.id)) {
      _advanceCoordinator.cancel(operation.id);
      return;
    }
    if (prepared != null) {
      _onlineNextPreparation.clear();
      final LegacyJsEpisode preparedNext = prepared.nextEpisode;
      final AppliedStreamSelection applied = _applyStreamPreferences(
        prepared.bundle,
      );
      final NormalizedStreamBundle playableBundle = applied.bundle;
      if (sameLegacyJsPlaybackEpisode(preparedNext, playableBundle.episode) &&
          playableBundle.activeUrl.trim().isNotEmpty) {
        _pendingAdvanceTarget = preparedNext;
        _sourceEpisodes = prepared.episodes;
        final bool useAddonSeason =
            _usesSourceSeasonFlow(_lastItem) && preparedNext.season > 0;
        _advanceCoordinator.move(
          operation.id,
          EpisodeAdvanceState.resolvingNext,
        );
        setState(() {
          _onlineNextResolutionUi.markStreamReady(hasPlayableStream: true);
          _session = _session?.copyWith(
            step: WatchStep.streamReady,
            episode: preparedNext,
            seasonNumber: useAddonSeason ? preparedNext.season : null,
            clearCandidate: true,
            clearError: true,
            isResolving: false,
          );
        });
        debugPrint(
          'OnlineNext: transition=${operation.id} '
          'next=S${preparedNext.season > 0 ? preparedNext.season : snapshot.currentSeason}'
          'E${preparedNext.displayNumber} state=streamReady prepared=true',
        );
        _playResolvedBundle(
          playableBundle,
          startPolicy: snapshot.startPolicy,
          explicitQualityLabel: applied.initialQualityLabel,
          transitionId: operation.id,
        );
        return;
      }
      debugPrint(
        'OnlineNext: transition=${operation.id} state=findingNext '
        'prepared=true invalid=true fallback=true',
      );
    }

    List<LegacyJsEpisode>? episodes = forcedNext == null
        ? null
        : (_sourceEpisodes ?? <LegacyJsEpisode>[forcedNext]);
    Object? lookupError;
    for (int attempt = 1; attempt <= 3 && episodes == null; attempt++) {
      try {
        final LegacyJsInstalledAddon? addon = ref
            .read(legacyJsAddonsProvider)
            .byId(snapshot.source.addonId);
        if (addon == null) {
          throw const LegacyJsAddonException('Addon is no longer installed.');
        }
        episodes = await ref
            .read(legacyJsRuntimeProvider)
            .extractEpisodes(addon: addon, result: snapshot.source);
      } on Object catch (error) {
        lookupError = error;
        debugPrint(
          'OnlineNext: transition=${operation.id} state=findingNext '
          'episodeListAttempt=$attempt failed=${error.runtimeType}',
        );
        if (attempt < 3) {
          await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
        }
      }
    }
    if (!mounted) {
      _advanceCoordinator.cancel(operation.id);
      return;
    }
    if (episodes == null) {
      _failOnlineAdvance(
        operation.id,
        'episode-list: ${lookupError ?? 'unknown'}',
      );
      return;
    }

    final LegacyJsNextEpisodeLookup? lookup = forcedNext == null
        ? findNextLegacyJsEpisode(
            episodes: episodes,
            currentHref: snapshot.current.href,
            currentSeason: snapshot.currentSeason,
            currentNumber: snapshot.current.number,
          )
        : null;
    final LegacyJsEpisode? rawNext = forcedNext ?? lookup?.episode;
    if (rawNext == null) {
      _advanceCoordinator.noNext(operation.id);
      _pendingAdvance = null;
      _pendingAdvanceTarget = null;
      _onlineNextResolutionUi.reset();
      _retryPendingAdvance = null;
      debugPrint(
        'OnlineNext: transition=${operation.id} state=noNext '
        'providerEpisodes=${episodes.length} reason=${lookup?.reason}',
      );
      _clearAutoNextFullscreen();
      if (mounted) {
        setState(() {
          _session = _session?.copyWith(
            step: WatchStep.streamReady,
            isResolving: false,
          );
        });
      }
      return;
    }

    _pendingAdvanceTarget = rawNext;
    _advanceCoordinator.move(operation.id, EpisodeAdvanceState.resolvingNext);
    final bool rawUsesAddonSeason =
        _usesSourceSeasonFlow(_lastItem) && rawNext.season > 0;
    setState(() {
      _session = _session?.copyWith(
        step: WatchStep.resolveStream,
        episode: rawNext,
        seasonNumber: rawUsesAddonSeason ? rawNext.season : null,
        clearCandidate: true,
        clearError: true,
        isResolving: true,
      );
    });
    debugPrint(
      'OnlineNext: transition=${operation.id} '
      'next=S${rawNext.season > 0 ? rawNext.season : snapshot.currentSeason}'
      'E${rawNext.displayNumber} providerEpisodes=${episodes.length} '
      'state=resolvingNext uiResolving=true resolutionAttempt=1',
    );
    final AnimeEpisodeMetadata? nextMetadata = await _metadataForAutoNext(
      snapshot.item,
      rawNext,
    );
    if (!mounted || !_isCurrentAdvance(operation.id)) {
      _advanceCoordinator.cancel(operation.id);
      return;
    }
    final LegacyJsEpisode next = _episodeForPlayback(
      rawNext,
      nextMetadata,
      null,
    );
    _sourceEpisodes = List<LegacyJsEpisode>.unmodifiable(episodes);
    _streamResolutionState.clear();

    // Auto-next owns its stream request directly. Rendering the generic
    // resolving section here allowed a previously queued provider callback to
    // consume the new transition and reopen the episode that just ended.
    final bool useAddonSeason =
        _usesSourceSeasonFlow(_lastItem) && next.season > 0;
    setState(() {
      _session = _session!.copyWith(
        step: WatchStep.resolveStream,
        episode: next,
        seasonNumber: useAddonSeason ? next.season : null,
        clearCandidate: true,
        clearError: true,
        isResolving: true,
      );
    });

    final LegacyJsStreamRequest request = LegacyJsStreamRequest(
      addonId: snapshot.source.addonId,
      episode: next,
    );
    NormalizedStreamBundle? resolvedBundle;
    Object? resolutionError;
    for (int attempt = 1; attempt <= 3 && resolvedBundle == null; attempt++) {
      if (!mounted || !_isCurrentAdvance(operation.id)) {
        _advanceCoordinator.cancel(operation.id);
        return;
      }
      try {
        // The bundle provider depends on the lower-level resolve provider.
        // Invalidating only the bundle can preserve a stale resolved episode.
        ref.invalidate(legacyJsStreamResolveProvider(request));
        ref.invalidate(legacyJsStreamBundleProvider(request));
        final NormalizedStreamBundle candidate = await ref.read(
          legacyJsStreamBundleProvider(request).future,
        );
        if (!sameLegacyJsPlaybackEpisode(next, candidate.episode)) {
          throw LegacyJsAddonException(
            'Resolved S${candidate.episode.season}'
            'E${candidate.episode.displayNumber} while requesting '
            'S${next.season}E${next.displayNumber}.',
          );
        }
        final AppliedStreamSelection preferred = _applyStreamPreferences(
          candidate,
        );
        if (preferred.bundle.activeUrl.trim().isEmpty) {
          throw const LegacyJsAddonException(
            'Next episode did not return a playable stream.',
          );
        }
        resolvedBundle = preferred.bundle;
      } on Object catch (error) {
        resolutionError = error;
        debugPrint(
          'OnlineNext: transition=${operation.id} state=resolvingNext '
          'resolutionAttempt=$attempt failed=${error.runtimeType}',
        );
        if (attempt < 3) {
          await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
        }
      }
    }
    if (!mounted || !_isCurrentAdvance(operation.id)) {
      _advanceCoordinator.cancel(operation.id);
      return;
    }
    if (resolvedBundle == null) {
      _failOnlineAdvance(
        operation.id,
        'stream-resolution: ${resolutionError ?? 'unknown'}',
      );
      return;
    }
    final AppliedStreamSelection applied = _applyStreamPreferences(
      resolvedBundle,
    );
    final NormalizedStreamBundle playableBundle = applied.bundle;

    setState(() {
      _onlineNextResolutionUi.markStreamReady(
        hasPlayableStream: playableBundle.activeUrl.trim().isNotEmpty,
      );
      _session = _session?.copyWith(
        step: WatchStep.streamReady,
        isResolving: false,
        clearError: true,
      );
    });
    _playResolvedBundle(
      playableBundle,
      startPolicy: snapshot.startPolicy,
      explicitQualityLabel: applied.initialQualityLabel,
      transitionId: operation.id,
    );
  }

  /// Builds the season-grouped episode list handed to the player so its
  /// in-player Episodes sheet mirrors the addon's episode picker. Episode ids
  /// carry the addon href so a tapped episode can be resolved and played.
  List<Season> _playerEpisodeSeasons() {
    final List<LegacyJsEpisode> episodes =
        _sourceEpisodes ?? const <LegacyJsEpisode>[];
    if (episodes.isEmpty) return const <Season>[];
    final List<LegacyJsSeasonGroup> groups = groupLegacyJsEpisodesIntoSeasons(
      episodes,
    );
    final bool multiSeason = groups.length > 1;
    return <Season>[
      for (final LegacyJsSeasonGroup group in groups)
        Season(
          number: group.season,
          title: multiSeason
              ? context.tf('Season {number}', <String, Object?>{
                  'number': group.season,
                })
              : context.t('Episodes'),
          episodes: <Episode>[
            for (final LegacyJsEpisode episode in group.episodes)
              Episode(
                id: episode.href,
                number: episode.number.round(),
                title: episode.title.trim().isNotEmpty
                    ? context.l10n.numbered(episode.title)
                    : context.tf('Episode {number}', <String, Object?>{
                        'number': episode.displayNumber,
                      }),
                thumbnailUrl: episode.image,
              ),
          ],
        ),
    ];
  }

  /// Resolves and plays the episode the user picked from the in-player Episodes
  /// sheet, reusing the same path as choosing an episode from the addon picker.
  Future<void> _playEpisodeFromPlayer(String href) async {
    final WatchSession? session = _session;
    final MediaItem? item = _lastItem;
    if (session == null || item == null) {
      debugPrint(
        'OnlineNext: transition=selection state=failed '
        'reason=session-unavailable retryAllowed=false',
      );
      _clearAutoNextFullscreen();
      return;
    }
    final LegacyJsSearchResult? source = session.source;
    if (source == null || href.trim().isEmpty) {
      _failOnlineEpisodeSelection(href, 'invalid-selection-context');
      return;
    }

    debugPrint(
      'OnlineNext: transition=selection state=findingNext '
      'fullscreen=$_nextEpisodeInFullscreen',
    );

    List<LegacyJsEpisode> episodes =
        _sourceEpisodes ?? const <LegacyJsEpisode>[];
    if (episodes.isEmpty) {
      Object? lastError;
      for (int attempt = 1; attempt <= 3 && episodes.isEmpty; attempt++) {
        try {
          final LegacyJsInstalledAddon? addon = ref
              .read(legacyJsAddonsProvider)
              .byId(source.addonId);
          if (addon == null) {
            throw const LegacyJsAddonException('Addon is no longer installed.');
          }
          episodes = await ref
              .read(legacyJsRuntimeProvider)
              .extractEpisodes(addon: addon, result: source);
        } on Object catch (error) {
          lastError = error;
          if (attempt < 3) {
            await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
          }
        }
      }
      if (episodes.isEmpty) {
        _failOnlineEpisodeSelection(
          href,
          'episode-list: ${lastError ?? 'empty'}',
        );
        return;
      }
      if (!mounted) {
        debugPrint(
          'OnlineNext: transition=selection state=cancelled reason=unmounted',
        );
        return;
      }
    }

    final String normalizedHref = normalizeEpisodeHref(href);
    final int index = episodes.indexWhere(
      (LegacyJsEpisode e) =>
          e.href == href || normalizeEpisodeHref(e.href) == normalizedHref,
    );
    if (index < 0) {
      _failOnlineEpisodeSelection(href, 'selected-episode-not-found');
      return;
    }

    final LegacyJsEpisode rawSelected = episodes[index];
    final AnimeEpisodeMetadata? metadata = await _metadataForAutoNext(
      item,
      rawSelected,
    );
    if (!mounted) {
      debugPrint(
        'OnlineNext: transition=selection state=cancelled reason=unmounted',
      );
      return;
    }

    final LegacyJsEpisode selected = _episodeForPlayback(
      rawSelected,
      metadata,
      null,
    );
    // Drop any stale cached stream so the picked episode resolves a fresh URL.
    invalidateLegacyJsStreamCaches(
      ref.invalidate,
      LegacyJsStreamRequest(addonId: source.addonId, episode: selected),
    );
    _pickEpisode(selected);
  }

  void _failOnlineEpisodeSelection(String href, String reason) {
    debugPrint(
      'OnlineNext: transition=selection state=failed reason=$reason '
      'retryAllowed=${href.trim().isNotEmpty}',
    );
    _clearAutoNextFullscreen();
    _retryPendingAdvance = href.trim().isEmpty
        ? null
        : () => unawaited(_playEpisodeFromPlayer(href));
    if (!mounted || _session == null) return;
    setState(() {
      _session = _session!.copyWith(
        step: WatchStep.streamReady,
        isResolving: false,
        error: 'Episode selection failed: $reason',
      );
    });
  }

  Future<AnimeEpisodeMetadata?> _metadataForAutoNext(
    MediaItem item,
    LegacyJsEpisode episode,
  ) async {
    final int? anilistId = _animeAnilistId(item);
    if (anilistId == null) return null;

    final SettingsState settings = ref.read(settingsProvider);
    try {
      final AnimeEpisodeMetadataBundle bundle = await ref.read(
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

  void _showStreamSheet(NormalizedStreamBundle bundle) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;

      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,

        backgroundColor: Colors.transparent,
        barrierColor: Colors.black54,
        elevation: 0,
        showDragHandle: false,
        useSafeArea: false,
        clipBehavior: Clip.none,

        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.zero,
          side: BorderSide.none,
        ),

        builder: (BuildContext sheetContext) {
          return Material(
            type: MaterialType.transparency,
            color: Colors.transparent,
            shadowColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            child: StreamReadySheet(
              bundle: bundle,
              onPlay: (NormalizedStreamBundle selected) {
                Navigator.of(sheetContext).pop();
                _playResolvedBundle(
                  selected,
                  explicitQualityLabel: selected.selectedQuality?.label,
                  rememberSelection: true,
                );
              },
            ),
          );
        },
      );
    });
  }

  void _debugWatchSeasonState({
    required MediaItem item,
    required bool hasDetails,
    required bool loadingSeasonDetails,
    required WatchSession? session,
  }) {
    final String signature =
        '${item.id}|${item.title}|$hasDetails|$loadingSeasonDetails|'
        '${session?.step.name}|${session?.seasonNumber}|'
        '${_seasonDebugSummary(item.seasons)}';
    if (_lastWatchDebugSignature == signature) {
      return;
    }
    _lastWatchDebugSignature = signature;
    debugPrint(
      '[WatchSeason] state id=${item.id} type=${item.type.name} '
      'title="${item.title}" details=$hasDetails '
      'loadingSeasons=$loadingSeasonDetails '
      'session=${session?.step.name ?? '<none>'}/s${session?.seasonNumber ?? '-'} '
      'seasons=${_seasonDebugSummary(item.seasons)}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<MediaItem?> asyncDetails = ref.watch(
      mediaDetailsProvider(widget.id),
    );
    final MediaItem? primaryDetails = asyncDetails.maybeWhen(
      data: (MediaItem? item) => item,
      orElse: () => null,
    );

    // When the stored ID is stale/wrong and returns 404, fall back to a title
    // search so we can resolve the correct TVDB ID and load season data.
    final policy = ref.watch(metadataContentPolicyProvider);
    final initial = widget.initialItem;
    // TMDB list responses lack regional certifications. The detail request
    // can reject a title that looked general in search or in a cached rail.
    final allowedInitial =
        initial != null &&
            !widget.id.startsWith('tmdb:') &&
            policy.allowsSources(initial)
        ? initial
        : null;
    final bool primaryFailed = asyncDetails.hasValue && primaryDetails == null;
    final String fallbackTitle = primaryFailed
        ? (allowedInitial?.title ?? '')
        : '';
    final AsyncValue<MediaItem?> asyncFallback = ref.watch(
      _titleFallbackDetailsProvider(
        _TitleFallbackQuery(
          title: fallbackTitle,
          type: widget.initialItem?.type,
        ),
      ),
    );
    final MediaItem? fallbackDetails = asyncFallback.maybeWhen(
      data: (MediaItem? item) => item,
      orElse: () => null,
    );

    final MediaItem? details = primaryDetails ?? fallbackDetails;
    final candidate = details ?? allowedInitial;
    final MediaItem? item = candidate != null && policy.allowsSources(candidate)
        ? policy.forDisplay(candidate)
        : null;
    if ((candidate ?? initial ?? _lastItem) != null && item == null) {
      return NeutralPlaceholder(
        title: context.t('Details unavailable'),
        message: context.t(
          'Try loading this title again or return to Discovery.',
        ),
        height: 360,
        icon: Icons.info_outline_rounded,
      );
    }
    if (item != null && isReadingMedia(item)) {
      return LibraryAddonReadingSourcesPage(item: item);
    }
    final bool loading = item == null && asyncDetails.isLoading;
    final bool loadingSeasonDetails =
        item != null &&
        details == null &&
        (asyncDetails.isLoading ||
            (primaryFailed && asyncFallback.isLoading)) &&
        _needsSeasonDetails(item);

    if (item != null) {
      if (_session == null) {
        _initSession(item);
      } else if (details != null) {
        _syncSessionForItem(item);
      } else {
        _lastItem = item;
      }
    }

    final WatchSession? session = _session;
    if (item != null) {
      _debugWatchSeasonState(
        item: item,
        hasDetails: details != null,
        loadingSeasonDetails: loadingSeasonDetails,
        session: session,
      );
    }

    final networkContinue = _visibleTab == 1 && _networkSource != null
        ? _networkContinue
        : null;
    final bool showContinueButton =
        networkContinue != null ||
        (!_onlineNextResolutionUi.ownsDirectResolution &&
            _visibleTab == 1 &&
            _networkSource == null &&
            !_episodeDownloadMode &&
            _continueEpisode != null &&
            _continueDisplayNum > 0);

    return Stack(
      children: <Widget>[
        AdaptivePage(
          maxWidth: 930,
          child: SingleChildScrollView(
            controller: _scrollController,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (loading)
                  const SkeletonBox(height: 144, radius: 12)
                else if (item == null)
                  NeutralPlaceholder(
                    title: context.t('Watch unavailable'),
                    message: context.t(
                      'Could not load details. Check your metadata settings.',
                    ),
                    height: 420,
                    icon: Icons.play_disabled_rounded,
                    action: OutlinedButton.icon(
                      onPressed: () => context.go(AppRoutes.discovery),
                      icon: const Icon(Icons.explore_rounded),
                      label: Text(context.t('Discovery')),
                    ),
                  )
                else ...<Widget>[
                  SourceMediaHeader(
                    item: _heroDisplayItem(item, session),
                    detailsItem: item,
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  if (session != null) ...<Widget>[
                    // Step 1: season picker for series with multiple seasons.
                    if (session.step == WatchStep.pickSeason)
                      _SeasonPickerSection(
                        item: item,
                        selectedSeason: session.seasonNumber,
                        loading: loadingSeasonDetails,
                        onSeasonPicked: _pickSeason,
                      ),

                    if (session.step == WatchStep.pickSourceSeason &&
                        session.source != null)
                      KeyedSubtree(
                        key: _episodeKey,
                        child: _SourceSeasonPickerSection(
                          item: item,
                          source: session.source!,
                          selectedSeason: session.seasonNumber,
                          episodesFuture: _sourceEpisodesFuture,
                          onSeasonPicked: _pickSourceSeason,
                          onRetry: () => _pickSource(session.source!),
                          onFindSources: _returnToSourceSearch,
                        ),
                      ),

                    // Tab bar (Find Sources / Choose Episode)
                    if (watchTabsRemainVisible(session.step)) ...<Widget>[
                      SourceSelectionTabs(
                        selectedTab: _visibleTab,
                        hasEpisodes:
                            session.source != null || _networkSource != null,
                        onTabSelected: (int tab) => setState(() {
                          _visibleTab = tab;
                          if (tab != 1) {
                            _episodeDownloadMode = false;
                            _networkContinue = null;
                          }
                        }),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                    ],

                    // Tab 0: source search. Hide it on the episode tab so searches
                    // stop after picking a source and restart if the user returns)
                    if (session.step != WatchStep.pickSeason &&
                        session.step != WatchStep.pickSourceSeason &&
                        _visibleTab == 0)
                      KeyedSubtree(
                        key: _sourceKey,
                        child: _resumePending
                            ? SizedBox(
                                height: 240,
                                child: _resumeSearching
                                    ? const Align(
                                        alignment: Alignment.topCenter,
                                        child: LinearProgressIndicator(),
                                      )
                                    : null,
                              )
                            : sourceArtworkLayer(
                                _SourceSearchSection(
                                  item: _seasonSearchItem(item, session),
                                  selectedHref: session.source?.href,
                                  onSourcePicked: _pickSource,
                                  onNetworkSourcePicked: _pickNetworkSource,
                                  networkItem: item,
                                  networkSource: _networkSource,
                                ),
                              ),
                      ),

                    // Tab 1: episode picker.
                    if (_visibleTab == 1 && _networkSource != null)
                      KeyedSubtree(
                        key: _episodeKey,
                        child: LibraryAddonEpisodePicker(
                          key: ValueKey((
                            item.id,
                            _networkSource!.addonKey,
                            _networkSource!.match?.media.id,
                          )),
                          item: item,
                          source: _networkSource!,
                          initialSeason: session.seasonNumber,
                          onContinueChanged: (episode, play) {
                            if (!mounted ||
                                _lastItem?.id != item.id ||
                                _visibleTab != 1) {
                              return;
                            }
                            setState(() {
                              _networkContinue = episode == null || play == null
                                  ? null
                                  : (episode: episode, play: play);
                            });
                          },
                        ),
                      )
                    else if (watchEpisodePickerRemainsVisible(
                      step: session.step,
                      visibleTab: _visibleTab,
                      hasSource: session.source != null,
                    ))
                      KeyedSubtree(
                        key: _episodeKey,
                        child: _EpisodePickerSection(
                          item: _seasonSearchItem(item, session),
                          source: session.source!,
                          selectedEpisodeHref: session.episode?.href,
                          onEpisodePicked: _pickEpisode,
                          seasonNumber: session.seasonNumber,
                          onContinueResolved: _onContinueResolved,
                          onDownloadModeChanged: (bool enabled) {
                            if (_episodeDownloadMode == enabled) return;
                            setState(() => _episodeDownloadMode = enabled);
                          },
                          episodesFuture: _sourceEpisodesFuture,
                          sourceEpisodes: _sourceEpisodes,
                          useSourceSeasonGroups: _usesSourceSeasonFlow(item),
                        ),
                      ),

                    // Stream resolving indicator
                    if (session.isResolving ||
                        session.step == WatchStep.resolveStream) ...<Widget>[
                      const SizedBox(height: AppSpacing.xxl),
                      KeyedSubtree(
                        key: _streamKey,
                        child: _onlineNextResolutionUi.ownsDirectResolution
                            ? _StreamResolvingStatus(
                                isLoading: session.isResolving,
                                hasError: session.error != null,
                              )
                            : _StreamResolvingSection(
                                source: session.source,
                                episode: session.episode,
                                onResolved: _onStreamResolved,
                                onError: _onStreamError,
                              ),
                      ),
                    ],

                    if (session.error != null) ...<Widget>[
                      const SizedBox(height: AppSpacing.lg),
                      Column(
                        key: _streamErrorKey,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _ErrorBanner(
                            message: legacyJsMessage(context, session.error!),
                            onRetry: _retryPendingAdvance,
                          ),
                          if (legacyWebAvailable &&
                              _visibleTab == 1 &&
                              _networkSource == null &&
                              session.step == WatchStep.pickEpisode &&
                              session.source != null &&
                              session.episode != null)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.md,
                              ),
                              child: OutlinedButton.icon(
                                icon: const Icon(Icons.search),
                                label: Text(context.t('Find Sources')),
                                onPressed: () {
                                  setState(() {
                                    _visibleTab = 0;
                                    _episodeDownloadMode = false;
                                    _networkContinue = null;
                                    _retryPendingAdvance = null;
                                    _session = session.copyWith(
                                      clearError: true,
                                    );
                                  });
                                  _scrollToKey(_sourceKey);
                                },
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ],
                SizedBox(height: showContinueButton ? 88 : AppSpacing.xxl),
              ],
            ),
          ),
        ),
        if (showContinueButton)
          PositionedDirectional(
            start: AppSpacing.lg,
            end: AppSpacing.lg,
            bottom: AppSpacing.xl,
            child: SafeArea(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton.icon(
                  onPressed:
                      networkContinue?.play ??
                      () => _pickEpisode(
                        _episodeForPlayback(
                          _continueEpisode!,
                          _continueEpisodeMeta,
                          _continueTmdbEpisodeMeta,
                        ),
                      ),
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: Text(
                    context.tf('Continue EP {number}', <String, Object?>{
                      'number': networkContinue?.episode ?? _continueDisplayNum,
                    }),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

// Season picker

class _SeasonPickerSection extends StatelessWidget {
  const _SeasonPickerSection({
    required this.item,
    required this.selectedSeason,
    required this.loading,
    required this.onSeasonPicked,
  });

  final MediaItem item;
  final int selectedSeason;
  final bool loading;
  final ValueChanged<int> onSeasonPicked;

  @override
  Widget build(BuildContext context) {
    final List<MediaSeason> all = _selectableSeasons(item);
    if (all.isEmpty) {
      return GlassCard(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              title: context.t('Choose Season'),
              subtitle: context.t('Select a season to find sources for.'),
            ),
            if (loading)
              const SkeletonBox(height: 132, radius: AppRadius.lg)
            else
              NeutralPlaceholder(
                title: context.t('No seasons found'),
                message: context.t(
                  'TVDB details did not return season metadata.',
                ),
                icon: Icons.event_busy_rounded,
                action: OutlinedButton.icon(
                  onPressed: () => onSeasonPicked(1),
                  icon: const Icon(Icons.search_rounded),
                  label: Text(context.t('Search sources')),
                ),
              ),
          ],
        ),
      );
    }

    return GlassCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionHeader(
            title: context.t('Choose Season'),
            subtitle: context.t('Select a season to find sources for.'),
          ),
          SizedBox(
            height: 196,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: all.length,
              separatorBuilder: (context, index) =>
                  const SizedBox(width: AppSpacing.md),
              itemBuilder: (BuildContext context, int index) {
                final MediaSeason season = all[index];
                final bool selected = selectedSeason == season.seasonNumber;
                final String label = _seasonPickerLabel(context, season);
                return TvFocusable(
                  onTap: () => onSeasonPicked(season.seasonNumber),
                  borderRadius: AppRadius.all(AppRadius.lg),
                  child: SizedBox(
                    width: 108,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Expanded(
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            decoration: BoxDecoration(
                              borderRadius: AppRadius.all(AppRadius.lg),
                              border: Border.all(
                                color: selected
                                    ? Theme.of(context).colorScheme.primary
                                    : AppColors.border,
                                width: selected ? 2.5 : 1,
                              ),
                            ),
                            child: ClipRRect(
                              borderRadius: AppRadius.all(
                                selected ? AppRadius.md : AppRadius.lg,
                              ),
                              child: season.posterUrl.isEmpty
                                  ? _SeasonPosterFallback(label: label)
                                  : CachedNetworkImage(
                                      imageUrl: season.posterUrl,
                                      fit: BoxFit.cover,
                                      placeholder: (context, url) =>
                                          const SkeletonBox(),
                                      errorWidget: (context, url, err) =>
                                          _SeasonPosterFallback(label: label),
                                    ),
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        AppText(
                          label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: selected
                                    ? Theme.of(context).colorScheme.primary
                                    : null,
                                fontWeight: selected ? FontWeight.w700 : null,
                              ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _SeasonPosterFallback extends StatelessWidget {
  const _SeasonPosterFallback({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            scheme.primary.withValues(alpha: 0.22),
            scheme.secondary.withValues(alpha: 0.14),
          ],
        ),
      ),
      child: Center(
        child: Text(
          label.isNotEmpty ? label[0].toUpperCase() : '?',
          style: Theme.of(context).textTheme.headlineMedium?.copyWith(
            color: scheme.primary,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}

class _SourceSeasonPickerSection extends ConsumerWidget {
  const _SourceSeasonPickerSection({
    required this.item,
    required this.source,
    required this.selectedSeason,
    required this.episodesFuture,
    required this.onSeasonPicked,
    required this.onRetry,
    required this.onFindSources,
  });

  final MediaItem item;
  final LegacyJsSearchResult source;
  final int selectedSeason;
  final Future<List<LegacyJsEpisode>>? episodesFuture;
  final ValueChanged<int> onSeasonPicked;
  final VoidCallback onRetry;
  final VoidCallback onFindSources;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Future<List<LegacyJsEpisode>>? future = episodesFuture;
    return GlassCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionHeader(
            title: context.t('Choose Season'),
            subtitle: context.t('Select a season to find sources for.'),
          ),
          if (future == null)
            const SkeletonBox(height: 196, radius: AppRadius.lg)
          else
            FutureBuilder<List<LegacyJsEpisode>>(
              future: future,
              builder:
                  (
                    BuildContext context,
                    AsyncSnapshot<List<LegacyJsEpisode>> snapshot,
                  ) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const SkeletonBox(
                        height: 196,
                        radius: AppRadius.lg,
                      );
                    }
                    if (snapshot.hasError) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _ErrorBanner(
                            message: legacyJsMessage(
                              context,
                              snapshot.error.toString(),
                            ),
                            onRetry: onRetry,
                          ),
                          const SizedBox(height: AppSpacing.md),
                          OutlinedButton.icon(
                            onPressed: onFindSources,
                            icon: const Icon(Icons.search_rounded),
                            label: Text(context.t('Find Sources')),
                          ),
                        ],
                      );
                    }

                    final List<LegacyJsSeasonGroup> groups =
                        groupLegacyJsEpisodesIntoSeasons(
                          snapshot.data ?? const <LegacyJsEpisode>[],
                        );
                    if (groups.length <= 1) {
                      return const SkeletonBox(
                        height: 132,
                        radius: AppRadius.lg,
                      );
                    }

                    final Set<String> watchedSet = ref.watch(
                      legacyJsEpisodeProgressProvider,
                    );
                    final LocalLibraryController libraryNotifier = ref.read(
                      localLibraryProvider.notifier,
                    );

                    return SizedBox(
                      height: 196,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: groups.length,
                        separatorBuilder: (BuildContext context, int index) =>
                            const SizedBox(width: AppSpacing.md),
                        itemBuilder: (BuildContext context, int index) {
                          final LegacyJsSeasonGroup group = groups[index];
                          final int seasonNumber = group.season;
                          final List<LegacyJsEpisode> episodes = group.episodes;
                          final bool selected = seasonNumber == selectedSeason;
                          final String label = _sourceSeasonLabel(
                            context,
                            item,
                            seasonNumber,
                          );
                          final String posterUrl = _sourceSeasonPosterUrl(
                            item,
                            seasonNumber,
                          );
                          final bool watched = _sourceSeasonWatched(
                            watchedSet: watchedSet,
                            libraryNotifier: libraryNotifier,
                            item: item,
                            source: source,
                            seasonNumber: seasonNumber,
                            episodes: episodes,
                            ref: ref,
                          );
                          return TvFocusable(
                            onTap: () => onSeasonPicked(seasonNumber),
                            borderRadius: AppRadius.all(AppRadius.lg),
                            child: SizedBox(
                              width: 108,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  Expanded(
                                    child: AnimatedContainer(
                                      duration: const Duration(
                                        milliseconds: 160,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius: AppRadius.all(
                                          AppRadius.lg,
                                        ),
                                        border: Border.all(
                                          color: selected
                                              ? Theme.of(
                                                  context,
                                                ).colorScheme.primary
                                              : AppColors.border,
                                          width: selected ? 2.5 : 1,
                                        ),
                                      ),
                                      child: ClipRRect(
                                        borderRadius: AppRadius.all(
                                          selected
                                              ? AppRadius.md
                                              : AppRadius.lg,
                                        ),
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: <Widget>[
                                            posterUrl.isEmpty
                                                ? _SeasonPosterFallback(
                                                    label: label,
                                                  )
                                                : CachedNetworkImage(
                                                    imageUrl: posterUrl,
                                                    fit: BoxFit.cover,
                                                    placeholder:
                                                        (context, url) =>
                                                            const SkeletonBox(),
                                                    errorWidget:
                                                        (context, url, err) =>
                                                            _SeasonPosterFallback(
                                                              label: label,
                                                            ),
                                                  ),
                                            if (watched)
                                              const WatchEpisodeBadge(
                                                isContinue: false,
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: AppSpacing.xs),
                                  Text(
                                    '$label · ${episodes.length}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(
                                          color: selected
                                              ? Theme.of(
                                                  context,
                                                ).colorScheme.primary
                                              : null,
                                          fontWeight: selected
                                              ? FontWeight.w700
                                              : null,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    );
                  },
            ),
        ],
      ),
    );
  }
}

// Source search

class _SourceSearchSection extends ConsumerStatefulWidget {
  const _SourceSearchSection({
    required this.item,
    required this.onSourcePicked,
    required this.onNetworkSourcePicked,
    required this.networkItem,
    required this.networkSource,
    this.selectedHref,
  });

  final MediaItem item;
  final MediaItem networkItem;
  final LibraryVideoSource? networkSource;
  final ValueChanged<LibraryVideoSource> onNetworkSourcePicked;
  final String? selectedHref;
  final ValueChanged<LegacyJsSearchResult> onSourcePicked;

  @override
  ConsumerState<_SourceSearchSection> createState() =>
      _SourceSearchSectionState();
}

class _SourceSearchSectionState extends ConsumerState<_SourceSearchSection> {
  final Map<String, bool> _showMore = <String, bool>{};
  final Map<String, String?> _customQueries = <String, String?>{};
  String? _lastSearchDebugSignature;

  @override
  Widget build(BuildContext context) {
    final List<String> languageCodes = ref.watch(
      legacyJsSourceLanguagesProvider,
    );
    final LegacyJsSourceLanguageController langController = ref.read(
      legacyJsSourceLanguagesProvider.notifier,
    );

    // Load each enabled addon independently in its configured order.
    final (
      :network,
      legacy: enabledAddons,
      loading: loadingAddons,
    ) = watchLibraryVideoAddons(
      ref,
      widget.networkItem,
      legacyType: widget.item.type,
    );
    _debugSourceSearchItem(languageCodes);

    if (enabledAddons.isEmpty && network.isEmpty) {
      if (loadingAddons) {
        return const SkeletonBox(height: 160, radius: AppRadius.xl);
      }
      return NeutralPlaceholder(
        title: context.t('No compatible video addons installed.'),
        message: context.t('Install an addon to search for sources.'),
        icon: Icons.extension_off_rounded,
        action: Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpacing.sm,
          children: [
            FilledButton.tonalIcon(
              onPressed: () => context.go(AppRoutes.addons),
              icon: const Icon(Icons.extension_rounded),
              label: Text(context.t('Addons')),
            ),
            const AddonHelpButton(),
          ],
        ),
      );
    }
    final priority =
        ref.watch(addonDisplayPriorityProvider).value ?? const <String>[];
    final related = network.isEmpty
        ? const <MediaItem>[]
        : relatedAnimeAddonEntries(widget.networkItem);
    final sourceRows = orderAddonEntries<Widget>({
      for (final addon in network)
        'network:${addon.key}': NetworkSourceRow(
          key: ValueKey((addon.key, addon.url, widget.networkItem.id)),
          addon: addon,
          item: widget.networkItem,
          selected: widget.networkSource?.addonKey == addon.key,
          selectedId: widget.networkSource?.match?.media.id,
          onPick: (match) => widget.onNetworkSourcePicked(
            LibraryVideoSource(addon.key, match: match),
          ),
        ),
      for (final addon in enabledAddons)
        'legacy:${addon.id}': LegacyJsAddonSearchRow(
          addon: addon,
          request: LegacyJsSourceSearchRequest(
            media: widget.item,
            languageCodes: languageCodes,
            addonId: addon.id,
            customQuery: _customQueries[addon.id],
          ),
          showMore: _showMore[addon.id] ?? false,
          selectedHref: widget.networkSource == null
              ? widget.selectedHref
              : null,
          onToggleMore: () => setState(() {
            _showMore[addon.id] = !(_showMore[addon.id] ?? false);
          }),
          onResultTapped: widget.onSourcePicked,
          onCustomSearch: (query) => setState(() {
            _customQueries[addon.id] = query;
          }),
        ),
    }, priority);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (enabledAddons.isNotEmpty && languageCodes.isNotEmpty) ...[
          SourceLanguagePriorityRow(
            languages: languageCodes,
            onMove: (code, direction) => langController.move(code, direction),
            onToggle: (code) => langController.toggle(code),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        if (network.length > 1) ...[
          SourceSelectionTile(
            selected:
                widget.networkSource != null &&
                widget.networkSource!.addonKey == null,
            onTap: () =>
                widget.onNetworkSourcePicked(const LibraryVideoSource(null)),
            child: ListTile(
              leading: const Icon(Icons.auto_awesome_rounded),
              title: Text(context.t('Automatic')),
              trailing: const Icon(Icons.chevron_right_rounded),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        for (final row in sourceRows) ...[
          row,
          const SizedBox(height: AppSpacing.md),
        ],
        if (related.isNotEmpty)
          PopupMenuButton<MediaItem>(
            tooltip: context.t('Find sources for a related anime'),
            onSelected: (entry) => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => WatchPage(id: entry.id, initialItem: entry),
              ),
            ),
            itemBuilder: (_) => [
              for (final entry in related)
                PopupMenuItem(value: entry, child: Text(entry.title)),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Text(context.t('Find sources for a related anime')),
            ),
          ),
      ],
    );
  }

  void _debugSourceSearchItem(List<String> languageCodes) {
    final MediaItem item = widget.item;
    final String signature =
        '${item.id}|${item.title}|${item.externalIds[LegacyJsNames.seasonNumber]}|'
        '${item.externalIds[LegacyJsNames.seasonName]}|'
        '${item.externalIds[LegacyJsNames.seasonOriginalName]}|'
        '${item.externalIds[LegacyJsNames.seasonAliases]}|${languageCodes.join(',')}';
    if (_lastSearchDebugSignature == signature) return;
    _lastSearchDebugSignature = signature;
    debugPrint(
      '[AddonSearchItem] id=${item.id} type=${item.type.name} '
      'title="${item.title}" original="${item.originalTitle}" '
      'season=${item.externalIds[LegacyJsNames.seasonNumber] ?? '-'} '
      'seasonName="${item.externalIds[LegacyJsNames.seasonName] ?? ''}" '
      'seasonOriginal="${item.externalIds[LegacyJsNames.seasonOriginalName] ?? ''}" '
      'langs=${languageCodes.join(' -> ')}',
    );
  }
}

// Episode picker

class _EpisodePickerSection extends ConsumerStatefulWidget {
  const _EpisodePickerSection({
    required this.item,
    required this.source,
    required this.onEpisodePicked,
    this.selectedEpisodeHref,
    this.seasonNumber = 1,
    this.onContinueResolved,
    this.onDownloadModeChanged,
    this.episodesFuture,
    this.sourceEpisodes,
    this.useSourceSeasonGroups = false,
  });

  final MediaItem item;
  final LegacyJsSearchResult source;
  final String? selectedEpisodeHref;
  final ValueChanged<LegacyJsEpisode> onEpisodePicked;
  final int seasonNumber;
  final void Function(
    LegacyJsEpisode?,
    AnimeEpisodeMetadata?,
    TmdbEpisodeMetadata?,
    int,
  )?
  onContinueResolved;
  final ValueChanged<bool>? onDownloadModeChanged;
  final Future<List<LegacyJsEpisode>>? episodesFuture;
  final List<LegacyJsEpisode>? sourceEpisodes;
  final bool useSourceSeasonGroups;

  @override
  ConsumerState<_EpisodePickerSection> createState() =>
      _EpisodePickerSectionState();
}

class _EpisodePickerSectionState extends ConsumerState<_EpisodePickerSection> {
  String? _lastNotifiedHref;
  int _lastNotifiedNum = -1;
  bool _downloadMode = false;
  bool _downloadBusy = false;
  final Set<String> _selectedForDownload = <String>{};
  String? _episodeMetadataLoadKey;
  bool _episodeMetadataLoadEnabled = false;
  bool _episodeMetadataLoadScheduled = false;
  Timer? _episodeMetadataLoadTimer;
  late LegacyJsSourceRequest _episodesRequest;
  late Future<List<LegacyJsEpisode>> _episodesFuture;

  @override
  void initState() {
    super.initState();
    _restartEpisodeLoad();
  }

  @override
  void dispose() {
    _episodeMetadataLoadTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _EpisodePickerSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id ||
        oldWidget.source.addonId != widget.source.addonId ||
        oldWidget.source.href != widget.source.href ||
        oldWidget.seasonNumber != widget.seasonNumber ||
        oldWidget.useSourceSeasonGroups != widget.useSourceSeasonGroups ||
        oldWidget.episodesFuture != widget.episodesFuture ||
        oldWidget.sourceEpisodes != widget.sourceEpisodes) {
      _restartEpisodeLoad();
      _resetEpisodeMetadataLoad();
      if (_downloadMode) {
        _downloadMode = false;
        _downloadBusy = false;
        _selectedForDownload.clear();
        widget.onDownloadModeChanged?.call(false);
      }
    }
  }

  void _setDownloadMode(bool enabled) {
    setState(() {
      _downloadMode = enabled;
      if (!enabled) {
        _downloadBusy = false;
        _selectedForDownload.clear();
      }
    });
    widget.onDownloadModeChanged?.call(enabled);
  }

  LegacyJsSourceRequest _requestForWidget() {
    return LegacyJsSourceRequest(
      addonId: widget.source.addonId,
      result: widget.source,
    );
  }

  void _restartEpisodeLoad() {
    _episodesRequest = _requestForWidget();
    _episodesFuture =
        widget.episodesFuture ??
        (widget.sourceEpisodes == null
            ? _loadEpisodes(_episodesRequest)
            : Future<List<LegacyJsEpisode>>.value(widget.sourceEpisodes));
  }

  Future<List<LegacyJsEpisode>> _loadEpisodes(
    LegacyJsSourceRequest request,
  ) async {
    final LegacyJsInstalledAddon? addon = ref
        .read(legacyJsAddonsProvider)
        .byId(request.addonId);
    if (addon == null) {
      throw const LegacyJsAddonException('Addon is no longer installed.');
    }
    return ref
        .read(legacyJsRuntimeProvider)
        .extractEpisodes(addon: addon, result: request.result);
  }

  void _resetEpisodeMetadataLoad() {
    _episodeMetadataLoadTimer?.cancel();
    _episodeMetadataLoadTimer = null;
    _episodeMetadataLoadKey = null;
    _episodeMetadataLoadEnabled = false;
    _episodeMetadataLoadScheduled = false;
  }

  bool _externalEpisodeVisualsEnabled({
    required SettingsState settings,
    required int? anilistId,
    required List<LegacyJsEpisode> episodes,
  }) {
    if (episodes.isEmpty) return false;
    if (!_episodesNeedExternalVisuals(episodes)) return false;

    final String languageCode = watchEpisodeMetadataLanguage(settings);
    final String key =
        '${widget.item.id}:${widget.source.addonId}:'
        '${widget.source.href}:$anilistId:$languageCode';
    if (_episodeMetadataLoadKey != key) {
      _episodeMetadataLoadTimer?.cancel();
      _episodeMetadataLoadTimer = null;
      _episodeMetadataLoadKey = key;
      _episodeMetadataLoadEnabled = false;
      _episodeMetadataLoadScheduled = false;
    }

    if (!_episodeMetadataLoadEnabled) {
      if (!_episodeMetadataLoadScheduled) {
        _episodeMetadataLoadScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _episodeMetadataLoadKey != key) return;
          _episodeMetadataLoadTimer?.cancel();
          _episodeMetadataLoadTimer = Timer(
            const Duration(milliseconds: 700),
            () {
              if (!mounted || _episodeMetadataLoadKey != key) return;
              setState(() {
                _episodeMetadataLoadEnabled = true;
                _episodeMetadataLoadScheduled = false;
              });
            },
          );
        });
      }
      return false;
    }

    return true;
  }

  bool _episodesNeedExternalVisuals(List<LegacyJsEpisode> episodes) {
    for (final LegacyJsEpisode episode in episodes) {
      final String title = episode.title.trim();
      final bool hasModuleTitle =
          title.isNotEmpty && !isGenericEpisodeTitle(title, episode.number);
      final bool hasModuleImage = episode.image.trim().isNotEmpty;
      if (!hasModuleTitle || !hasModuleImage) {
        return true;
      }
    }
    return false;
  }

  AnimeEpisodeMetadataBundle _episodeMetadata({
    required String languageCode,
    required bool externalVisualsEnabled,
    required bool useAniListProgress,
    required int? anilistId,
  }) {
    if (!externalVisualsEnabled || !useAniListProgress || anilistId == null) {
      return AnimeEpisodeMetadataBundle.empty;
    }
    return ref
        .watch(
          animeEpisodeMetadataProvider(
            AnimeEpisodeMetadataRequest(
              anilistId: anilistId,
              languageCode: languageCode,
            ),
          ),
        )
        .maybeWhen(
          data: (AnimeEpisodeMetadataBundle value) => value,
          orElse: () => AnimeEpisodeMetadataBundle.empty,
        );
  }

  TmdbSeasonEpisodeMetadataBundle _tmdbEpisodeMetadata({
    required MediaItem item,
    required int seasonNumber,
  }) {
    if (!_usesSourceSeasonFlow(item)) {
      return TmdbSeasonEpisodeMetadataBundle.empty;
    }
    final int? tmdbId = _tmdbId(item);
    if (tmdbId == null || seasonNumber <= 0) {
      return TmdbSeasonEpisodeMetadataBundle.empty;
    }
    return ref
        .watch(
          tmdbSeasonEpisodeMetadataProvider(
            TmdbSeasonEpisodeMetadataRequest(
              tmdbId: tmdbId,
              seasonNumber: seasonNumber,
            ),
          ),
        )
        .maybeWhen(
          data: (TmdbSeasonEpisodeMetadataBundle value) => value,
          orElse: () => TmdbSeasonEpisodeMetadataBundle.empty,
        );
  }

  @override
  Widget build(BuildContext context) {
    final Future<List<LegacyJsEpisode>> episodesFuture = _episodesFuture;
    final Set<String> watchedSet = ref.watch(legacyJsEpisodeProgressProvider);
    final Map<String, DownloadStatus> downloadKeys = offlineDownloadsAvailable
        ? ref.watch(downloadedKeysProvider)
        : const <String, DownloadStatus>{};
    final SettingsState settings = ref.watch(settingsProvider);
    final bool useAniListProgress =
        ref.watch(catalogModeProvider) == CatalogMode.anilist;
    final int? anilistId = _animeAnilistId(widget.item);

    final LocalLibraryController libraryNotifier = ref.read(
      localLibraryProvider.notifier,
    );
    final checkpoints = currentEpisodeCheckpoints(
      ref.watch(mediaEpisodeProgressProvider(widget.item.id)),
    );
    EpisodeProgress? progressFor(LegacyJsEpisode episode) =>
        _sourceEpisodeProgress(
          checkpoints: checkpoints,
          library: libraryNotifier,
          item: widget.item,
          source: widget.source,
          season: widget.seasonNumber,
          episode: episode,
        );
    final progressNotifier = ref.read(legacyJsEpisodeProgressProvider.notifier);
    bool isRecordedWatched(
      LegacyJsEpisode episode,
      EpisodeProgress? progress,
    ) =>
        progress?.isWatched ??
        watchedSet.contains(
          progressNotifier.keyFor(
            mediaId: widget.item.id,
            result: widget.source,
            episode: episode,
          ),
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionHeader(
            title: widget.item.type == MediaType.movie
                ? context.t('Start Watching')
                : context.t('Choose Episode'),
            subtitle: _downloadMode
                ? context.t('Select episodes to download.')
                : null,
            trailing: !offlineDownloadsAvailable
                ? null
                : IconButton(
                    tooltip: _downloadBusy
                        ? context.t('Loading...')
                        : _downloadMode
                        ? context.t('Cancel')
                        : context.t('Download'),
                    icon: _downloadBusy
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            _downloadMode
                                ? Icons.close_rounded
                                : Icons.download_rounded,
                          ),
                    onPressed: _downloadBusy
                        ? null
                        : () => _setDownloadMode(!_downloadMode),
                  ),
          ),
          FutureBuilder<List<LegacyJsEpisode>>(
            future: episodesFuture,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const SkeletonBox(height: 200, radius: AppRadius.lg);
              }
              if (snapshot.hasError) {
                return Text(
                  legacyJsMessage(context, snapshot.error.toString()),
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium?.copyWith(color: AppColors.danger),
                );
              }

              final List<LegacyJsEpisode> rawEpisodes =
                  snapshot.data ?? const <LegacyJsEpisode>[];
              final List<LegacyJsEpisode> sourceEpisodes =
                  _sourceSeasonEpisodes(
                    rawEpisodes,
                    widget.seasonNumber,
                    widget.useSourceSeasonGroups,
                  );
              final int? airedEpisodeLimit = _downloadMode
                  ? anilistAiredEpisodeLimit(widget.item)
                  : null;
              final List<LegacyJsEpisode> episodes = _downloadMode
                  ? airedDownloadEpisodes(sourceEpisodes, widget.item)
                  : sourceEpisodes;
              final String episodeMetadataLanguage =
                  watchEpisodeMetadataLanguage(settings);
              final bool externalVisualsEnabled =
                  _externalEpisodeVisualsEnabled(
                    settings: settings,
                    anilistId: anilistId,
                    episodes: episodes,
                  );
              final AnimeEpisodeMetadataBundle episodeMetadata =
                  _episodeMetadata(
                    languageCode: episodeMetadataLanguage,
                    externalVisualsEnabled: externalVisualsEnabled,
                    useAniListProgress: useAniListProgress,
                    anilistId: anilistId,
                  );
              final TmdbSeasonEpisodeMetadataBundle tmdbEpisodeMetadata =
                  _tmdbEpisodeMetadata(
                    item: widget.item,
                    seasonNumber: widget.seasonNumber,
                  );

              if (episodes.isEmpty &&
                  sourceEpisodes.isNotEmpty &&
                  airedEpisodeLimit != null) {
                return NeutralPlaceholder(
                  title: context.t('No aired episodes'),
                  message: context.t(
                    'Episodes will become downloadable after they air.',
                  ),
                  icon: Icons.schedule_rounded,
                  height: 180,
                );
              }

              if (episodes.isEmpty) {
                final LegacyJsEpisode episode = LegacyJsEpisode(
                  number: 1,
                  href: widget.source.href,
                  title: '',
                  image: '',
                  description: '',
                  duration: '',
                );
                final LegacyJsEpisode singleEnriched = _episodeForPlayback(
                  episode,
                  episodeMetadata.forNumber(episode.number),
                  tmdbEpisodeMetadata.forNumber(episode.number),
                );
                final DownloadStatus? singleStatus =
                    downloadKeys['${widget.source.addonId}|${episode.href}'];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () =>
                              widget.onEpisodePicked(singleEnriched),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: Text(context.t('Play')),
                        ),
                      ),
                      if (offlineDownloadsAvailable) ...<Widget>[
                        const SizedBox(width: AppSpacing.sm),
                        OutlinedButton.icon(
                          onPressed:
                              _downloadBusy ||
                                  singleStatus == DownloadStatus.downloading ||
                                  singleStatus == DownloadStatus.queued
                              ? null
                              : () => unawaited(
                                  _enqueueDownloads(
                                    <LegacyJsEpisode>[singleEnriched],
                                    availableEpisodes: <LegacyJsEpisode>[
                                      singleEnriched,
                                    ],
                                  ),
                                ),
                          icon: _downloadBusy
                              ? const SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Icon(
                                  singleStatus == DownloadStatus.completed
                                      ? Icons.download_done_rounded
                                      : Icons.download_rounded,
                                  size: 18,
                                ),
                          label: Text(
                            _downloadBusy
                                ? context.t('Loading...')
                                : context.t('Download'),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              }

              // The tracker and local completions establish a watched range.
              // An older partial checkpoint in that range still has a seek
              // position, but no longer determines the row's watched status.
              final watchedThrough = watchWatchedEpisodeThrough(
                trackerProgress: watchTrackerEpisodeProgress(
                  ref: ref,
                  useTrackerProgress: useAniListProgress,
                  item: widget.item,
                ).progress,
                checkpoints: checkpoints,
                season: widget.seasonNumber,
                sourceWatched: sourceEpisodes
                    .where(
                      (episode) =>
                          isRecordedWatched(episode, progressFor(episode)),
                    )
                    .map((episode) => episode.number),
              );
              final int lastWholeEpisode = watchedThrough.floor();
              final nextNumber = watchContinueEpisode(
                watchedThrough,
                episodes.map((episode) => episode.number),
              );
              final continueEp = episodes
                  .where((episode) => episode.number == nextNumber)
                  .firstOrNull;
              final continueEpMeta = nextNumber == null
                  ? null
                  : episodeMetadata.forNumber(nextNumber);
              final TmdbEpisodeMetadata? continueTmdbMeta = continueEp == null
                  ? null
                  : tmdbEpisodeMetadata.forNumber(continueEp.number);

              // Notify parent about continue episode (deduplicated).
              final String? newHref = continueEp?.href;
              if (newHref != _lastNotifiedHref ||
                  lastWholeEpisode != _lastNotifiedNum) {
                _lastNotifiedHref = newHref;
                _lastNotifiedNum = lastWholeEpisode;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    widget.onContinueResolved?.call(
                      continueEp,
                      continueEpMeta,
                      continueTmdbMeta,
                      lastWholeEpisode,
                    );
                  }
                });
              }

              final Widget episodeList = ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: episodes.length,
                separatorBuilder: (context, index) =>
                    const SizedBox(height: AppSpacing.sm),
                itemBuilder: (BuildContext context, int index) {
                  final LegacyJsEpisode episode = episodes[index];
                  final AnimeEpisodeMetadata? metadata = episodeMetadata
                      .forNumber(episode.number);
                  final TmdbEpisodeMetadata? tmdbMetadata = tmdbEpisodeMetadata
                      .forNumber(episode.number);
                  final EpisodeProgress? localProg = progressFor(episode);
                  final bool isWatched =
                      (episode.number >= 1 &&
                          episode.number <= watchedThrough) ||
                      isRecordedWatched(episode, localProg);
                  final bool isContinue =
                      !isWatched &&
                      ((localProg?.positionSeconds ?? 0) > 0 ||
                          episode == continueEp);

                  final DownloadStatus? downloadStatus =
                      downloadKeys['${widget.source.addonId}|${episode.href}'];
                  final bool selectedForDownload = _selectedForDownload
                      .contains(episode.href);

                  return WatchEpisodeTile(
                    episode: episode,
                    displayTitle: watchEpisodeCardTitle(
                      episode,
                      metadata,
                      tmdbMetadata,
                    ),
                    imageUrls: watchEpisodeImageUrls(
                      episode: episode,
                      metadata: metadata,
                      tmdbMetadata: tmdbMetadata,
                      item: widget.item,
                      allowExternalVisuals: externalVisualsEnabled,
                    ),
                    isSelected: watchEpisodeIsSelected(
                      widget.selectedEpisodeHref,
                      episode.href,
                    ),
                    isWatched: isWatched,
                    isContinue: isContinue,
                    localProgress: localProg,
                    downloadMode: _downloadMode,
                    selectedForDownload: selectedForDownload,
                    downloadStatus: downloadStatus,
                    onTap: _downloadMode
                        ? () => _toggleDownloadSelection(episode.href)
                        : () => widget.onEpisodePicked(
                            _episodeForPlayback(
                              episode,
                              metadata,
                              tmdbMetadata,
                            ),
                          ),
                  );
                },
              );

              return Column(
                children: <Widget>[
                  episodeList,
                  if (_downloadMode)
                    _downloadActionBar(
                      episodes,
                      episodeMetadata,
                      tmdbEpisodeMetadata,
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _downloadActionBar(
    List<LegacyJsEpisode> episodes,
    AnimeEpisodeMetadataBundle episodeMetadata,
    TmdbSeasonEpisodeMetadataBundle tmdbEpisodeMetadata,
  ) {
    final int count = _selectedForDownload.length;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Row(
        children: <Widget>[
          TextButton(
            onPressed: _downloadBusy
                ? null
                : () {
                    final bool selectAll =
                        _selectedForDownload.length < episodes.length;
                    setState(() {
                      _selectedForDownload.clear();
                      if (selectAll) {
                        _selectedForDownload.addAll(
                          episodes.map((LegacyJsEpisode e) => e.href),
                        );
                      }
                    });
                  },
            child: Text(
              _selectedForDownload.length < episodes.length
                  ? context.t('Select all')
                  : context.t('Clear'),
            ),
          ),
          const Spacer(),
          FilledButton.icon(
            onPressed: count == 0 || _downloadBusy
                ? null
                : () {
                    final List<LegacyJsEpisode> chosen = <LegacyJsEpisode>[
                      for (final LegacyJsEpisode e in episodes)
                        if (_selectedForDownload.contains(e.href))
                          _episodeForPlayback(
                            e,
                            episodeMetadata.forNumber(e.number),
                            tmdbEpisodeMetadata.forNumber(e.number),
                          ),
                    ];
                    unawaited(
                      _enqueueDownloads(chosen, availableEpisodes: episodes),
                    );
                  },
            icon: _downloadBusy
                ? SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: scheme.onPrimary,
                    ),
                  )
                : const Icon(Icons.download_rounded, size: 18),
            label: Text(
              _downloadBusy
                  ? context.t('Loading...')
                  : '${context.t('Download')} $count',
            ),
          ),
        ],
      ),
    );
  }

  void _toggleDownloadSelection(String href) {
    if (_downloadBusy) return;
    setState(() {
      if (!_selectedForDownload.add(href)) {
        _selectedForDownload.remove(href);
      }
    });
  }

  Future<void> _enqueueDownloads(
    List<LegacyJsEpisode> episodes, {
    required List<LegacyJsEpisode> availableEpisodes,
  }) async {
    if (episodes.isEmpty || _downloadBusy) return;
    setState(() => _downloadBusy = true);
    try {
      final _DownloadStreamChoice? choice = await _chooseDownloadStream(
        episodes.first,
      );
      if (choice == null || !mounted) return;

      final DownloadController notifier = ref.read(downloadsProvider.notifier);
      final List<LegacyJsEpisode> queued = <LegacyJsEpisode>[];
      final List<LegacyJsEpisode> skipped = <LegacyJsEpisode>[];
      int availableEpisodeLimit = 0;
      for (final LegacyJsEpisode available in availableEpisodes) {
        if (available.number <= 0) continue;
        final int number = available.number.floor();
        if (number > availableEpisodeLimit) availableEpisodeLimit = number;
      }

      for (final LegacyJsEpisode episode in episodes) {
        NormalizedStreamBundle bundle;
        try {
          bundle = episode.href == episodes.first.href
              ? choice.bundle
              : await _resolveDownloadBundle(
                  episode,
                  voiceover: choice.preference.voiceoverId,
                );
        } catch (_) {
          skipped.add(episode);
          continue;
        }

        final NormalizedStreamBundle? matched = _bundleWithDownloadPreference(
          bundle,
          choice.preference,
        );
        if (matched == null || !_isDownloadableSelection(matched)) {
          skipped.add(episode);
          continue;
        }

        final bool added = await notifier.enqueue(
          item: widget.item,
          source: widget.source,
          episode: episode,
          seasonNumber: widget.seasonNumber,
          availableEpisodeLimit: availableEpisodeLimit,
          streamPreference: choice.preference,
        );
        if (added) queued.add(episode);
      }
      if (!mounted) return;
      if (skipped.isNotEmpty) {
        _showSkippedDownloadsWarning(skipped);
      }
      if (queued.isEmpty) {
        if (skipped.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                context.t('Selected stream is already downloaded.'),
              ),
            ),
          );
        }
        return;
      }
      _setDownloadMode(false);
      // Open the title's downloads page so the user can watch progress.
      context.push(
        AppRoutes.offlineTitlePath(
          widget.item.id,
          addonId: widget.source.addonId,
        ),
      );
    } finally {
      if (mounted && _downloadBusy) {
        setState(() => _downloadBusy = false);
      }
    }
  }

  Future<_DownloadStreamChoice?> _chooseDownloadStream(
    LegacyJsEpisode episode,
  ) async {
    final NormalizedStreamBundle bundle;
    try {
      bundle = await _resolveDownloadBundle(episode);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.tf('Stream resolution failed: {error}', <String, Object?>{
                'error': error,
              }),
            ),
          ),
        );
      }
      return null;
    }
    if (!mounted) return null;
    if (bundle.availableServers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.t('No streams available for this source.')),
        ),
      );
      return null;
    }

    final NormalizedStreamBundle? selected =
        await showModalBottomSheet<NormalizedStreamBundle>(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          barrierColor: Colors.black54,
          elevation: 0,
          showDragHandle: false,
          useSafeArea: false,
          clipBehavior: Clip.none,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.zero,
            side: BorderSide.none,
          ),
          builder: (BuildContext sheetContext) {
            return Material(
              type: MaterialType.transparency,
              color: Colors.transparent,
              shadowColor: Colors.transparent,
              surfaceTintColor: Colors.transparent,
              child: StreamReadySheet(
                bundle: bundle,
                actionLabel: context.t('Download'),
                actionIcon: Icons.download_rounded,
                onPlay: (NormalizedStreamBundle selected) {
                  Navigator.of(sheetContext).pop(selected);
                },
              ),
            );
          },
        );
    if (selected == null) return null;
    final DownloadStreamPreference preference = _downloadPreferenceFromBundle(
      selected,
    );
    NormalizedStreamBundle selectedForDownload = selected;
    final String selectedVoiceover = preference.voiceoverId.trim();
    if (selectedVoiceover.isNotEmpty &&
        selectedVoiceover != bundle.selectedVoiceOver?.id) {
      try {
        final NormalizedStreamBundle resolvedVoiceover =
            await _resolveDownloadBundle(episode, voiceover: selectedVoiceover);
        final NormalizedStreamBundle? matchedVoiceover =
            _bundleWithDownloadPreference(resolvedVoiceover, preference);
        if (matchedVoiceover == null) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  context.t('Selected stream is not downloadable.'),
                ),
              ),
            );
          }
          return null;
        }
        selectedForDownload = matchedVoiceover;
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                context.tf(
                  'Stream resolution failed: {error}',
                  <String, Object?>{'error': error},
                ),
              ),
            ),
          );
        }
        return null;
      }
    }
    if (!_isDownloadableSelection(selectedForDownload)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.t('Selected stream is not downloadable.')),
          ),
        );
      }
      return null;
    }
    return _DownloadStreamChoice(
      bundle: selectedForDownload,
      preference: preference,
    );
  }

  Future<NormalizedStreamBundle> _resolveDownloadBundle(
    LegacyJsEpisode episode, {
    String? voiceover,
  }) async {
    final LegacyJsInstalledAddon? addon = ref
        .read(legacyJsAddonsProvider)
        .byId(widget.source.addonId);
    if (addon == null) {
      throw const LegacyJsAddonException('Addon is no longer installed.');
    }
    final LegacyJsResolvedStreams streams = await ref
        .read(legacyJsRuntimeProvider)
        .extractStreams(
          addon: addon,
          episode: episode,
          voiceover: voiceover?.trim().isEmpty == true ? null : voiceover,
        );
    return parseLegacyJsStreamBundle(
      streams,
      streamType: addon.manifest.streamType,
    );
  }

  DownloadStreamPreference _downloadPreferenceFromBundle(
    NormalizedStreamBundle bundle,
  ) {
    return DownloadStreamPreference(
      serverId: bundle.selectedServer.id,
      serverTitle: bundle.selectedServer.title,
      qualityLabel: bundle.selectedQuality?.label ?? '',
      voiceoverId: bundle.selectedVoiceOver?.id ?? '',
      voiceoverLabel: bundle.selectedVoiceOver?.label ?? '',
    );
  }

  NormalizedStreamBundle? _bundleWithDownloadPreference(
    NormalizedStreamBundle bundle,
    DownloadStreamPreference preference,
  ) {
    final NormalizedServer? server = _preferredDownloadServer(
      bundle,
      preference,
    );
    if (server == null) return null;

    NormalizedStreamBundle selected = bundle.withServer(server);
    final String qualityLabel = preference.qualityLabel.trim().toLowerCase();
    if (qualityLabel.isNotEmpty) {
      for (final NormalizedQuality quality in server.qualities) {
        if (quality.label.trim().toLowerCase() == qualityLabel) {
          return selected.withQuality(quality);
        }
      }
      // The selected quality is a preference, not part of stream identity.
      // Keep the exact server/voiceover and let the downloader choose the
      // best remaining quality from that server.
      return selected;
    }
    return selected;
  }

  NormalizedServer? _preferredDownloadServer(
    NormalizedStreamBundle bundle,
    DownloadStreamPreference preference,
  ) {
    final String serverTitle = preference.serverTitle.trim().toLowerCase();
    if (serverTitle.isNotEmpty) {
      for (final NormalizedServer server in bundle.availableServers) {
        if (server.title.trim().toLowerCase() == serverTitle) return server;
      }
    }

    final String serverId = preference.serverId.trim();
    if (serverId.isNotEmpty) {
      for (final NormalizedServer server in bundle.availableServers) {
        if (server.id == serverId) return server;
      }
    }
    return null;
  }

  bool _isDownloadableSelection(NormalizedStreamBundle bundle) {
    final String url =
        bundle.selectedQuality?.streamUrl ?? bundle.selectedServer.streamUrl;
    final Uri? uri = Uri.tryParse(url.trim());
    return uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
  }

  void _showSkippedDownloadsWarning(List<LegacyJsEpisode> skipped) {
    final String labels = skipped
        .map((LegacyJsEpisode e) {
          return e.displayNumber.isNotEmpty
              ? '${context.t('Episode')} ${e.displayNumber}'
              : e.title;
        })
        .where((String label) => label.trim().isNotEmpty)
        .take(6)
        .join(', ');
    final String episodes = labels.isNotEmpty
        ? labels
        : skipped.length.toString();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          context.tf(
            'Skipped downloads: {episodes}. Choose a stream for them separately.',
            <String, Object?>{'episodes': episodes},
          ),
        ),
      ),
    );
  }
}

class _DownloadStreamChoice {
  const _DownloadStreamChoice({required this.bundle, required this.preference});

  final NormalizedStreamBundle bundle;
  final DownloadStreamPreference preference;
}

int? _animeAnilistId(MediaItem item) {
  if (item.type != MediaType.anime) return null;
  final int? direct = int.tryParse(item.externalIds['anilist'] ?? '');
  if (direct != null && direct > 0) return direct;
  final List<String> parts = item.id.split(':');
  if (parts.length == 2 && parts.first == 'anilist') {
    final int? id = int.tryParse(parts[1]);
    if (id != null && id > 0) return id;
  }
  return null;
}

String? _streamRequestKey(
  LegacyJsSearchResult? source,
  LegacyJsEpisode? episode,
) {
  if (source == null || episode == null) return null;
  return '${source.addonId}:${episode.season}:${episode.number}:'
      '${episode.href}';
}

LegacyJsEpisode _episodeForPlayback(
  LegacyJsEpisode episode,
  AnimeEpisodeMetadata? metadata,
  TmdbEpisodeMetadata? tmdbMetadata,
) {
  return episode.copyWith(
    metadataTitle:
        metadata?.fallbackTitle(episode.number) ?? tmdbMetadata?.title ?? '',
    metadataImage: metadata?.preferredImage ?? tmdbMetadata?.imageUrl ?? '',
    tvdbTitle: metadata?.tvdbTitle ?? '',
  );
}

// Stream resolving section

class _StreamResolvingSection extends ConsumerWidget {
  const _StreamResolvingSection({
    required this.source,
    required this.episode,
    required this.onResolved,
    required this.onError,
  });

  final LegacyJsSearchResult? source;
  final LegacyJsEpisode? episode;
  final void Function(String requestKey, NormalizedStreamBundle bundle)
  onResolved;
  final void Function(String requestKey, Object error) onError;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final LegacyJsSearchResult? src = source;
    if (src == null) {
      return const SizedBox.shrink();
    }

    final LegacyJsEpisode ep =
        episode ??
        LegacyJsEpisode(
          number: 1,
          href: src.href,
          title: '',
          image: '',
          description: '',
          duration: '',
        );

    final LegacyJsStreamRequest request = LegacyJsStreamRequest(
      addonId: src.addonId,
      episode: ep,
    );
    final String requestKey = _streamRequestKey(src, ep)!;

    final AsyncValue<NormalizedStreamBundle> bundleAsync = ref.watch(
      legacyJsStreamBundleProvider(request),
    );

    // A refresh carries the previous error/value until the new attempt ends.
    // Consuming it here would complete Retry with the stale result.
    bundleAsync.whenOrNull(
      skipLoadingOnRefresh: false,
      data: (NormalizedStreamBundle bundle) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => onResolved(requestKey, bundle),
        );
      },
      error: (Object error, _) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => onError(requestKey, error),
        );
      },
    );

    return _StreamResolvingStatus(
      isLoading: bundleAsync.isLoading,
      hasError: bundleAsync.hasError,
    );
  }
}

class _StreamResolvingStatus extends StatelessWidget {
  const _StreamResolvingStatus({
    required this.isLoading,
    required this.hasError,
  });

  final bool isLoading;
  final bool hasError;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Row(
        children: <Widget>[
          isLoading
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  hasError
                      ? Icons.error_outline_rounded
                      : Icons.check_circle_outline_rounded,
                  color: hasError ? AppColors.danger : AppColors.success,
                ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              isLoading
                  ? context.t('Resolving stream…')
                  : hasError
                  ? context.t('Stream resolution failed')
                  : context.t('Choose stream'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.12),
        borderRadius: AppRadius.all(AppRadius.lg),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.28)),
      ),
      child: Row(
        children: <Widget>[
          const Icon(Icons.error_outline_rounded, color: AppColors.danger),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: AppText(
              message,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          if (onRetry != null) ...<Widget>[
            const SizedBox(width: AppSpacing.md),
            TextButton(onPressed: onRetry, child: Text(context.t('Retry'))),
          ],
        ],
      ),
    );
  }
}

// Helpers

List<MediaSeason> _selectableSeasons(MediaItem item) {
  final List<MediaSeason> seasons = item.seasons.toList(growable: false);
  seasons.sort((MediaSeason a, MediaSeason b) {
    final int left = a.seasonNumber <= 0 ? 1 << 30 : a.seasonNumber;
    final int right = b.seasonNumber <= 0 ? 1 << 30 : b.seasonNumber;
    final int order = left.compareTo(right);
    if (order != 0) {
      return order;
    }
    return a.name.compareTo(b.name);
  });
  return seasons;
}

List<List<LegacyJsEpisode>> groupLegacyJsEpisodesBySeason(
  List<LegacyJsEpisode> episodes,
) {
  if (episodes.isEmpty) return const <List<LegacyJsEpisode>>[];
  final List<List<LegacyJsEpisode>> groups = <List<LegacyJsEpisode>>[];
  List<LegacyJsEpisode> current = <LegacyJsEpisode>[episodes.first];
  for (final LegacyJsEpisode episode in episodes.skip(1)) {
    final LegacyJsEpisode last = current.last;
    if (episode.number > 0 && last.number > 0 && episode.number < last.number) {
      groups.add(current);
      current = <LegacyJsEpisode>[episode];
    } else {
      current.add(episode);
    }
  }
  groups.add(current);
  return groups;
}

/// A set of episodes that belong to one season, tagged with the season number.
class LegacyJsSeasonGroup {
  const LegacyJsSeasonGroup({required this.season, required this.episodes});

  final int season;
  final List<LegacyJsEpisode> episodes;
}

/// Splits [episodes] into seasons. Prefers the addon's explicit per-episode
/// season numbers when it provides them (so the picker shows exactly the
/// addon's seasons and progress keys use the addon's season number); otherwise
/// falls back to the number-reset heuristic and numbers seasons sequentially.
List<LegacyJsSeasonGroup> groupLegacyJsEpisodesIntoSeasons(
  List<LegacyJsEpisode> episodes,
) {
  if (episodes.isEmpty) return const <LegacyJsSeasonGroup>[];

  if (episodes.any((LegacyJsEpisode e) => e.season > 0)) {
    final Map<int, List<LegacyJsEpisode>> bySeason =
        <int, List<LegacyJsEpisode>>{};
    for (final LegacyJsEpisode episode in episodes) {
      final int season = episode.season > 0 ? episode.season : 1;
      bySeason.putIfAbsent(season, () => <LegacyJsEpisode>[]).add(episode);
    }
    final List<int> seasons = bySeason.keys.toList()..sort();
    return <LegacyJsSeasonGroup>[
      for (final int season in seasons)
        LegacyJsSeasonGroup(season: season, episodes: bySeason[season]!),
    ];
  }

  final List<List<LegacyJsEpisode>> raw = groupLegacyJsEpisodesBySeason(
    episodes,
  );
  return <LegacyJsSeasonGroup>[
    for (int i = 0; i < raw.length; i += 1)
      LegacyJsSeasonGroup(season: i + 1, episodes: raw[i]),
  ];
}

List<LegacyJsEpisode> _sourceSeasonEpisodes(
  List<LegacyJsEpisode> episodes,
  int seasonNumber,
  bool useSourceSeasonGroups,
) {
  if (!useSourceSeasonGroups) return episodes;
  final List<LegacyJsSeasonGroup> groups = groupLegacyJsEpisodesIntoSeasons(
    episodes,
  );
  if (groups.length <= 1) return episodes;
  for (final LegacyJsSeasonGroup group in groups) {
    if (group.season == seasonNumber) return group.episodes;
  }
  return groups.first.episodes;
}

bool _usesSourceSeasonFlow(MediaItem? item) {
  if (item == null || item.type == MediaType.movie) return false;
  if (item.id.startsWith('tmdb:')) return true;
  return item.sourceProvider.trim().toLowerCase() == 'tmdb';
}

String _sourceSeasonLabel(
  BuildContext context,
  MediaItem item,
  int seasonNumber,
) {
  final MediaSeason? season = _seasonByNumber(item, seasonNumber);
  if (season != null) {
    return _seasonPickerLabel(context, season);
  }
  return '${context.t('Season')} $seasonNumber';
}

String _sourceSeasonPosterUrl(MediaItem item, int seasonNumber) {
  final MediaSeason? season = _seasonByNumber(item, seasonNumber);
  final String seasonPoster = season?.posterUrl.trim() ?? '';
  if (seasonPoster.isNotEmpty) return seasonPoster;
  return item.posterUrl;
}

MediaSeason? _seasonByNumber(MediaItem item, int seasonNumber) {
  for (final MediaSeason season in item.seasons) {
    if (season.seasonNumber == seasonNumber) return season;
  }
  return null;
}

bool _sourceSeasonWatched({
  required Set<String> watchedSet,
  required LocalLibraryController libraryNotifier,
  required MediaItem item,
  required LegacyJsSearchResult source,
  required int seasonNumber,
  required List<LegacyJsEpisode> episodes,
  required WidgetRef ref,
}) {
  final List<LegacyJsEpisode> numbered = episodes
      .where((LegacyJsEpisode episode) => episode.number >= 1)
      .toList(growable: false);
  final List<LegacyJsEpisode> check = numbered.isEmpty ? episodes : numbered;
  if (check.isEmpty) return false;
  for (final LegacyJsEpisode episode in check) {
    if (!_sourceEpisodeWatched(
      watchedSet: watchedSet,
      libraryNotifier: libraryNotifier,
      item: item,
      source: source,
      seasonNumber: seasonNumber,
      episode: episode,
      ref: ref,
    )) {
      return false;
    }
  }
  return true;
}

bool _sourceEpisodeWatched({
  required Set<String> watchedSet,
  required LocalLibraryController libraryNotifier,
  required MediaItem item,
  required LegacyJsSearchResult source,
  required int seasonNumber,
  required LegacyJsEpisode episode,
  required WidgetRef ref,
}) {
  final checkpoints = currentEpisodeCheckpoints(
    ref.watch(mediaEpisodeProgressProvider(item.id)),
  );
  final progress = _sourceEpisodeProgress(
    checkpoints: checkpoints,
    library: libraryNotifier,
    item: item,
    source: source,
    season: seasonNumber,
    episode: episode,
  );
  if (progress != null) return progress.isWatched;
  final String watchedKey = ref
      .read(legacyJsEpisodeProgressProvider.notifier)
      .keyFor(mediaId: item.id, result: source, episode: episode);
  return watchedSet.contains(watchedKey);
}

EpisodeProgress? _sourceEpisodeProgress({
  required Map<(int, double), EpisodeProgress> checkpoints,
  required LocalLibraryController library,
  required MediaItem item,
  required LegacyJsSearchResult source,
  required int season,
  required LegacyJsEpisode episode,
}) {
  final legacyId = legacyJsEpisodeProgressMediaId(
    addonId: source.addonId,
    episodeHref: episode.href,
  );
  return sharedEpisodeProgress(
    checkpoints: checkpoints,
    season: season,
    episode: episode.number,
    compatible: library.episodeProgress(item.id, season, episode.number),
    legacySource: legacyId == null
        ? null
        : library.episodeProgress(legacyId, season, episode.number),
  );
}

int? _tmdbId(MediaItem item) {
  final int? external = int.tryParse(item.externalIds['tmdb'] ?? '');
  if (external != null && external > 0) return external;
  final List<String> parts = item.id.split(':');
  if (parts.length >= 3 && parts.first == 'tmdb') {
    final int? id = int.tryParse(parts[2]);
    if (id != null && id > 0) return id;
  }
  return null;
}

String _seasonPickerLabel(BuildContext context, MediaSeason season) {
  final String cleaned = _cleanSeasonName(season.name);
  if (cleaned.isNotEmpty) {
    return cleaned;
  }
  if (season.isSpecials) {
    return context.t('Specials');
  }
  return '${context.t('Season')} ${season.seasonNumber}';
}

String _cleanSeasonName(String value) {
  return value
      .trim()
      .replaceFirst(
        RegExp(
          r'^(?:Season\s+\d+|S\d+|Movie|Specials?|OVA|ONA)\s*[·:–—-]\s*',
          caseSensitive: false,
        ),
        '',
      )
      .trim();
}

bool _needsSeasonDetails(MediaItem item) {
  return item.type != MediaType.movie && item.seasons.isEmpty;
}

String _seasonDebugSummary(List<MediaSeason> seasons) {
  if (seasons.isEmpty) return '<empty>';
  return seasons
      .map(
        (MediaSeason s) =>
            '${s.seasonNumber}:${s.name.isEmpty ? '<blank>' : s.name}'
            ':episodes=${s.episodeCount}:poster=${s.posterUrl.isNotEmpty}',
      )
      .join(', ');
}

MediaItem _seasonSearchItem(MediaItem item, WatchSession session) {
  if (item.type == MediaType.movie) {
    return item;
  }
  final int seasonNumber = session.seasonNumber;
  if (seasonNumber <= 1) {
    return item;
  }
  MediaSeason? season;
  for (final MediaSeason s in item.seasons) {
    if (s.seasonNumber == seasonNumber) {
      season = s;
      break;
    }
  }
  final String seasonName = season?.name.trim() ?? '';
  final String originalSeasonName = season?.originalName.trim() ?? '';
  final List<String> seasonAliases = season == null
      ? const <String>[]
      : _uniqueSeasonSearchAliases(season);
  return MediaItem(
    id: item.id,
    title: item.title,
    originalTitle: item.originalTitle,
    overview: season != null && season.overview.isNotEmpty
        ? season.overview
        : item.overview,
    type: item.type,
    year: item.year,
    posterUrl: season != null && season.posterUrl.isNotEmpty
        ? season.posterUrl
        : item.posterUrl,
    backdropUrl: item.backdropUrl,
    rating: item.rating,
    genres: item.genres,
    sourceProvider: item.sourceProvider,
    externalIds: <String, String>{
      ...item.externalIds,
      if (season != null) ...season.externalIds,
      LegacyJsNames.seasonNumber: seasonNumber.toString(),
      if (seasonName.isNotEmpty) ...{
        LegacyJsNames.seasonName: seasonName,
        // Full season title used as the primary source-search query.
        // Sources index seasons by their real name ("JJK: Shibuya Incident",
        // "AoT: The Final Season"), not by synthetic "Series Season 2" strings.
        LegacyJsNames.seasonFullTitle: _fullSeasonTitle(item.title, seasonName),
      },
      if (originalSeasonName.isNotEmpty)
        LegacyJsNames.seasonOriginalName: originalSeasonName,
      if (seasonAliases.isNotEmpty)
        LegacyJsNames.seasonAliases: seasonAliases.join('\n'),
    },
    runtimeMinutes: item.runtimeMinutes,
    episodeCount: season?.episodeCount ?? item.episodeCount,
    seasons: item.seasons,
    statusLabel: item.statusLabel,
    aliases: item.aliases,
    originalLanguage: item.originalLanguage,
  );
}

MediaItem _playerRouteItem(MediaItem item, WatchSession session) {
  final MediaItem base = _seasonSearchItem(item, session);
  final Map<String, String> externalIds = <String, String>{
    ...base.externalIds,
    'mirushin_metadata_title': base.title,
    'mirushin_metadata_original_title': base.originalTitle,
    if (item.episodeCount != null && item.episodeCount! > 0)
      'mirushin_total_episode_count': item.episodeCount!.toString(),
  };
  final String sourceTitle = session.source?.title.trim() ?? '';
  return MediaItem(
    id: base.id,
    title: sourceTitle.isEmpty ? base.title : sourceTitle,
    originalTitle: base.originalTitle,
    overview: base.overview,
    type: base.type,
    year: base.year,
    posterUrl: base.posterUrl,
    backdropUrl: base.backdropUrl,
    rating: base.rating,
    genres: base.genres,
    sourceProvider: base.sourceProvider,
    externalIds: externalIds,
    runtimeMinutes: base.runtimeMinutes,
    episodeCount: item.episodeCount,
    seasons: base.seasons,
    statusLabel: base.statusLabel,
    aliases: base.aliases,
    originalLanguage: base.originalLanguage,
  );
}

/// Returns a display-only MediaItem reflecting the selected season's poster,
/// overview, and full title. This is used only for the hero; source search continues
/// to use [_seasonSearchItem].
MediaItem _heroDisplayItem(MediaItem item, WatchSession? session) {
  if (session == null || session.step == WatchStep.pickSeason) return item;
  if (item.type == MediaType.movie) return item;
  if (item.sourceProvider == 'AniList') return item;
  final int seasonNumber = session.seasonNumber;
  MediaSeason? season;
  for (final MediaSeason s in item.seasons) {
    if (s.seasonNumber == seasonNumber) {
      season = s;
      break;
    }
  }
  if (season == null) return item;
  final String seasonName = season.name.trim();
  // Only replace the title when the season has a real distinctive name.
  // Synthetic fallbacks like "Season 1", "Season 2", "Specials" are not
  // meaningful titles. Appending them to the series name would be
  // misleading (e.g. "Rascal Does Not Dream: Season 1").
  final bool hasRealName =
      seasonName.isNotEmpty &&
      !RegExp(r'^(Season\s+\d+|Specials?)$').hasMatch(seasonName);
  final String displayTitle = hasRealName
      ? _fullSeasonTitle(item.title, seasonName)
      : item.title;
  return MediaItem(
    id: item.id,
    title: displayTitle,
    originalTitle: item.originalTitle,
    overview: season.overview.isNotEmpty ? season.overview : item.overview,
    type: item.type,
    year: item.year,
    posterUrl: season.posterUrl.isNotEmpty ? season.posterUrl : item.posterUrl,
    backdropUrl: item.backdropUrl,
    rating: item.rating,
    genres: item.genres,
    sourceProvider: item.sourceProvider,
    externalIds: item.externalIds,
    runtimeMinutes: item.runtimeMinutes,
    episodeCount: season.episodeCount > 0
        ? season.episodeCount
        : item.episodeCount,
    seasons: item.seasons,
    statusLabel: item.statusLabel,
    aliases: item.aliases,
    originalLanguage: item.originalLanguage,
  );
}

bool _containsJapaneseScript(String text) => text.runes.any(
  (int r) => (r >= 0x3040 && r <= 0x30FF) || (r >= 0x3400 && r <= 0x9FFF),
);

/// Returns the canonical full title for a season.
///
/// If [seasonName] already contains [seriesTitle] (e.g. "Sword Art Online:
/// Alicization"), returns [seasonName] unchanged. If the titles are in
/// different scripts (e.g. English series + Japanese season name), returns
/// [seasonName] alone rather than producing a garbled mixed-script title.
/// Otherwise returns "[seriesTitle]: [seasonName]".
String _fullSeasonTitle(String seriesTitle, String seasonName) {
  if (seasonName.isEmpty) return seriesTitle;
  final String seriesLower = seriesTitle.toLowerCase().trim();
  if (seriesLower.isNotEmpty &&
      seasonName.toLowerCase().trim().contains(seriesLower)) {
    return seasonName;
  }
  // Different scripts -> don't combine (e.g. "Rascal: 青春ブタ野郎は..." is wrong).
  if (_containsJapaneseScript(seasonName) !=
      _containsJapaneseScript(seriesTitle)) {
    return seasonName;
  }
  return '$seriesTitle: $seasonName';
}

List<String> _uniqueSeasonSearchAliases(MediaSeason season) {
  final List<String> aliases = <String>[
    if (season.originalName.trim().isNotEmpty) season.originalName.trim(),
    ...season.aliases,
  ];
  final List<String> result = <String>[];
  final Set<String> seen = <String>{season.name.trim().toLowerCase()};
  for (final String alias in aliases) {
    final String trimmed = alias.trim();
    if (trimmed.isEmpty) continue;
    if (seen.add(trimmed.toLowerCase())) result.add(trimmed);
  }
  return result;
}
