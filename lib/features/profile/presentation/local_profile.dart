part of 'profile_page.dart';

/// Profile built from the library on this device, for use without AniList.
class _LocalProfile extends ConsumerWidget {
  const _LocalProfile();

  static const _historyLength = 8;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final anime = ref.watch(trackerLocalAnimeLibraryProvider);
    final manga = ref.watch(trackerLocalMangaLibraryProvider);
    final days = localActivityDays(
      ref.watch(libraryActivityProvider).value ?? const [],
    );
    List<AniListAnimeListEntry> entries(
      AsyncValue<TrackerLocalAnimeLibrary> library,
    ) => [
      for (final folder in library.value?.folders ?? const [])
        for (final entry in folder.entries)
          if (policy.allowsMedia(entry.mediaItem)) entry,
    ];
    final animeEntries = entries(anime);
    final mangaEntries = entries(manga);
    final recent = [...animeEntries, ...mangaEntries]
      ..sort((a, b) => (b.updatedAt ?? 0).compareTo(a.updatedAt ?? 0));

    final Widget body;
    if (recent.isNotEmpty) {
      final profile = AniListUserProfile(
        id: 0,
        name: '',
        activityHistory: days,
        animeStats: localLibraryStatistics(animeEntries, manga: false),
        mangaStats: localLibraryStatistics(mangaEntries, manga: true),
      );
      final summary = _ProfileSummary(profile: profile);
      final genres = _ProfileGenres(profile: profile);
      final activity = days.isEmpty
          ? const SizedBox.shrink()
          : _ProfileActivityHistory(days: days);
      final history = _ProfileBlock(
        title: 'History',
        onOpen: () => context.push(AppRoutes.profileHistory),
        child: Column(
          children: [
            for (final entry in recent.take(_historyLength))
              _LocalHistoryTile(
                key: ValueKey(entry.mediaItem.id),
                entry: entry,
              ),
          ],
        ),
      );
      body = LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth < 820 ||
              MediaQuery.textScalerOf(context).scale(14) > 19) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [summary, history, activity, genres],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [activity, history],
                ),
              ),
              const SizedBox(width: 32),
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [summary, genres],
                ),
              ),
            ],
          );
        },
      );
    } else if (anime.hasError || manga.hasError) {
      body = _ProfileRetry(
        label: 'Could not load the library',
        onRetry: () => retryLocalLibrary(ref),
      );
    } else if (anime.isLoading || manga.isLoading) {
      body = const _ProfileProgress();
    } else {
      body = NeutralPlaceholder(
        title: 'Nothing here yet',
        message:
            'Add a title to your library and your statistics and history will appear here.',
        icon: Icons.insights_rounded,
        height: 260,
        action: FilledButton.tonal(
          onPressed: () => context.push(AppRoutes.discovery),
          child: Text(context.t('Discovery')),
        ),
      );
    }

    return AdaptivePage(
      maxWidth: 1360,
      child: ListView(
        children: [
          PageHeading(context.t('Profile'), showBackIfPushed: true),
          const _ProfileNavigation(
            routes: [('History', AppRoutes.profileHistory)],
          ),
          const SizedBox(height: AppSpacing.lg),
          const _ConnectAniListCard(),
          const SizedBox(height: AppSpacing.xl),
          body,
        ],
      ),
    );
  }
}

class _ConnectAniListCard extends ConsumerWidget {
  const _ConnectAniListCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: AppRadius.all(AppRadius.md),
      ),
      child: Wrap(
        spacing: AppSpacing.lg,
        runSpacing: AppSpacing.md,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.t('Want the full profile?'),
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  context.t(
                    'This page is based on your MiruShin library. Connect AniList for detailed statistics, favourites, activity and friends.',
                  ),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          FilledButton.icon(
            onPressed: () => loginAniList(context, ref),
            icon: const Icon(Icons.login_rounded),
            label: Text(context.t('Sign in with AniList')),
          ),
        ],
      ),
    );
  }
}

class _LocalHistoryTile extends StatelessWidget {
  const _LocalHistoryTile({required this.entry, super.key});

  final AniListAnimeListEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = entry.mediaItem;
    final manga = item.type == MediaType.manga;
    final total = item.episodeCount;
    final updated = entry.updatedAt;
    return InkWell(
      borderRadius: AppRadius.all(AppRadius.sm),
      onTap: () =>
          context.push(AppRoutes.mediaDetailsPath(item.id), extra: item),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: AppRadius.all(AppRadius.sm),
              child: SizedBox(
                width: 42,
                height: 60,
                child: item.posterUrl.isEmpty
                    ? ColoredBox(
                        color: theme.colorScheme.surfaceContainerHigh,
                        child: const Icon(Icons.movie_outlined, size: 20),
                      )
                    : PosterImage(imageUrl: item.posterUrl),
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppText(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      context.t(libraryStatusLabel(entry.status, manga: manga)),
                      if (entry.progress > 0)
                        total != null && total > 0
                            ? '${entry.progress}/$total'
                            : '${entry.progress}',
                    ].join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (updated != null) ...[
              const SizedBox(width: AppSpacing.sm),
              Text(
                DateFormat.MMMd(
                  Localizations.localeOf(context).toString(),
                ).format(DateTime.fromMillisecondsSinceEpoch(updated * 1000)),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
