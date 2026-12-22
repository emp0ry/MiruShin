import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_fonts.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/content/catalog_text.dart';
import '../../../core/content/content_safety_policy.dart';
import '../../../core/platform/url_opener.dart';
import '../../../core/responsive/app_breakpoints.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/expandable_description.dart';
import '../../../core/widgets/glass_card.dart';
import '../../../core/widgets/metadata_chip.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/page_back_button.dart';
import '../../../core/widgets/poster_image.dart';
import '../../../core/widgets/section_header.dart';
import '../../../core/widgets/skeleton_box.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/library_item.dart';
import '../../../shared/models/media_item.dart';
import '../../../shared/utils/media_duration_label.dart';
import '../../../shared/utils/media_status_formatter.dart';
import '../../../shared/utils/score_label.dart';
import '../../addons/application/addon_capabilities.dart';
import '../../addons/application/addon_reader_resume.dart';
import '../../addons/application/universal_addons.dart';
import '../../addons/presentation/addon_catalog_shelf.dart';
import '../../addons/presentation/library_addon_sources_page.dart';
import '../../addons/presentation/sora_reader_page.dart';
import '../../addons/protocol/addon_protocol.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../catalog/presentation/catalog_offline_banner.dart';
import '../../downloads/application/downloads_provider.dart';
import '../../downloads/domain/download_models.dart';
import '../../library/application/local_library_provider.dart';
import '../../library/presentation/anilist_progress_sync_notice.dart';
import '../../library/presentation/local_library_editor.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../player/data/youtube_trailer_resolver.dart';
import '../../player/domain/player_models.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/application/anilist_library_provider.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../../tracking/domain/anilist_connections.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../../tracking/presentation/anilist_entry_editor.dart';
import '../../tracking/presentation/anilist_favorite_button.dart';
import '../application/anilist_connections.dart';
import '../application/imdb_rating_provider.dart';
import '../data/anime_themes_client.dart';
import 'anilist_connections.dart';
import 'fanart_gallery.dart';
import 'media_links_dialog.dart';
import 'poster_fullscreen_viewer.dart';
import 'watch_order_section.dart';

const double _kDetailsHeroHeight = 330;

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
    final policy = ref.watch(metadataContentPolicyProvider);
    final candidate =
        details ?? (asyncDetails.isLoading ? widget.initialItem : null);
    final baseItem = candidate != null && policy.allowsMedia(candidate)
        ? candidate
        : null;
    MediaItem? presentation = baseItem;
    final target = baseItem == null
        ? null
        : policy.alternateCatalogCover(baseItem);
    if (baseItem != null && target != null) {
      final alternate = ref
          .watch(
            alternateCatalogCoverProvider((
              provider: target.provider,
              id: target.id,
              type: baseItem.type,
            )),
          )
          .value;
      if (alternate != null) {
        presentation = policy.withAlternateCatalogCover(baseItem, alternate);
      }
    }
    final designated =
        baseItem != null && policy.isProviderDesignated(baseItem);
    final MediaItem? item = presentation == null
        ? null
        : policy.forDisplay(
            designated ? presentation : localizedCatalogItem(ref, presentation),
            supportsBlur: true,
          );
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
          'Try loading this title again or return to Discovery.',
        ),
        height: 420,
        icon: Icons.info_outline_rounded,
        action: Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpacing.sm,
          children: [
            FilledButton.tonalIcon(
              onPressed: () => ref.invalidate(mediaDetailsProvider(widget.id)),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(context.t('Retry')),
            ),
            TextButton.icon(
              onPressed: () => context.go(AppRoutes.discovery),
              icon: const Icon(Icons.explore_rounded),
              label: Text(context.t('Discovery')),
            ),
          ],
        ),
      );
    } else {
      // Only the original title may supply a trailer. Reclassification can
      // happen while this same page remains mounted.
      final hero = designated || item.posterUrl.isEmpty
          ? item
          : _withStickyTrailer(item)!;
      pageState = Column(
        key: ValueKey<String>('details-${item.id}'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _DetailsHero(
            item: hero,
            original: presentation!,
            showLinks: !designated,
          ),
          const SizedBox(height: AppSpacing.lg),
          _DetailsBody(
            item: designated ? item : policy.forDisplay(hero),
            designatedOriginal: designated ? baseItem : null,
          ),
        ],
      );
    }

    return AdaptivePage(
      onRefresh: () async {
        final updated = ref.refresh(mediaDetailsProvider(widget.id).future);
        await updated;
      },
      child: SingleChildScrollView(
        physics: AdaptivePage.refreshPhysics,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[const CatalogOfflineBanner(), pageState],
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

class _BibliographicDetails extends ConsumerWidget {
  const _BibliographicDetails({required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final relations = <(String, String)>[];
    if (item.sourceProvider == 'AniList' ||
        item.sourceProvider == 'AniList Manga') {
      for (final relation in item.seasons) {
        final id = int.tryParse(relation.externalIds['anilist'] ?? '');
        if (id == null || id <= 0) continue;
        final key = 'anilist:$id';
        final related = MediaItem.fromJson({
          'id': key,
          'type': 'anime',
          'title': sanitizeCatalogText(relation.name),
          'sourceProvider': 'AniList',
          'externalIds': relation.externalIds,
        });
        if (related.title.isNotEmpty && policy.allowsMedia(related)) {
          relations.add((key, related.title));
        }
      }
    }
    List<String> staff = const [];
    final encoded = item.externalIds['anilist_staff'];
    if (encoded != null && encoded.length <= 16000) {
      try {
        final decoded = jsonDecode(encoded);
        if (decoded is List) {
          staff = [
            for (final entry in decoded.whereType<Map>().take(12))
              if (entry['name'] case final String name when name.isNotEmpty)
                [
                  sanitizeCatalogText(name),
                  if (entry['role'] case final String role when role.isNotEmpty)
                    sanitizeCatalogText(role),
                ].join(' · '),
          ];
        }
      } on FormatException {
        // Older cached metadata may not contain a staff list.
      }
    }
    if (staff.isEmpty && relations.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xxl),
      child: GlassCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (staff.isNotEmpty) ...[
              SectionHeader(title: context.t('Staff')),
              for (final line in staff)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: Text(
                    line,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
            ],
            if (relations.isNotEmpty) ...[
              if (staff.isNotEmpty) const SizedBox(height: AppSpacing.md),
              SectionHeader(title: context.t('Related works')),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: [
                  for (final (id, title) in relations)
                    TextButton(
                      onPressed: () =>
                          context.push(AppRoutes.mediaDetailsPath(id)),
                      child: Text(title),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DetailsBody extends ConsumerWidget {
  const _DetailsBody({required this.item, this.designatedOriginal});

  final MediaItem item;

  // Keep the original for library actions and checked relations only.
  // Display fields come from the same filtered projection as the hero.
  final MediaItem? designatedOriginal;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode =
        catalogModeForMediaId(item.id) ?? ref.watch(catalogModeProvider);
    final policy = ref.watch(metadataContentPolicyProvider);
    final original = designatedOriginal;
    final limited =
        original != null && !policy.distribution.showsExtendedAdultDetails;
    final allowSources = policy.allowsSources(original ?? item);
    final key = original == null && mode == CatalogMode.anilist
        ? titleKeyFor(item)
        : null;
    final connections = key == null
        ? null
        : ref.watch(titleConnectionsProvider(key));
    final extras = connections?.value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ActionPanel(
          item: item,
          original: original,
          allowSources: allowSources,
        ),
        if (original != null &&
            !allowSources &&
            policy.allowsSelectedAddonSources(original))
          if (isReadingMedia(original))
            TextButton.icon(
              key: const ValueKey('details-selected-reader-sources'),
              onPressed: () => openLibraryAddonReader(context, original),
              icon: const Icon(Icons.menu_book_outlined),
              label: Text(context.t('Reading Sources')),
            )
          else if (policy.allowsClassifiedUserVideo(original))
            TextButton.icon(
              key: const ValueKey('details-classified-video-sources'),
              onPressed: () =>
                  showClassifiedLibraryVideoSources(context, original),
              icon: const Icon(Icons.play_circle_outline),
              label: Text(context.t('Choose Video Source')),
            ),
        if (original == null &&
            mode == CatalogMode.anilist &&
            !isAniListManga(item))
          AniListProgressSyncNotice(mediaId: item.id),
        if (item.overview.isNotEmpty || original == null) ...[
          const SizedBox(height: AppSpacing.xl),
          _OverviewPanel(
            item: item,
            showCatalogChips: original == null && mode != CatalogMode.anilist,
          ),
        ],
        if (mode == CatalogMode.anilist || original != null)
          _DetailsInfoPanel(
            item: item,
            limited: limited,
            includeTitles: original != null && !limited,
            extras: extras,
          ),
        if (original != null && !limited) _BibliographicDetails(item: original),
        if (original == null) ...[
          if (policy.artworkFor(item) == ArtworkVisibility.normal)
            FanartGallerySection(item: item),
          if (item.type == MediaType.anime && allowSources)
            AnimeThemesSection(
              item: item,
              posterUrl: policy.artworkFor(item) == ArtworkVisibility.normal
                  ? extras?.posterUrl
                  : null,
            ),
          WatchOrderSection(item: item),
          if (extras != null)
            CreditsOverview(
              id: extras.id,
              sections: extras.sections,
              manga: isAniListManga(item),
            )
          else if (key != null && connections?.hasError == true)
            TextButton.icon(
              onPressed: () => ref.invalidate(titleConnectionsProvider(key)),
              icon: const Icon(Icons.refresh),
              label: Text(context.t('Retry related content')),
            ),
          if (mode == CatalogMode.tmdb && item.seasons.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xxl),
            _SeasonsPanel(item: item),
          ],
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

  final bool isManga = isAniListManga(item);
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

bool _isAniListAnime(MediaItem item) {
  if (isAniListManga(item) || item.type != MediaType.anime) return false;
  return item.externalIds['anilist_type'] == 'ANIME' ||
      RegExp(r'^(anilist|mal|shikimori):\d+$').hasMatch(item.id) ||
      item.externalIds['anilist'] != null ||
      item.externalIds['mal'] != null ||
      item.externalIds['shikimori'] != null;
}

String _aniListStatusLabel(AniListListStatus status, MediaItem item) {
  final bool isManga = isAniListManga(item);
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

String _mediaKindLabel(MediaItem item, {String? fallbackFormat}) {
  final String format = mediaFormatLabel(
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

class _OverviewPanel extends StatelessWidget {
  const _OverviewPanel({required this.item, required this.showCatalogChips});

  final MediaItem item;
  final bool showCatalogChips;

  @override
  Widget build(BuildContext context) {
    final List<Widget> chips = <Widget>[
      if (showCatalogChips && item.sourceProvider.isNotEmpty)
        MetadataChip(label: item.sourceProvider),
      if (showCatalogChips && item.externalIds['tmdb'] != null)
        MetadataChip(label: 'TMDB ${item.externalIds['tmdb']}'),
      if (showCatalogChips) MetadataChip(label: context.t(item.type.labelKey)),
    ];
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 780),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionHeader(title: context.t('Overview')),
          ExpandableDescription(key: ValueKey(item.id), text: item.overview),
          if (chips.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.lg),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: chips,
            ),
          ],
          if (showCatalogChips && item.genres.isNotEmpty) ...<Widget>[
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

// Shared catalog details

class _DetailsInfoPanel extends ConsumerStatefulWidget {
  const _DetailsInfoPanel({
    required this.item,
    required this.limited,
    required this.includeTitles,
    this.extras,
  });

  final MediaItem item;
  final bool limited;
  final bool includeTitles;
  final TitleConnections? extras;

  @override
  ConsumerState<_DetailsInfoPanel> createState() => _DetailsInfoPanelState();
}

class _DetailsInfoPanelState extends ConsumerState<_DetailsInfoPanel> {
  bool _spoilersRevealed = false;

  Map<String, String> get _ext =>
      widget.limited ? const {} : widget.item.externalIds;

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

  static String _count(BuildContext context, String raw) {
    final count = int.tryParse(raw);
    return count == null
        ? raw
        : NumberFormat.compact(
            locale: Localizations.localeOf(context).toString(),
          ).format(count);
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

    final status = widget.limited
        ? ''
        : humanReadableMediaStatus(widget.item.statusLabel);
    final volumes = int.tryParse(_ext['volumes'] ?? '');
    final language = widget.item.originalLanguage.trim().toUpperCase();
    final titles = [
      if (widget.includeTitles &&
          widget.item.originalTitle.isNotEmpty &&
          widget.item.originalTitle != widget.item.title)
        ('Original Title', widget.item.originalTitle),
      if (widget.includeTitles && widget.item.aliases.isNotEmpty)
        ('Alternative titles', widget.item.aliases.join(' · ')),
    ];

    // The alternative titles below already cover the limited presentation.
    final names = widget.includeTitles || widget.limited
        ? const <(String, String)>[]
        : _catalogNames(ref, widget.item);

    final extras = widget.extras;
    final credits = <({String name, EntityKey? key, bool main})>[
      for (final entry in extras?.studios ?? const <StudioCredit>[])
        (name: entry.studio.name, key: entry.studio.key, main: entry.main),
    ];
    // Cached titles can have names before the linked AniList credits arrive.
    if (credits.isEmpty) {
      for (final entry
          in _ext['anilist_studios']?.split('|') ?? const <String>[]) {
        final separator = entry.lastIndexOf(':');
        if (separator < 1) continue;
        credits.add((
          name: entry.substring(0, separator),
          key: null,
          main: entry.substring(separator + 1) == '1',
        ));
      }
    }
    final studios = credits.where((s) => s.main);
    final producers = credits.where((s) => !s.main);
    final valueStyle = tt.bodyLarge?.copyWith(
      color: cs.onSurface,
      height: 1.25,
      fontWeight: FontWeight.w500,
    );
    Widget value(String text) => Text(context.t(text), style: valueStyle);
    String dateLabel(String raw) {
      // AniList may only know a year or a year and month.
      if (raw.length != 10) return raw;
      final date = DateTime.tryParse(raw);
      if (date == null || !date.toIso8601String().startsWith(raw)) return raw;
      return MaterialLocalizations.of(context).formatShortDate(date);
    }

    final infoRows = <(IconData, String, Widget)>[
      if (episodeLabel.isNotEmpty)
        (
          Icons.format_list_numbered_rounded,
          isAniListManga(widget.item) ? 'Chapters' : 'Episodes',
          value(episodeLabel),
        ),
      if (status.isNotEmpty) (Icons.live_tv_outlined, 'Status', value(status)),
      if (isAniListManga(widget.item) && volumes != null && volumes > 0)
        (Icons.menu_book_outlined, 'Volume count', value('$volumes')),
      if (widget.item.runtimeMinutes case final minutes? when minutes > 0)
        (
          Icons.schedule_rounded,
          'Duration',
          value(context.tf('{minutes} min', {'minutes': minutes})),
        ),
      if (_ext['anilist_country'] case final country?)
        (Icons.flag_outlined, 'Origin', value(mediaCountryLabel(country))),
      if (source != null)
        (Icons.auto_stories_outlined, 'Source', value(_fmtSource(source))),
      if (studios.isNotEmpty)
        (
          Icons.movie_creation_outlined,
          'Studios',
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.xs,
            children: [
              for (final studio in studios)
                if (studio.key case final key?)
                  InkWell(
                    onTap: () => context.push(AppRoutes.entityPath(key)),
                    child: Text(
                      studio.name,
                      style: valueStyle?.copyWith(color: cs.primary),
                    ),
                  )
                else
                  Text(studio.name, style: valueStyle),
            ],
          ),
        ),
      if (_ext['anilist_season'] case final season?)
        (
          Icons.wb_sunny_outlined,
          'Season',
          value(
            [
              context.t(_fmtSeason(season)),
              ?_ext['anilist_season_year'],
            ].join(' '),
          ),
        ),
      if (widget.includeTitles && RegExp(r'^[A-Z]{2,3}$').hasMatch(language))
        (Icons.language_rounded, 'Language', value(language)),
      if (startDate != null)
        (
          Icons.calendar_month_outlined,
          'Released',
          value(dateLabel(startDate)),
        ),
      if (endDate != null)
        (Icons.event_available_outlined, 'Ended', value(dateLabel(endDate))),
    ];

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

    if (popularity == null &&
        _ext['anilist_favourites'] == null &&
        infoRows.isEmpty &&
        widget.item.genres.isEmpty &&
        tags.isEmpty &&
        producers.isEmpty &&
        (extras == null || extras.links.isEmpty) &&
        names.isEmpty &&
        titles.isEmpty) {
      return const SizedBox.shrink();
    }
    final card = GlassCard(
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
                    value: _count(context, popularity),
                    label: context.t('watching'),
                  ),
                if (_ext['anilist_favourites'] != null)
                  _AniListStat(
                    Icons.favorite_outline_rounded,
                    iconColor: cs.error,
                    value: _count(context, _ext['anilist_favourites']!),
                    label: context.t('favorites'),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
          ],

          if (infoRows.isNotEmpty) ...[
            _DetailsGrid(infoRows),
            if (widget.item.genres.isNotEmpty ||
                tags.isNotEmpty ||
                producers.isNotEmpty ||
                (extras?.links.isNotEmpty ?? false))
              const SizedBox(height: AppSpacing.xl),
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

          if (names.isNotEmpty) ...[
            Text(context.t('Names'), style: tt.titleSmall),
            const SizedBox(height: AppSpacing.xs),
            for (final (label, name) in names)
              _CopyableName(label: label, name: name),
            const SizedBox(height: AppSpacing.lg),
          ],

          if (producers.isNotEmpty) ...[
            Text(context.t('Producers'), style: tt.titleSmall),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                for (final producer in producers)
                  if (producer.key case final key?)
                    ActionChip(
                      label: Text(producer.name),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => context.push(AppRoutes.entityPath(key)),
                    )
                  else
                    Chip(
                      label: Text(producer.name),
                      visualDensity: VisualDensity.compact,
                    ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
          ],
          if (extras != null && extras.links.isNotEmpty) ...[
            Text(context.t('External & Streaming links'), style: tt.titleSmall),
            const SizedBox(height: AppSpacing.sm),
            ServiceButtons(extras.links),
          ],
          for (final (label, value) in titles) ...[
            const SizedBox(height: AppSpacing.md),
            Text(context.t(label), style: tt.titleSmall),
            const SizedBox(height: AppSpacing.xs),
            Text(value, style: tt.bodyMedium),
          ],
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xxl),
      child: card,
    );
  }
}

class _DetailsGrid extends StatelessWidget {
  const _DetailsGrid(this.fields);

  final List<(IconData, String, Widget)> fields;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final labelStyle = theme.textTheme.bodyMedium?.copyWith(
      color: muted,
      fontWeight: FontWeight.w400,
      height: 1.25,
    );
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;

    return LayoutBuilder(
      builder: (context, bounds) {
        const gap = AppSpacing.md;
        final columns = ((bounds.maxWidth + gap) / (108 * scale + gap))
            .floor()
            .clamp(1, 3);
        final width = (bounds.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: 20,
          children: [
            for (final (icon, label, content) in fields)
              SizedBox(
                width: width,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(icon, size: 15, color: muted),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(context.t(label), style: labelStyle),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    content,
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Every name of a title, whatever the title language setting is.
List<(String, String)> _catalogNames(WidgetRef ref, MediaItem item) {
  final ids = item.externalIds;
  final malId = int.tryParse(ids['mal'] ?? '') ?? 0;
  final country = ids['anilist_country'];
  return [
    for (final (label, name) in [
      (
        country == null || country == 'JP' ? 'Japanese' : 'Native',
        ids['anilist_title_native'] ??
            (item.id.startsWith('mal:') ? item.originalTitle : null),
      ),
      ('Romaji', ids['anilist_title_romaji']),
      ('English', ids['anilist_title_english']),
      (
        'Russian',
        malId <= 0
            ? null
            : ref
                  .watch(
                    russianCatalogTitleProvider((
                      mal: malId,
                      manga: isAniListManga(item),
                    )),
                  )
                  .value,
      ),
    ])
      if (name != null && name.trim().isNotEmpty) (label, name.trim()),
  ];
}

class _CopyableName extends StatelessWidget {
  const _CopyableName({required this.label, required this.name});

  final String label;
  final String name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Tooltip(
      message: context.t('Copy title'),
      child: InkWell(
        key: ValueKey('details-name-$label'),
        borderRadius: AppRadius.all(AppRadius.sm),
        onTap: () {
          Clipboard.setData(ClipboardData(text: name));
          _showSnack(context, context.t('Title copied'));
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.t(label),
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                    Text(name, style: theme.textTheme.bodyLarge),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Icon(Icons.copy_rounded, size: 18, color: muted),
            ],
          ),
        ),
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
        AppText(label, style: textTheme.bodySmall),
      ],
    );
  }
}

// Details hero

class _DetailsHero extends ConsumerWidget {
  const _DetailsHero({
    required this.item,
    required this.original,
    required this.showLinks,
  });

  final MediaItem item;
  final MediaItem original;
  final bool showLinks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final hasPoster = item.posterUrl.isNotEmpty;
    final blurPoster = policy.artworkFor(original) == ArtworkVisibility.blurred;
    final blurBackdrop =
        policy.artworkFor(original, backdrop: true) ==
        ArtworkVisibility.blurred;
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
        final double compactTextWidth = !hasPoster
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
            : PosterImage(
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
            SensitiveArtworkBlur(enabled: blurBackdrop, child: backdrop),
            DecoratedBox(
              decoration: BoxDecoration(gradient: palette.heroOverlayGradient),
            ),
          ],
        );
        return RepaintBoundary(
          key: const ValueKey<String>('details-hero'),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.hardEdge,
            child: ColoredBox(
              color: palette.surfaceColor,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: double.infinity,
                  minHeight: compact
                      ? (constraints.maxWidth * 0.72)
                            .clamp(235.0, 310.0)
                            .toDouble()
                      : _kDetailsHeroHeight,
                ),
                child: Stack(
                  fit: StackFit.passthrough,
                  children: <Widget>[
                    Positioned.fill(
                      child: item.backdropUrl.isEmpty || blurBackdrop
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
                                      media: original,
                                    ),
                                child: backdropWithOverlay,
                              ),
                            ),
                    ),

                    Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            AppSpacing.md,
                            AppSpacing.md,
                            AppSpacing.md,
                            AppSpacing.md,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              PageBackButton(
                                onArtwork: true,
                                onPressed: () => _goBackFromDetails(context),
                              ),
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.34),
                                  borderRadius: AppRadius.all(AppRadius.lg),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    if (showLinks) MediaLinksButton(item: item),
                                    AniListFavoriteButton(
                                      item: item,
                                      onImage: true,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            compact ? AppSpacing.lg : AppSpacing.xxl,
                            0,
                            compact ? AppSpacing.lg : AppSpacing.xxl,
                            AppSpacing.xl,
                          ),
                          child: compact
                              ? _HeroCopy(
                                  item: item,
                                  compact: true,
                                  compactTextScale: compactTextScale,
                                  leading: !hasPoster
                                      ? null
                                      : _PosterPreview(
                                          item: item,
                                          original: original,
                                          blurred: blurPoster,
                                          width: compactPosterWidth,
                                          height: compactPosterWidth * 1.5,
                                          radius: AppRadius.lg,
                                        ),
                                )
                              : Row(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: <Widget>[
                                    _PosterPreview(
                                      item: item,
                                      original: original,
                                      blurred: blurPoster,
                                    ),
                                    const SizedBox(width: AppSpacing.xxl),
                                    Expanded(child: _HeroCopy(item: item)),
                                  ],
                                ),
                        ),
                      ],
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
    required this.original,
    required this.blurred,
    this.width = 160,
    this.height = 240,
    this.radius = AppRadius.xl,
  });

  final MediaItem item;
  final MediaItem original;
  final bool blurred;
  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final BorderRadius borderRadius = AppRadius.all(radius);
    final Widget fallback = DecoratedBox(
      decoration: BoxDecoration(gradient: palette.posterFallbackGradient),
    );
    final Widget poster = item.posterUrl.isEmpty
        ? fallback
        : PosterImage(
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
      child: item.posterUrl.isEmpty || blurred
          ? ClipRRect(
              borderRadius: borderRadius,
              child: SensitiveArtworkBlur(enabled: blurred, child: poster),
            )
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
                    previewImageUrl: PosterImage.sourceForLayout(
                      context,
                      item.posterUrl,
                      width: width,
                      height: height,
                    ),
                    title: item.title,
                    media: original,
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
        ? textTheme.displayLarge?.copyWith(fontSize: 32, letterSpacing: -0.8)
        : textTheme.displayLarge;
    final double? titleFontSize = compact
        ? (baseTitleStyle?.fontSize ?? 32).clamp(0.0, 32.0) * compactTextScale
        : null;
    final List<Widget> titleAndOverview = <Widget>[
      GestureDetector(
        onTap: () {
          Clipboard.setData(ClipboardData(text: item.title));
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(context.t('Title copied'))));
        },
        child: AppText(
          item.title,
          maxLines: compact ? 4 : 3,
          overflow: TextOverflow.ellipsis,
          style: AppFonts.forMediaTitle(
            item,
            baseTitleStyle?.copyWith(
              color: Colors.white,
              fontSize: titleFontSize,
            ),
          ),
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
              if (item.year > 0)
                MetadataChip(label: item.year.toString(), onImage: true),
              if (item.rating > 0 && item.rating <= 10)
                MetadataChip(
                  icon: Icons.star_rounded,
                  label: scoreLabel(context, item.rating),
                  color: AppColors.accentAmber,
                  onImage: true,
                ),
              if (imdbRating != null && imdbRating > 0 && imdbRating <= 10)
                MetadataChip(
                  key: const ValueKey<String>('details-imdb-rating'),
                  icon: Icons.star_rounded,
                  label: 'IMDB ${scoreLabel(context, imdbRating)}',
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
                MetadataChip(
                  label: mediaDurationLabel(context, item),
                  onImage: true,
                ),
              if (mode != CatalogMode.anilist)
                MetadataChip(label: item.sourceProvider, onImage: true),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          if (leading == null)
            ...titleAndOverview
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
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
  const _ActionPanel({
    required this.item,
    this.original,
    this.allowSources = true,
  });

  final MediaItem item;
  final MediaItem? original;
  final bool allowSources;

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
    final bool readingMedia = isReadingMedia(item);
    final bool canRead = allowSources && readingMedia;
    final hasDownloads =
        offlineDownloadsAvailable &&
        ref
            .watch(downloadsProvider)
            .any(
              (download) =>
                  download.mediaId == item.id &&
                  (download.kind == DownloadKind.manga) == readingMedia,
            );
    final hasDownloadedChapters = canRead && hasDownloads;
    final bool canWatch =
        allowSources &&
        !canRead &&
        (mode == CatalogMode.tmdb ||
            (mode == CatalogMode.anilist && isAniListAnime));
    final bool canPlayTrailer =
        allowSources &&
        item.trailer?.isYouTube == true &&
        (item.trailer?.youtubeId.isNotEmpty ?? false);
    final bool canEditTracking =
        mode == CatalogMode.anilist &&
        identity.hasProviderId &&
        (!settings.hasTrackerSession ||
            (anilistToken.isNotEmpty &&
                (identity.anilistId != null || identity.malId != null)) ||
            (settings.hasMalSession && identity.malId != null) ||
            (settings.hasShikimoriSession &&
                (identity.shikimoriId != null || identity.malId != null)));
    final AniListAnimeListEntry? anilistEntry = canEditTracking
        ? _findAniListEntry(ref, item)
        : null;

    final resume = canRead
        ? ref.watch(libraryAddonReadingProvider(item.id)).value
        : null;
    final addonPolicy = AddonContentPolicy.fromPolicy(
      ref.watch(metadataContentPolicyProvider),
    );
    final soraReader = availableReader(ref, resume);
    final reader = resume == null || soraReader != null
        ? null
        : ref
              .watch(universalAddonsProvider)
              .value
              ?.where(
                (addon) =>
                    addon.key == resume.addon &&
                    addon.canRead(resume.type) &&
                    addonPolicy.allowsTransport([addon.rating]),
              )
              .firstOrNull;

    // Without an addon Watch and Read lead to an empty source list, so the
    // library becomes the main action. Unknown while addons are loading.
    final bool? hasSource = hasDownloads || reader != null || soraReader != null
        ? true
        : canRead
        ? watchHasReadingAddons(ref)
        : canWatch
        ? _hasVideoAddon(ref, item)
        : false;
    final _DetailsActionStyle sourceStyle = hasSource == false
        ? _DetailsActionStyle.utility
        : _DetailsActionStyle.primary;
    final bool inLibrary = mode == CatalogMode.tmdb
        ? libraryItem != null
        : anilistEntry != null;

    final VoidCallback? editEntry = mode == CatalogMode.tmdb
        ? () => _editLocalEntry(
            context,
            controller,
            item: item,
            original: original,
            current: libraryItem,
          )
        : canEditTracking
        ? () => _editAniListEntry(context, ref, entry: anilistEntry, item: item)
        : null;
    final _DetailsActionButton libraryAction = _DetailsActionButton(
      key: const ValueKey<String>('details-edit-action'),
      // One tap adds the title as planned. A long press opens every field.
      onPressed: inLibrary || editEntry == null
          ? editEntry
          : mode == CatalogMode.tmdb
          ? () => _addLocalEntry(context, controller, original ?? item)
          : () => _isListLoaded(ref, item)
                ? _addAniListEntry(context, item)
                : editEntry(),
      onLongPress: inLibrary ? null : editEntry,
      icon: inLibrary ? Icons.tune_rounded : Icons.bookmark_add_outlined,
      label: context.t(inLibrary ? 'Edit' : 'Add to Library'),
      style: hasSource == false
          ? _DetailsActionStyle.primary
          : _DetailsActionStyle.utility,
    );

    final List<_DetailsActionButton> actions = <_DetailsActionButton>[
      if (hasSource == false) libraryAction,
      if (canRead)
        _DetailsActionButton(
          key: const ValueKey<String>('details-read-action'),
          onPressed: () => soraReader != null
              ? openSoraReader(context, soraReader, item: item, resume: resume)
              : openLibraryAddonReader(
                  context,
                  item,
                  resume: resume,
                  addon: reader,
                ),
          icon: Icons.menu_book_outlined,
          label: context.t(
            reader == null && soraReader == null ? 'Read' : 'Continue reading',
          ),
          style: sourceStyle,
        ),
      if (canWatch)
        _DetailsActionButton(
          key: const ValueKey<String>('details-watch-action'),
          onPressed: () =>
              context.push(AppRoutes.watchPath(item.id), extra: item),
          icon: Icons.play_arrow_rounded,
          label: context.t('Watch'),
          style: sourceStyle,
        ),
      if (canPlayTrailer)
        _DetailsActionButton(
          key: const ValueKey<String>('details-trailer-action'),
          onPressed: () => _playTrailer(context, ref, item),
          icon: Icons.smart_display_rounded,
          label: context.t('Trailer'),
          style: _DetailsActionStyle.trailer,
        ),
      if (hasSource != false) libraryAction,
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ...actions,
              if (reader != null)
                TextButton(
                  onPressed: () => openLibraryAddonReader(context, item),
                  child: Text(context.t('Reading Sources')),
                ),
              if (hasDownloadedChapters)
                TextButton.icon(
                  onPressed: () =>
                      context.push(AppRoutes.offlineTitlePath(item.id)),
                  icon: const Icon(Icons.download_outlined),
                  label: Text(context.t('Downloads')),
                ),
            ],
          ),
          if (canRead && anilistEntry != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                [
                  context.t(_aniListStatusLabel(anilistEntry.status, item)),
                  context.tf('Chapters read: {count}', {
                    'count': anilistEntry.progress,
                  }),
                  if (anilistEntry.progressVolumes > 0)
                    context.tf('Volumes read: {count}', {
                      'count': anilistEntry.progressVolumes,
                    }),
                ].join(' · '),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

bool? _hasVideoAddon(WidgetRef ref, MediaItem item) {
  final addons = watchLibraryVideoAddons(ref, item, legacyType: item.type);
  if (addons.network.isNotEmpty || addons.legacy.isNotEmpty) return true;
  return addons.loading ? null : false;
}

final Set<String> _adding = <String>{};

Future<void> _addOnce(String id, Future<void> Function() add) async {
  if (!_adding.add(id)) return;
  try {
    await add();
  } finally {
    _adding.remove(id);
  }
}

Future<void> _addLocalEntry(
  BuildContext context,
  LocalLibraryController controller,
  MediaItem item,
) => _addOnce(item.id, () async {
  await controller.addToLibrary(item);
  if (context.mounted) _showSnack(context, context.t('Saved to Library'));
});

Future<void> _addAniListEntry(BuildContext context, MediaItem item) => _addOnce(
  item.id,
  () => saveAniListEntryEdit(
    context: context,
    entry: _newAniListEntry(item),
    draft: const AniListEntryEditDraft(
      status: AniListListStatus.planning,
      progress: 0,
      score: null,
      notes: '',
      repeat: 0,
    ),
  ),
);

AniListAnimeListEntry _newAniListEntry(MediaItem item) => AniListAnimeListEntry(
  id: 0,
  status: AniListListStatus.planning,
  progress: 0,
  mediaItem: item,
);

/// Whether a title missing from the library is known to be new. Until the
/// lists arrive, a quick add could replace progress saved on the tracker.
bool _isListLoaded(WidgetRef ref, MediaItem item) {
  final manga = isAniListManga(item);
  final local = ref.read(
    manga ? trackerLocalMangaLibraryProvider : trackerLocalAnimeLibraryProvider,
  );
  if (!local.hasValue || local.hasError) return false;
  final settings = ref.read(settingsProvider);
  if (!settings.hasTrackerSession) return true;
  final list = ref.read(
    settings.hasAniListSession
        ? manga
              ? anilistMangaListProvider
              : anilistAnimeListProvider
        : manga
        ? trackerMangaListProvider
        : trackerAnimeListProvider,
  );
  return list.hasValue && !list.hasError;
}

Future<void> _editLocalEntry(
  BuildContext context,
  LocalLibraryController controller, {
  required MediaItem item,
  required MediaItem? original,
  required LibraryItem? current,
}) async {
  final LocalLibraryEditResult? result = await showLocalLibraryEditor(
    context,
    item: item,
    current: current?.status,
  );
  if (result == null || !context.mounted) return;
  if (result.remove) {
    await controller.remove(item.id);
    if (context.mounted) {
      _showSnack(context, context.t('Removed from Library'));
    }
  } else {
    await controller.addToLibrary(
      original ?? item,
      status: result.status,
      progress: current?.progress ?? 0,
    );
    if (context.mounted) {
      _showSnack(context, context.t('Library updated'));
    }
  }
}

enum _DetailsActionStyle { primary, trailer, utility }

class _DetailsActionButton extends StatelessWidget {
  const _DetailsActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    required this.style,
    this.onLongPress,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final _DetailsActionStyle style;

  @override
  Widget build(BuildContext context) {
    final Text caption = AppText(
      label,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
    );
    final Icon symbol = Icon(icon, size: 20);
    final bool isPrimary = style == _DetailsActionStyle.primary;
    final ButtonStyle buttonStyle = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(isPrimary ? 118 : 0, 46)),
      visualDensity: VisualDensity.standard,
      padding: WidgetStatePropertyAll(
        isPrimary
            ? const EdgeInsetsDirectional.fromSTEB(
                AppSpacing.lg,
                AppSpacing.sm,
                AppSpacing.xl,
                AppSpacing.sm,
              )
            : const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.sm,
              ),
      ),
    );
    if (isPrimary) {
      return FilledButton.icon(
        style: buttonStyle,
        onPressed: onPressed,
        onLongPress: onLongPress,
        icon: symbol,
        label: caption,
      );
    }
    return TextButton.icon(
      style: buttonStyle,
      onPressed: onPressed,
      onLongPress: onLongPress,
      icon: symbol,
      label: caption,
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
  final AniListAnimeListEntry editableEntry = entry ?? _newAniListEntry(item);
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

final _shikimoriRussianTitleProvider = FutureProvider.autoDispose
    .family<String?, int>((Ref ref, int malId) {
      return ref.watch(shikimoriClientProvider).findRussianTitleByMalId(malId);
    });

class AnimeThemesSection extends ConsumerStatefulWidget {
  const AnimeThemesSection({required this.item, this.posterUrl, super.key});

  final String? posterUrl;

  final MediaItem item;

  @override
  ConsumerState<AnimeThemesSection> createState() => _AnimeThemesSectionState();
}

class _AnimeThemesSectionState extends ConsumerState<AnimeThemesSection> {
  late Future<AnimeThemesAnime?> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void didUpdateWidget(covariant AnimeThemesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id ||
        oldWidget.item.title != widget.item.title ||
        oldWidget.item.originalTitle != widget.item.originalTitle ||
        oldWidget.item.year != widget.item.year ||
        oldWidget.item.externalIds != widget.item.externalIds ||
        oldWidget.item.aliases != widget.item.aliases) {
      _future = _load();
    }
  }

  Future<AnimeThemesAnime?> _load() {
    return ref.read(animeThemesClientProvider).findForMediaItem(widget.item);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<AnimeThemesAnime?>(
      future: _future,
      builder: (context, snapshot) {
        final anime = snapshot.data;
        if (snapshot.connectionState != ConnectionState.done ||
            snapshot.hasError ||
            anime == null ||
            anime.slug.isEmpty) {
          return const SizedBox.shrink();
        }
        final themes = anime.themes
            .where(
              (theme) =>
                  !theme.nsfw &&
                  theme.label.isNotEmpty &&
                  theme.videoUrl.isNotEmpty,
            )
            .toList();
        if (themes.isEmpty) return const SizedBox.shrink();
        final cover = widget.posterUrl?.trim() ?? '';
        final poster = cover.isNotEmpty ? cover : widget.item.posterUrl;

        return Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xxl),
          child: GlassCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(title: 'Anime Themes'),
                for (final theme in themes)
                  _AnimeThemeDetailTile(
                    theme: theme,
                    item: widget.item,
                    imageUrl: poster,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _AnimeThemeDetailTile extends StatelessWidget {
  const _AnimeThemeDetailTile({
    required this.theme,
    required this.item,
    required this.imageUrl,
  });

  final String imageUrl;

  final AnimeThemeInfo theme;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final TextTheme tt = Theme.of(context).textTheme;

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
              title: item.title,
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
                    _animeThemeSubtitle(context, theme),
                    style: tt.labelSmall?.copyWith(color: AppColors.textMuted),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            IconButton(
              tooltip: context.t('Play'),
              onPressed: () => _play(context),
              icon: const Icon(Icons.play_arrow_rounded),
            ),
            IconButton(
              tooltip: "${context.t('Open')} · AnimeThemes",
              onPressed: () => _openAnimeTheme(context, theme),
              icon: const Icon(Icons.open_in_new_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }

  void _play(BuildContext context) {
    // This clip has its own playback identity. Never resume or track an episode.
    final clip = MediaPlaybackItem(
      id: 'animethemes:${item.id}:${theme.label}',
      contentMedia: item,
      mediaType: item.type,
      title: item.title,
      subtitle: '${theme.label} · ${theme.songTitle}',
      posterUrl: imageUrl,
      backdropUrl: item.backdropUrl,
      servers: [
        MediaServer(
          id: 'animethemes',
          name: 'AnimeThemes',
          sourceName: 'AnimeThemes',
          url: theme.videoUrl,
        ),
      ],
      startPolicy: PlaybackStartPolicy.forceBeginning,
      ignoreProgress: true,
      seasonNumber: 0,
      episodeNumber: 0,
    );
    context.push(AppRoutes.watchPlay, extra: clip);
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
              child: PosterImage(
                imageUrl: imageUrl,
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
                child: AppText(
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

String _animeThemeSubtitle(BuildContext context, AnimeThemeInfo theme) {
  final List<String> parts = <String>[theme.label];
  if (theme.episodes.isNotEmpty) {
    parts.add(context.tf('Episodes {range}', {'range': theme.episodes}));
  }
  if (theme.versionCount > 1) {
    parts.add(context.tf('{count} versions', {'count': theme.versionCount}));
  }
  if (theme.spoiler) parts.add(context.t('Spoiler'));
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
        ref.watch(aniListEffectiveTitleLanguageProvider) == 'RUSSIAN';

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
        ? scoreLabel(context, season.rating)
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
                child: SizedBox(
                  width: 48,
                  height: 68,
                  child: PosterImage(
                    imageUrl: season.posterUrl,
                    errorWidget: (_, _, _) => _PosterFallback(season.name),
                  ),
                ),
              )
            else
              _PosterFallback(season.name, width: 48, height: 68),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  AppText(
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
