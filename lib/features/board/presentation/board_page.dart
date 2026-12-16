import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_fonts.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/platform/tv_platform.dart';
import '../../../core/responsive/app_breakpoints.dart';
import '../../../core/responsive/responsive_grid.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/app_logo.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/media_poster_card.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/page_heading.dart';
import '../../../core/widgets/poster_image.dart';
import '../../../core/widgets/section_header.dart';
import '../../../core/widgets/skeleton_box.dart';
import '../../../core/widgets/tv_directional_focus.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/library_item.dart';
import '../../../shared/models/media_item.dart';
import '../../addons/presentation/addon_catalog_shelf.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../catalog/application/catalog_repository.dart';
import '../../catalog/presentation/catalog_offline_banner.dart';
import '../../library/application/local_library_provider.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/application/anilist_library_provider.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../../tracking/presentation/anilist_entry_editor.dart';

const double _kPosterRowVerticalOverflow = AppSpacing.xxl + AppSpacing.sm;

class BoardPage extends ConsumerStatefulWidget {
  const BoardPage({super.key});

  @override
  ConsumerState<BoardPage> createState() => _BoardPageState();
}

class _BoardPageState extends ConsumerState<BoardPage> {
  late final int _heroSeed = Random().nextInt(1 << 31);

  @override
  Widget build(BuildContext context) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final AsyncValue<BoardRails> asyncRails = ref.watch(boardRailsProvider);
    final BoardRails rails = asyncRails.maybeWhen(
      skipLoadingOnReload: true,
      data: (BoardRails value) => value.where(policy.allowsRecommendation),
      orElse: BoardRails.empty,
    );
    final bool loadingInitialBoard =
        asyncRails.isLoading && !asyncRails.hasValue;
    final CatalogMode mode = ref.watch(catalogModeProvider);
    final suggestMal =
        kIsWeb &&
        mode == CatalogMode.anilist &&
        !loadingInitialBoard &&
        rails.hero == null &&
        !ref.watch(settingsProvider.select((s) => s.hasMalSession));
    final needsTmdb =
        mode == CatalogMode.tmdb &&
        !ref.watch(settingsProvider.select((s) => s.hasTmdbToken));
    final MediaItem? hero = rails.heroForSeed(
      _heroSeed,
      preferRecentMovies: mode == CatalogMode.tmdb,
    );
    final AsyncValue<List<AniListAnimeListFolder>> anilistFoldersAsync =
        mode == CatalogMode.anilist
        ? ref.watch(anilistAnimeListProvider)
        : const AsyncData<List<AniListAnimeListFolder>>(
            <AniListAnimeListFolder>[],
          );
    final TrackerLocalAnimeLibrary? localAnimeLibrary =
        mode == CatalogMode.anilist
        ? ref
              .watch(trackerLocalAnimeLibraryProvider)
              .maybeWhen(
                skipLoadingOnReload: true,
                data: (TrackerLocalAnimeLibrary value) => value,
                orElse: () => null,
              )
        : null;
    final List<AniListAnimeListFolder> anilistFolders =
        mode == CatalogMode.anilist
        ? effectiveTrackerAnimeLibrary(
            providerFolders: anilistFoldersAsync.maybeWhen(
              skipLoadingOnReload: true,
              data: (List<AniListAnimeListFolder> value) => value,
              orElse: () => const <AniListAnimeListFolder>[],
            ),
            local: localAnimeLibrary,
            optimistic: ref.watch(trackerLibraryOptimisticMutationsProvider),
            useLocalFallback: !anilistFoldersAsync.hasValue,
          )
        : const <AniListAnimeListFolder>[];
    final List<AniListAnimeListEntry> watchingEntries =
        (anilistFolders
                .where(
                  (AniListAnimeListFolder f) =>
                      f.status == AniListListStatus.current,
                )
                .expand((AniListAnimeListFolder f) => f.entries)
                .where(
                  (AniListAnimeListEntry e) =>
                      e.mediaItem.statusLabel != 'NOT_YET_RELEASED' &&
                      policy.allowsMedia(e.mediaItem),
                )
                .toList(growable: true)
              ..sort(
                (AniListAnimeListEntry a, AniListAnimeListEntry b) =>
                    (b.updatedAt ?? 0).compareTo(a.updatedAt ?? 0),
              ))
            .take(12)
            .toList(growable: false);
    final List<MediaItem> continueWatching = watchingEntries
        .map((AniListAnimeListEntry e) => e.mediaItem)
        .toList(growable: false);
    final Map<String, double> continueWatchingProgress = <String, double>{
      for (final AniListAnimeListEntry e in watchingEntries)
        if (e.mediaItem.episodeCount != null && e.mediaItem.episodeCount! > 0)
          e.mediaItem.id: (e.progress / e.mediaItem.episodeCount!).clamp(
            0.0,
            1.0,
          ),
    };
    final Map<String, String> statusBadges = mode == CatalogMode.anilist
        ? _anilistStatusBadges(anilistFolders, context)
        : const <String, String>{};
    final Map<String, AniListAnimeListEntry> anilistEntryMap =
        mode == CatalogMode.anilist
        ? _anilistEntryMap(anilistFolders)
        : const <String, AniListAnimeListEntry>{};
    final List<MediaItem> recentlyAdded = mode == CatalogMode.tmdb
        ? ref
              .watch(localLibraryProvider)
              .where(
                (LibraryItem item) =>
                    item.mediaItem.id.startsWith('tmdb:') &&
                    policy.allowsMedia(item.mediaItem),
              )
              .take(12)
              .map((LibraryItem item) => item.mediaItem)
              .toList(growable: false)
        : const <MediaItem>[];
    final reading = mode == CatalogMode.anilist
        ? [
            ...?ref
                .watch(trackerLocalMangaLibraryProvider)
                .asData
                ?.value
                .folders
                .where((f) => f.status == AniListListStatus.current)
                .expand((f) => f.entries)
                .where((e) => policy.allowsMedia(e.mediaItem)),
          ]
        : <AniListAnimeListEntry>[];
    reading.sort((a, b) => (b.updatedAt ?? 0).compareTo(a.updatedAt ?? 0));
    if (loadingInitialBoard && continueWatching.isEmpty && reading.isEmpty) {
      const Widget loadingPage = AdaptivePage(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _BoardHeading(),
            SizedBox(height: AppSpacing.md),
            Expanded(
              child: Align(
                alignment: Alignment.topCenter,
                child: _BoardHeroSkeleton(),
              ),
            ),
          ],
        ),
      );
      return TvPlatform.isAndroidTv
          ? const TvDirectionalFocus(child: loadingPage)
          : loadingPage;
    }
    final Widget page = AdaptivePage(
      onRefresh: () async {
        ref.invalidate(_deferredShelfProvider);
        final updated = ref.refresh(boardRailsProvider.future);
        await updated;
      },
      child: _BoardScroll(
        children: <Widget>[
          const _BoardHeading(),
          const SizedBox(height: AppSpacing.md),
          const CatalogOfflineBanner(),
          if (loadingInitialBoard && hero == null)
            const _BoardHeroSkeleton()
          else if (hero == null)
            NeutralPlaceholder(
              title: context.t(
                needsTmdb
                    ? 'TMDB access is not configured'
                    : 'Could not load catalog',
              ),
              message: context.t(
                needsTmdb
                    ? 'Add a personal TMDB read token in API connections or switch to AniList. Your saved titles are still available.'
                    : suggestMal
                    ? 'Try again or connect MyAnimeList to use it when AniList is unavailable.'
                    : 'Try again to load the latest titles.',
              ),
              height: 340,
              icon: Icons.movie_filter_rounded,
              action: Wrap(
                alignment: WrapAlignment.center,
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: <Widget>[
                  if (needsTmdb)
                    FilledButton.tonal(
                      onPressed: () => ref
                          .read(catalogModeProvider.notifier)
                          .setMode(CatalogMode.anilist),
                      child: Text(context.t('Switch to AniList')),
                    )
                  else
                    FilledButton.tonal(
                      onPressed: () => ref.invalidate(boardRailsProvider),
                      child: Text(context.t('Retry')),
                    ),
                  if (mode == CatalogMode.tmdb)
                    TextButton(
                      onPressed: () => context.go(
                        '${AppRoutes.settings}?section=connections',
                      ),
                      child: Text(context.t('Settings')),
                    ),
                ],
              ),
            )
          else
            _HeroSection(
              item: policy.forDisplay(localizedCatalogItem(ref, hero)),
              mode: mode,
            ),
          if (mode == CatalogMode.tmdb
              ? rails.recentMovies.isNotEmpty
              : continueWatching.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.xxl),
            _MediaSection(
              title: context.t(
                mode == CatalogMode.tmdb
                    ? 'Recently Aired Movies'
                    : 'Continue Watching',
              ),
              items: mode == CatalogMode.tmdb
                  ? rails.recentMovies
                  : continueWatching,
              progressMap: mode == CatalogMode.tmdb
                  ? const <String, double>{}
                  : continueWatchingProgress,
              statusBadgeMap: {
                if (mode == CatalogMode.anilist)
                  for (final e in watchingEntries)
                    if (e.progress > 0)
                      e.mediaItem.id: context.tf('Episode {n}', {
                        'n': e.progress,
                      }),
              },
              anilistEntryMap: anilistEntryMap,
              enableAniListEditing: mode == CatalogMode.anilist,
              loadMoreQuery: mode == CatalogMode.tmdb
                  ? const _BoardLoadMoreQuery(
                      type: MediaType.movie,
                      filter: 'New Releases',
                    )
                  : null,
            ),
          ],
          if (mode == CatalogMode.anilist) ...<Widget>[
            if (reading.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xl),
              _MediaSection(
                title: context.t('Continue Reading'),
                items: [for (final e in reading.take(12)) e.mediaItem],
                statusBadgeMap: {
                  for (final e in reading.take(12))
                    if (e.progress > 0)
                      e.mediaItem.id: context.tf('Chapter {n}', {
                        'n': e.progress,
                      }),
                },
              ),
            ],
            for (final String filter in _anilistBoardFilters)
              if (_anilistBoardItems(rails, filter).isNotEmpty) ...<Widget>[
                const SizedBox(height: AppSpacing.xxl),
                _MediaSection(
                  title: context.t(filter),
                  items: _anilistBoardItems(rails, filter),
                  loadMoreQuery: _BoardLoadMoreQuery(
                    filter: filter,
                    anilistKind: 'anime',
                  ),
                  statusBadgeMap: statusBadges,
                  anilistEntryMap: anilistEntryMap,
                  enableAniListEditing: true,
                ),
              ],
            if (hero != null)
              for (final filter in _anilistBoardFilters.skip(3))
                if (!rails.additionalSections.containsKey(filter))
                  _DeferredShelf(
                    key: ValueKey(filter),
                    filter: filter,
                    badges: statusBadges,
                    entries: anilistEntryMap,
                  ),
          ] else ...<Widget>[
            if (rails.recentSeries.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.xxl),
              _MediaSection(
                title: context.t('Recently Aired Series'),
                items: rails.recentSeries,
                loadMoreQuery: const _BoardLoadMoreQuery(
                  type: MediaType.series,
                  filter: 'Popular',
                ),
              ),
            ],
            if (rails.topAnime.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.xxl),
              _MediaSection(
                title: context.t('Top Anime'),
                items: rails.topAnime,
                loadMoreQuery: const _BoardLoadMoreQuery(
                  type: MediaType.anime,
                  filter: 'Popular',
                ),
              ),
            ],
            if (recentlyAdded.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.xxl),
              _MediaSection(
                title: context.t('Recently Added to Library'),
                items: recentlyAdded,
              ),
            ],
          ],
          const AddonContinueReading(),
          const AddonCatalogShelf(),
          const SizedBox(height: AppSpacing.xxl),
        ],
      ),
    );
    return TvPlatform.isAndroidTv ? TvDirectionalFocus(child: page) : page;
  }
}

class _BoardScroll extends StatelessWidget {
  const _BoardScroll({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    const key = ValueKey<String>('board-page-scroll-view');
    if (kIsWeb) {
      // Build each shelf only when it approaches the viewport. Keep visited
      // sections alive so returning does not reset pagination or refetch rows.
      return ListView.custom(
        key: key,
        physics: AdaptivePage.refreshPhysics,
        padding: EdgeInsets.zero,
        clipBehavior: Clip.none,
        cacheExtent: 180,
        childrenDelegate: SliverChildListDelegate(
          [
            for (final child in children)
              KeepAlive(
                key: child.key,
                keepAlive: true,
                child: RepaintBoundary(child: child),
              ),
          ],
          addAutomaticKeepAlives: false,
          addRepaintBoundaries: false,
          addSemanticIndexes: false,
        ),
      );
    }
    return SingleChildScrollView(
      key: key,
      clipBehavior: Clip.none,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}

class _DeferredShelf extends ConsumerStatefulWidget {
  const _DeferredShelf({
    super.key,
    required this.filter,
    required this.badges,
    required this.entries,
  });
  final String filter;
  final Map<String, String> badges;
  final Map<String, AniListAnimeListEntry> entries;
  @override
  ConsumerState<_DeferredShelf> createState() => _DeferredShelfState();
}

final _deferredShelfProvider = FutureProvider.autoDispose
    .family<List<MediaItem>, String>((ref, filter) async {
      final repository = ref.watch(activeCatalogRepositoryProvider);
      if (repository == null) return [];
      return repository.discover(
        search: '',
        type: null,
        filter: filter,
        page: 1,
        pageSize: 24,
        anilistKind: 'anime',
      );
    });

class _DeferredShelfState extends ConsumerState<_DeferredShelf> {
  bool opened = false;
  @override
  Widget build(BuildContext context) {
    final request = _deferredShelfProvider(widget.filter);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: opened
          ? ref
                .watch(request)
                .when(
                  loading: () => const LinearProgressIndicator(),
                  error: (_, _) => TextButton(
                    onPressed: () => ref.invalidate(request),
                    child: Text(context.t('Retry')),
                  ),
                  data: (items) => items.isEmpty
                      ? ListTile(
                          title: Text(context.t(widget.filter)),
                          trailing: IconButton(
                            tooltip: context.t('Retry'),
                            icon: const Icon(Icons.refresh),
                            onPressed: () => ref.invalidate(request),
                          ),
                        )
                      : _MediaSection(
                          title: context.t(widget.filter),
                          items: items,
                          statusBadgeMap: widget.badges,
                          anilistEntryMap: widget.entries,
                          enableAniListEditing: true,
                          loadMoreQuery: _BoardLoadMoreQuery(
                            filter: widget.filter,
                            anilistKind: 'anime',
                          ),
                        ),
                )
          : ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.t(widget.filter)),
              trailing: const Icon(Icons.expand_more),
              onTap: () => setState(() => opened = true),
            ),
    );
  }
}

class _BoardHeading extends StatelessWidget {
  const _BoardHeading();

  @override
  Widget build(BuildContext context) {
    final bool compact =
        MediaQuery.sizeOf(context).width < AppBreakpoints.compact;
    void search() => context.go(AppRoutes.discoverySearch);
    final Widget searchButton = compact
        ? IconButton(
            tooltip: context.t('Search'),
            onPressed: search,
            icon: const Icon(Icons.search_rounded),
          )
        : TextButton.icon(
            onPressed: search,
            icon: const Icon(Icons.search_rounded, size: 18),
            label: Text(context.t('Search titles')),
          );
    if (compact) {
      return Row(
        children: <Widget>[
          const Expanded(child: AppLogo()),
          searchButton,
        ],
      );
    }
    return PageHeading(context.t('Board'), action: searchButton);
  }
}

class _BoardHeroSkeleton extends ConsumerWidget {
  const _BoardHeroSkeleton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final compactMode = ref.watch(
      settingsProvider.select((s) => s.compactMode),
    );
    const lines = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SkeletonBox(width: 85, height: 12, radius: 3),
        SizedBox(height: 12),
        SkeletonBox(width: 230, height: 28, radius: 4),
        SizedBox(height: 16),
        SkeletonBox(width: 185, height: 12, radius: 3),
      ],
    );
    return Semantics(
      label: context.t('Loading...'),
      child: LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth < 650 || compactMode) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const AspectRatio(
                  aspectRatio: 2.1,
                  child: SkeletonBox(radius: 8),
                ),
                const SizedBox(height: 16),
                lines,
              ],
            );
          }
          return SizedBox(
            height: 205,
            child: Row(
              children: [
                const Expanded(
                  flex: 4,
                  child: Padding(padding: EdgeInsets.all(24), child: lines),
                ),
                const Expanded(
                  flex: 5,
                  child: SkeletonBox(height: 205, radius: 10),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _BoardLoadingAnimation extends StatelessWidget {
  const _BoardLoadingAnimation({required this.height});

  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: height,
      child: Center(
        child: Semantics(
          label: context.t('Loading...'),
          child: const SizedBox.square(
            dimension: 42,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
        ),
      ),
    );
  }
}

const List<String> _anilistBoardFilters = <String>[
  'Trending',
  'Popular',
  'Top Rated',
  'Favorites',
  'Airing',
  'Upcoming',
  'Finished',
  'Newest',
  'Recently Updated',
];

List<MediaItem> _anilistBoardItems(BoardRails rails, String filter) {
  return switch (filter) {
    'Trending' => rails.recentMovies,
    'Popular' => rails.recentSeries,
    'Top Rated' => rails.topAnime,
    _ => rails.additionalSection(filter),
  };
}

Map<String, String> _anilistStatusBadges(
  List<AniListAnimeListFolder> folders,
  BuildContext context,
) {
  final Map<String, String> badges = <String, String>{};
  for (final AniListAnimeListFolder folder in folders) {
    for (final AniListAnimeListEntry entry in folder.entries) {
      final String label = context.t(entry.status.label);
      badges[entry.mediaItem.id] = label;
      final String? anilistId = entry.mediaItem.externalIds['anilist'];
      if (anilistId != null && anilistId.isNotEmpty) {
        badges['anilist:$anilistId'] = label;
        badges['anilist:manga:$anilistId'] = label;
      }
      final String? malId = entry.mediaItem.externalIds['mal'];
      if (malId != null && malId.isNotEmpty) {
        badges['mal:$malId'] = label;
      }
      final String? shikimoriId = entry.mediaItem.externalIds['shikimori'];
      if (shikimoriId != null && shikimoriId.isNotEmpty) {
        badges['shikimori:$shikimoriId'] = label;
      }
    }
  }
  return badges;
}

Map<String, AniListAnimeListEntry> _anilistEntryMap(
  List<AniListAnimeListFolder> folders,
) {
  final Map<String, AniListAnimeListEntry> entries =
      <String, AniListAnimeListEntry>{};
  for (final AniListAnimeListFolder folder in folders) {
    for (final AniListAnimeListEntry entry in folder.entries) {
      entries[entry.mediaItem.id] = entry;
      final String? anilistId = entry.mediaItem.externalIds['anilist'];
      if (anilistId != null && anilistId.isNotEmpty) {
        entries['anilist:$anilistId'] = entry;
        entries['anilist:manga:$anilistId'] = entry;
      }
      final String? malId = entry.mediaItem.externalIds['mal'];
      if (malId != null && malId.isNotEmpty) {
        entries['mal:$malId'] = entry;
      }
      final String? shikimoriId = entry.mediaItem.externalIds['shikimori'];
      if (shikimoriId != null && shikimoriId.isNotEmpty) {
        entries['shikimori:$shikimoriId'] = entry;
      }
    }
  }
  return entries;
}

Future<void> _openAniListEntryEditor(
  BuildContext context,
  WidgetRef ref, {
  required MediaItem item,
  required AniListAnimeListEntry? entry,
}) async {
  final AniListAnimeListEntry editableEntry =
      entry ??
      AniListAnimeListEntry(
        id: 0,
        status: AniListListStatus.planning,
        progress: 0,
        mediaItem: item,
      );
  final AniListEntryEditDraft? draft = await showAniListEntryEditor(
    context,
    ref: ref,
    entry: editableEntry,
    status: editableEntry.status,
    progress: editableEntry.progress,
    score: editableEntry.score,
    notes: editableEntry.notes,
    repeat: editableEntry.repeat,
    scoreFormat: ref.read(aniListEffectiveScoreFormatProvider),
    allowRemove: entry != null,
  );
  if (draft == null || !context.mounted) return;
  if (draft.remove && entry != null) {
    await deleteAniListEntry(context: context, entry: entry);
    return;
  }
  await saveAniListEntryEdit(
    context: context,
    entry: editableEntry,
    draft: draft,
  );
}

class _HeroSection extends ConsumerWidget {
  const _HeroSection({required this.item, required this.mode});

  final MediaItem item;
  final CatalogMode mode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final bool forceCompact = ref.watch(
      settingsProvider.select((SettingsState settings) => settings.compactMode),
    );
    final String backdrop = item.backdropUrl.trim();
    final String poster = item.posterUrl.trim();
    final bool panoramic = backdrop.isNotEmpty && backdrop != poster;
    void open() =>
        context.push(AppRoutes.mediaDetailsPath(item.id), extra: item);

    Widget image(String url, Widget fallback, {BoxFit fit = BoxFit.cover}) {
      if (url.isEmpty) return fallback;
      return PosterImage(
        imageUrl: url,
        fit: fit,
        errorWidget: (_, _, _) => fallback,
      );
    }

    final Widget actions = Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        FilledButton.tonalIcon(
          onPressed: open,
          iconAlignment: IconAlignment.end,
          icon: const Icon(Icons.arrow_forward_rounded, size: 16),
          label: Text(context.t('Details')),
        ),
        if (mode == CatalogMode.tmdb)
          TextButton.icon(
            onPressed: () async {
              await ref.read(localLibraryProvider.notifier).markWatched(item);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(context.t('Marked as watched'))),
                );
              }
            },
            icon: const Icon(Icons.check_rounded, size: 16),
            label: Text(context.t('Mark as Watched')),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool compact =
            forceCompact ||
            AppBreakpoints.classify(MediaQuery.sizeOf(context).width) ==
                WindowSizeClass.compact ||
            constraints.maxWidth < 650;
        final bool portrait = !panoramic && poster.isNotEmpty;
        final themeColors = theme.colorScheme;
        final Widget heading = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Wrap(
              spacing: 12,
              runSpacing: 3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  context.t('Featured'),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: themeColors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (item.year > 0) _HeroFact(item.year.toString()),
                if (mode != CatalogMode.anilist)
                  _HeroFact(context.t(item.type.labelKey)),
                if (item.runtimeMinutes != null || item.episodeCount != null)
                  _HeroFact(item.durationLabel),
                if (item.rating > 0)
                  _HeroFact(
                    item.rating.toStringAsFixed(1),
                    icon: Icons.star_rounded,
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Semantics(
              header: true,
              child: AppText(
                item.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: AppFonts.forMediaTitle(
                  item,
                  theme.textTheme.displayLarge?.copyWith(
                    fontSize: compact ? 27 : 36,
                    letterSpacing: compact ? -0.9 : -1.5,
                  ),
                ),
              ),
            ),
          ],
        );
        final Widget description = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (item.overview.trim().isNotEmpty) ...<Widget>[
              AppText(
                item.overview,
                maxLines: compact ? 2 : 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 10),
            ],
            actions,
          ],
        );
        final Widget caption = !compact && !portrait
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(flex: 5, child: heading),
                  const SizedBox(width: 38),
                  Expanded(flex: 4, child: description),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  heading,
                  const SizedBox(height: 10),
                  description,
                ],
              );
        final Widget artwork = RepaintBoundary(
          child: ClipRRect(
            key: const ValueKey<String>('board-hero-clip'),
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.hardEdge,
            child: Stack(
              key: const ValueKey<String>('board-hero-stack'),
              fit: StackFit.expand,
              clipBehavior: Clip.hardEdge,
              children: <Widget>[
                ColoredBox(color: themeColors.surfaceContainerHigh),
                if (panoramic)
                  image(
                    backdrop,
                    image(poster, const SizedBox.expand(), fit: BoxFit.contain),
                  )
                else
                  image(poster, const SizedBox.expand()),
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: open,
                    excludeFromSemantics: true,
                    canRequestFocus: false,
                  ),
                ),
                const Positioned(
                  key: ValueKey<String>('board-hero-bottom-hairline'),
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 1,
                  child: ColoredBox(color: Color(0x26000000)),
                ),
              ],
            ),
          ),
        );
        if (panoramic && !compact) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: ColoredBox(
              color: themeColors.surface,
              // Size the row from the caption. Artwork resolves its physical
              // pixel bounds in LayoutBuilder and has no intrinsic height.
              child: Stack(
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 196),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 4,
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: constraints.maxWidth < 840 ? 18 : 32,
                              vertical: 24,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                heading,
                                const SizedBox(height: 12),
                                description,
                              ],
                            ),
                          ),
                        ),
                        const Spacer(flex: 5),
                      ],
                    ),
                  ),
                  PositionedDirectional(
                    top: 0,
                    bottom: 0,
                    end: 0,
                    width: constraints.maxWidth * 5 / 9,
                    child: artwork,
                  ),
                ],
              ),
            ),
          );
        }
        if (portrait) {
          final double width = compact
              ? constraints.maxWidth * 0.30
              : (constraints.maxWidth * 0.23).clamp(130.0, 200.0);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              SizedBox(width: width, height: width * 1.5, child: artwork),
              SizedBox(width: compact ? 16 : 32),
              Expanded(child: caption),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (panoramic) ...<Widget>[
              SizedBox(
                height: (constraints.maxWidth / (compact ? 2.1 : 3.9)).clamp(
                  compact ? 136.0 : 185.0,
                  292.0,
                ),
                child: artwork,
              ),
              SizedBox(height: compact ? 13 : 19),
            ],
            caption,
          ],
        );
      },
    );
  }
}

class _HeroFact extends StatelessWidget {
  const _HeroFact(this.label, {this.icon});
  final String label;
  final IconData? icon;
  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (icon != null) ...<Widget>[
          Icon(
            icon,
            size: 13,
            color: Theme.of(context).brightness == Brightness.dark
                ? AppColors.warning
                : const Color(0xFF895D08),
          ),
          const SizedBox(width: 3),
        ],
        AppText(
          label,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w400,
          ),
        ),
      ],
    );
  }
}

class _BoardLoadMoreQuery {
  const _BoardLoadMoreQuery({
    required this.filter,
    this.type,
    this.anilistKind,
  });

  final String filter;
  final MediaType? type;
  final String? anilistKind;

  @override
  bool operator ==(Object other) {
    return other is _BoardLoadMoreQuery &&
        other.filter == filter &&
        other.type == type &&
        other.anilistKind == anilistKind;
  }

  @override
  int get hashCode => Object.hash(filter, type, anilistKind);
}

class _MediaSection extends ConsumerStatefulWidget {
  const _MediaSection({
    required this.title,
    required this.items,
    this.progressMap = const <String, double>{},
    this.statusBadgeMap = const <String, String>{},
    this.anilistEntryMap = const <String, AniListAnimeListEntry>{},
    this.enableAniListEditing = false,
    this.loadMoreQuery,
  });

  final String title;
  final List<MediaItem> items;
  final Map<String, double> progressMap;
  final Map<String, String> statusBadgeMap;
  final Map<String, AniListAnimeListEntry> anilistEntryMap;
  final bool enableAniListEditing;
  final _BoardLoadMoreQuery? loadMoreQuery;

  @override
  ConsumerState<_MediaSection> createState() => _MediaSectionState();
}

class _MediaSectionState extends ConsumerState<_MediaSection> {
  final List<MediaItem> _additionalItems = <MediaItem>[];
  late final ScrollController _compactScrollController;
  int _page = 1;
  int _requestSerial = 0;
  bool _loadingMore = false;
  bool _hasMore = true;
  int _pageSize = 20;
  int? _pendingPageSize;

  @override
  void initState() {
    super.initState();
    _compactScrollController = ScrollController()
      ..addListener(_onCompactScroll);
  }

  @override
  void dispose() {
    _compactScrollController
      ..removeListener(_onCompactScroll)
      ..dispose();
    super.dispose();
  }

  void _onCompactScroll() {
    if (!_compactScrollController.hasClients ||
        _compactScrollController.position.pixels <= 0 ||
        _compactScrollController.position.extentAfter > 220) {
      return;
    }
    unawaited(_loadMore(pageSize: 20, compact: true));
  }

  @override
  void didUpdateWidget(covariant _MediaSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loadMoreQuery != widget.loadMoreQuery ||
        !identical(oldWidget.items, widget.items)) {
      _requestSerial += 1;
      _additionalItems.clear();
      _page = 1;
      _loadingMore = false;
      _hasMore = true;
    }
  }

  void _schedulePageSize(int pageSize) {
    if (_pageSize == pageSize || _pendingPageSize == pageSize) return;
    _pendingPageSize = pageSize;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pendingPageSize != pageSize) return;
      _pendingPageSize = null;
      if (_pageSize == pageSize) return;
      setState(() {
        _requestSerial += 1;
        _additionalItems.clear();
        _page = 1;
        _loadingMore = false;
        _hasMore = true;
        _pageSize = pageSize;
      });
    });
  }

  List<MediaItem> _visibleItems({
    required int pageSize,
    required bool compact,
  }) {
    final Set<String> seen = <String>{};
    final Iterable<MediaItem> initialItems =
        !compact && widget.loadMoreQuery != null
        ? widget.items.take(pageSize)
        : widget.items;
    return <MediaItem>[
      ...initialItems,
      ..._additionalItems,
    ].where((MediaItem item) => seen.add(item.id)).toList(growable: false);
  }

  Future<void> _loadMore({required int pageSize, required bool compact}) async {
    final _BoardLoadMoreQuery? query = widget.loadMoreQuery;
    if (query == null || _loadingMore || !_hasMore) return;

    final CatalogRepository? repository = ref.read(
      activeCatalogRepositoryProvider,
    );
    if (repository == null) {
      setState(() => _hasMore = false);
      return;
    }

    final int requestId = ++_requestSerial;
    final int nextPage = _page + 1;
    setState(() => _loadingMore = true);
    try {
      final List<MediaItem> nextItems = await repository.discover(
        search: '',
        type: query.type,
        filter: query.filter,
        page: nextPage,
        pageSize: pageSize,
        anilistKind: query.anilistKind,
      );
      if (!mounted || requestId != _requestSerial) return;

      final Set<String> seen = _visibleItems(
        pageSize: pageSize,
        compact: compact,
      ).map((MediaItem item) => item.id).toSet();
      setState(() {
        _additionalItems.addAll(
          nextItems.where((MediaItem item) => seen.add(item.id)),
        );
        if (nextItems.isNotEmpty) _page = nextPage;
        _hasMore = nextItems.length >= pageSize;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || requestId != _requestSerial) return;
      setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final bool forceCompact = ref.watch(
      settingsProvider.select(
        (SettingsState settings) => settings.compactCards,
      ),
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool compact =
            AppBreakpoints.classify(
              constraints.maxWidth,
              forceCompact: forceCompact,
            ) ==
            WindowSizeClass.compact;
        final int columns = responsiveGridColumnCount(
          availableWidth: constraints.maxWidth,
          minItemWidth: 168,
          maxColumns: 8,
          maxColumnsForWidth: MediaPosterCard.maxGridColumns,
        );
        final int pageSize = compact ? 20 : columns * 3;
        _schedulePageSize(pageSize);
        final List<MediaItem> items = _visibleItems(
          pageSize: pageSize,
          compact: compact,
        ).where(policy.allowsMedia).toList();
        final VoidCallback? onShowMore = widget.loadMoreQuery == null
            ? null
            : () => unawaited(_loadMore(pageSize: pageSize, compact: compact));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              title: widget.title,
              trailing: compact && constraints.maxWidth >= 540
                  ? ListenableBuilder(
                      listenable: _compactScrollController,
                      builder: (context, _) {
                        final pos = _compactScrollController.hasClients
                            ? _compactScrollController.position
                            : null;
                        void move(int direction) {
                          if (!_compactScrollController.hasClients) return;
                          final current = _compactScrollController.position;
                          _compactScrollController.animateTo(
                            (current.pixels +
                                    direction * current.viewportDimension * .85)
                                .clamp(0, current.maxScrollExtent)
                                .toDouble(),
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                          );
                        }

                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: MaterialLocalizations.of(
                                context,
                              ).previousPageTooltip,
                              onPressed:
                                  pos != null &&
                                      pos.hasContentDimensions &&
                                      pos.extentBefore > 0
                                  ? () => move(-1)
                                  : null,
                              icon: const Icon(Icons.chevron_left_rounded),
                            ),
                            IconButton(
                              tooltip: MaterialLocalizations.of(
                                context,
                              ).nextPageTooltip,
                              onPressed:
                                  pos == null ||
                                      !pos.hasContentDimensions ||
                                      pos.extentAfter > 0
                                  ? () => move(1)
                                  : null,
                              icon: const Icon(Icons.chevron_right_rounded),
                            ),
                          ],
                        );
                      },
                    )
                  : null,
            ),
            if (items.isEmpty)
              const _BoardLoadingAnimation(height: 240)
            else ...<Widget>[
              if (compact)
                SizedBox(
                  height: MediaPosterCard.extentFor(context, 156),
                  child: ClipRect(
                    key: const ValueKey<String>(
                      'media-section-horizontal-clip',
                    ),
                    clipper: const _HorizontalPosterRowClipper(),
                    child: ListView.separated(
                      key: const ValueKey<String>(
                        'media-section-horizontal-list',
                      ),
                      controller: _compactScrollController,
                      scrollDirection: Axis.horizontal,
                      clipBehavior: Clip.none,
                      itemCount: items.length + (_loadingMore ? 1 : 0),
                      separatorBuilder: (_, _) =>
                          const SizedBox(width: AppSpacing.md),
                      itemBuilder: (BuildContext context, int index) {
                        if (index == items.length) {
                          return const SizedBox(
                            key: ValueKey<String>('compact-row-loading-more'),
                            width: 64,
                            child: Center(
                              child: SizedBox.square(
                                dimension: 24,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            ),
                          );
                        }
                        final MediaItem item = items[index];
                        final AniListAnimeListEntry? entry =
                            widget.anilistEntryMap[item.id];
                        final VoidCallback? editAniListEntry =
                            widget.enableAniListEditing
                            ? () => unawaited(
                                _openAniListEntryEditor(
                                  context,
                                  ref,
                                  item: item,
                                  entry: entry,
                                ),
                              )
                            : null;
                        return SizedBox(
                          width: 156,
                          child: MediaPosterCard(
                            item: item,
                            compact: false,
                            watchProgress: widget.progressMap[item.id],
                            statusBadgeLabel: widget.statusBadgeMap[item.id],
                            ratingStarColor: AppColors.warning,
                            onTap: () => context.push(
                              AppRoutes.mediaDetailsPath(item.id),
                              extra: item,
                            ),
                            onLongPress: editAniListEntry,
                            onSecondaryTap: editAniListEntry,
                          ),
                        );
                      },
                    ),
                  ),
                )
              else
                ResponsiveGrid(
                  itemCount: items.length,
                  maxColumns: 8,
                  maxColumnsForWidth: MediaPosterCard.maxGridColumns,
                  mainAxisExtent: MediaPosterCard.extentFor(
                    context,
                    (constraints.maxWidth - (columns - 1) * AppSpacing.lg) /
                        columns,
                  ),
                  clipBehavior: Clip.none,
                  itemBuilder: (BuildContext context, int index) {
                    final MediaItem item = items[index];
                    final AniListAnimeListEntry? entry =
                        widget.anilistEntryMap[item.id];
                    final VoidCallback? editAniListEntry =
                        widget.enableAniListEditing
                        ? () => unawaited(
                            _openAniListEntryEditor(
                              context,
                              ref,
                              item: item,
                              entry: entry,
                            ),
                          )
                        : null;
                    return MediaPosterCard(
                      item: item,
                      watchProgress: widget.progressMap[item.id],
                      statusBadgeLabel: widget.statusBadgeMap[item.id],
                      ratingStarColor: AppColors.warning,
                      onTap: () => context.push(
                        AppRoutes.mediaDetailsPath(item.id),
                        extra: item,
                      ),
                      onLongPress: editAniListEntry,
                      onSecondaryTap: editAniListEntry,
                    );
                  },
                ),
              if (!compact && onShowMore != null) ...<Widget>[
                const SizedBox(height: AppSpacing.lg),
                Center(
                  child: _SectionLoadMoreButton(
                    onPressed: onShowMore,
                    loading: _loadingMore,
                    hasMore: _hasMore,
                  ),
                ),
              ],
            ],
          ],
        );
      },
    );
  }
}

class _HorizontalPosterRowClipper extends CustomClipper<Rect> {
  const _HorizontalPosterRowClipper();

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
    0,
    -_kPosterRowVerticalOverflow,
    size.width,
    size.height + _kPosterRowVerticalOverflow,
  );

  @override
  bool shouldReclip(_HorizontalPosterRowClipper oldClipper) => false;
}

class _SectionLoadMoreButton extends StatelessWidget {
  const _SectionLoadMoreButton({
    required this.onPressed,
    required this.loading,
    required this.hasMore,
  });

  final VoidCallback onPressed;
  final bool loading;
  final bool hasMore;

  @override
  Widget build(BuildContext context) {
    if (!hasMore) {
      return Text(
        context.t('All caught up'),
        style: Theme.of(context).textTheme.labelLarge,
      );
    }
    return OutlinedButton.icon(
      onPressed: loading ? null : onPressed,
      icon: loading
          ? const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.expand_more_rounded),
      label: Text(context.t(loading ? 'Loading more' : 'Load more')),
    );
  }
}
