import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/widgets/app_text.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/media_item.dart';
import '../../addons/domain/sora_models.dart';
import '../../addons/presentation/source_selection_widgets.dart';
import '../../downloads/domain/download_models.dart';
import '../../metadata/domain/anime_episode_metadata.dart';
import '../../metadata/domain/tmdb_episode_metadata.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/application/anilist_library_provider.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../domain/normalized_models.dart';

class WatchEpisodeTile extends StatelessWidget {
  const WatchEpisodeTile({
    super.key,
    required this.episode,
    required this.displayTitle,
    required this.imageUrl,
    required this.isSelected,
    required this.isWatched,
    required this.isContinue,
    required this.onTap,
    this.localProgress,
    this.downloadMode = false,
    this.selectedForDownload = false,
    this.downloadStatus,
  });

  final bool downloadMode;
  final bool selectedForDownload;
  final DownloadStatus? downloadStatus;
  final SoraEpisode episode;
  final String displayTitle;
  final String imageUrl;
  final bool isSelected;
  final bool isWatched;
  final bool isContinue;
  final EpisodeProgress? localProgress;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final String header = episode.displayNumber.isNotEmpty
        ? '${context.t('Episode')} ${episode.displayNumber}'
        : displayTitle.isNotEmpty
        ? displayTitle
        : context.t('Episode 0');
    final bool showDisplayTitle =
        displayTitle.isNotEmpty &&
        displayTitle.toLowerCase() != header.toLowerCase();
    final String subtitle = showDisplayTitle
        ? displayTitle
        : episode.description;

    final double progressFraction = localProgress?.fraction ?? 0.0;
    final bool showProgressBar =
        !isWatched && progressFraction > 0.02 && progressFraction < 0.99;

    final bool highlight = isSelected || (downloadMode && selectedForDownload);
    final hasBadge = episode.number != 0 && (isWatched || isContinue);
    final compact = MediaQuery.sizeOf(context).width < 520;
    return SourceSelectionTile(
      selected: highlight,
      onTap: onTap,
      child: Row(
        children: <Widget>[
          ClipRRect(
            borderRadius: AppRadius.all(AppRadius.md),
            child: SizedBox(
              width: compact ? 88 : 112,
              height: compact ? 50 : 63,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  imageUrl.isEmpty
                      ? _EpisodeThumbFallback(
                          number: episode.number,
                          hasBadge: hasBadge,
                        )
                      : CachedNetworkImage(
                          imageUrl: imageUrl,
                          fit: BoxFit.cover,
                          errorWidget: (context, url, err) =>
                              _EpisodeThumbFallback(
                                number: episode.number,
                                hasBadge: hasBadge,
                              ),
                        ),
                  if (hasBadge) WatchEpisodeBadge(isContinue: isContinue),
                  if (showProgressBar)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: progressFraction,
                        minHeight: 3,
                        backgroundColor: Colors.black38,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  header,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                if (subtitle.isNotEmpty) ...<Widget>[
                  const SizedBox(height: AppSpacing.xs),
                  AppText(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          if (downloadMode)
            Icon(
              selectedForDownload
                  ? Icons.check_box_rounded
                  : Icons.check_box_outline_blank_rounded,
              color: selectedForDownload
                  ? Theme.of(context).colorScheme.primary
                  : null,
              size: 22,
            )
          else if (downloadStatus == DownloadStatus.completed)
            Icon(
              Icons.download_done_rounded,
              color: Theme.of(context).colorScheme.primary,
              size: 20,
            )
          else if (downloadStatus == DownloadStatus.failed)
            const Icon(Icons.error_outline_rounded, size: 20)
          else if (downloadStatus != null)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else if (isSelected)
            Icon(
              Icons.radio_button_checked,
              color: Theme.of(context).colorScheme.primary,
              size: 20,
            )
          else
            const Icon(Icons.chevron_right, size: 20),
        ],
      ),
    );
  }
}

class WatchEpisodeBadge extends StatelessWidget {
  const WatchEpisodeBadge({super.key, required this.isContinue});
  final bool isContinue;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: AlignmentDirectional.bottomStart,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        decoration: const BoxDecoration(
          color: Color(0xB8000000),
          borderRadius: BorderRadiusDirectional.only(
            topEnd: Radius.circular(6),
          ),
        ),
        child: Text(
          context.t(isContinue ? 'Continue' : 'Watched'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _EpisodeThumbFallback extends StatelessWidget {
  const _EpisodeThumbFallback({required this.number, required this.hasBadge});

  final double number;
  final bool hasBadge;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final int n = number.round();
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            scheme.primary.withValues(alpha: 0.18),
            scheme.secondary.withValues(alpha: 0.12),
          ],
        ),
      ),
      child: hasBadge
          ? null
          : Center(
              child: Text(
                n > 0 ? n.toString().padLeft(2, '0') : '▶',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
    );
  }
}

String watchEpisodeMetadataLanguage(SettingsState settings) {
  return (settings.metadataLocale ?? settings.appLocale)?.languageCode ??
      settings.effectiveTmdbLanguage.split('-').first.toLowerCase();
}

String watchEpisodeCardTitle(
  SoraEpisode episode,
  AnimeEpisodeMetadata? metadata,
  TmdbEpisodeMetadata? tmdbMetadata,
) {
  final String moduleTitle = episode.title.trim();
  if (moduleTitle.isNotEmpty &&
      !isGenericEpisodeTitle(moduleTitle, episode.number)) {
    return moduleTitle;
  }

  final String tmdbTitle = tmdbMetadata?.title.trim() ?? '';
  if (tmdbTitle.isNotEmpty) {
    return _cleanEpisodePrefix(tmdbTitle);
  }

  final String fallbackTitle = metadata == null
      ? ''
      : (metadata.aniListTitle.trim().isNotEmpty
            ? metadata.aniListTitle
            : metadata.aniZipTitle);
  return _cleanEpisodePrefix(fallbackTitle);
}

String _cleanEpisodePrefix(String title) {
  return title
      .trim()
      .replaceFirst(
        RegExp(r'^\s*(episode|ep)\s*\d+\s*[-:–—]?\s*', caseSensitive: false),
        '',
      )
      .trim();
}

String watchEpisodeImageUrl({
  required SoraEpisode episode,
  required AnimeEpisodeMetadata? metadata,
  required TmdbEpisodeMetadata? tmdbMetadata,
  required MediaItem item,
  required bool allowExternalVisuals,
}) {
  for (final String image in <String>[
    tmdbMetadata?.imageUrl ?? '',
    if (allowExternalVisuals) metadata?.aniZipImage ?? '',
    if (allowExternalVisuals) metadata?.aniListThumbnail ?? '',
    episode.image,
    if (allowExternalVisuals) item.posterUrl,
  ]) {
    final String trimmed = image.trim();
    if (trimmed.isNotEmpty) return trimmed;
  }
  return '';
}

({bool found, int progress}) watchTrackerEpisodeProgress({
  required WidgetRef ref,
  required bool useTrackerProgress,
  required MediaItem item,
}) {
  if (!useTrackerProgress) return (found: false, progress: 0);
  final MediaIdentity identity = MediaIdentity.fromExternalIds(
    item.externalIds,
    mediaId: item.id,
  );
  if (!identity.hasProviderId) return (found: false, progress: 0);

  int progress = 0;
  bool found = false;
  void scanFolders(List<AniListAnimeListFolder> folders) {
    for (final AniListAnimeListFolder folder in folders) {
      for (final AniListAnimeListEntry entry in folder.entries) {
        final MediaIdentity entryIdentity = MediaIdentity.fromExternalIds(
          entry.mediaItem.externalIds,
          mediaId: entry.mediaItem.id,
        );
        if (entryIdentity.matches(identity)) {
          found = true;
          if (entry.progress > progress) progress = entry.progress;
        }
      }
    }
  }

  ref
      .watch(trackerLocalAnimeLibraryProvider)
      .whenData((TrackerLocalAnimeLibrary value) => scanFolders(value.folders));
  if (!found) {
    ref.watch(anilistAnimeListProvider).whenData(scanFolders);
  }
  if (!found) {
    ref.watch(anilistAnimePreviewListProvider).whenData(scanFolders);
  }
  return (found: found, progress: progress);
}

double watchWatchedEpisodeThrough({
  required int trackerProgress,
  required Map<(int, double), EpisodeProgress> checkpoints,
  required int season,
  Iterable<double> sourceWatched = const [],
}) {
  double watchedThrough = trackerProgress.toDouble();
  for (final entry in checkpoints.entries) {
    final (checkpointSeason, number) = entry.key;
    if (checkpointSeason == season &&
        number >= 1 &&
        number > watchedThrough &&
        entry.value.isWatched) {
      watchedThrough = number;
    }
  }
  for (final number in sourceWatched) {
    if (number >= 1 && number > watchedThrough) watchedThrough = number;
  }
  return watchedThrough;
}

double? watchContinueEpisode(double watchedThrough, Iterable<double> episodes) {
  final previous = watchedThrough.floor();
  if (previous < 1) return null;
  return episodes
      .where(
        (number) => number > watchedThrough && number.round() == previous + 1,
      )
      .firstOrNull;
}
