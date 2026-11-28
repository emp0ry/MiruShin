import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_animations.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/platform/url_opener.dart';
import '../../../core/responsive/app_breakpoints.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/glass_card.dart';
import '../../../core/widgets/metadata_chip.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/page_back_button.dart';
import '../../../core/widgets/section_header.dart';
import '../../../core/widgets/skeleton_box.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/library_item.dart';
import '../../../shared/models/media_item.dart';
import '../../../shared/utils/media_status_formatter.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../catalog/presentation/catalog_offline_banner.dart';
import '../../library/application/local_library_provider.dart';
import '../../library/presentation/anilist_progress_sync_notice.dart';
import '../../library/presentation/local_library_editor.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../metadata/data/shikimori_client.dart';
import '../../player/data/youtube_trailer_resolver.dart';
import '../../player/domain/player_models.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/application/anilist_library_provider.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../../tracking/presentation/anilist_entry_editor.dart';
import '../../tracking/presentation/anilist_favorite_button.dart';
import '../application/imdb_rating_provider.dart';
import '../data/anime_themes_client.dart';
import 'fanart_gallery.dart';
import 'media_links_dialog.dart';
import 'poster_fullscreen_viewer.dart';
import 'watch_order_section.dart';

const double _kDetailsHeroHeight = 420;
const double _kCompactDetailsHeroHeight = 380;

class MediaDetailsPage extends ConsumerStatefulWidget {
  const MediaDetailsPage({required this.id, this.initialItem, super.key});

  final String id;
  final MediaItem? initialItem;

  @override
  ConsumerState<MediaDetailsPage> createState() => _MediaDetailsPageState();
}

class _MediaDetailsPageState extends ConsumerState<MediaDetailsPage> {
  String? _stickyTrailerItemId;
  MediaTrailer? _stickyTrailer;

  @override
  void didUpdateWidget(covariant MediaDetailsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      _stickyTrailerItemId = null;
      _stickyTrailer = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<MediaItem?> asyncDetails = ref.watch(
      mediaDetailsProvider(widget.id),
    );
    final MediaItem? details = asyncDetails.maybeWhen(
      data: (MediaItem? item) => item,
      orElse: () => null,
    );
    final MediaItem? item = _withStickyTrailer(details ?? widget.initialItem);
    final Widget pageState;
    if (item == null && asyncDetails.isLoading) {
      pageState = const SkeletonBox(
        key: ValueKey<String>('details-loading'),
        height: _kDetailsHeroHeight,
        radius: AppRadius.xxl,
      );
    } else if (item == null) {
      pageState = NeutralPlaceholder(
        key: const ValueKey<String>('details-unavailable'),
        title: context.t('Details unavailable'),
        message: context.t(
          'Metadata details could not be loaded. Check your settings.',
        ),
        height: 420,
        icon: Icons.info_outline_rounded,
        action: OutlinedButton.icon(
          onPressed: () => context.go(AppRoutes.discovery),
          icon: const Icon(Icons.explore_rounded),
          label: Text(context.t('Discovery')),
        ),
      );
    } else {
      pageState = Column(
        key: ValueKey<String>('details-${item.id}'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _DetailsHero(item: item),
          const SizedBox(height: AppSpacing.xxl),
          _DetailsBody(item: item),
        ],
      );
    }

    return AdaptivePage(
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const CatalogOfflineBanner(),
            AnimatedSwitcher(
              duration: AppAnimations.duration(context, AppAnimations.medium),
              switchInCurve: AppAnimations.emphasized,
              switchOutCurve: AppAnimations.exit,
              layoutBuilder:
                  (Widget? currentChild, List<Widget> previousChildren) {
                    return Stack(
                      alignment: Alignment.topCenter,
                      children: <Widget>[...previousChildren, ?currentChild],
                    );
                  },
              transitionBuilder: (Widget child, Animation<double> animation) {
                return FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0, 0.012),
                      end: Offset.zero,
                    ).animate(animation),
                    child: child,
                  ),
                );
              },
              child: pageState,
            ),
          ],
        ),
      ),
    );
  }

  MediaItem? _withStickyTrailer(MediaItem? item) {
    if (item == null) {
      return null;
    }

    final MediaTrailer? trailer = item.trailer;
    if (trailer != null && trailer.isYouTube && trailer.youtubeId.isNotEmpty) {
      _stickyTrailerItemId = item.id;
      _stickyTrailer = trailer;
      return item;
    }

    final MediaTrailer? sticky = _stickyTrailer;
    if (sticky != null && _stickyTrailerItemId == item.id) {
      return item.copyWith(trailer: sticky);
    }

    return item;
  }
}

class _DetailsBody extends ConsumerWidget {
  const _DetailsBody({required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final CatalogMode mode =
        catalogModeForMediaId(item.id) ?? ref.watch(catalogModeProvider);
    final bool hasAniListInfo =
        mode == CatalogMode.anilist &&
        (item.externalIds['anilist_source'] != null ||
            item.externalIds['anilist_studios'] != null ||
            item.externalIds['anilist_tags'] != null ||
            item.externalIds['anilist_format'] != null ||
            item.externalIds['anilist_relation_type'] != null ||
            item.externalIds['anilist_popularity'] != null ||
            item.episodeCount != null ||
            item.genres.isNotEmpty);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _ActionPanel(item: item),
        if (mode == CatalogMode.anilist && !_isAniListManga(item))
          AniListProgressSyncNotice(mediaId: item.id),
        const SizedBox(height: AppSpacing.xxl),
        _OverviewPanel(item: item),
        if (hasAniListInfo) ...<Widget>[
          const SizedBox(height: AppSpacing.xxl),
          _AniListInfoPanel(item: item),
        ],
        FanartGallerySection(item: item),
        if (item.type == MediaType.anime) ...<Widget>[
          const SizedBox(height: AppSpacing.xxl),
          _AnimeThemesPanel(item: item),
        ],
        WatchOrderSection(item: item),
        if (mode == CatalogMode.tmdb && item.seasons.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.xxl),
          _SeasonsPanel(item: item),
        ],
      ],
    );
  }
}

AniListAnimeListEntry? _findAniListEntry(WidgetRef ref, MediaItem item) {
  final MediaIdentity identity = MediaIdentity.fromExternalIds(
    item.externalIds,
    mediaId: item.id,
  );
  if (!identity.hasProviderId) return null;

  final bool isManga = _isAniListManga(item);
  final bool useTrackerSource = ref.watch(
    settingsProvider.select(
      (SettingsState settings) => !settings.hasAniListSession,
    ),
  );
  final AsyncValue<List<AniListAnimeListFolder>> fullAsync = ref.watch(
    isManga
        ? useTrackerSource
              ? trackerMangaListProvider
              : anilistMangaListProvider
        : useTrackerSource
        ? trackerAnimeListProvider
        : anilistAnimeListProvider,
  );
  List<AniListAnimeListFolder> fullFolders = fullAsync.maybeWhen(
    skipLoadingOnReload: true,
    data: (List<AniListAnimeListFolder> folders) => folders,
    orElse: () => const <AniListAnimeListFolder>[],
  );
  final TrackerLocalAnimeLibrary? local = ref
      .watch(
        isManga
            ? trackerLocalMangaLibraryProvider
            : trackerLocalAnimeLibraryProvider,
      )
      .maybeWhen(
        skipLoadingOnReload: true,
        data: (TrackerLocalAnimeLibrary value) => value,
        orElse: () => null,
      );
  final List<TrackerLibraryOptimisticMutation> optimistic = isManga
      ? const <TrackerLibraryOptimisticMutation>[]
      : ref.watch(trackerLibraryOptimisticMutationsProvider);
  fullFolders = effectiveTrackerAnimeLibrary(
    providerFolders: fullFolders,
    local: local,
    optimistic: optimistic,
    useLocalFallback: !fullAsync.hasValue,
  );
  final AniListAnimeListEntry? fullEntry = _findAniListEntryInFolders(
    identity,
    fullFolders,
  );
  if (fullEntry != null) return fullEntry;

  final AsyncValue<List<AniListAnimeListFolder>> previewAsync = ref.watch(
    isManga
        ? useTrackerSource
              ? trackerMangaListProvider
              : anilistMangaPreviewListProvider
        : useTrackerSource
        ? trackerAnimeListProvider
        : anilistAnimePreviewListProvider,
  );
  List<AniListAnimeListFolder> previewFolders = previewAsync.maybeWhen(
    skipLoadingOnReload: true,
    data: (List<AniListAnimeListFolder> folders) => folders,
    orElse: () => const <AniListAnimeListFolder>[],
  );
  previewFolders = effectiveTrackerAnimeLibrary(
    providerFolders: previewFolders,
    local: local,
    optimistic: optimistic,
    useLocalFallback: !previewAsync.hasValue,
    statuses: const <AniListListStatus>{
      AniListListStatus.current,
      AniListListStatus.repeating,
    },
  );
  return _findAniListEntryInFolders(identity, previewFolders);
}

AniListAnimeListEntry? _findAniListEntryInFolders(
  MediaIdentity identity,
  List<AniListAnimeListFolder> folders,
) {
  for (final AniListAnimeListFolder folder in folders) {
    for (final AniListAnimeListEntry entry in folder.entries) {
      final MediaIdentity entryIdentity = MediaIdentity.fromExternalIds(
        entry.mediaItem.externalIds,
        mediaId: entry.mediaItem.id,
      );
      if (entryIdentity.matches(identity)) {
        return entry;
      }
    }
  }
  return null;
}

bool _isAniListManga(MediaItem item) {
  return item.externalIds['anilist_type'] == 'MANGA' ||
      item.id.toLowerCase().startsWith('anilist:manga:');
}

bool _isAniListAnime(MediaItem item) {
  if (_isAniListManga(item) || item.type != MediaType.anime) return false;
  return item.externalIds['anilist_type'] == 'ANIME' ||
      RegExp(r'^(anilist|mal|shikimori):\d+$').hasMatch(item.id) ||
      item.externalIds['anilist'] != null ||
      item.externalIds['mal'] != null ||
      item.externalIds['shikimori'] != null;
}

String _aniListStatusLabel(AniListListStatus status, MediaItem item) {
  final bool isManga = _isAniListManga(item);
  return switch (status) {
    AniListListStatus.current => isManga ? 'Reading' : 'Watching',
    AniListListStatus.planning => 'Planning',
    AniListListStatus.completed => 'Finished',
    AniListListStatus.dropped => 'Dropped',
    AniListListStatus.paused => 'Paused',
    AniListListStatus.repeating => isManga ? 'Rereading' : 'Rewatching',
  };
}

String _personalStatusLabel(WidgetRef ref, MediaItem item, CatalogMode mode) {
  if (mode == CatalogMode.anilist) {
    final AniListAnimeListEntry? entry = _findAniListEntry(ref, item);
    return entry == null ? '' : _aniListStatusLabel(entry.status, item);
  }

  final List<LibraryItem> library = ref.watch(localLibraryProvider);
  for (final LibraryItem current in library) {
    if (current.mediaItem.id == item.id) {
      return current.status.label;
    }
  }
  return '';
}

String _formatMediaFormat(String raw) {
  final String value = raw.trim();
  if (value.isEmpty) return '';
  return switch (value.toUpperCase()) {
    'TV' => 'TV',
    'TV_SHORT' => 'TV Short',
    'MOVIE' => 'Movie',
    'SPECIAL' => 'Special',
    'OVA' => 'OVA',
    'ONA' => 'ONA',
    'MUSIC' => 'Music',
    'MANGA' => 'Manga',
    'NOVEL' => 'Novel',
    'ONE_SHOT' => 'One Shot',
    _ => _titleCaseToken(value),
  };
}

String _mediaKindLabel(MediaItem item, {String? fallbackFormat}) {
  final String format = _formatMediaFormat(
    item.externalIds['anilist_format'] ??
        item.externalIds['mal_media_type'] ??
        fallbackFormat ??
        '',
  );
  final String relation = _formatRelationType(
    item.externalIds['anilist_relation_type'] ?? '',
  );
  if (format.isNotEmpty && relation.isNotEmpty) {
    return '$format · $relation';
  }
  return format.isNotEmpty ? format : relation;
}

String _formatRelationType(String raw) {
  final String value = raw.trim();
  if (value.isEmpty) return '';
  return switch (value.toUpperCase()) {
    'SIDE_STORY' => 'Side Story',
    'SPIN_OFF' => 'Spin-off',
    'PREQUEL' => 'Prequel',
    'SEQUEL' => 'Sequel',
    'ADAPTATION' => 'Adaptation',
    'ALTERNATIVE' => 'Alternative',
    'SUMMARY' => 'Summary',
    'OTHER' => 'Other',
    _ => _titleCaseToken(value),
  };
}

String _titleCaseToken(String value) {
  return value
      .split(RegExp(r'[_\s]+'))
      .where((String part) => part.isNotEmpty)
      .map((String part) {
        if (part.length <= 3 && part.toUpperCase() == part) return part;
        final String lower = part.toLowerCase();
        return '${lower[0].toUpperCase()}${lower.substring(1)}';
      })
      .join(' ');
}

String _episodeCountLabel(MediaItem item) {
  final int? count = item.episodeCount;
  if (count == null || count <= 0) return '';
  return '$count';
}

class _OverviewPanel extends ConsumerWidget {
  const _OverviewPanel({required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final CatalogMode mode =
        catalogModeForMediaId(item.id) ?? ref.watch(catalogModeProvider);
    final List<Widget> chips = <Widget>[
      if (mode != CatalogMode.anilist && item.sourceProvider.isNotEmpty)
        MetadataChip(label: item.sourceProvider),
      if (mode != CatalogMode.anilist && item.externalIds['tmdb'] != null)
        MetadataChip(label: 'TMDB ${item.externalIds['tmdb']}'),
      if (mode != CatalogMode.anilist)
        MetadataChip(label: context.t(item.type.labelKey)),
    ];
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionHeader(
            title: context.t('Overview'),
            subtitle: context.t(
              'Metadata, progress, and library actions only.',
            ),
          ),
          Text(
            _localizedOverview(ref, item),
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          if (chips.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.lg),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: chips,
            ),
          ],
          if (mode != CatalogMode.anilist &&
              item.genres.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.lg),
            Text(
              context.t('Genres'),
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final String genre in item.genres.take(12))
                  MetadataChip(label: context.t(genre)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// AniList info panel

class _AniListInfoPanel extends StatefulWidget {
  const _AniListInfoPanel({required this.item});

  final MediaItem item;

  @override
  State<_AniListInfoPanel> createState() => _AniListInfoPanelState();
}

class _AniListInfoPanelState extends State<_AniListInfoPanel> {
  bool _spoilersRevealed = false;

  Map<String, String> get _ext => widget.item.externalIds;

  static String _fmtSource(String s) => switch (s.toUpperCase()) {
    'ORIGINAL' => 'Original',
    'MANGA' => 'Manga',
    'LIGHT_NOVEL' => 'Light Novel',
    'VISUAL_NOVEL' => 'Visual Novel',
    'VIDEO_GAME' => 'Video Game',
    'NOVEL' => 'Novel',
    'DOUJINSHI' => 'Doujinshi',
    'ANIME' => 'Anime',
    'WEB_NOVEL' => 'Web Novel',
    'LIVE_ACTION' => 'Live Action',
    'GAME' => 'Game',
    'COMIC' => 'Comic',
    'MULTIMEDIA_PROJECT' => 'Multimedia',
    'OTHER' => 'Other',
    _ => s,
  };

  static String _fmtSeason(String s) => switch (s.toUpperCase()) {
    'WINTER' => 'Winter',
    'SPRING' => 'Spring',
    'SUMMER' => 'Summer',
    'FALL' => 'Fall',
    _ => s,
  };

  static String _fmtStatus(String s) => mediaStatusOrFallback(s);

  static String _fmtCountry(String c) => switch (c.toUpperCase()) {
    'JP' => 'Japan',
    'CN' => 'China',
    'KR' => 'South Korea',
    'TW' => 'Taiwan',
    _ => c,
  };

  static String _fmtNum(String raw) {
    final int? n = int.tryParse(raw);
    if (n == null) return raw;
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}K';
    return '$n';
  }

  static bool _isAniListTagBit(String value) => value == '0' || value == '1';

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextTheme tt = Theme.of(context).textTheme;
    final Color spoilerTextColor = Colors.red.shade200;
    final String episodeLabel = _episodeCountLabel(widget.item);
    final String? source = _ext['anilist_source'] ?? _ext['mal_source'];
    final String? startDate =
        _ext['anilist_start_date'] ?? _ext['mal_start_date'];
    final String? endDate = _ext['anilist_end_date'] ?? _ext['mal_end_date'];
    final String? popularity =
        _ext['anilist_popularity'] ?? _ext['mal_num_list_users'];

    // Info rows
    final List<({IconData icon, String label, String value})> infoRows =
        <({IconData icon, String label, String value})>[
          if (episodeLabel.isNotEmpty)
            (
              icon: Icons.format_list_numbered_rounded,
              label: _isAniListManga(widget.item) ? 'Chapters' : 'Episodes',
              value: episodeLabel,
            ),
          if (_ext['anilist_country'] != null)
            (
              icon: Icons.flag_outlined,
              label: 'Origin',
              value: _fmtCountry(_ext['anilist_country']!),
            ),
          if (source != null)
            (
              icon: Icons.auto_stories_outlined,
              label: 'Source',
              value: _fmtSource(source),
            ),
          if (_ext['anilist_season'] != null)
            (
              icon: Icons.wb_sunny_outlined,
              label: 'Season',
              value: [
                context.t(_fmtSeason(_ext['anilist_season']!)),
                if (_ext['anilist_season_year'] != null)
                  _ext['anilist_season_year']!,
              ].join(' '),
            ),
          if (widget.item.statusLabel.isNotEmpty &&
              widget.item.statusLabel != 'AniList')
            (
              icon: Icons.live_tv_outlined,
              label: 'Status',
              value: _fmtStatus(widget.item.statusLabel),
            ),
          if (startDate != null)
            (
              icon: Icons.calendar_month_outlined,
              label: 'Released',
              value: startDate,
            ),
          if (endDate != null)
            (
              icon: Icons.event_available_outlined,
              label: 'Ended',
              value: endDate,
            ),
        ];

    // Studios / producers
    final List<({String name, bool isStudio})> studios =
        <({String name, bool isStudio})>[];
    final String? studiosRaw = _ext['anilist_studios'];
    if (studiosRaw != null) {
      for (final String entry in studiosRaw.split('|')) {
        final List<String> parts = entry.split(':');
        if (parts.length < 2) continue;
        final String name = parts.sublist(0, parts.length - 1).join(':');
        studios.add((name: name, isStudio: parts.last == '1'));
      }
    }
    final List<String> animationStudios = studios
        .where((s) => s.isStudio)
        .map((s) => s.name)
        .toList(growable: false);
    final List<String> producers = studios
        .where((s) => !s.isStudio)
        .map((s) => s.name)
        .toList(growable: false);

    // Tags
    final List<({String name, int rank, bool spoiler})> tags =
        <({String name, int rank, bool spoiler})>[];
    final String? tagsRaw = _ext['anilist_tags'];
    if (tagsRaw != null) {
      for (final String entry in tagsRaw.split('|')) {
        final List<String> parts = entry.split(':');
        if (parts.length < 4) continue;
        final bool hasCategory =
            parts.length >= 5 &&
            int.tryParse(parts[parts.length - 4]) != null &&
            _isAniListTagBit(parts[parts.length - 3]) &&
            _isAniListTagBit(parts[parts.length - 2]);
        final int rankIndex = hasCategory ? parts.length - 4 : parts.length - 3;
        final int generalSpoilerIndex = rankIndex + 1;
        final int mediaSpoilerIndex = rankIndex + 2;
        final String name = parts.sublist(0, rankIndex).join(':');
        final int rank = int.tryParse(parts[rankIndex]) ?? 0;
        final bool isSpoiler =
            parts[generalSpoilerIndex] == '1' ||
            parts[mediaSpoilerIndex] == '1';
        tags.add((name: name, rank: rank, spoiler: isSpoiler));
      }
      tags.sort((a, b) => b.rank.compareTo(a.rank));
    }
    final List<({String name, int rank, bool spoiler})> visibleTags = tags
        .where((t) => !t.spoiler)
        .toList(growable: false);
    final List<({String name, int rank, bool spoiler})> spoilerTags = tags
        .where((t) => t.spoiler)
        .toList(growable: false);

    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionHeader(title: context.t('Details')),

          // Stats row: popularity + favorites
          if (popularity != null ||
              _ext['anilist_favourites'] != null) ...<Widget>[
            Wrap(
              spacing: AppSpacing.lg,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (popularity != null)
                  _AniListStat(
                    Icons.people_outline_rounded,
                    iconColor: cs.primary,
                    value: _fmtNum(popularity),
                    label: context.t('watching'),
                  ),
                if (_ext['anilist_favourites'] != null)
                  _AniListStat(
                    Icons.favorite_outline_rounded,
                    iconColor: cs.error,
                    value: _fmtNum(_ext['anilist_favourites']!),
                    label: context.t('favorites'),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
          ],

          // Info rows
          if (infoRows.isNotEmpty) ...<Widget>[
            ...infoRows.map(
              (row) => Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: Row(
                  children: <Widget>[
                    Icon(row.icon, size: 16, color: cs.onSurfaceVariant),
                    const SizedBox(width: AppSpacing.sm),
                    Text(
                      '${context.t(row.label)}: ',
                      style: tt.bodyMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        context.t(row.value),
                        style: tt.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],

          // Genres
          if (widget.item.genres.isNotEmpty) ...<Widget>[
            Text(context.t('Genres'), style: tt.titleSmall),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final String genre in widget.item.genres.take(12))
                  Chip(
                    label: Text(context.t(genre)),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
          ],

          // Tags
          if (tags.isNotEmpty) ...<Widget>[
            Text(context.t('Tags'), style: tt.titleSmall),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                ...visibleTags.map(
                  (t) => Chip(
                    label: Text('${t.rank}% ${context.t(t.name)}'),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                if (spoilerTags.isNotEmpty)
                  ..._spoilersRevealed
                      ? spoilerTags.map(
                          (t) => Chip(
                            label: Text('${t.rank}% ${context.t(t.name)}'),
                            visualDensity: VisualDensity.compact,
                            labelStyle: TextStyle(color: spoilerTextColor),
                          ),
                        )
                      : <Widget>[
                          ActionChip(
                            avatar: Icon(
                              Icons.visibility_off_outlined,
                              size: 14,
                              color: spoilerTextColor,
                            ),
                            label: Text(
                              '${spoilerTags.length} ${context.t('spoiler tags')}',
                            ),
                            onPressed: () =>
                                setState(() => _spoilersRevealed = true),
                            visualDensity: VisualDensity.compact,
                            labelStyle: TextStyle(color: spoilerTextColor),
                          ),
                        ],
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
          ],

          // Animation studios
          if (animationStudios.isNotEmpty) ...<Widget>[
            Text(context.t('Studios'), style: tt.titleSmall),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: animationStudios
                  .map(
                    (s) => Chip(
                      avatar: const Icon(
                        Icons.movie_creation_outlined,
                        size: 14,
                      ),
                      label: Text(s),
                      visualDensity: VisualDensity.compact,
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: AppSpacing.lg),
          ],

          // Producers
          if (producers.isNotEmpty) ...<Widget>[
            Text(context.t('Producers'), style: tt.titleSmall),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: producers
                  .map(
                    (p) => Chip(
                      label: Text(p),
                      visualDensity: VisualDensity.compact,
                    ),
                  )
                  .toList(),
            ),
          ],
        ],
      ),
    );
  }
}

class _AniListStat extends StatelessWidget {
  const _AniListStat(
    this.icon, {
    required this.iconColor,
    required this.value,
    required this.label,
  });

  final IconData icon;
  final Color iconColor;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(icon, size: 18, color: iconColor),
        const SizedBox(width: AppSpacing.xs),
        Text(value, style: textTheme.titleMedium),
        const SizedBox(width: AppSpacing.xs),
        Text(label, style: textTheme.bodySmall),
      ],
    );
  }
}

// Details hero

class _DetailsHero extends ConsumerWidget {
  const _DetailsHero({required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool forceCompact = ref.watch(
      settingsProvider.select((SettingsState settings) => settings.compactMode),
    );
    final AppThemeExtension palette = AppThemeExtension.of(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool compact =
            AppBreakpoints.classify(
              constraints.maxWidth,
              forceCompact: forceCompact,
            ) ==
            WindowSizeClass.compact;
        final double compactPosterWidth =
            ((constraints.maxWidth - (AppSpacing.lg * 2)) * 0.30)
                .clamp(84.0, 112.0)
                .toDouble();
        final double compactCopyWidth =
            (constraints.maxWidth - (AppSpacing.lg * 2))
                .clamp(0.0, 820.0)
                .toDouble();
        final double compactTextWidth = item.posterUrl.isEmpty
            ? compactCopyWidth
            : compactCopyWidth - compactPosterWidth - AppSpacing.md;
        final double compactTextScale =
            0.75 +
            (((compactTextWidth - 160) / 200).clamp(0.0, 1.0).toDouble() *
                0.25);
        final Widget backdrop = item.backdropUrl.isEmpty
            ? DecoratedBox(
                decoration: BoxDecoration(
                  gradient: palette.posterFallbackGradient,
                ),
              )
            : CachedNetworkImage(
                imageUrl: item.backdropUrl,
                fit: BoxFit.cover,
                placeholder: (BuildContext context, String url) =>
                    const SkeletonBox(),
                errorWidget: (BuildContext context, String url, Object error) =>
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: palette.posterFallbackGradient,
                      ),
                    ),
              );
        final Widget backdropWithOverlay = Stack(
          fit: StackFit.expand,
          children: <Widget>[
            backdrop,
            DecoratedBox(
              decoration: BoxDecoration(gradient: palette.heroOverlayGradient),
            ),
          ],
        );
        return RepaintBoundary(
          key: const ValueKey<String>('details-hero'),
          child: ClipRRect(
            borderRadius: AppRadius.all(AppRadius.xxl),
            clipBehavior: Clip.hardEdge,
            child: ColoredBox(
              color:
                  palette.surfaceColor, // use your page/background color here
              child: SizedBox(
                height: compact
                    ? _kCompactDetailsHeroHeight
                    : _kDetailsHeroHeight,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  clipBehavior: Clip.hardEdge,
                  children: <Widget>[
                    Positioned.fill(
                      child: item.backdropUrl.isEmpty
                          ? backdropWithOverlay
                          : Semantics(
                              button: true,
                              label: context.t(
                                'View background image fullscreen',
                              ),
                              child: GestureDetector(
                                key: const ValueKey<String>(
                                  'details-backdrop-open',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onTap: () =>
                                    showNetworkBackdropFullscreenViewer(
                                      context,
                                      imageUrl: item.backdropUrl,
                                      title: item.title,
                                    ),
                                child: backdropWithOverlay,
                              ),
                            ),
                    ),

                    // This hides the scrolling hairline inside the bottom edge.
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 2,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: palette.heroOverlayGradient,
                        ),
                      ),
                    ),

                    Positioned(
                      top: AppSpacing.md,
                      left: AppSpacing.md,
                      child: PageBackButton(
                        onPressed: () => _goBackFromDetails(context),
                      ),
                    ),
                    Positioned(
                      top: AppSpacing.md,
                      right: AppSpacing.md,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.34),
                          borderRadius: AppRadius.all(AppRadius.lg),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            MediaLinksButton(item: item),
                            AniListFavoriteButton(item: item, onImage: true),
                          ],
                        ),
                      ),
                    ),

                    Positioned(
                      left: compact ? AppSpacing.lg : AppSpacing.xxl,
                      right: compact ? AppSpacing.lg : AppSpacing.xxl,
                      bottom: compact ? AppSpacing.xl : AppSpacing.xxl,
                      child: compact
                          ? _HeroCopy(
                              item: item,
                              compact: true,
                              compactTextScale: compactTextScale,
                              leading: item.posterUrl.isEmpty
                                  ? null
                                  : _PosterPreview(
                                      item: item,
                                      width: compactPosterWidth,
                                      height: compactPosterWidth * 1.5,
                                      radius: AppRadius.lg,
                                    ),
                            )
                          : Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: <Widget>[
                                _PosterPreview(item: item),
                                const SizedBox(width: AppSpacing.xxl),
                                Expanded(child: _HeroCopy(item: item)),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

void _goBackFromDetails(BuildContext context) {
  goBackOrGo(context, AppRoutes.discovery);
}

class _PosterPreview extends StatelessWidget {
  const _PosterPreview({
    required this.item,
    this.width = 188,
    this.height = 282,
    this.radius = AppRadius.xl,
  });

  final MediaItem item;
  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final BorderRadius borderRadius = AppRadius.all(radius);
    final Widget poster = item.posterUrl.isEmpty
        ? DecoratedBox(
            decoration: BoxDecoration(gradient: palette.posterFallbackGradient),
          )
        : CachedNetworkImage(
            imageUrl: item.posterUrl,
            fit: BoxFit.cover,
            placeholder: (BuildContext context, String url) =>
                const SkeletonBox(),
            errorWidget: (BuildContext context, String url, Object error) =>
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: palette.posterFallbackGradient,
                  ),
                ),
          );
    return SizedBox(
      width: width,
      height: height,
      child: item.posterUrl.isEmpty
          ? ClipRRect(borderRadius: borderRadius, child: poster)
          : Semantics(
              button: true,
              label: context.t('View poster fullscreen'),
              child: Material(
                color: Colors.transparent,
                borderRadius: borderRadius,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey<String>('details-poster-open'),
                  onTap: () => showNetworkPosterFullscreenViewer(
                    context,
                    imageUrl: item.posterUrl,
                    title: item.title,
                  ),
                  child: poster,
                ),
              ),
            ),
    );
  }
}

class _HeroCopy extends ConsumerWidget {
  const _HeroCopy({
    required this.item,
    this.compact = false,
    this.compactTextScale = 1,
    this.leading,
  });

  final MediaItem item;
  final bool compact;
  final double compactTextScale;
  final Widget? leading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final CatalogMode mode =
        catalogModeForMediaId(item.id) ?? ref.watch(catalogModeProvider);
    final String formatLabel = _mediaKindLabel(item);
    final String personalStatusLabel = _personalStatusLabel(ref, item, mode);
    final double? imdbRating = ref
        .watch(imdbRatingProvider(ImdbRatingRequest(item)))
        .maybeWhen(data: (double? value) => value, orElse: () => null);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final TextStyle? baseTitleStyle = compact
        ? textTheme.headlineLarge
        : textTheme.displayLarge;
    final TextStyle? baseOverviewStyle = textTheme.bodyLarge;
    final double overviewTextScale = 1 - ((1 - compactTextScale) * 0.5);
    final double? titleFontSize = compact
        ? (baseTitleStyle?.fontSize ?? 32) * compactTextScale
        : null;
    final double? overviewFontSize = compact
        ? (baseOverviewStyle?.fontSize ?? 16) * overviewTextScale
        : null;
    // final String aniListTitleLanguage = ref.watch(
    //   aniListEffectiveTitleLanguageProvider,
    // );
    // final String? secondaryTitle = _secondaryHeroTitle(
    //   item,
    //   aniListTitleLanguage: aniListTitleLanguage,
    // );
    final List<Widget> titleAndOverview = <Widget>[
      GestureDetector(
        onTap: () {
          Clipboard.setData(ClipboardData(text: item.title));
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(context.t('Title copied'))));
        },
        child: Text(
          item.title,
          maxLines: compact ? 4 : 3,
          overflow: TextOverflow.ellipsis,
          style: baseTitleStyle?.copyWith(
            color: Colors.white,
            fontSize: titleFontSize,
          ),
        ),
      ),
      // if (secondaryTitle != null) ...<Widget>[
      //   const SizedBox(height: AppSpacing.sm),
      //   Text(
      //     secondaryTitle,
      //     maxLines: 1,
      //     overflow: TextOverflow.ellipsis,
      //     style: Theme.of(
      //       context,
      //     ).textTheme.titleMedium?.copyWith(color: Colors.white70),
      //   ),
      // ],
      const SizedBox(height: AppSpacing.md),
      Text(
        _localizedOverview(ref, item),
        maxLines: compact ? 4 : 5,
        overflow: TextOverflow.ellipsis,
        style: baseOverviewStyle?.copyWith(
          color: Colors.white70,
          fontSize: overviewFontSize,
        ),
      ),
    ];
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 820),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              if (mode != CatalogMode.anilist)
                MetadataChip(
                  label: context.t(item.type.labelKey),
                  onImage: true,
                ),
              MetadataChip(label: item.year.toString(), onImage: true),
              if (item.rating > 0 && item.rating <= 10)
                MetadataChip(
                  icon: Icons.star_rounded,
                  label: item.rating.toStringAsFixed(1),
                  color: AppColors.accentAmber,
                  onImage: true,
                ),
              if (imdbRating != null && imdbRating > 0 && imdbRating <= 10)
                MetadataChip(
                  key: const ValueKey<String>('details-imdb-rating'),
                  icon: Icons.star_rounded,
                  label: 'IMDB ${imdbRating.toStringAsFixed(1)}',
                  color: AppColors.accentAmber,
                  onImage: true,
                ),
              if (mode == CatalogMode.anilist && formatLabel.isNotEmpty)
                MetadataChip(label: context.t(formatLabel), onImage: true),
              if (personalStatusLabel.isNotEmpty)
                MetadataChip(
                  label: context.t(personalStatusLabel),
                  onImage: true,
                ),
              if (mode != CatalogMode.anilist)
                MetadataChip(label: item.durationLabel, onImage: true),
              if (mode != CatalogMode.anilist)
                MetadataChip(label: item.sourceProvider, onImage: true),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          if (leading == null)
            ...titleAndOverview
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                leading!,
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: titleAndOverview,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

// String? _secondaryHeroTitle(
//   MediaItem item, {
//   required String aniListTitleLanguage,
// }) {
//   final String primaryTitle = item.title.trim();
//   final String originalTitle = item.originalTitle.trim();
//   final String nativeTitle = _firstDistinctTitle(primaryTitle, <String>[
//     item.externalIds['anilist_title_native'] ?? '',
//     originalTitle,
//   ]);
//   final String romajiTitle = _firstDistinctTitle(
//     primaryTitle,
//     <String>[item.externalIds['anilist_title_romaji'] ?? '', ...item.aliases],
//     requireLatin: true,
//     rejectJapanese: true,
//   );

//   if (item.type == MediaType.anime) {
//     if (aniListTitleLanguage == 'NATIVE') {
//       if (romajiTitle.isNotEmpty) return romajiTitle;
//       if (nativeTitle.isNotEmpty) return nativeTitle;
//     } else if (aniListTitleLanguage == 'ROMAJI') {
//       if (nativeTitle.isNotEmpty) return nativeTitle;
//       if (romajiTitle.isNotEmpty) return romajiTitle;
//     } else {
//       if (romajiTitle.isNotEmpty) return romajiTitle;
//       if (nativeTitle.isNotEmpty) return nativeTitle;
//     }
//   }

//   if (originalTitle.isNotEmpty && !_sameTitle(originalTitle, primaryTitle)) {
//     return originalTitle;
//   }
//   return null;
// }

// String _firstDistinctTitle(
//   String primaryTitle,
//   List<String> candidates, {
//   bool requireLatin = false,
//   bool rejectJapanese = false,
// }) {
//   final String normalizedPrimary = primaryTitle.trim();
//   for (final String candidate in candidates) {
//     final String trimmed = candidate.trim();
//     if (trimmed.isEmpty || _sameTitle(trimmed, normalizedPrimary)) {
//       continue;
//     }
//     if (requireLatin && !_containsLatin(trimmed)) {
//       continue;
//     }
//     if (rejectJapanese && _containsJapanese(trimmed)) {
//       continue;
//     }
//     return trimmed;
//   }
//   return '';
// }

// bool _sameTitle(String a, String b) {
//   return a.toLowerCase() == b.toLowerCase();
// }

// bool _containsLatin(String text) {
//   return RegExp(r'[A-Za-z]').hasMatch(text);
// }

// bool _containsJapanese(String text) {
//   return RegExp(r'[぀-ゟ゠-ヿ一-鿿]').hasMatch(text);
// }

class _ActionPanel extends ConsumerWidget {
  const _ActionPanel({required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final CatalogMode mode =
        catalogModeForMediaId(item.id) ?? ref.watch(catalogModeProvider);
    final SettingsState settings = ref.watch(settingsProvider);
    final String anilistToken = settings.anilistAccessToken.trim();

    LibraryItem? libraryItem;
    if (mode == CatalogMode.tmdb) {
      final List<LibraryItem> library = ref.watch(localLibraryProvider);
      for (final LibraryItem current in library) {
        if (current.mediaItem.id == item.id) {
          libraryItem = current;
          break;
        }
      }
    }
    final LocalLibraryController controller = ref.read(
      localLibraryProvider.notifier,
    );

    final MediaIdentity identity = MediaIdentity.fromExternalIds(
      item.externalIds,
      mediaId: item.id,
    );
    final bool isAniListAnime = _isAniListAnime(item);
    final bool canWatch =
        mode == CatalogMode.tmdb ||
        (mode == CatalogMode.anilist && isAniListAnime);
    final bool canPlayTrailer =
        item.trailer?.isYouTube == true &&
        (item.trailer?.youtubeId.isNotEmpty ?? false);
    final bool canEditTracking =
        mode == CatalogMode.anilist &&
        identity.hasProviderId &&
        ((anilistToken.isNotEmpty &&
                (identity.anilistId != null || identity.malId != null)) ||
            (settings.hasMalSession && identity.malId != null) ||
            (settings.hasShikimoriSession &&
                (identity.shikimoriId != null || identity.malId != null)));
    final AniListAnimeListEntry? anilistEntry = canEditTracking
        ? _findAniListEntry(ref, item)
        : null;

    final List<_DetailsActionButton> actions = <_DetailsActionButton>[
      if (canWatch)
        _DetailsActionButton(
          key: const ValueKey<String>('details-watch-action'),
          onPressed: () =>
              context.push(AppRoutes.watchPath(item.id), extra: item),
          icon: Icons.play_arrow_rounded,
          label: context.t(_isAniListManga(item) ? 'Read' : 'Watch'),
          style: _DetailsActionStyle.primary,
        ),
      if (canPlayTrailer)
        _DetailsActionButton(
          key: const ValueKey<String>('details-trailer-action'),
          onPressed: () => _playTrailer(context, ref, item),
          icon: Icons.smart_display_rounded,
          label: context.t('Trailer'),
          style: _DetailsActionStyle.trailer,
        ),
      if (mode == CatalogMode.anilist)
        _DetailsActionButton(
          key: const ValueKey<String>('details-edit-action'),
          onPressed: canEditTracking
              ? () => _editAniListEntry(
                  context,
                  ref,
                  entry: anilistEntry,
                  item: item,
                )
              : null,
          icon: Icons.tune_rounded,
          label: context.t('Edit'),
          style: _DetailsActionStyle.utility,
        ),
      if (mode == CatalogMode.tmdb)
        _DetailsActionButton(
          key: const ValueKey<String>('details-edit-action'),
          onPressed: () async {
            final LocalLibraryEditResult? result = await showLocalLibraryEditor(
              context,
              item: item,
              current: libraryItem?.status,
            );
            if (result == null || !context.mounted) return;
            if (result.remove) {
              await controller.remove(item.id);
              if (context.mounted) {
                _showSnack(context, context.t('Removed from Library'));
              }
            } else {
              await controller.addToLibrary(
                item,
                status: result.status,
                progress: libraryItem?.progress ?? 0,
              );
              if (context.mounted) {
                _showSnack(context, context.t('Library updated'));
              }
            }
          },
          icon: Icons.tune_rounded,
          label: context.t('Edit'),
          style: _DetailsActionStyle.utility,
        ),
    ];

    return GlassCard(
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final int primaryIndex = actions.indexWhere(
            (_DetailsActionButton action) =>
                action.style == _DetailsActionStyle.primary,
          );
          final _DetailsActionButton? primary = primaryIndex < 0
              ? null
              : actions[primaryIndex];
          final List<_DetailsActionButton> secondary = actions
              .where(
                (_DetailsActionButton action) =>
                    action.style != _DetailsActionStyle.primary,
              )
              .toList(growable: false);

          if (constraints.maxWidth < 600) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (primary != null) SizedBox(height: 58, child: primary),
                if (primary != null && secondary.isNotEmpty)
                  const SizedBox(height: AppSpacing.md),
                if (secondary.length == 1)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      width: constraints.maxWidth > 420
                          ? 210
                          : (constraints.maxWidth - AppSpacing.md) / 2,
                      height: 54,
                      child: secondary.first,
                    ),
                  )
                else if (secondary.isNotEmpty)
                  Row(
                    children: <Widget>[
                      for (
                        int index = 0;
                        index < secondary.length;
                        index++
                      ) ...<Widget>[
                        if (index > 0) const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: SizedBox(height: 54, child: secondary[index]),
                        ),
                      ],
                    ],
                  ),
              ],
            );
          }

          final double rowWidth = switch (actions.length) {
            1 => 280,
            2 => 560,
            _ => 860,
          };
          return Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: rowWidth.clamp(0.0, constraints.maxWidth).toDouble(),
              ),
              child: Row(
                children: <Widget>[
                  for (
                    int index = 0;
                    index < actions.length;
                    index++
                  ) ...<Widget>[
                    if (index > 0) const SizedBox(width: AppSpacing.md),
                    Expanded(
                      flex: switch (actions[index].style) {
                        _DetailsActionStyle.primary => 5,
                        _DetailsActionStyle.trailer => 4,
                        _DetailsActionStyle.utility => 3,
                      },
                      child: SizedBox(height: 58, child: actions[index]),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

enum _DetailsActionStyle { primary, trailer, utility }

class _DetailsActionButton extends StatefulWidget {
  const _DetailsActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    required this.style,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final _DetailsActionStyle style;

  @override
  State<_DetailsActionButton> createState() => _DetailsActionButtonState();
}

class _DetailsActionButtonState extends State<_DetailsActionButton> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  bool get _enabled => widget.onPressed != null;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final bool highlighted = _enabled && (_hovered || _focused);
    final Duration duration = AppAnimations.duration(
      context,
      AppAnimations.quick,
    );

    final Color foreground;
    final Color iconColor;
    final Color iconSurface;
    final Color borderColor;
    final Color baseColor;
    final Gradient gradient;
    final List<BoxShadow> shadows;

    switch (widget.style) {
      case _DetailsActionStyle.primary:
        foreground = scheme.onPrimary;
        iconColor = scheme.onPrimary;
        iconSurface = scheme.onPrimary.withValues(
          alpha: highlighted ? 0.22 : 0.15,
        );
        borderColor = scheme.onPrimary.withValues(alpha: 0.18);
        baseColor = scheme.primary;
        gradient = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color.lerp(scheme.primary, Colors.white, highlighted ? 0.12 : 0)!,
            Color.lerp(scheme.primary, scheme.secondary, 0.72)!,
          ],
        );
        shadows = <BoxShadow>[
          BoxShadow(
            color: scheme.primary.withValues(alpha: highlighted ? 0.34 : 0.22),
            blurRadius: highlighted ? 24 : 16,
            offset: const Offset(0, 7),
          ),
        ];
        break;
      case _DetailsActionStyle.trailer:
        foreground = palette.textPrimaryColor;
        iconColor = AppColors.accentRose;
        iconSurface = AppColors.accentRose.withValues(
          alpha: highlighted ? 0.24 : 0.16,
        );
        borderColor = AppColors.accentRose.withValues(
          alpha: highlighted ? 0.58 : 0.34,
        );
        baseColor = palette.glassStrongColor;
        gradient = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            AppColors.accentRose.withValues(alpha: highlighted ? 0.21 : 0.14),
            scheme.secondary.withValues(alpha: highlighted ? 0.18 : 0.10),
          ],
        );
        shadows = highlighted
            ? <BoxShadow>[
                BoxShadow(
                  color: AppColors.accentRose.withValues(alpha: 0.16),
                  blurRadius: 20,
                  offset: const Offset(0, 6),
                ),
              ]
            : const <BoxShadow>[];
        break;
      case _DetailsActionStyle.utility:
        foreground = palette.textSecondaryColor;
        iconColor = highlighted ? scheme.primary : palette.textSecondaryColor;
        iconSurface = highlighted
            ? scheme.primary.withValues(alpha: 0.15)
            : palette.textSecondaryColor.withValues(alpha: 0.10);
        borderColor = highlighted ? scheme.primary : palette.borderColor;
        baseColor = palette.glassStrongColor;
        gradient = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            highlighted
                ? scheme.primary.withValues(alpha: 0.11)
                : palette.surfaceSoftColor.withValues(alpha: 0.72),
            palette.glassStrongColor.withValues(alpha: 0.76),
          ],
        );
        shadows = const <BoxShadow>[];
        break;
    }

    final double scale = _pressed ? 0.975 : (highlighted ? 1.015 : 1);
    final BorderRadius radius = AppRadius.all(AppRadius.md);

    return Semantics(
      button: true,
      enabled: _enabled,
      label: widget.label,
      child: MouseRegion(
        cursor: _enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.forbidden,
        child: AnimatedScale(
          scale: scale,
          duration: duration,
          curve: AppAnimations.emphasized,
          child: AnimatedOpacity(
            opacity: _enabled ? 1 : 0.46,
            duration: duration,
            child: Material(
              color: Colors.transparent,
              borderRadius: radius,
              child: Ink(
                decoration: BoxDecoration(
                  color: baseColor,
                  gradient: gradient,
                  borderRadius: radius,
                  border: Border.all(
                    color: borderColor,
                    width: _focused ? 1.8 : 1,
                  ),
                  boxShadow: shadows,
                ),
                child: InkWell(
                  onTap: widget.onPressed,
                  canRequestFocus: _enabled,
                  borderRadius: radius,
                  focusColor: Colors.transparent,
                  hoverColor: Colors.transparent,
                  highlightColor: Colors.transparent,
                  splashColor: foreground.withValues(alpha: 0.13),
                  onHover: (bool value) {
                    if (_enabled && value != _hovered) {
                      setState(() => _hovered = value);
                    }
                  },
                  onFocusChange: (bool value) {
                    if (value != _focused) setState(() => _focused = value);
                  },
                  onHighlightChanged: (bool value) {
                    if (_enabled && value != _pressed) {
                      setState(() => _pressed = value);
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.sm,
                    ),
                    child: Row(
                      children: <Widget>[
                        AnimatedContainer(
                          duration: duration,
                          curve: AppAnimations.standard,
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: iconSurface,
                            borderRadius: AppRadius.all(AppRadius.sm),
                          ),
                          child: Icon(widget.icon, color: iconColor, size: 23),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Text(
                            widget.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: foreground,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.15,
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        AnimatedSlide(
                          offset: highlighted
                              ? Offset.zero
                              : const Offset(-0.12, 0),
                          duration: duration,
                          curve: AppAnimations.emphasized,
                          child: Icon(
                            widget.style == _DetailsActionStyle.utility
                                ? Icons.arrow_outward_rounded
                                : Icons.arrow_forward_rounded,
                            size: 18,
                            color: foreground.withValues(alpha: 0.72),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _playTrailer(
  BuildContext context,
  WidgetRef ref,
  MediaItem item,
) async {
  try {
    final MediaPlaybackItem playbackItem = await ref
        .read(youtubeTrailerResolverProvider)
        .resolve(item);
    if (!context.mounted) {
      return;
    }
    context.push(AppRoutes.watchPlay, extra: playbackItem);
  } on Object {
    if (context.mounted) {
      _showSnack(context, context.t('Trailer unavailable'));
    }
  }
}

Future<void> _editAniListEntry(
  BuildContext context,
  WidgetRef ref, {
  required AniListAnimeListEntry? entry,
  required MediaItem item,
}) async {
  final AniListAnimeListEntry editableEntry =
      entry ??
      AniListAnimeListEntry(
        id: 0,
        status: AniListListStatus.planning,
        progress: 0,
        mediaItem: item,
      );
  final String scoreFormat = ref.read(aniListEffectiveScoreFormatProvider);
  final AniListEntryEditDraft? draft = await showAniListEntryEditor(
    context,
    ref: ref,
    entry: editableEntry,
    // A title that is not in the library yet must visibly start as unset.
    // The synthetic entry still carries Planning as the safe API fallback if
    // the user saves without choosing a different status.
    status: entry?.status,
    progress: editableEntry.progress,
    score: editableEntry.score,
    notes: editableEntry.notes,
    repeat: editableEntry.repeat,
    scoreFormat: scoreFormat,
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

void _showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

// Seasons panel

MediaItem _seasonAsItem(MediaItem parent, MediaSeason season) {
  final String? anilistId = season.externalIds['anilist'];
  final String? anilistType = season.externalIds['anilist_type'];
  final Map<String, String> externalIds = <String, String>{
    ...parent.externalIds,
  };
  if (anilistId != null) {
    externalIds['anilist'] = anilistId;
  }
  if (anilistType != null) {
    externalIds['anilist_type'] = anilistType;
  }
  if (season.format.isNotEmpty) {
    externalIds['anilist_format'] = season.format;
  }
  if (season.relationType.isNotEmpty) {
    externalIds['anilist_relation_type'] = season.relationType;
  }
  return MediaItem(
    id: anilistId != null
        ? 'anilist:$anilistId'
        : '${parent.id}:s${season.seasonNumber}',
    title: season.name,
    originalTitle: season.originalName.isNotEmpty
        ? season.originalName
        : season.name,
    overview: season.overview.isNotEmpty ? season.overview : parent.overview,
    type: parent.type,
    year: parent.year,
    posterUrl: season.posterUrl.isNotEmpty
        ? season.posterUrl
        : parent.posterUrl,
    backdropUrl: parent.backdropUrl,
    rating: parent.rating,
    genres: parent.genres,
    sourceProvider: parent.sourceProvider,
    externalIds: externalIds,
    runtimeMinutes: parent.runtimeMinutes,
    episodeCount: season.episodeCount > 0
        ? season.episodeCount
        : parent.episodeCount,
    seasons: const <MediaSeason>[],
    statusLabel: parent.statusLabel,
    aliases: season.aliases,
    originalLanguage: parent.originalLanguage,
  );
}

final _shikimoriForDetailsProvider = Provider<ShikimoriClient>(
  (Ref ref) => ShikimoriClient(),
);

final _shikimoriRussianTitleProvider = FutureProvider.autoDispose
    .family<String?, int>((Ref ref, int malId) {
      return ref
          .watch(_shikimoriForDetailsProvider)
          .findRussianTitleByMalId(malId);
    });

// Query candidates are joined with a unit-separator so the family key stays a
// value type (records don't give List<String> structural equality).
const String _querySeparator = '';

final _shikimoriRussianDescriptionProvider = FutureProvider.autoDispose
    .family<String?, ({int malId, String queryBlob, bool isManga})>((
      Ref ref,
      ({int malId, String queryBlob, bool isManga}) key,
    ) async {
      final List<String> queries = key.queryBlob
          .split(_querySeparator)
          .where((String q) => q.isNotEmpty)
          .toList(growable: false);
      if (key.malId <= 0 && queries.isEmpty) return null;
      final ShikimoriRussianDetails? details = await ref
          .watch(_shikimoriForDetailsProvider)
          .getRussianDetailsForMedia(
            malId: key.malId > 0 ? key.malId : null,
            queries: queries,
            isManga: key.isManga,
          );
      final String description = details?.description.trim() ?? '';
      return description.isEmpty ? null : description;
    });

/// The media synopsis localized for the chosen AniList title language: when the
/// user picked "Russian (Shikimori)", pull the Russian description from
/// Shikimori by MAL ID, with original, Romaji, and alias title fallbacks. This
/// matches the Russian title lookup and falls back to the original overview while
/// it loads or when Shikimori has none.
String _localizedOverview(WidgetRef ref, MediaItem item) {
  final bool wantsRussian =
      (catalogModeForMediaId(item.id) ?? ref.watch(catalogModeProvider)) ==
          CatalogMode.anilist &&
      ref.watch(aniListEffectiveTitleLanguageProvider) == 'RUSSIAN';
  if (!wantsRussian) return item.overview;
  final int malId = int.tryParse(item.externalIds['mal'] ?? '') ?? 0;
  final List<String> queries = <String>{
    item.originalTitle.trim(),
    item.title.trim(),
    ...item.aliases.map((String a) => a.trim()),
  }.where((String q) => q.isNotEmpty).toList(growable: false);
  if (malId <= 0 && queries.isEmpty) return item.overview;
  final String? russian = ref
      .watch(
        _shikimoriRussianDescriptionProvider((
          malId: malId,
          queryBlob: queries.join(_querySeparator),
          isManga: _isAniListManga(item),
        )),
      )
      .maybeWhen(data: (String? value) => value, orElse: () => null);
  return (russian != null && russian.isNotEmpty) ? russian : item.overview;
}

class _AnimeThemesPanel extends ConsumerStatefulWidget {
  const _AnimeThemesPanel({required this.item});

  final MediaItem item;

  @override
  ConsumerState<_AnimeThemesPanel> createState() => _AnimeThemesPanelState();
}

class _AnimeThemesPanelState extends ConsumerState<_AnimeThemesPanel> {
  late Future<AnimeThemesAnime?> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void didUpdateWidget(covariant _AnimeThemesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id ||
        oldWidget.item.title != widget.item.title) {
      _future = _load();
    }
  }

  Future<AnimeThemesAnime?> _load() {
    return ref.read(animeThemesClientProvider).findForMediaItem(widget.item);
  }

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionHeader(title: 'Anime Themes'),
          FutureBuilder<AnimeThemesAnime?>(
            future: _future,
            builder:
                (
                  BuildContext context,
                  AsyncSnapshot<AnimeThemesAnime?> snapshot,
                ) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const _AnimeThemesStatusRow(
                      icon: Icons.music_note_rounded,
                      label: 'Loading themes...',
                      showProgress: true,
                    );
                  }
                  if (snapshot.hasError) {
                    return const _AnimeThemesStatusRow(
                      icon: Icons.cloud_off_rounded,
                      label: 'Anime Themes unavailable',
                    );
                  }

                  final AnimeThemesAnime? anime = snapshot.data;
                  if (anime == null || anime.themes.isEmpty) {
                    return const _AnimeThemesStatusRow(
                      icon: Icons.music_off_rounded,
                      label: 'No themes found',
                    );
                  }

                  return Column(
                    children: <Widget>[
                      for (final AnimeThemeInfo theme in anime.themes)
                        _AnimeThemeDetailTile(
                          theme: theme,
                          fallbackImageUrl: anime.imageUrl,
                        ),
                    ],
                  );
                },
          ),
        ],
      ),
    );
  }
}

class _AnimeThemeDetailTile extends StatelessWidget {
  const _AnimeThemeDetailTile({
    required this.theme,
    required this.fallbackImageUrl,
  });

  final AnimeThemeInfo theme;
  final String fallbackImageUrl;

  @override
  Widget build(BuildContext context) {
    final TextTheme tt = Theme.of(context).textTheme;
    final String imageUrl = theme.imageUrl.isNotEmpty
        ? theme.imageUrl
        : fallbackImageUrl;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: InkWell(
        onTap: () => _openAnimeTheme(context, theme),
        borderRadius: AppRadius.all(AppRadius.sm),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            _AnimeThemePoster(
              imageUrl: imageUrl,
              label: theme.label,
              title: theme.songTitle,
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    theme.songTitle,
                    style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    _animeThemeSubtitle(theme),
                    style: tt.labelSmall?.copyWith(color: AppColors.textMuted),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            FilledButton(
              onPressed: () => _openAnimeTheme(context, theme),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: const Size(56, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
              child: const Icon(Icons.play_arrow_rounded, size: 16),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openAnimeTheme(
    BuildContext context,
    AnimeThemeInfo theme,
  ) async {
    final bool opened = await openExternalUrl(theme.openUrl);
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.t('Could not open Anime Themes'))),
      );
    }
  }
}

class _AnimeThemePoster extends StatelessWidget {
  const _AnimeThemePoster({
    required this.imageUrl,
    required this.label,
    required this.title,
  });

  final String imageUrl;
  final String label;
  final String title;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 48,
      height: 68,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (imageUrl.isNotEmpty)
            ClipRRect(
              borderRadius: AppRadius.all(AppRadius.sm),
              child: CachedNetworkImage(
                imageUrl: imageUrl,
                fit: BoxFit.cover,
                errorWidget: (_, _, _) => _PosterFallback(title),
              ),
            )
          else
            _PosterFallback(title),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: .72),
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(AppRadius.sm),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    height: 1,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AnimeThemesStatusRow extends StatelessWidget {
  const _AnimeThemesStatusRow({
    required this.icon,
    required this.label,
    this.showProgress = false,
  });

  final IconData icon;
  final String label;
  final bool showProgress;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 48,
          height: 68,
          child: Center(
            child: showProgress
                ? const SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator.adaptive(strokeWidth: 2),
                  )
                : Icon(icon, color: AppColors.textMuted),
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Text(
            context.t(label),
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: AppColors.textMuted),
          ),
        ),
      ],
    );
  }
}

String _animeThemeSubtitle(AnimeThemeInfo theme) {
  final List<String> parts = <String>[theme.label];
  if (theme.episodes.isNotEmpty) parts.add('Episodes ${theme.episodes}');
  if (theme.versionCount > 1) parts.add('${theme.versionCount} versions');
  if (theme.spoiler) parts.add('Spoiler');
  if (theme.nsfw) parts.add('NSFW');
  return parts.join(' · ');
}

/// Interleaves side-content (OVA/Special/Movie/SideStory/SpinOff) near the
/// main-story entry (Prequel/Sequel) whose air year is closest and prior.
List<MediaSeason> _buildWatchOrder(List<MediaSeason> all) {
  bool isMain(MediaSeason s) =>
      s.relationType == 'PREQUEL' || s.relationType == 'SEQUEL';

  final List<MediaSeason> main = all.where(isMain).toList()
    ..sort((MediaSeason a, MediaSeason b) {
      if (a.year == 0 && b.year == 0) return 0;
      if (a.year == 0) return 1;
      if (b.year == 0) return -1;
      return a.year.compareTo(b.year);
    });

  final List<MediaSeason> side =
      all.where((MediaSeason s) => !isMain(s)).toList()
        ..sort((MediaSeason a, MediaSeason b) {
          if (a.year == 0 && b.year == 0) return 0;
          if (a.year == 0) return 1;
          if (b.year == 0) return -1;
          return a.year.compareTo(b.year);
        });

  if (main.isEmpty) return side;

  final List<MediaSeason> result = <MediaSeason>[];
  int si = 0;
  for (int mi = 0; mi < main.length; mi++) {
    result.add(main[mi]);
    final int nextYear = mi + 1 < main.length && main[mi + 1].year > 0
        ? main[mi + 1].year
        : 999999;
    while (si < side.length) {
      final int sy = side[si].year;
      if (sy == 0 || sy <= nextYear) {
        result.add(side[si++]);
      } else {
        break;
      }
    }
  }
  while (si < side.length) {
    result.add(side[si++]);
  }
  return result;
}

String _seasonTypeLabel(MediaSeason s) {
  return switch (s.format.toUpperCase()) {
    'MOVIE' => 'Movie',
    'OVA' => 'OVA',
    'SPECIAL' => 'Special',
    'ONA' => 'ONA',
    'MUSIC' => 'Music',
    _ => switch (s.relationType) {
      'SIDE_STORY' => 'Side Story',
      'SPIN_OFF' => 'Spin-off',
      'PREQUEL' => 'Prequel',
      'SEQUEL' => 'Sequel',
      _ => '',
    },
  };
}

class _SeasonsPanel extends ConsumerWidget {
  const _SeasonsPanel({required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final CatalogMode mode =
        catalogModeForMediaId(item.id) ?? ref.watch(catalogModeProvider);
    final SettingsState settings = ref.watch(settingsProvider);
    final String anilistToken = settings.anilistAccessToken.trim();
    final LocalLibraryController controller = ref.read(
      localLibraryProvider.notifier,
    );
    final List<String> libraryIds = ref
        .watch(localLibraryProvider)
        .map((LibraryItem i) => i.mediaItem.id)
        .toList(growable: false);

    final bool useTrackerSource = !settings.hasAniListSession;
    final AsyncValue<List<AniListAnimeListFolder>> anilistFoldersAsync = ref
        .watch(
          useTrackerSource
              ? trackerAnimeListProvider
              : anilistAnimeListProvider,
        );
    final AsyncValue<List<AniListAnimeListFolder>> anilistPreviewFoldersAsync =
        ref.watch(
          useTrackerSource
              ? trackerAnimeListProvider
              : anilistAnimePreviewListProvider,
        );
    final TrackerLocalAnimeLibrary? localAnimeLibrary = ref
        .watch(trackerLocalAnimeLibraryProvider)
        .maybeWhen(
          skipLoadingOnReload: true,
          data: (TrackerLocalAnimeLibrary value) => value,
          orElse: () => null,
        );
    final List<TrackerLibraryOptimisticMutation> optimisticMutations = ref
        .watch(trackerLibraryOptimisticMutationsProvider);
    final List<AniListAnimeListFolder> anilistFolders =
        effectiveTrackerAnimeLibrary(
          providerFolders: anilistFoldersAsync.maybeWhen(
            skipLoadingOnReload: true,
            data: (List<AniListAnimeListFolder> value) => value,
            orElse: () => const <AniListAnimeListFolder>[],
          ),
          local: localAnimeLibrary,
          optimistic: optimisticMutations,
          useLocalFallback: !anilistFoldersAsync.hasValue,
        );
    final List<AniListAnimeListFolder> anilistPreviewFolders =
        effectiveTrackerAnimeLibrary(
          providerFolders: anilistPreviewFoldersAsync.maybeWhen(
            skipLoadingOnReload: true,
            data: (List<AniListAnimeListFolder> value) => value,
            orElse: () => const <AniListAnimeListFolder>[],
          ),
          local: localAnimeLibrary,
          optimistic: optimisticMutations,
          useLocalFallback: !anilistPreviewFoldersAsync.hasValue,
          statuses: const <AniListListStatus>{
            AniListListStatus.current,
            AniListListStatus.repeating,
          },
        );

    final bool showRussian =
        settings.metadataLocale?.languageCode == 'ru' ||
        (settings.metadataLocale == null &&
            WidgetsBinding.instance.platformDispatcher.locale.languageCode ==
                'ru');

    final List<MediaSeason> sorted = _buildWatchOrder(
      item.seasons
          .where((MediaSeason s) => s.externalIds['anilist_type'] != 'MANGA')
          .toList(growable: false),
    );

    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionHeader(
            title: context.t(
              mode == CatalogMode.anilist ? 'Related titles' : 'Seasons',
            ),
          ),
          ...sorted.map((MediaSeason season) {
            final MediaItem seasonItem = _seasonAsItem(item, season);
            final bool inLibrary = libraryIds.contains(seasonItem.id);
            final String? alIdStr = seasonItem.externalIds['anilist'];
            final int? alId = alIdStr != null ? int.tryParse(alIdStr) : null;
            final bool canUseAniList =
                mode == CatalogMode.anilist &&
                anilistToken.isNotEmpty &&
                alId != null;

            AniListAnimeListEntry? anilistEntry;
            if (canUseAniList) {
              outer:
              for (final AniListAnimeListFolder folder in anilistFolders) {
                for (final AniListAnimeListEntry entry in folder.entries) {
                  if (entryAniListId(entry) == alId) {
                    anilistEntry = entry;
                    break outer;
                  }
                }
              }
              if (anilistEntry == null) {
                outerPreview:
                for (final AniListAnimeListFolder folder
                    in anilistPreviewFolders) {
                  for (final AniListAnimeListEntry entry in folder.entries) {
                    if (entryAniListId(entry) == alId) {
                      anilistEntry = entry;
                      break outerPreview;
                    }
                  }
                }
              }
            }

            Future<void> openAniListDialog() async {
              final AniListAnimeListEntry entry =
                  anilistEntry ??
                  AniListAnimeListEntry(
                    id: 0,
                    status: AniListListStatus.planning,
                    progress: 0,
                    mediaItem: seasonItem,
                  );
              final String scoreFormat = ref.read(
                aniListEffectiveScoreFormatProvider,
              );
              final AniListEntryEditDraft? draft = await showAniListEntryEditor(
                context,
                ref: ref,
                entry: entry,
                status: anilistEntry?.status,
                progress: entry.progress,
                score: entry.score,
                notes: entry.notes,
                repeat: entry.repeat,
                scoreFormat: scoreFormat,
                allowRemove: anilistEntry != null,
              );
              if (draft == null || !context.mounted) return;
              if (draft.remove && anilistEntry != null) {
                await deleteAniListEntry(context: context, entry: anilistEntry);
                return;
              }
              await saveAniListEntryEdit(
                context: context,
                entry: entry,
                draft: draft,
              );
            }

            return _SeasonTile(
              season: season,
              seasonItem: seasonItem,
              inLibrary: inLibrary,
              useAniList: canUseAniList,
              showRussian: showRussian,
              anilistEntry: anilistEntry,
              onTap: () => context.push(
                AppRoutes.mediaDetailsPath(seasonItem.id),
                extra: seasonItem,
              ),
              onWatch: () => context.push(
                AppRoutes.watchPath(seasonItem.id),
                extra: seasonItem,
              ),
              onAniListOpen: openAniListDialog,
              onLocalAdd: () async {
                await controller.addToLibrary(seasonItem);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(context.t('Added to Library'))),
                  );
                }
              },
            );
          }),
        ],
      ),
    );
  }
}

class _SeasonTile extends ConsumerWidget {
  const _SeasonTile({
    required this.season,
    required this.seasonItem,
    required this.inLibrary,
    required this.useAniList,
    required this.showRussian,
    required this.onTap,
    required this.onWatch,
    required this.onAniListOpen,
    required this.onLocalAdd,
    this.anilistEntry,
  });

  final MediaSeason season;
  final MediaItem seasonItem;
  final bool inLibrary;
  final bool useAniList;
  final bool showRussian;
  final AniListAnimeListEntry? anilistEntry;
  final VoidCallback onTap;
  final VoidCallback onWatch;
  final Future<void> Function() onAniListOpen;
  final Future<void> Function() onLocalAdd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final TextTheme tt = Theme.of(context).textTheme;

    final String? malIdStr = season.externalIds['mal'];
    final int malId = malIdStr != null ? (int.tryParse(malIdStr) ?? 0) : 0;
    final String? russianTitle = (showRussian && malId > 0)
        ? ref
              .watch(_shikimoriRussianTitleProvider(malId))
              .maybeWhen(data: (String? v) => v, orElse: () => null)
        : null;

    final String displayTitle = russianTitle?.isNotEmpty == true
        ? russianTitle!
        : season.name;
    final String typeLabel = context.t(_seasonTypeLabel(season));
    final String yearLabel = season.year > 0 ? '${season.year}' : '';
    final String ratingLabel = season.rating > 0
        ? season.rating.toStringAsFixed(1)
        : '';
    final String epLabel = season.episodeCount > 0
        ? context.tf('{count} ep.', <String, Object?>{
            'count': season.episodeCount,
          })
        : '';

    final List<String> subtitleParts = <String>[
      if (typeLabel.isNotEmpty) typeLabel,
      if (yearLabel.isNotEmpty) yearLabel,
      if (ratingLabel.isNotEmpty) '★ $ratingLabel',
      if (epLabel.isNotEmpty) epLabel,
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: InkWell(
        onTap: onTap,
        onLongPress: useAniList ? onAniListOpen : null,
        borderRadius: AppRadius.all(AppRadius.sm),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            if (season.posterUrl.isNotEmpty)
              ClipRRect(
                borderRadius: AppRadius.all(AppRadius.sm),
                child: CachedNetworkImage(
                  imageUrl: season.posterUrl,
                  width: 48,
                  height: 68,
                  fit: BoxFit.cover,
                  errorWidget: (_, _, _) => _PosterFallback(season.name),
                ),
              )
            else
              _PosterFallback(season.name, width: 48, height: 68),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    displayTitle,
                    style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (subtitleParts.isNotEmpty)
                    Text(
                      subtitleParts.join(' · '),
                      style: tt.labelSmall?.copyWith(
                        color: AppColors.textMuted,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            FilledButton(
              onPressed: onWatch,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: const Size(56, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
              child: const Icon(Icons.play_arrow_rounded, size: 16),
            ),
            const SizedBox(width: AppSpacing.xs),
            OutlinedButton(
              onPressed: useAniList ? onAniListOpen : onLocalAdd,
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: const Size(56, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(fontSize: 12),
              ),
              child: Icon(
                useAniList
                    ? Icons.tune_rounded
                    : inLibrary
                    ? Icons.library_add_check_rounded
                    : Icons.playlist_add_rounded,
                size: 16,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PosterFallback extends StatelessWidget {
  const _PosterFallback(this.title, {this.width = 48, this.height = 68});

  final String title;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: AppRadius.all(AppRadius.sm),
      ),
      alignment: Alignment.center,
      child: Text(
        title.isNotEmpty ? title[0].toUpperCase() : '?',
        style: Theme.of(
          context,
        ).textTheme.labelMedium?.copyWith(color: AppColors.textMuted),
      ),
    );
  }
}
