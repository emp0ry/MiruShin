import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_fonts.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/cache/artwork_cache_manager.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/glass_card.dart';
import '../../../core/widgets/section_header.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/media_item.dart';
import '../../../shared/utils/media_status_formatter.dart';
import '../../../shared/utils/score_label.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../tracking/application/anilist_favorite_provider.dart';
import '../../tracking/application/anilist_library_provider.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../../tracking/presentation/anilist_entry_editor.dart';
import '../application/watch_order_provider.dart';
import '../domain/watch_order.dart';

class WatchOrderSection extends ConsumerStatefulWidget {
  const WatchOrderSection({required this.item, super.key});
  final MediaItem item;

  @override
  ConsumerState<WatchOrderSection> createState() => _WatchOrderSectionState();
}

class _WatchOrderSectionState extends ConsumerState<WatchOrderSection> {
  bool _mainOnly = false;
  int _visibleCount = 12;

  @override
  void didUpdateWidget(covariant WatchOrderSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      _mainOnly = false;
      _visibleCount = 12;
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final malId = int.tryParse(item.externalIds['mal'] ?? '');
    if (item.id.startsWith('anilist:manga:') ||
        item.externalIds['anilist_type'] == 'MANGA' ||
        item.type != MediaType.anime ||
        malId == null ||
        malId <= 0) {
      return const SizedBox.shrink();
    }
    final order = ref.watch(watchOrderProvider(malId));
    return order.when(
      loading: () =>
          _panel(context, [const LinearProgressIndicator(minHeight: 2)]),
      error: (error, stack) => _panel(context, [
        Text(context.t('Watch order could not be loaded.')),
        const SizedBox(height: AppSpacing.sm),
        OutlinedButton.icon(
          onPressed: () => ref.invalidate(watchOrderProvider(malId)),
          icon: const Icon(Icons.refresh_rounded),
          label: Text(context.t('Retry')),
        ),
      ]),
      data: (order) {
        if (order.entries.length < 2 && order.missingEntries == 0) {
          return const SizedBox.shrink();
        }
        final entries = order.entries
            .where((entry) => !_mainOnly || entry.isMainline)
            .toList();
        final progress = <String, AniListAnimeListEntry>{};
        final AsyncValue<List<AniListAnimeListFolder>> previewAsync = ref.watch(
          anilistAnimePreviewListProvider,
        );
        final AsyncValue<List<AniListAnimeListFolder>> fullAsync = ref.watch(
          anilistAnimeListProvider,
        );
        final TrackerLocalAnimeLibrary? local = ref
            .watch(trackerLocalAnimeLibraryProvider)
            .maybeWhen(
              skipLoadingOnReload: false,
              data: (TrackerLocalAnimeLibrary value) => value,
              orElse: () => null,
            );
        final List<TrackerLibraryOptimisticMutation> optimistic = ref.watch(
          trackerLibraryOptimisticMutationsProvider,
        );
        for (final List<AniListAnimeListFolder> folders
            in <List<AniListAnimeListFolder>>[
              effectiveTrackerAnimeLibrary(
                providerFolders: previewAsync.maybeWhen(
                  skipLoadingOnReload: false,
                  data: (List<AniListAnimeListFolder> value) => value,
                  orElse: () => const <AniListAnimeListFolder>[],
                ),
                local: local,
                optimistic: optimistic,
                useLocalFallback: !previewAsync.hasValue,
                statuses: const <AniListListStatus>{
                  AniListListStatus.current,
                  AniListListStatus.repeating,
                },
              ),
              effectiveTrackerAnimeLibrary(
                providerFolders: fullAsync.maybeWhen(
                  skipLoadingOnReload: false,
                  data: (List<AniListAnimeListFolder> value) => value,
                  orElse: () => const <AniListAnimeListFolder>[],
                ),
                local: local,
                optimistic: optimistic,
                useLocalFallback: !fullAsync.hasValue,
              ),
            ]) {
          for (final folder in folders) {
            for (final entry in folder.entries) {
              final int? aniListId = int.tryParse(
                entry.mediaItem.externalIds['anilist'] ?? '',
              );
              final int? entryMalId = int.tryParse(
                entry.mediaItem.externalIds['mal'] ?? '',
              );
              if (aniListId != null) progress['anilist:$aniListId'] = entry;
              if (entryMalId != null) progress['mal:$entryMalId'] = entry;
            }
          }
        }
        final palette = AppThemeExtension.of(context);
        final scoreFormat = ref.watch(aniListEffectiveScoreFormatProvider);
        return _panel(context, [
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              FilterChip(
                label: Text(context.t('Main story only')),
                selected: _mainOnly,
                onSelected: (value) => setState(() {
                  _mainOnly = value;
                  _visibleCount = 12;
                }),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            context.t(
              'Automatic order. Side stories may be watched separately.',
            ),
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: palette.textMutedColor),
          ),
          if (order.missingEntries > 0) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              context.tf('Some franchise entries are unavailable ({count}).', {
                'count': order.missingEntries,
              }),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (order.hasCycles) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              context.t(
                'Conflicting sequence data was resolved by release date.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (entries.isEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            Text(context.t('No main story could be identified.')),
          ],
          for (var i = 0; i < entries.length && i < _visibleCount; i++) ...[
            const SizedBox(height: AppSpacing.sm),
            _WatchOrderTile(
              entry: entries[i],
              number: i + 1,
              current: entries[i].media.malId == malId,
              progress:
                  progress['anilist:${entries[i].media.item.externalIds['anilist'] ?? ''}'] ??
                  progress['mal:${entries[i].media.malId}'],
              scoreFormat: scoreFormat,
            ),
          ],
          if (entries.length > _visibleCount) ...[
            const SizedBox(height: AppSpacing.sm),
            TextButton(
              onPressed: () => setState(() => _visibleCount += 12),
              child: Text(context.t('Load more')),
            ),
          ],
        ]);
      },
    );
  }

  Widget _panel(BuildContext context, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.xxl),
    child: GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(title: 'Watch Order'),
          ...children,
        ],
      ),
    ),
  );
}

class _WatchOrderTile extends ConsumerWidget {
  const _WatchOrderTile({
    required this.entry,
    required this.number,
    required this.current,
    required this.scoreFormat,
    this.progress,
  });
  final WatchOrderEntry entry;
  final int number;
  final bool current;
  final String scoreFormat;
  final AniListAnimeListEntry? progress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final media = entry.media;
    final item = media.item;
    final palette = AppThemeExtension.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final total = item.episodeCount;
    final watched = progress?.progress ?? 0;
    final episodeProgress = watched <= 0
        ? ''
        : total != null && total > 0
        ? ' · $watched / $total'
        : ' · $watched';
    final progressItem = progress?.mediaItem;
    final favoriteOverrides = ref.watch(anilistFavoriteProvider);
    final favorite = progressItem != null
        ? localFavoriteFor(
                favoriteOverrides,
                MediaIdentity.fromExternalIds(
                  progressItem.externalIds,
                  mediaId: progressItem.id,
                ),
              ) ??
              aniListItemIsFavourite(progressItem)
        : false;
    final metadata = <String>[
      context.t(entry.isMainline ? 'Main story' : 'Extra'),
      if (media.format.isNotEmpty) context.t(mediaFormatLabel(media.format)),
      if (media.startDate.year != null) '${media.startDate.year}',
    ];
    Widget placeholder() => ColoredBox(
      color: palette.surfaceSoftColor,
      child: const Center(child: Icon(Icons.movie_outlined, size: 24)),
    );
    final BorderRadius corners = AppRadius.all(AppRadius.sm);
    return Material(
      key: ValueKey('watch-order-shell-${media.id}'),
      color: current
          ? Color.alphaBlend(
              colorScheme.primary.withValues(alpha: 0.08),
              palette.surfaceColor,
            )
          : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: corners,
        side: current
            ? BorderSide(color: colorScheme.primary, width: 2)
            : BorderSide.none,
      ),
      child: InkWell(
        key: ValueKey('watch-order-${media.id}'),
        borderRadius: corners,
        hoverColor: colorScheme.primary.withValues(alpha: 0.14),
        focusColor: colorScheme.primary.withValues(alpha: 0.20),
        onTap: current
            ? null
            : () => context.push(
                AppRoutes.mediaDetailsPath(item.id),
                extra: item,
              ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.sm),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 28,
                child: Text('$number', textAlign: TextAlign.center),
              ),
              const SizedBox(width: AppSpacing.sm),
              ClipRRect(
                borderRadius: AppRadius.all(AppRadius.sm),
                child: SizedBox(
                  width: 48,
                  height: 68,
                  child: item.posterUrl.isEmpty
                      ? placeholder()
                      : CachedNetworkImage(
                          imageUrl: item.posterUrl,
                          fit: BoxFit.cover,
                          cacheManager: miruShinArtworkCacheManager,
                          memCacheWidth: 144,
                          placeholder: (context, url) => placeholder(),
                          errorWidget: (context, url, error) => placeholder(),
                        ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.xs,
                        children: [
                          AppText(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppFonts.forMediaTitle(
                              item,
                              Theme.of(context).textTheme.titleSmall,
                            ),
                          ),
                          if (media.releaseStatus case final status?)
                            _ReleaseBadge(status),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    DefaultTextStyle(
                      style: Theme.of(context).textTheme.bodySmall!.copyWith(
                        color: palette.textSecondaryColor,
                      ),
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: AppSpacing.xs,
                        children: [
                          Text(metadata.join(' · ')),
                          if (item.rating > 0 && item.rating <= 10)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.star_rounded,
                                  color: AppColors.ratingStar,
                                  size: 14,
                                ),
                                const SizedBox(width: 2),
                                Text(scoreLabel(context, item.rating)),
                              ],
                            ),
                        ],
                      ),
                    ),
                    if (progress != null) ...[
                      const SizedBox(height: AppSpacing.xs),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.xs,
                        children: [
                          Text(
                            '${context.t(progress!.status.labelFor(manga: item.isReading))}$episodeProgress',
                            key: ValueKey('watch-order-progress-${media.id}'),
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: colorScheme.primary,
                                  fontWeight: FontWeight.bold,
                                ),
                          ),
                          if (progress!.score != null && progress!.score! > 0)
                            _WatchOrderMetric(
                              child: _WatchOrderScore(
                                score: progress!.score!,
                                format: scoreFormat,
                              ),
                            ),
                          if (favorite)
                            _WatchOrderMetric(
                              child: Icon(
                                Icons.favorite_rounded,
                                key: ValueKey(
                                  'watch-order-favorite-${media.id}',
                                ),
                                size: 17,
                                color: colorScheme.primary,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReleaseBadge extends StatelessWidget {
  const _ReleaseBadge(this.status);
  final WatchOrderStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final (label, color) = switch (status) {
      WatchOrderStatus.released => (
        'Fully released',
        AppThemeExtension.of(context).textSecondaryColor,
      ),
      WatchOrderStatus.ongoing => (
        'Ongoing',
        dark ? AppColors.success : Colors.teal.shade900,
      ),
      WatchOrderStatus.upcoming => (
        'Announced',
        dark ? AppColors.accentAqua : Colors.blue.shade900,
      ),
      WatchOrderStatus.hiatus => (
        'On Hiatus',
        dark ? AppColors.warning : Colors.brown.shade800,
      ),
      WatchOrderStatus.cancelled => ('Cancelled', theme.colorScheme.error),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: .11),
        borderRadius: AppRadius.all(AppRadius.sm),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        child: Text(
          context.t(label),
          style: theme.textTheme.labelSmall?.copyWith(
            color: color,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _WatchOrderMetric extends StatelessWidget {
  const _WatchOrderMetric({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '·',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.primary,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        child,
      ],
    );
  }
}

class _WatchOrderScore extends StatelessWidget {
  const _WatchOrderScore({required this.score, required this.format});

  final double score;
  final String format;

  @override
  Widget build(BuildContext context) {
    if (isSmileyAniListFormat(format)) {
      return Icon(
        aniListSmileyScoreIcon(score),
        size: 16,
        color: Theme.of(context).colorScheme.primary,
      );
    }
    final stars = format == 'POINT_5';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!stars) ...[
          const Icon(Icons.star_rounded, size: 16, color: AppColors.ratingStar),
          const SizedBox(width: 2),
        ],
        Text(
          formatAniListScore(score, format, context: context),
          key: const ValueKey('watch-order-score'),
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.bold,
            color: stars ? AppColors.ratingStar : null,
          ),
        ),
      ],
    );
  }
}
