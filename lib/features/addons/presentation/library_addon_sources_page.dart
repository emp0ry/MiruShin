import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/widgets/section_header.dart';
import '../../../shared/models/media_item.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../downloads/application/downloads_provider.dart';
import '../../library/application/episode_progress_provider.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../metadata/domain/tmdb_media_identity.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../../mirushin_id/application/portable_journal.dart';
import '../../player/application/player_host.dart';
import '../../player/domain/player_models.dart';
import '../../player/presentation/player_host_layer.dart';
import '../../settings/application/settings_state.dart';
import '../../watch/application/episode_resume.dart';
import '../../watch/application/resume_choice.dart';
import '../../watch/presentation/watch_episode_tile.dart';
import '../application/addon_capabilities.dart';
import '../application/addon_display_priority.dart';
import '../application/addon_playback.dart';
import '../application/legacy_addon_access.dart';
import '../application/legacy_js_addons_provider.dart';
import '../application/library_addon_identity.dart';
import '../application/universal_addons.dart';
import '../data/addon_media_session.dart';
import '../data/addon_transport.dart';
import '../domain/legacy_js_models.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import '../protocol/torrent_source.dart';
import 'addon_catalog_page.dart';
import 'legacy_js_reader_page.dart' show canBrowseLegacyJsReader;
import 'network_source_row.dart';
import 'stream_ready_sheet.dart';
import 'torrent_playback_consent.dart';

List<NetworkAddon> compatibleLibraryVideoAddons(
  MediaItem item,
  List<NetworkAddon> addons, {
  required AddonContentPolicy policy,
}) {
  if (isReadingMedia(item) || !addonMediaPlaybackAvailable) return const [];
  final identity = LibraryAddonIdentity(item, const {});
  return [
    for (final addon in addons)
      if (addon.enabled &&
          identity.streamTypes.any(addon.canStream) &&
          policy.allowsTransport([addon.rating]))
        addon,
  ];
}

/// Installed addons that can search for [item]. [legacyType] is the catalog
/// type a Legacy JS module must support.
({
  List<NetworkAddon> network,
  List<LegacyJsInstalledAddon> legacy,
  bool loading,
})
watchLibraryVideoAddons(
  WidgetRef ref,
  MediaItem item, {
  required MediaType legacyType,
}) {
  final installed = ref.watch(universalAddonsProvider);
  final legacy = ref.watch(legacyJsAddonsProvider);
  final consent = ref.watch(legacyAddonAccessProvider);
  return (
    network: compatibleLibraryVideoAddons(
      item,
      installed.value ?? const [],
      policy: AddonContentPolicy.fromPolicy(
        ref.watch(metadataContentPolicyProvider),
      ),
    ),
    legacy: [
      for (final addon in legacy.enabledOrdered)
        if (consent.value?.allows(addon.id) == true &&
            legacyVideoTypes(addon.manifest).contains(legacyType.name))
          addon,
    ],
    loading:
        installed.isLoading ||
        consent.isLoading ||
        (consent.value?.enabled == true && legacy.loading),
  );
}

/// Whether a reader addon is installed for library titles. Null while loading.
bool? watchHasReadingAddons(WidgetRef ref) {
  final content = ref.watch(metadataContentPolicyProvider);
  final policy = AddonContentPolicy.fromPolicy(content);
  final installed = ref.watch(universalAddonsProvider);
  final legacy = ref.watch(legacyJsAddonsProvider);
  final consent = ref.watch(legacyAddonAccessProvider);
  if ((installed.value ?? const <NetworkAddon>[]).any(
        (addon) =>
            addon.readingTypes.any(addon.canRead) &&
            policy.allowsTransport([addon.rating]),
      ) ||
      legacy.enabledOrdered.any(
        (addon) =>
            consent.value?.allows(addon.id) == true &&
            canBrowseLegacyJsReader(addon, content),
      )) {
    return true;
  }
  return installed.isLoading ||
          consent.isLoading ||
          (consent.value?.enabled == true && legacy.loading)
      ? null
      : false;
}

Future<void> showClassifiedLibraryVideoSources(
  BuildContext context,
  MediaItem item,
) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute(builder: (_) => _ClassifiedVideoSources(item: item)),
  );
}

class _ClassifiedVideoSources extends ConsumerStatefulWidget {
  const _ClassifiedVideoSources({required this.item});

  final MediaItem item;

  @override
  ConsumerState<_ClassifiedVideoSources> createState() =>
      _ClassifiedVideoSourcesState();
}

class _ClassifiedVideoSourcesState
    extends ConsumerState<_ClassifiedVideoSources> {
  String? _addonKey;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final policy = ref.watch(metadataContentPolicyProvider);
    final installed = ref.watch(universalAddonsProvider);
    final enabled = policy.allowsClassifiedUserVideo(item);
    final addons = enabled
        ? compatibleLibraryVideoAddons(
            item,
            installed.value ?? const [],
            policy: AddonContentPolicy.fromPolicy(policy),
          )
        : <NetworkAddon>[];
    final selected = addons.any((addon) => addon.key == _addonKey)
        ? _addonKey
        : null;
    return Scaffold(
      appBar: AppBar(title: Text(context.t(policy.forDisplay(item).title))),
      body: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: selected != null
            ? LibraryAddonEpisodePicker(
                key: ValueKey(selected),
                item: item,
                source: LibraryVideoSource(selected),
                initialSeason: 1,
              )
            : ListView(
                children: [
                  if (!enabled || addons.isEmpty)
                    Text(
                      context.t(
                        enabled
                            ? 'No compatible video addons installed.'
                            : 'This episode is restricted by your edition’s content policy.',
                      ),
                    ),
                  for (final addon in addons)
                    ListTile(
                      title: Text(addon.manifest.name),
                      onTap: () => setState(() => _addonKey = addon.key),
                    ),
                ],
              ),
      ),
    );
  }
}

/// A null addon key selects streams from compatible sources in priority order.
class LibraryVideoSource {
  const LibraryVideoSource(this.addonKey, {this.match, this.resume});
  final NetworkTitle? match;
  final String? addonKey;

  /// Accepted by the user: its episode opens as soon as the list is ready.
  final ResumeOffer? resume;
}

class LibraryAddonEpisodePicker extends ConsumerStatefulWidget {
  const LibraryAddonEpisodePicker({
    super.key,
    required this.item,
    required this.source,
    required this.initialSeason,
    this.onContinueChanged,
  });

  final MediaItem item;
  final LibraryVideoSource source;
  final int initialSeason;
  final void Function(int? episode, VoidCallback? play)? onContinueChanged;

  @override
  ConsumerState<LibraryAddonEpisodePicker> createState() =>
      _LibraryAddonEpisodePickerState();
}

class _LibraryAddonEpisodePickerState
    extends ConsumerState<LibraryAddonEpisodePicker> {
  late int _season = widget.initialSeason;
  int _page = 0;
  static const _pageSize = 40;
  AddonCancellation? _cancellation;
  String? _error;
  bool _downloadMode = false;
  VoidCallback? _playContinue;
  int? _continueNumber;
  late ResumeOffer? _resume = widget.source.resume;

  void _updateContinue(int? episode, VoidCallback? play) {
    _playContinue = play;
    if (_continueNumber == episode) return;
    _continueNumber = episode;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _continueNumber == episode) {
        widget.onContinueChanged?.call(
          episode,
          episode == null ? null : () => _playContinue?.call(),
        );
      }
    });
  }

  @override
  void dispose() {
    _cancellation?.cancel();
    super.dispose();
  }

  Future<void> _play(
    LibraryAddonIdentity identity,
    int episode,
    int season,
    Map<int, List<int>> groups,
    String Function(int season, int episode) episodeTitle, {
    bool download = false,
    ResumeChoice? resume,
  }) async {
    _resume = null;
    final MediaItem item = widget.item;
    final LibraryVideoSource source = widget.source;
    Object tagOf(int season, int number) =>
        ('library', source.addonKey, item.id, season, number);
    final PlayerHost host = ref.read(playerHostProvider.notifier);
    if (!download && host.show(tagOf(season, episode))) return;
    final policy = ref.read(metadataContentPolicyProvider);
    final classified =
        !policy.allowsSources(widget.item) &&
        policy.allowsClassifiedUserVideo(widget.item) &&
        widget.source.addonKey != null;
    if (_cancellation != null ||
        (!classified && !policy.allowsSources(widget.item))) {
      return;
    }
    final AddonCancellation cancellation = AddonCancellation();
    setState(() {
      _cancellation?.cancel();
      _cancellation = cancellation;
      _error = null;
    });
    final protocol = ref.read(addonProtocolProvider);
    final AddonMedia media = AddonMedia({
      'id': widget.item.id,
      'type': identity.videoType,
      'name': widget.item.title,
    }, expectedType: identity.videoType);
    final episodes = [
      if (!identity.movie)
        for (final group in groups.entries)
          for (final number in group.value)
            AddonEpisode(
              'library:${group.key}:$number',
              episodeTitle(group.key, number),
              group.key,
              number,
              const {},
            ),
    ];
    var selected = episodes.firstWhere(
      (entry) => entry.season == season && entry.number == episode,
      orElse: () => AddonEpisode(
        'library:$season:$episode',
        widget.item.title,
        season,
        episode,
        const {},
      ),
    );
    var fullscreen = false;
    // The page can be closed while the small player goes on to an episode.
    final container = ProviderScope.containerOf(context, listen: false);
    PlayerHandoff? handoff;
    PlayerNextEpisodeResult? playing;
    try {
      Future<TorrentCompanion?>? torrent;
      while ((mounted || handoff != null) && !cancellation.isCancelled) {
        final addons =
            container.read(universalAddonsProvider).value ??
            const <NetworkAddon>[];
        final ordered = orderAddonEntries({
          for (final addon in addons) 'network:${addon.key}': addon,
        }, container.read(addonDisplayPriorityProvider).value ?? const []);
        final hint = source.addonKey == null && !download
            ? container
                  .read(mirushinIdProvider)
                  ?.preferredSource(resumeKey(item.type, item.externalIds))
            : null;
        final result =
            await AddonPlayback(
              protocol,
              preferInstalledSource(ordered, hint),
              cancellation,
              policy: container.read(metadataContentPolicyProvider),
              initializeTorrent: download
                  ? null
                  : () => torrent ??= mounted
                        ? authorizeTorrentPlayback(context, ref)
                        : Future.value(),
            ).resolve(
              null,
              media,
              selected,
              libraryItem: item,
              videoIds: identity.videoIds(selected.season, selected.number),
              streamTypes: identity.streamTypes,
              preferredAddonKey: source.addonKey,
              libraryEpisodes: episodes,
            );
        final MediaPlaybackItem? found = result.item;
        if (handoff != null) {
          // Nobody is asked here: the stream most like the last one goes on.
          final next = found?.startingWith(
            similarServer(found.servers, playing?.serverTitle) ??
                found.servers.first,
          );
          if (next == null ||
              cancellation.isCancelled ||
              !next.allowedBy(container.read(metadataContentPolicyProvider))) {
            return;
          }
          if (host.isWaiting(handoff)) {
            _remember(
              container,
              item,
              source,
              next.servers.first,
              selected,
              ordered,
            );
          }
          final given = handoff;
          final Object? wish = await host.open(
            DirectPlayerRouteArgs(item: next, startInFullscreen: fullscreen),
            tag: tagOf(selected.season, selected.number),
            handoff: given,
          );
          handoff = playerHandoffOf(wish);
          final AddonEpisode? following = _following(episodes, selected, wish);
          if (following == null || handoff == null) {
            host.abandon(handoff);
            return;
          }
          selected = following;
          fullscreen = playerStartsFullscreen(wish);
          playing = wish is PlayerNextEpisodeResult ? wish : playing;
          continue;
        }
        if (!mounted || cancellation.isCancelled) return;
        if (found == null && !download && result.external.isNotEmpty) {
          await showDialog<void>(
            context: context,
            builder: (dialog) => SimpleDialog(
              title: Text(dialog.t('Open external stream')),
              children: [
                for (final url in result.external.toSet())
                  SimpleDialogOption(
                    onPressed: () async {
                      final active = ref.read(metadataContentPolicyProvider);
                      if ((!active.allowsSources(widget.item) &&
                              !(widget.source.addonKey != null &&
                                  active.allowsClassifiedUserVideo(
                                    widget.item,
                                  ))) ||
                          cancellation.isCancelled) {
                        return;
                      }
                      if (await launchUrl(
                            url,
                            mode: LaunchMode.externalApplication,
                          ) &&
                          dialog.mounted) {
                        Navigator.pop(dialog);
                      }
                    },
                    child: Text(url.host),
                  ),
              ],
            ),
          );
          return;
        }
        if (found == null) {
          setState(
            () => _error = result.unsupported > 0
                ? context.t(
                    kIsWeb
                        ? 'The browser needs a direct MP4 with CORS and no addon headers.'
                        : 'The addon returned stream types this build cannot play.',
                  )
                : context.t(
                    result.compatibleSources == 0
                        ? 'The selected sources do not support this title’s video IDs.'
                        : result.failedSources > 0
                        ? 'Some sources could not be reached. Try again or choose another source.'
                        : 'No enabled addon returned a playable stream for this episode.',
                  ),
          );
          return;
        }
        if (download) {
          await _download(found);
          return;
        }
        final resumed = resume == null
            ? null
            : resumedServer(found.servers, resume);
        resume = null;
        final chosen = resumed != null
            ? found.startingWith(resumed)
            : await chooseAddonStream(context, found);
        if (chosen == null ||
            !mounted ||
            cancellation.isCancelled ||
            !chosen.allowedBy(ref.read(metadataContentPolicyProvider))) {
          return;
        }
        _remember(
          container,
          item,
          source,
          chosen.servers.first,
          selected,
          ordered,
        );
        // From here the page is free: another episode can be picked while the
        // player is small, and closing the page does not end the stream.
        setState(() => _cancellation = null);
        final Object? next = await openPlayer(
          context,
          DirectPlayerRouteArgs(item: chosen, startInFullscreen: fullscreen),
          tag: tagOf(selected.season, selected.number),
        );
        handoff = playerHandoffOf(next);
        final AddonEpisode? following = _following(episodes, selected, next);
        if (following == null) {
          host.abandon(handoff);
          return;
        }
        selected = following;
        fullscreen = playerStartsFullscreen(next);
        playing = next is PlayerNextEpisodeResult ? next : null;
        if (handoff == null) {
          if (!mounted || _cancellation != null) return;
          setState(() => _cancellation = cancellation);
        }
      }
    } on AddonException catch (error) {
      if (mounted && !cancellation.isCancelled) {
        setState(() => _error = context.l10n.message(error.message));
      }
    } on Object {
      if (mounted && !cancellation.isCancelled) {
        setState(
          () => _error = context.t(
            download
                ? 'Could not queue this download.'
                : 'Could not open this episode.',
          ),
        );
      }
    } finally {
      host.abandon(handoff, failed: true);
      if (mounted && identical(_cancellation, cancellation)) {
        setState(() => _cancellation = null);
      }
    }
  }

  /// The episode the player asked for, by name or as the next one.
  AddonEpisode? _following(
    List<AddonEpisode> episodes,
    AddonEpisode played,
    Object? wish,
  ) {
    switch (wish) {
      case PlayerEpisodeSelectionResult():
        return episodes
            .where((entry) => entry.selectionId == wish.episodeHref)
            .firstOrNull;
      case PlayerNextEpisodeResult():
        final int index = episodes.indexOf(played);
        return index < 0 || index + 1 >= episodes.length
            ? null
            : episodes[index + 1];
      default:
        return null;
    }
  }

  void _remember(
    ProviderContainer container,
    MediaItem item,
    LibraryVideoSource source,
    MediaServer server,
    AddonEpisode episode,
    List<NetworkAddon> addons,
  ) {
    // An automatic choice has to name the addon it ended up with.
    final addon = addons
        .where(
          (addon) => source.addonKey == null
              ? addon.sourceHint == server.portableSourceHint &&
                    streamText(addon.manifest.name) == server.sourceName
              : addon.key == source.addonKey,
        )
        .singleOrNull;
    if (addon == null) return;
    container
        .read(resumeChoicesProvider)
        .save(
          item.type,
          item.id,
          ResumeChoice(
            addon: addon.key,
            addonName: server.sourceName,
            season: episode.season,
            number: episode.number.toDouble(),
            stream: server.name,
          ),
          ids: item.externalIds,
        )
        .ignore();
  }

  Future<void> _download(MediaPlaybackItem item) async {
    final sources = item.servers
        .where((server) => server.addonDownload != null)
        .toList();
    if (sources.isEmpty) {
      setState(
        () => _error = context.t(
          'No enabled addon returned a downloadable stream for this episode.',
        ),
      );
      return;
    }
    final server = await showModalBottomSheet<MediaServer>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final source in sources)
              ListTile(
                leading: const Icon(Icons.download_outlined),
                title: Text(source.name),
                onTap: () => Navigator.of(sheet).pop(source),
              ),
          ],
        ),
      ),
    );
    if (!mounted || server == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final queued = await ref
        .read(downloadsProvider.notifier)
        .enqueueAddon(item, server);
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          context.t(
            queued
                ? 'Added to Downloads'
                : 'This source is already in Downloads.',
          ),
        ),
      ),
    );
  }

  String _episodeRange(List<int> episodes, int page) {
    final start = episodes[page * _pageSize];
    final end =
        episodes[((page + 1) * _pageSize - 1).clamp(0, episodes.length - 1)];
    return start == end ? '$start' : '$start–$end';
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(managedTorrentEngineProvider);
    final policy = ref.watch(metadataContentPolicyProvider);
    final classified = policy.requiresSelectedSource(widget.item);
    final identity = ref.watch(
      libraryAddonIdentityProvider(LibraryAddonTitle(widget.item)),
    );
    final resolved = identity.value;
    final fallback = LibraryAddonIdentity(
      widget.item,
      establishedAddonIds(widget.item),
    );
    final verified = resolved ?? fallback;
    final settings = ref.watch(settingsProvider);
    final useTrackerProgress =
        ref.watch(catalogModeProvider) == CatalogMode.anilist;
    final installed = ref.watch(universalAddonsProvider);
    final addons = compatibleLibraryVideoAddons(
      widget.item,
      installed.value ?? const [],
      policy: AddonContentPolicy.fromPolicy(policy),
    );
    final selected = addons
        .where((addon) => addon.key == widget.source.addonKey)
        .firstOrNull;
    if (widget.source.match case final match?) {
      if (selected == null || !match.availableFrom(selected) || classified) {
        return Text(context.t('No compatible video addons installed.'));
      }
      return SizedBox(
        height: MediaQuery.sizeOf(context).height * .62,
        child: AddonTitlePage(
          addon: selected,
          preview: match.media,
          extended: match.extended,
          embedded: true,
          watchItem: widget.item,
          resume: _resume,
        ),
      );
    }
    final busy = _cancellation != null;

    final initial = libraryAddonEpisodeNumbers(widget.item);
    final anilistId = int.tryParse(
      establishedAddonIds(widget.item)['anilist'] ?? '',
    );
    final language = watchEpisodeMetadataLanguage(settings);
    final episodeMetadata =
        !classified &&
            widget.item.type == MediaType.anime &&
            !verified.movie &&
            anilistId != null
        ? ref.watch(
            animeEpisodeMetadataProvider(
              AnimeEpisodeMetadataRequest(
                anilistId: anilistId,
                languageCode: language,
              ),
            ),
          )
        : null;
    final animeDetails = episodeMetadata?.asData?.value;
    final groups = initial.isEmpty && animeDetails != null
        ? libraryAddonEpisodeNumbers(
            widget.item,
            animeMetadataNumbers: animeDetails.episodes.keys,
          )
        : initial;
    final season = groups.containsKey(_season)
        ? _season
        : groups.keys.firstOrNull ?? 1;
    final episodes = groups[season] ?? const <int>[];
    final page = _page.clamp(
      0,
      episodes.isEmpty ? 0 : (episodes.length - 1) ~/ _pageSize,
    );
    final checkpoints = currentEpisodeCheckpoints(
      ref.watch(mediaEpisodeProgressProvider(widget.item.id)),
    );
    final tmdbIdentity = TmdbMediaIdentity.fromMediaItem(widget.item);
    final tmdbDetails =
        !classified &&
            widget.item.type == MediaType.series &&
            tmdbIdentity != null &&
            season > 0
        ? ref
              .watch(
                tmdbSeasonEpisodeMetadataProvider(
                  TmdbSeasonEpisodeMetadataRequest(
                    tmdbId: tmdbIdentity.id,
                    seasonNumber: season,
                  ),
                ),
              )
              .asData
              ?.value
        : null;
    LegacyJsEpisode episodeRow(int number) => LegacyJsEpisode(
      number: number.toDouble(),
      href: 'library:$season:$number',
      title: '',
      image: '',
      description: '',
      duration: '',
    );
    String titleFor(int group, int number) {
      final title = watchEpisodeCardTitle(
        episodeRow(number),
        group == 1 ? animeDetails?.forNumber(number.toDouble()) : null,
        group == season ? tmdbDetails?.forNumber(number.toDouble()) : null,
      );
      return title.isNotEmpty
          ? title
          : context.tf('Episode {episode}', {'episode': number});
    }

    final watchedThrough = watchWatchedEpisodeThrough(
      trackerProgress: watchTrackerEpisodeProgress(
        ref: ref,
        useTrackerProgress:
            useTrackerProgress && widget.item.type == MediaType.anime,
        item: widget.item,
      ).progress,
      checkpoints: checkpoints,
      season: season,
    );
    final next = watchContinueEpisode(
      watchedThrough,
      episodes.map((episode) => episode.toDouble()),
    )?.toInt();
    final partial =
        checkpoints.entries
            .where(
              (entry) =>
                  entry.key.$1 == season &&
                  entry.key.$2 > watchedThrough &&
                  episodes.contains(entry.key.$2) &&
                  entry.value.positionSeconds > 0 &&
                  !entry.value.isWatched,
            )
            .toList()
          ..sort(
            (left, right) =>
                right.value.updatedAt.compareTo(left.value.updatedAt),
          );
    final cloudPoint = ref
        .read(mirushinIdProvider)
        ?.resumePoint(resumeKey(widget.item.type, widget.item.externalIds));
    final continueEpisode =
        cloudPoint != null &&
            cloudPoint.season == season &&
            episodes.contains(cloudPoint.part)
        ? cloudPoint.part.toInt()
        : next ?? partial.firstOrNull?.key.$2.toInt();

    final ids = verified.videoIds(season, episodes.firstOrNull ?? 1);
    final selectedAddons = selected == null
        ? (widget.source.addonKey == null ? addons : const <NetworkAddon>[])
        : [selected];
    final compatible = selectedAddons.any(
      (addon) => verified.streamTypes.any(
        (type) =>
            addon.canStream(type) &&
            ids.any((id) => addon.manifest.supports('stream', type, id)),
      ),
    );
    final canPlay = !identity.isLoading && !installed.isLoading && compatible;
    final message = selectedAddons.isEmpty
        ? 'No compatible video addons installed.'
        : ids.isEmpty
        ? 'No verified network addon ID for this title.'
        : !compatible
        ? 'The selected sources do not support this title’s video IDs.'
        : null;
    void play(int episode) => _play(
      verified,
      episode,
      season,
      groups,
      titleFor,
      download: _downloadMode,
    );
    _updateContinue(
      canPlay && !_downloadMode && !busy ? continueEpisode : null,
      continueEpisode == null ? null : () => play(continueEpisode),
    );
    if (_resume case final offer?
        when canPlay && !busy && episodeMetadata?.isLoading != true) {
      _resume = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _play(
          verified,
          offer.number.round(),
          offer.choice.season,
          groups,
          titleFor,
          resume: offer.choice,
        );
      });
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          title: context.t(
            verified.movie ? 'Start Watching' : 'Choose Episode',
          ),
          subtitle: _downloadMode
              ? context.t('Choose an episode to download.')
              : null,
          trailing: !kIsWeb && canPlay
              ? IconButton(
                  tooltip: context.t(_downloadMode ? 'Cancel' : 'Download'),
                  icon: Icon(
                    _downloadMode
                        ? Icons.close_rounded
                        : Icons.download_rounded,
                  ),
                  onPressed: busy
                      ? null
                      : () => setState(() => _downloadMode = !_downloadMode),
                )
              : null,
        ),
        if (!installed.isLoading && !identity.isLoading && message != null)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.t(message)),
              if (selectedAddons.isNotEmpty)
                PopupMenuButton<NetworkAddon>(
                  tooltip: context.t('Open addon catalog or enter a video ID'),
                  onSelected: (addon) => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => AddonCatalogPage(
                        addon: addon,
                        searchFor: widget.item,
                      ),
                    ),
                  ),
                  itemBuilder: (_) => [
                    for (final addon in selectedAddons)
                      PopupMenuItem(
                        value: addon,
                        child: Text(addon.manifest.name),
                      ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.md,
                    ),
                    child: Text(
                      context.t('Open addon catalog or enter a video ID'),
                    ),
                  ),
                ),
            ],
          ),
        if (!verified.movie &&
            episodes.isEmpty &&
            episodeMetadata?.isLoading != true &&
            !identity.isLoading)
          Text(context.t('Episode information is unavailable for this title.')),
        if (identity.isLoading ||
            installed.isLoading ||
            (episodes.isEmpty && episodeMetadata?.isLoading == true))
          const LinearProgressIndicator(),
        if (busy) ...[
          const LinearProgressIndicator(),
          TextButton(
            onPressed: () {
              _cancellation?.cancel();
              setState(() => _cancellation = null);
            },
            child: Text(context.t('Cancel')),
          ),
        ],
        if (_error case final String message)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Text(message),
          ),
        if (verified.movie)
          FilledButton.icon(
            onPressed: busy || !canPlay ? null : () => play(1),
            icon: const Icon(Icons.play_arrow_rounded),
            label: Text(context.t('Find playable streams')),
          )
        else ...[
          if (groups.length > 1)
            Wrap(
              spacing: AppSpacing.sm,
              children: [
                for (final number in groups.keys)
                  ChoiceChip(
                    selected: season == number,
                    label: Text(
                      number == 0
                          ? context.t('Specials')
                          : context.tf('Season {season}', {'season': number}),
                    ),
                    onSelected: busy
                        ? null
                        : (_) => setState(() {
                            _season = number;
                            _page = 0;
                            _error = null;
                          }),
                  ),
              ],
            ),
          if (episodes.length > _pageSize)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                IconButton(
                  tooltip: context.t('Previous'),
                  onPressed: busy || page == 0
                      ? null
                      : () => setState(() => _page = page - 1),
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                PopupMenuButton<int>(
                  enabled: !busy,
                  tooltip: context.t('Choose Episode'),
                  initialValue: page,
                  onSelected: (value) => setState(() => _page = value),
                  itemBuilder: (_) => [
                    for (
                      var index = 0;
                      index * _pageSize < episodes.length;
                      index++
                    )
                      PopupMenuItem(
                        value: index,
                        child: Text(_episodeRange(episodes, index)),
                      ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                    child: Text(_episodeRange(episodes, page)),
                  ),
                ),
                IconButton(
                  tooltip: context.t('Next'),
                  onPressed: busy || (page + 1) * _pageSize >= episodes.length
                      ? null
                      : () => setState(() => _page = page + 1),
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
              ],
            ),
          for (final episode in episodes.skip(page * _pageSize).take(_pageSize))
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: WatchEpisodeTile(
                episode: episodeRow(episode),
                displayTitle: titleFor(season, episode),
                imageUrls: watchEpisodeImageUrls(
                  episode: episodeRow(episode),
                  metadata: animeDetails?.forNumber(episode.toDouble()),
                  tmdbMetadata: tmdbDetails?.forNumber(episode.toDouble()),
                  item: widget.item,
                  allowExternalVisuals: true,
                ),
                isSelected: false,
                isWatched: episode <= watchedThrough,
                isContinue:
                    episode > watchedThrough &&
                    (episode == continueEpisode ||
                        (checkpoints[(season, episode.toDouble())]
                                    ?.positionSeconds ??
                                0) >
                            0),
                localProgress: checkpoints[(season, episode.toDouble())],
                downloadMode: _downloadMode,
                onTap: busy || !canPlay ? null : () => play(episode),
              ),
            ),
        ],
      ],
    );
  }
}
