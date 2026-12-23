import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/media_item.dart';
import '../../addons/domain/legacy_js_models.dart';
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
    required this.imageUrls,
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
  final LegacyJsEpisode episode;
  final String displayTitle;
  final List<String> imageUrls;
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
    Widget thumbnail(int index) {
      if (index >= imageUrls.length) {
        final n = episode.number.round();
        return SourceEntryNumber(
          number: n > 0 ? n.toString().padLeft(2, '0') : '▶',
          hasBadge: hasBadge,
        );
      }
      final url = imageUrls[index];
      return CachedNetworkImage(
        key: ValueKey((url, index)),
        imageUrl: url,
        fit: BoxFit.cover,
        errorWidget: (context, _, _) => thumbnail(index + 1),
      );
    }

    Widget? trailing() {
      if (downloadMode) {
        return Icon(
          selectedForDownload
              ? Icons.check_box_rounded
              : Icons.check_box_outline_blank_rounded,
          color: selectedForDownload
              ? Theme.of(context).colorScheme.primary
              : null,
          size: 22,
        );
      }
      if (downloadStatus == DownloadStatus.completed) {
        return Icon(
          Icons.download_done_rounded,
          color: Theme.of(context).colorScheme.primary,
          size: 20,
        );
      }
      if (downloadStatus == DownloadStatus.failed) {
        return const Icon(Icons.error_outline_rounded, size: 20);
      }
      if (downloadStatus != null) {
        return const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      }
      if (isSelected) {
        return Icon(
          Icons.radio_button_checked,
          color: Theme.of(context).colorScheme.primary,
          size: 20,
        );
      }
      return null;
    }

    return SourceEntryTile(
      header: header,
      subtitle: subtitle,
      selected: highlight,
      onTap: onTap,
      trailing: trailing(),
      thumbnail: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          thumbnail(0),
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

String watchEpisodeMetadataLanguage(SettingsState settings) {
  return (settings.metadataLocale ?? settings.appLocale)?.languageCode ??
      settings.effectiveTmdbLanguage.split('-').first.toLowerCase();
}

String watchEpisodeCardTitle(
  LegacyJsEpisode episode,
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

List<String> watchEpisodeImageUrls({
  required LegacyJsEpisode episode,
  required AnimeEpisodeMetadata? metadata,
  required TmdbEpisodeMetadata? tmdbMetadata,
  required MediaItem item,
  required bool allowExternalVisuals,
}) {
  final urls = <String>{};
  for (final String image in <String>[
    tmdbMetadata?.imageUrl ?? '',
    if (allowExternalVisuals) metadata?.aniZipImage ?? '',
    if (allowExternalVisuals) metadata?.aniListThumbnail ?? '',
    episode.image,
    if (allowExternalVisuals) episode.metadataImage,
    if (allowExternalVisuals) item.posterUrl,
  ]) {
    final String trimmed = image.trim();
    if (trimmed.isNotEmpty) urls.add(trimmed);
  }
  return urls.toList(growable: false);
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
    final int? saved = _episodeProgressIn(folders, identity);
    if (saved == null) return;
    found = true;
    if (saved > progress) progress = saved;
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

/// Watched episodes or read chapters for one decision, without following
/// later changes.
Future<int> readTrackerProgress(WidgetRef ref, MediaItem item) async {
  final bool manga = item.type == MediaType.manga;
  final MediaIdentity identity = MediaIdentity.fromExternalIds(
    item.externalIds,
    mediaId: item.id,
  );
  if (!identity.hasProviderId) return 0;
  List<AniListAnimeListFolder> local = const <AniListAnimeListFolder>[];
  try {
    local =
        (await ref
                .read(
                  (manga
                          ? trackerLocalMangaLibraryProvider
                          : trackerLocalAnimeLibraryProvider)
                      .future,
                )
                .timeout(const Duration(seconds: 2)))
            .folders;
  } on Object {
    // The lists that are already loaded still count.
  }
  if (!ref.context.mounted) return 0;
  return _episodeProgressIn(local, identity) ??
      _episodeProgressIn(
        ref
                .read(
                  manga ? anilistMangaListProvider : anilistAnimeListProvider,
                )
                .value ??
            const [],
        identity,
      ) ??
      0;
}

int? _episodeProgressIn(
  List<AniListAnimeListFolder> folders,
  MediaIdentity identity,
) {
  int? progress;
  for (final AniListAnimeListFolder folder in folders) {
    for (final AniListAnimeListEntry entry in folder.entries) {
      final MediaIdentity entryIdentity = MediaIdentity.fromExternalIds(
        entry.mediaItem.externalIds,
        mediaId: entry.mediaItem.id,
      );
      if (entryIdentity.matches(identity) &&
          entry.progress > (progress ?? -1)) {
        progress = entry.progress;
      }
    }
  }
  return progress;
}
