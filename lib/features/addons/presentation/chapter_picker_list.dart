import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/media_item.dart';
import '../../tracking/application/anilist_library_provider.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../../tracking/domain/tracker_models.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../domain/chapter_progress.dart';

/// A secondary id match cannot override conflicting tracker ids.
AniListAnimeListEntry? chapterTrackerEntry(
  MediaItem item,
  List<AniListAnimeListFolder>? folders,
) {
  MediaIdentity? identity(MediaItem title) {
    if (!title.isReading) return null;
    final key = MediaIdentity.fromExternalIds({
      ...title.externalIds,
      'anilist_type': 'MANGA',
    }, mediaId: title.id);
    final canonical = MediaIdentity.fromExternalIds(
      const {},
      mediaId: title.id,
    );
    for (final provider in TrackerSource.values) {
      final id = canonical.idFor(provider);
      if (id != null && id != key.idFor(provider)) return null;
    }
    return key.hasProviderId ? key : null;
  }

  final key = identity(item);
  if (key == null || folders == null) return null;
  AniListAnimeListEntry? match;
  for (final folder in folders) {
    for (final entry in folder.entries) {
      final other = identity(entry.mediaItem);
      if (other == null || !key.matches(other)) continue;
      for (final provider in TrackerSource.values) {
        final a = key.idFor(provider), b = other.idFor(provider);
        if (a != null && b != null && a != b) return null;
      }
      // The same list entry can appear in a custom folder too.
      if (match != null &&
          (match.mediaItem.id != entry.mediaItem.id ||
              match.progress != entry.progress ||
              match.progressVolumes != entry.progressVolumes)) {
        return null;
      }
      match = entry;
    }
  }
  return match;
}

/// Opening a picker should not start a remote tracker refresh.
AniListAnimeListEntry? _watchEntry(WidgetRef ref, MediaItem? item) {
  if (item == null || !item.isReading) return null;
  final local = ref.watch(trackerLocalMangaLibraryProvider).value;
  final entry = chapterTrackerEntry(item, local?.folders);
  if (entry != null || local?.canonical == true) return entry;
  for (final provider in [
    anilistMangaListProvider,
    anilistMangaPreviewListProvider,
    trackerMangaListProvider,
  ]) {
    if (ref.exists(provider)) {
      final cached = chapterTrackerEntry(item, ref.watch(provider).value);
      if (cached != null) return cached;
    }
  }
  return null;
}

class ChapterPickerList extends ConsumerWidget {
  const ChapterPickerList({
    super.key,
    required this.item,
    required this.chapters,
    required this.checkpoint,
    required this.next,
    required this.open,
    required this.number,
    required this.builder,
    this.header,
    this.showContinue = true,
  });

  final MediaItem? item;
  final List<ChapterProgressKey> chapters;
  final int? checkpoint;
  final int? Function(int) next;
  final void Function(int) open;
  final String? Function(int) number;
  final Widget Function(BuildContext, int, bool read, bool resume) builder;
  final Widget? header;
  final bool showContinue;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entry = _watchEntry(ref, item);
    final state = chapterProgress(
      chapters,
      progress: entry?.progress ?? 0,
      volumes: entry?.progressVolumes ?? 0,
      checkpoint: checkpoint,
      next: next,
    );
    final target = showContinue ? state.resume : null;
    final label = target == null ? null : number(target);
    final offset = header == null ? 0 : 1;
    return Stack(
      children: [
        ListView.separated(
          padding: EdgeInsets.only(bottom: target == null ? AppSpacing.md : 88),
          itemCount: chapters.length + offset,
          separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
          itemBuilder: (context, row) {
            if (row < offset) return header!;
            final index = row - offset;
            return builder(
              context,
              index,
              state.read.contains(index),
              index == target,
            );
          },
        ),
        if (target != null)
          PositionedDirectional(
            end: AppSpacing.lg,
            start: AppSpacing.lg,
            bottom: AppSpacing.xl,
            child: SafeArea(
              top: false,
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton.icon(
                  key: const ValueKey('continue-chapter'),
                  onPressed: () => open(target),
                  icon: const Icon(Icons.menu_book_rounded, size: 18),
                  label: Text(
                    label == null
                        ? context.t('Continue')
                        : context.tf('Continue Ch. {number}', {
                            'number': label,
                          }),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
