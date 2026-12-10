import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../shared/models/media_item.dart';
import '../../library/application/episode_progress_provider.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../player/domain/player_models.dart';
import '../../watch/domain/normalized_models.dart';
import '../application/addon_capabilities.dart';
import '../application/addon_display_priority.dart';
import '../application/addon_playback.dart';
import '../application/library_addon_identity.dart';
import '../application/universal_addons.dart';
import '../data/addon_media_session.dart';
import '../data/addon_transport.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import '../protocol/torrent_source.dart';
import 'addon_catalog_page.dart';
import 'source_selection_widgets.dart';
import 'torrent_playback_consent.dart';

List<NetworkAddon> compatibleLibraryVideoAddons(
  MediaItem item,
  List<NetworkAddon> addons,
) {
  if (isReadingMedia(item) || !addonMediaPlaybackAvailable) return const [];
  final identity = LibraryAddonIdentity(item, const {});
  return [
    for (final addon in addons)
      if (identity.streamTypes.any(addon.canStream) &&
          AddonContentPolicy.current.allows([addon.rating]))
        addon,
  ];
}

/// A null addon key selects streams from compatible sources in priority order.
class LibraryVideoSource {
  const LibraryVideoSource(this.addonKey);
  final String? addonKey;
}

class LibraryAddonEpisodePicker extends ConsumerStatefulWidget {
  const LibraryAddonEpisodePicker({
    super.key,
    required this.item,
    required this.source,
    required this.initialSeason,
  });

  final MediaItem item;
  final LibraryVideoSource source;
  final int initialSeason;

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
  ) async {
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
              context.tf('Episode {episode}', {'episode': number}),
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
    try {
      Future<TorrentCompanion?>? torrent;
      while (mounted && !cancellation.isCancelled) {
        final addons =
            ref.read(universalAddonsProvider).value ?? const <NetworkAddon>[];
        final ordered = orderAddonEntries({
          for (final addon in addons) 'network:${addon.key}': addon,
        }, ref.read(addonDisplayPriorityProvider).value ?? const []);
        final result =
            await AddonPlayback(
              protocol,
              ordered,
              cancellation,
              initializeTorrent: () =>
                  torrent ??= authorizeTorrentPlayback(context, ref),
            ).resolve(
              null,
              media,
              selected,
              libraryItem: widget.item,
              videoIds: identity.videoIds(selected.season, selected.number),
              streamTypes: identity.streamTypes,
              preferredAddonKey: widget.source.addonKey,
              libraryEpisodes: episodes,
            );
        if (!mounted || cancellation.isCancelled) return;
        final MediaPlaybackItem? item = result.item;
        if (item == null) {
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
        final Object? next = await context.push(
          AppRoutes.watchPlay,
          extra: DirectPlayerRouteArgs(
            item: item,
            startInFullscreen: fullscreen,
          ),
        );
        if (!mounted) return;
        switch (next) {
          case PlayerEpisodeSelectionResult():
            final AddonEpisode? match = episodes
                .where((entry) => entry.selectionId == next.episodeHref)
                .firstOrNull;
            if (match == null) return;
            selected = match;
            fullscreen = next.startInFullscreen;
          case PlayerNextEpisodeResult():
            final int index = episodes.indexOf(selected);
            if (index < 0 || index + 1 >= episodes.length) return;
            selected = episodes[index + 1];
            fullscreen = next.startInFullscreen;
          default:
            return;
        }
      }
    } on AddonException catch (error) {
      if (mounted && !cancellation.isCancelled) {
        setState(() => _error = context.t(error.message));
      }
    } finally {
      if (mounted && identical(_cancellation, cancellation)) {
        setState(() => _cancellation = null);
      }
    }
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
    final identity = ref.watch(libraryAddonIdentityProvider(widget.item));
    final resolved = identity.value;
    final installed = ref.watch(universalAddonsProvider);
    final addons = compatibleLibraryVideoAddons(
      widget.item,
      installed.value ?? const [],
    );
    final selected = addons
        .where((addon) => addon.key == widget.source.addonKey)
        .firstOrNull;
    final busy = _cancellation != null;

    final initial = libraryAddonEpisodeNumbers(widget.item);
    final anilistId = int.tryParse(
      establishedAddonIds(widget.item)['anilist'] ?? '',
    );
    final episodeMetadata =
        initial.isEmpty &&
            widget.item.type == MediaType.anime &&
            resolved?.movie != true &&
            anilistId != null
        ? ref.watch(
            animeEpisodeMetadataProvider(
              AnimeEpisodeMetadataRequest(
                anilistId: anilistId,
                languageCode: Localizations.localeOf(context).languageCode,
              ),
            ),
          )
        : null;
    final groups = episodeMetadata?.hasValue == true
        ? libraryAddonEpisodeNumbers(
            widget.item,
            animeMetadataNumbers: episodeMetadata!.requireValue.episodes.keys,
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
    final resume = checkpoints.entries
        .where(
          (entry) =>
              entry.key.$1 == season &&
              episodes.contains(entry.key.$2) &&
              !entry.value.completed &&
              entry.value.positionSeconds > 0,
        )
        .fold<MapEntry<(int, double), EpisodeProgress>?>(null, (latest, entry) {
          return latest == null ||
                  entry.value.updatedAt.isAfter(latest.value.updatedAt)
              ? entry
              : latest;
        });

    if (identity.isLoading ||
        installed.isLoading ||
        episodeMetadata?.isLoading == true) {
      return const LinearProgressIndicator();
    }
    if (addons.isEmpty ||
        (widget.source.addonKey != null && selected == null)) {
      return Text(context.t('No compatible video addons installed.'));
    }
    final ids =
        resolved?.videoIds(season, episodes.firstOrNull ?? 1) ??
        const <String>[];
    final compatible = resolved == null
        ? false
        : (selected == null ? addons : [selected]).any(
            (addon) => resolved.streamTypes.any(
              (type) =>
                  addon.canStream(type) &&
                  ids.any((id) => addon.manifest.supports('stream', type, id)),
            ),
          );
    if (identity.hasError ||
        ids.isEmpty ||
        !compatible ||
        (resolved.movie != true && episodes.isEmpty)) {
      final message = identity.hasError
          ? 'Could not resolve the title for network addons.'
          : ids.isEmpty
          ? 'No verified network addon ID for this title.'
          : !compatible
          ? 'The selected sources do not support this title’s video IDs.'
          : 'Episode information is unavailable for this title.';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.t(message)),
          PopupMenuButton<NetworkAddon>(
            tooltip: context.t('Open addon catalog or enter a video ID'),
            onSelected: (addon) => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => AddonCatalogPage(addon: addon)),
            ),
            itemBuilder: (_) => [
              for (final addon in selected == null ? addons : [selected])
                PopupMenuItem(value: addon, child: Text(addon.manifest.name)),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Text(context.t('Open addon catalog or enter a video ID')),
            ),
          ),
        ],
      );
    }
    final verified = resolved;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          selected?.manifest.name ?? context.t('Automatic'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: AppSpacing.sm),
        if (busy) const LinearProgressIndicator(),
        if (_error case final String message)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Text(message),
          ),
        if (verified.movie)
          FilledButton.icon(
            onPressed: busy ? null : () => _play(verified, 1, 1, groups),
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
          if (resume != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton.tonalIcon(
                onPressed: busy
                    ? null
                    : () => _play(
                        verified,
                        resume.key.$2.toInt(),
                        season,
                        groups,
                      ),
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(
                  context.tf('Continue Episode {episode}', {
                    'episode': resume.key.$2.toInt(),
                  }),
                ),
              ),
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
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: SourceSelectionTile(
                selected: false,
                onTap: busy
                    ? null
                    : () => _play(verified, episode, season, groups),
                child: ListTile(
                  dense: true,
                  title: Text(
                    context.tf('Episode {episode}', {'episode': episode}),
                  ),
                  trailing: Icon(
                    checkpoints[(season, episode.toDouble())]?.completed == true
                        ? Icons.check_circle_outline
                        : Icons.play_arrow_rounded,
                  ),
                ),
              ),
            ),
        ],
      ],
    );
  }
}
