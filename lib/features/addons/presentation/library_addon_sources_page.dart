import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../shared/models/media_item.dart';
import '../../player/domain/player_models.dart';
import '../application/addon_playback.dart';
import '../application/library_addon_identity.dart';
import '../application/universal_addons.dart';
import '../data/addon_media_session.dart';
import '../data/addon_transport.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_urls.dart';
import 'addon_catalog_page.dart';

class LibraryAddonSourcesButton extends ConsumerWidget {
  const LibraryAddonSourcesButton({super.key, required this.item, this.season});

  final MediaItem item;
  final int? season;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final List<NetworkAddon> addons =
        ref.watch(universalAddonsProvider).value ?? const [];
    if (item.type == MediaType.manga ||
        !addons.any(
          (addon) =>
              addon.enabled && addon.manifest.resources.contains('stream'),
        )) {
      return const SizedBox.shrink();
    }
    if (!addonMediaPlaybackAvailable) return const SizedBox.shrink();
    return OutlinedButton.icon(
      icon: const Icon(Icons.extension_outlined),
      label: Text(context.t('Browse network sources')),
      onPressed: () => Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) =>
              LibraryAddonSourcesPage(item: item, initialSeason: season),
        ),
      ),
    );
  }
}

class LibraryAddonSourcesPage extends ConsumerStatefulWidget {
  const LibraryAddonSourcesPage({
    super.key,
    required this.item,
    this.initialSeason,
  });

  final MediaItem item;
  final int? initialSeason;

  @override
  ConsumerState<LibraryAddonSourcesPage> createState() =>
      _LibraryAddonSourcesPageState();
}

class _LibraryAddonSourcesPageState
    extends ConsumerState<LibraryAddonSourcesPage> {
  late final Map<int, int> _counts = widget.item.type == MediaType.series
      ? {
          for (final MediaSeason season in widget.item.seasons)
            if (season.seasonNumber >= 0 && season.episodeCount > 0)
              season.seasonNumber: season.episodeCount.clamp(1, 10000),
        }
      : {
          if ((widget.item.episodeCount ?? 0) > 0)
            1: widget.item.episodeCount!.clamp(1, 10000),
        };
  late int _season = _counts.containsKey(widget.initialSeason)
      ? widget.initialSeason!
      : (_counts.keys.firstOrNull ?? 1);
  AddonCancellation? _cancellation;
  String? _error;
  late final List<MediaItem> _related = relatedAnimeAddonEntries(widget.item);

  @override
  void dispose() {
    _cancellation?.cancel();
    super.dispose();
  }

  Future<void> _play(
    LibraryAddonIdentity identity,
    int episode,
    int season,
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
      'videos': [
        if (!identity.movie)
          for (final MapEntry<int, int> group in _counts.entries)
            for (int number = 1; number <= group.value; number++)
              {
                'id': 'library:${group.key}:$number',
                'title': context.tf('Episode {episode}', {'episode': number}),
                'season': group.key,
                'episode': number,
              },
      ],
    }, expectedType: identity.videoType);
    final List<AddonEpisode> episodes = AddonEpisode.fromMedia(media);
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
      final companion = await ref.read(addonTorrentCompanionProvider.future);
      while (mounted && !cancellation.isCancelled) {
        final addons = ref.read(universalAddonsProvider).value ?? const [];
        final result =
            await AddonPlayback(
              protocol,
              addons,
              cancellation,
              torrentCompanion: companion,
            ).resolve(
              null,
              media,
              selected,
              libraryItem: widget.item,
              videoIds: identity.videoIds(selected.season, selected.number),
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
                    'No enabled addon returned a playable stream for this episode.',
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

  @override
  Widget build(BuildContext context) {
    ref.watch(addonTorrentCompanionProvider);
    final identity = ref.watch(libraryAddonIdentityProvider(widget.item));
    final LibraryAddonIdentity? resolved = identity.value;
    final String videoType =
        (resolved ?? LibraryAddonIdentity(widget.item, const {})).videoType;
    final bool busy = _cancellation != null;
    final addons =
        ref
            .watch(universalAddonsProvider)
            .value
            ?.where(
              (addon) =>
                  addon.enabled &&
                  addon.manifest.typesFor('stream').contains(videoType),
            )
            .toList() ??
        const <NetworkAddon>[];
    return Scaffold(
      appBar: AppBar(title: Text(widget.item.title)),
      body: SafeArea(
        child: Column(
          children: [
            if (identity.isLoading || busy) const LinearProgressIndicator(),
            if (_related.isNotEmpty)
              PopupMenuButton<MediaItem>(
                enabled: !busy,
                tooltip: context.t('Find sources for a related anime'),
                onSelected: (entry) => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => LibraryAddonSourcesPage(item: entry),
                  ),
                ),
                itemBuilder: (_) => [
                  for (final entry in _related)
                    PopupMenuItem(value: entry, child: Text(entry.title)),
                ],
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Text(context.t('Find sources for a related anime')),
                ),
              ),
            if (addons.isNotEmpty)
              PopupMenuButton<NetworkAddon>(
                enabled: !busy,
                tooltip: context.t('Open addon catalog or enter a video ID'),
                onSelected: (addon) => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => AddonCatalogPage(addon: addon),
                  ),
                ),
                itemBuilder: (_) => [
                  for (final addon in addons)
                    PopupMenuItem(
                      value: addon,
                      child: Text(addon.manifest.name),
                    ),
                ],
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Text(
                    context.t('Open addon catalog or enter a video ID'),
                  ),
                ),
              ),
            if (_error case final String message)
              Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Text(message),
              ),
            if (identity.hasError)
              Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Text(
                  context.t('Could not resolve the title for network addons.'),
                ),
              ),
            if (resolved != null)
              if (resolved.videoIds(_season, 1).isEmpty)
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Text(
                    context.t('No verified network addon ID for this title.'),
                  ),
                )
              else if (resolved.movie)
                FilledButton.icon(
                  onPressed: busy ? null : () => _play(resolved, 1, 1),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(context.t('Find playable streams')),
                )
              else if (_counts.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Text(
                    context.t(
                      'Episode information is unavailable for this title.',
                    ),
                  ),
                )
              else ...[
                if (_counts.length > 1)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                    ),
                    child: DropdownButtonFormField<int>(
                      initialValue: _season,
                      items: [
                        for (final int season in _counts.keys)
                          DropdownMenuItem(
                            value: season,
                            child: Text(
                              season == 0
                                  ? context.t('Specials')
                                  : context.tf('Season {season}', {
                                      'season': season,
                                    }),
                            ),
                          ),
                      ],
                      onChanged: busy
                          ? null
                          : (int? value) {
                              if (value != null) {
                                setState(() {
                                  _season = value;
                                  _error = null;
                                });
                              }
                            },
                    ),
                  ),
                Expanded(
                  child: ListView.builder(
                    itemCount: _counts[_season] ?? 0,
                    itemBuilder: (BuildContext context, int index) => ListTile(
                      title: Text(
                        context.tf('Episode {episode}', {'episode': index + 1}),
                      ),
                      trailing: const Icon(Icons.play_arrow_rounded),
                      onTap: busy
                          ? null
                          : () => _play(resolved, index + 1, _season),
                    ),
                  ),
                ),
              ],
          ],
        ),
      ),
    );
  }
}
