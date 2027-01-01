import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show
        MethodChannel,
        MissingPluginException,
        PlatformException,
        SystemChrome,
        SystemUiMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/utils/app_wakelock.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/glass_card.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/page_back_button.dart';
import '../../../core/widgets/section_header.dart';
import '../../../shared/models/media_item.dart';
import '../../addons/presentation/addon_page_reader.dart';
import '../../library/application/episode_progress_provider.dart';
import '../../library/application/local_library_provider.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../player/application/playback_controller.dart';
import '../../player/application/player_host.dart';
import '../../player/domain/player_models.dart';
import '../../player/presentation/player_host_layer.dart';
import '../../reader/reader_discord.dart';
import '../../reader/reader_document.dart';
import '../../reader/reader_repository.dart';
import '../../reader/reader_route.dart';
import '../../reader/reader_tracking.dart';
import '../../watch/application/resume_choice.dart';
import '../../watch/domain/normalized_models.dart';
import '../application/download_episode_availability.dart';
import '../application/download_episode_display.dart';
import '../application/download_settings.dart';
import '../application/downloaded_reading.dart';
import '../application/downloads_provider.dart';
import '../application/offline_playback.dart';
import '../domain/download_identity.dart';
import '../domain/download_models.dart';
import 'downloaded_artwork_image.dart';

class _OfflineDeleteResult {
  const _OfflineDeleteResult({
    required this.enabled,
    required this.deleted,
    required this.reason,
  });

  final bool enabled;
  final bool deleted;
  final String reason;
}

/// Offline detail page for a downloaded title: pick a module, then play its
/// downloaded episodes (non-downloaded episodes are shown disabled).
class OfflineTitlePage extends ConsumerStatefulWidget {
  const OfflineTitlePage({
    required this.mediaId,
    this.initialAddonId,
    super.key,
  });

  final String mediaId;
  final String? initialAddonId;

  @override
  ConsumerState<OfflineTitlePage> createState() => _OfflineTitlePageState();
}

class _OfflineTitlePageState extends ConsumerState<OfflineTitlePage> {
  static const MethodChannel _windowChannel = MethodChannel('mirushin/window');

  String? _selectedAddonId;
  final Map<String, String> _selectedVariantByAddon = <String, String>{};
  final Map<String, int> _selectedSeasonByAddon = <String, int>{};
  Timer? _wakelockTimer;
  bool _wakelockHeld = false;
  bool? _pendingWakelockState;

  @override
  void dispose() {
    _wakelockTimer?.cancel();
    if (_wakelockHeld) {
      unawaited(AppWakelock.release(this));
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant OfflineTitlePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mediaId != widget.mediaId ||
        oldWidget.initialAddonId != widget.initialAddonId) {
      _selectedAddonId = null;
      _selectedVariantByAddon.clear();
      _selectedSeasonByAddon.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<DownloadedEpisode> downloads = ref.watch(downloadsProvider);
    ref.watch(downloadSettingsProvider);
    _scheduleWakelockUpdate(
      downloads.any((DownloadedEpisode episode) => episode.isActive),
    );
    ref.watch(localLibraryProvider);
    ref.watch(mediaEpisodeProgressProvider(widget.mediaId));
    final DownloadController controller = ref.read(downloadsProvider.notifier);
    final policy = ref.watch(metadataContentPolicyProvider);
    final List<DownloadedEpisode> episodes = controller
        .episodesFor(widget.mediaId)
        .where((episode) => policy.allowsRecordedSource(episode.media))
        .toList();

    if (episodes.isEmpty) {
      return AdaptivePage(
        child: Column(
          children: <Widget>[
            Align(
              alignment: Alignment.centerLeft,
              child: PageBackButton(
                onPressed: () => goBackOrGo(context, AppRoutes.library),
              ),
            ),
            NeutralPlaceholder(
              title: context.t('No downloads'),
              message: context.t('This title has no downloaded episodes.'),
              icon: Icons.download_done_rounded,
              height: 360,
            ),
          ],
        ),
      );
    }

    final String? rootPath = controller.rootPath;
    final MediaItem downloadedMedia = downloadedMediaWithLocalArtwork(
      episodes.first,
      rootPath: rootPath,
    );
    final MediaItem? currentMedia = ref
        .watch(mediaDetailsProvider(widget.mediaId))
        .maybeWhen(data: (MediaItem? value) => value, orElse: () => null);
    final MediaItem media = policy.forDisplay(
      currentMedia == null
          ? downloadedMedia
          : downloadedMedia.copyWith(
              episodeCount: currentMedia.episodeCount,
              seasons: currentMedia.seasons,
              statusLabel: currentMedia.statusLabel,
              externalIds: <String, String>{
                ...downloadedMedia.externalIds,
                ...currentMedia.externalIds,
              },
            ),
    );

    // Distinct modules with downloads for this title.
    final Map<String, String> modules = <String, String>{};
    for (final DownloadedEpisode e in episodes) {
      modules.putIfAbsent(e.addonId, () => e.addonName);
    }
    final String? requestedAddonId = _selectedAddonId ?? widget.initialAddonId;
    final String selected =
        (requestedAddonId != null && modules.containsKey(requestedAddonId))
        ? requestedAddonId
        : modules.keys.first;

    final List<DownloadedEpisode> moduleEpisodes = episodes
        .where((DownloadedEpisode e) => e.addonId == selected)
        .toList(growable: false);
    final Map<String, DownloadedEpisode> streamVariants =
        <String, DownloadedEpisode>{};
    for (final DownloadedEpisode episode in moduleEpisodes) {
      final String key = downloadStreamVariantKey(episode.streamPreference);
      final DownloadedEpisode? current = streamVariants[key];
      if (current == null || episode.updatedAt.isAfter(current.updatedAt)) {
        streamVariants[key] = episode;
      }
    }
    final String? requestedVariant = _selectedVariantByAddon[selected];
    final String selectedVariant =
        requestedVariant != null && streamVariants.containsKey(requestedVariant)
        ? requestedVariant
        : (streamVariants.entries.toList()..sort(
                (
                  MapEntry<String, DownloadedEpisode> left,
                  MapEntry<String, DownloadedEpisode> right,
                ) => right.value.updatedAt.compareTo(left.value.updatedAt),
              ))
              .first
              .key;
    final List<DownloadedEpisode> selectedStreamEpisodes = moduleEpisodes
        .where(
          (DownloadedEpisode episode) =>
              downloadStreamVariantKey(episode.streamPreference) ==
              selectedVariant,
        )
        .toList(growable: false);
    final List<_OfflineSeasonOption> seasonOptions = _seasonOptions(
      media,
      selectedStreamEpisodes,
    );
    final bool useSeasonFlow = _usesOfflineSeasonFlow(media, seasonOptions);
    final String seasonSelectionKey = '$selected|$selectedVariant';
    final int? selectedSeason = useSeasonFlow
        ? _selectedSeason(seasonSelectionKey, seasonOptions)
        : null;
    final List<DownloadedEpisode> visibleEpisodes = selectedSeason == null
        ? selectedStreamEpisodes
        : selectedStreamEpisodes
              .where((DownloadedEpisode e) => e.seasonNumber == selectedSeason)
              .toList(growable: false);
    final manga = visibleEpisodes.firstOrNull?.kind == DownloadKind.manga;
    final reading = manga
        ? ref
              .watch(offlineReadingProvider((widget.mediaId, selected)))
              .asData
              ?.value
        : null;
    final continueEpisode = manga
        ? visibleEpisodes
              .where((e) => e.isComplete && e.id == reading?.resume)
              .firstOrNull
        : offlineContinueEpisode(
            visibleEpisodes,
            isWatched: (e) => _localProgress(e)?.isWatched == true,
          );

    return Stack(
      children: <Widget>[
        AdaptivePage(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _OfflineHero(media: media),
                const SizedBox(height: AppSpacing.xl),

                // Module chooser (only modules with downloads).
                GlassCard(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SectionHeader(
                        title: context.t('Choose Module'),
                        subtitle: context.t('Modules you downloaded from.'),
                        trailing: IconButton(
                          tooltip: context.t('Delete all'),
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () => _confirmDeleteTitle(controller),
                        ),
                      ),
                      Wrap(
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.sm,
                        children: modules.entries.map((
                          MapEntry<String, String> m,
                        ) {
                          return ChoiceChip(
                            label: Text(m.value.isNotEmpty ? m.value : m.key),
                            selected: m.key == selected,
                            onSelected: (_) =>
                                setState(() => _selectedAddonId = m.key),
                          );
                        }).toList(),
                      ),
                      if (streamVariants.length > 1) ...<Widget>[
                        const SizedBox(height: AppSpacing.lg),
                        Text(
                          context.t('Soundtrack'),
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.sm,
                          children: streamVariants.entries.map((
                            MapEntry<String, DownloadedEpisode> variant,
                          ) {
                            return ChoiceChip(
                              label: Text(
                                _downloadVariantLabel(context, variant.value),
                              ),
                              selected: variant.key == selectedVariant,
                              onSelected: (_) => setState(
                                () => _selectedVariantByAddon[selected] =
                                    variant.key,
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),

                if (useSeasonFlow && selectedSeason != null) ...<Widget>[
                  _seasonPickerCard(
                    context,
                    seasonSelectionKey,
                    seasonOptions,
                    selectedSeason,
                  ),
                  const SizedBox(height: AppSpacing.lg),
                ],

                GlassCard(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SectionHeader(
                        title: context.t(
                          media.type == MediaType.manga
                              ? 'Chapters'
                              : 'Episodes',
                        ),
                        subtitle: context.t(
                          media.type == MediaType.manga
                              ? 'Read downloaded chapters offline.'
                              : 'Downloaded episodes play offline.',
                        ),
                      ),
                      if (manga)
                        for (final row in visibleEpisodes)
                          _episodeTile(
                            context,
                            controller,
                            media,
                            row,
                            selectedStreamEpisodes,
                            continueEpisode?.id,
                            reading: reading,
                          )
                      else
                        ..._buildEpisodeRows(
                          context,
                          controller,
                          media,
                          selectedStreamEpisodes,
                          selectedSeason,
                          continueEpisode?.id,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.xxl * 2),
              ],
            ),
          ),
        ),
        if (continueEpisode != null)
          Positioned(
            right: AppSpacing.lg,
            bottom: AppSpacing.xl,
            child: SafeArea(
              child: FilledButton.icon(
                onPressed: () => _play(continueEpisode, selectedStreamEpisodes),
                icon: Icon(
                  continueEpisode.kind == DownloadKind.manga
                      ? Icons.menu_book_outlined
                      : Icons.play_arrow_rounded,
                  size: 18,
                ),
                label: Text(
                  continueEpisode.kind == DownloadKind.manga
                      ? context.t('Continue reading')
                      : continueEpisode.displayNumber.isEmpty
                      ? context.t('Continue')
                      : context.tf('Continue EP {number}', <String, Object?>{
                          'number': continueEpisode.displayNumber,
                        }),
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _scheduleWakelockUpdate(bool enabled) {
    if (_pendingWakelockState == enabled ||
        (_pendingWakelockState == null && _wakelockHeld == enabled)) {
      return;
    }
    _pendingWakelockState = enabled;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final bool? target = _pendingWakelockState;
      _pendingWakelockState = null;
      if (target == null || target == _wakelockHeld) return;
      _setWakelock(target);
    });
  }

  void _setWakelock(bool enabled) {
    _wakelockHeld = enabled;
    _wakelockTimer?.cancel();
    _wakelockTimer = null;
    if (enabled) {
      unawaited(AppWakelock.acquire(this));
      _wakelockTimer = Timer.periodic(const Duration(seconds: 60), (_) {
        if (mounted && _wakelockHeld) {
          unawaited(AppWakelock.reassert());
        }
      });
    } else {
      unawaited(AppWakelock.release(this));
    }
  }

  EpisodeProgress? _localProgress(DownloadedEpisode ep) {
    final LocalLibraryController library = ref.read(
      localLibraryProvider.notifier,
    );
    final String? legacyJsMediaId = legacyJsEpisodeProgressMediaId(
      addonId: ep.addonId,
      episodeHref: ep.episodeHref,
    );
    return sharedEpisodeProgress(
      checkpoints: currentEpisodeCheckpoints(
        ref.read(mediaEpisodeProgressProvider(ep.mediaId)),
      ),
      season: ep.seasonNumber,
      episode: ep.episodeNumber,
      compatible: library.episodeProgress(
        ep.mediaId,
        ep.seasonNumber,
        ep.episodeNumber,
      ),
      legacySource: legacyJsMediaId == null
          ? null
          : library.episodeProgress(
              legacyJsMediaId,
              ep.seasonNumber,
              ep.episodeNumber,
            ),
    );
  }

  String _downloadVariantLabel(
    BuildContext context,
    DownloadedEpisode episode,
  ) {
    final DownloadStreamPreference preference = episode.streamPreference;
    final String voiceover = downloadedEpisodeVoiceoverLabel(episode);
    final String server = preference.serverTitle.trim().isNotEmpty
        ? preference.serverTitle.trim()
        : preference.serverId.trim();
    if (voiceover.isNotEmpty && server.isNotEmpty && voiceover != server) {
      return '$voiceover · $server';
    }
    if (voiceover.isNotEmpty) return voiceover;
    if (server.isNotEmpty) return server;
    return context.t('Downloaded');
  }

  List<Widget> _buildEpisodeRows(
    BuildContext context,
    DownloadController controller,
    MediaItem media,
    List<DownloadedEpisode> moduleEpisodes,
    int? selectedSeason,
    String? continueEpisodeId,
  ) {
    if (selectedSeason != null) {
      final List<DownloadedEpisode> seasonEpisodes = moduleEpisodes
          .where((DownloadedEpisode e) => e.seasonNumber == selectedSeason)
          .toList(growable: false);
      return _buildSeasonEpisodeRows(
        context,
        controller,
        media,
        moduleEpisodes,
        selectedSeason,
        seasonEpisodes,
        continueEpisodeId,
      );
    }

    // Group by season.
    final Map<int, List<DownloadedEpisode>> bySeason =
        <int, List<DownloadedEpisode>>{};
    for (final DownloadedEpisode e in moduleEpisodes) {
      bySeason.putIfAbsent(e.seasonNumber, () => <DownloadedEpisode>[]).add(e);
    }
    final List<int> seasons = bySeason.keys.toList()..sort();
    final bool multiSeason = seasons.length > 1;

    final List<Widget> rows = <Widget>[];
    for (final int season in seasons) {
      final List<DownloadedEpisode> seasonEpisodes = bySeason[season]!;
      if (multiSeason) {
        rows.add(
          Padding(
            padding: const EdgeInsets.only(
              top: AppSpacing.md,
              bottom: AppSpacing.xs,
            ),
            child: Text(
              context.tf('Season {number}', <String, Object?>{
                'number': season,
              }),
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
        );
      }

      rows.addAll(
        _buildSeasonEpisodeRows(
          context,
          controller,
          media,
          moduleEpisodes,
          season,
          seasonEpisodes,
          continueEpisodeId,
        ),
      );
    }
    return rows;
  }

  List<Widget> _buildSeasonEpisodeRows(
    BuildContext context,
    DownloadController controller,
    MediaItem media,
    List<DownloadedEpisode> moduleEpisodes,
    int season,
    List<DownloadedEpisode> seasonEpisodes,
    String? continueEpisodeId,
  ) {
    final List<Widget> rows = <Widget>[];

    // Downloaded episodes keyed by rounded number for placeholder matching.
    final Map<int, DownloadedEpisode> downloadedByNum =
        <int, DownloadedEpisode>{};
    for (final DownloadedEpisode e in seasonEpisodes) {
      downloadedByNum[e.episodeNumber.round()] = e;
    }

    final int total = _seasonEpisodeTotal(media, season, seasonEpisodes);
    final Set<int> rendered = <int>{};

    for (int n = 1; n <= total; n++) {
      final DownloadedEpisode? ep = downloadedByNum[n];
      rendered.add(n);
      if (ep != null) {
        rows.add(
          _episodeTile(
            context,
            controller,
            media,
            ep,
            moduleEpisodes,
            continueEpisodeId,
          ),
        );
      } else {
        rows.add(_disabledEpisodeRow(context, n));
      }
    }
    // Specials / non-integer / out-of-range downloads not covered above.
    for (final DownloadedEpisode e in seasonEpisodes) {
      if (rendered.contains(e.episodeNumber.round()) &&
          e.episodeNumber == e.episodeNumber.roundToDouble() &&
          e.episodeNumber.round() <= total &&
          e.episodeNumber.round() >= 1) {
        continue;
      }
      rows.add(
        _episodeTile(
          context,
          controller,
          media,
          e,
          moduleEpisodes,
          continueEpisodeId,
        ),
      );
    }
    return rows;
  }

  List<_OfflineSeasonOption> _seasonOptions(
    MediaItem media,
    List<DownloadedEpisode> moduleEpisodes,
  ) {
    final Map<int, int> localCounts = <int, int>{};
    for (final DownloadedEpisode e in moduleEpisodes) {
      localCounts[e.seasonNumber] = (localCounts[e.seasonNumber] ?? 0) + 1;
    }

    final Set<int> numbers = <int>{};
    for (final MediaSeason season in media.seasons) {
      if (season.episodeCount > 0 ||
          localCounts.containsKey(season.seasonNumber)) {
        numbers.add(season.seasonNumber);
      }
    }
    numbers.addAll(localCounts.keys);

    final List<int> sorted = numbers.toList()..sort();
    return <_OfflineSeasonOption>[
      for (final int number in sorted)
        _OfflineSeasonOption(
          number: number,
          totalEpisodes: _seasonEpisodeTotal(
            media,
            number,
            moduleEpisodes
                .where((DownloadedEpisode e) => e.seasonNumber == number)
                .toList(growable: false),
          ),
          localCount: localCounts[number] ?? 0,
        ),
    ];
  }

  bool _usesOfflineSeasonFlow(
    MediaItem media,
    List<_OfflineSeasonOption> seasonOptions,
  ) {
    if (media.type == MediaType.movie || seasonOptions.length <= 1) {
      return false;
    }
    if (media.id.startsWith('tmdb:')) return true;
    return media.sourceProvider.trim().toLowerCase() == 'tmdb';
  }

  int? _selectedSeason(
    String addonId,
    List<_OfflineSeasonOption> seasonOptions,
  ) {
    if (seasonOptions.isEmpty) return null;
    final int? saved = _selectedSeasonByAddon[addonId];
    if (saved != null &&
        seasonOptions.any(
          (_OfflineSeasonOption option) => option.number == saved,
        )) {
      return saved;
    }
    for (final _OfflineSeasonOption option in seasonOptions) {
      if (option.localCount > 0) return option.number;
    }
    return seasonOptions.first.number;
  }

  Widget _seasonPickerCard(
    BuildContext context,
    String addonId,
    List<_OfflineSeasonOption> seasonOptions,
    int selectedSeason,
  ) {
    return GlassCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionHeader(
            title: context.t('Choose Season'),
            subtitle: context.t('Downloaded episodes play offline.'),
          ),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              for (final _OfflineSeasonOption option in seasonOptions)
                ChoiceChip(
                  label: Text(
                    '${context.tf('Season {number}', <String, Object?>{'number': option.number})} · ${option.localCount}/${option.totalEpisodes}',
                  ),
                  selected: selectedSeason == option.number,
                  onSelected: (_) {
                    setState(() {
                      _selectedSeasonByAddon[addonId] = option.number;
                    });
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  int _seasonEpisodeTotal(
    MediaItem media,
    int season,
    List<DownloadedEpisode> seasonEpisodes,
  ) {
    int maxNum = 0;
    int availableLimit = 0;
    for (final DownloadedEpisode e in seasonEpisodes) {
      final int n = e.episodeNumber.round();
      if (n > maxNum) maxNum = n;
      final int storedLimit = downloadedAvailableEpisodeLimit(e.media);
      if (storedLimit > availableLimit) availableLimit = storedLimit;
    }
    return offlineSeasonEpisodeTotal(
      media,
      season,
      highestDownloadedEpisode: maxNum,
      sourceAvailableEpisodeLimit: availableLimit,
    );
  }

  Widget _episodeTile(
    BuildContext context,
    DownloadController controller,
    MediaItem media,
    DownloadedEpisode ep,
    List<DownloadedEpisode> moduleEpisodes,
    String? continueEpisodeId, {
    OfflineReading? reading,
  }) {
    final bool complete = ep.isComplete;
    final category = context.t(
      ep.kind == DownloadKind.manga ? 'Chapter' : 'Episode',
    );
    final chapter = ep.chapterNumber;
    final number = chapter == null
        ? ep.displayNumber
        : chapter == chapter.round()
        ? chapter.round().toString()
        : chapter.toString();
    final numberLabel = number.isEmpty ? category : '$category $number';
    final manga = ep.kind == DownloadKind.manga;
    final localProgress = manga ? null : _localProgress(ep);
    final watched = manga
        ? reading?.done.contains(ep.id) == true
        : localProgress?.isWatched == true;
    final bool isContinue = complete && ep.id == continueEpisodeId;
    final String displayTitle = downloadedEpisodeDisplayTitle(ep);
    final String status = _statusLabel(
      context,
      ep,
      localProgress,
      isContinue,
      reading?.pages[ep.id],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: _OfflineEpisodeTile(
        number: chapter?.toDouble() ?? ep.episodeNumber,
        header: numberLabel,
        displayTitle: displayTitle,
        imageUrl: downloadedEpisodeImageUrl(
          ep,
          media: media,
          rootPath: controller.rootPath,
        ),
        statusLabel: status,
        downloadProgress: complete ? 0 : ep.progressFraction,
        localProgress: localProgress,
        isEnabled: complete,
        isWatched: watched,
        isChapter: manga,
        isContinue: isContinue,
        onTap: complete ? () => _play(ep, moduleEpisodes) : null,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: _tileActions(context, controller, ep),
        ),
      ),
    );
  }

  List<Widget> _tileActions(
    BuildContext context,
    DownloadController controller,
    DownloadedEpisode ep,
  ) {
    final List<Widget> actions = <Widget>[];
    switch (ep.status) {
      case DownloadStatus.downloading:
      case DownloadStatus.queued:
        actions.add(
          IconButton(
            icon: const Icon(Icons.pause_rounded),
            tooltip: context.t('Pause'),
            onPressed: () => controller.pauseResume(ep.id),
          ),
        );
      case DownloadStatus.paused:
        actions.add(
          IconButton(
            icon: const Icon(Icons.play_arrow_rounded),
            tooltip: context.t('Resume'),
            onPressed: () => controller.pauseResume(ep.id),
          ),
        );
      case DownloadStatus.failed:
        actions.add(
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: context.t('Retry'),
            onPressed: () => controller.retry(ep.id),
          ),
        );
      case DownloadStatus.completed:
        break;
    }
    actions.add(
      IconButton(
        icon: const Icon(Icons.delete_outline_rounded),
        tooltip: context.t('Delete'),
        onPressed: () => controller.delete(ep.id),
      ),
    );
    return actions;
  }

  Widget _disabledEpisodeRow(BuildContext context, int number) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Opacity(
        opacity: 0.42,
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.sm),
          decoration: BoxDecoration(
            borderRadius: AppRadius.all(AppRadius.lg),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: <Widget>[
              ClipRRect(
                borderRadius: AppRadius.all(AppRadius.md),
                child: SizedBox(
                  width: 120,
                  height: 68,
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      _OfflineEpisodeThumbFallback(number: number.toDouble()),
                      Center(
                        child: Icon(
                          Icons.lock_rounded,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  '${context.t('Episode')} $number',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                context.t('Not downloaded'),
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _statusLabel(
    BuildContext context,
    DownloadedEpisode ep,
    EpisodeProgress? localProgress,
    bool isContinue,
    int? page,
  ) {
    switch (ep.status) {
      case DownloadStatus.completed:
        final List<String> parts = <String>[];
        if (ep.kind == DownloadKind.manga) {
          if (page != null) {
            parts.add(
              ep.totalSegments > page
                  ? context.tf('page {page} of {pages}', {
                      'page': page + 1,
                      'pages': ep.totalSegments,
                    })
                  : "${context.t('Page')} ${page + 1}",
            );
          }
        } else {
          final status = _playbackStatusLabel(
            context,
            localProgress,
            isContinue,
          );
          if (status.isNotEmpty) parts.add(status);
        }
        final String quality = downloadedEpisodeQualityLabel(ep);
        if (quality.isNotEmpty) parts.add(quality);
        final String voiceover = downloadedEpisodeVoiceoverLabel(ep);
        if (voiceover.isNotEmpty) parts.add(voiceover);
        final int sizeBytes = downloadedEpisodeSizeBytes(ep);
        if (sizeBytes > 0) parts.add(_formatBytes(sizeBytes));
        return parts.isEmpty ? context.t('Downloaded') : parts.join(' · ');
      case DownloadStatus.downloading:
        if (ep.kind != DownloadKind.mp4 && ep.totalSegments > 0) {
          return '${context.t('Downloading')} ${ep.doneSegments}/${ep.totalSegments}';
        }
        return '${context.t('Downloading')} ${(ep.progressFraction * 100).round()}%';
      case DownloadStatus.queued:
        return context.t('Queued');
      case DownloadStatus.paused:
        return context.t('Paused');
      case DownloadStatus.failed:
        return context.l10n.message(ep.error ?? 'Failed');
    }
  }

  String _playbackStatusLabel(
    BuildContext context,
    EpisodeProgress? progress,
    bool isContinue,
  ) {
    if (isContinue) return context.t('Continue');
    if (progress?.isWatched == true) return context.t('Watched');
    if (progress?.isStarted == true && progress!.positionSeconds > 0) {
      return context.tf('Progress {minutes} min', <String, Object?>{
        'minutes': progress.positionSeconds ~/ 60,
      });
    }
    return '';
  }

  Future<void> _play(
    DownloadedEpisode ep,
    List<DownloadedEpisode> moduleEpisodes, {
    bool startInFullscreen = false,
    PlaybackStartPolicy startPolicy = PlaybackStartPolicy.resumeSaved,
  }) async {
    if (!ref
        .read(metadataContentPolicyProvider)
        .allowsRecordedSource(ep.media)) {
      return;
    }
    final controller = ref.read(downloadsProvider.notifier);
    if (ep.kind == DownloadKind.manga) {
      final progress = offlineReadingProvider((ep.mediaId, ep.addonId));
      final owner = ref.read(readerRepositoryProvider);
      final reading = await ref.read(progress.future);
      if (!mounted || !identical(owner, ref.read(readerRepositoryProvider))) {
        return;
      }
      final chapter = await controller.chapterForReading(ep);
      if (!mounted) return;
      if (chapter == null) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              context.t(
                'Download is incomplete or damaged. Retry to repair it.',
              ),
            ),
          ),
        );
        return;
      }
      final preferences = await SharedPreferences.getInstance();
      if (!mounted) return;
      if (!identical(owner, ref.read(readerRepositoryProvider))) return;
      final chapters = OfflineChapters(moduleEpisodes, ep);
      final available = chapters.rows;
      final edition = ep.edition;
      var position = available.indexWhere((e) => e.id == ep.id);
      var entry = ReaderChapterEntry.resume;
      var opened = chapter;
      var generation = 0;
      await Navigator.of(context, rootNavigator: true).push<void>(
        ReaderPageRoute<void>(
          builder: (_) => ReaderHost(
            child: StatefulBuilder(
              builder: (route, update) => Consumer(
                builder: (context, ref, _) {
                  final current = position;
                  final selected = available[current];
                  if (!ref
                      .watch(metadataContentPolicyProvider)
                      .allowsRecordedSource(selected.media)) {
                    return Scaffold(
                      appBar: AppBar(),
                      body: Center(
                        child: Text(
                          context.t('Reading stopped due to content settings.'),
                        ),
                      ),
                    );
                  }
                  final repository = ref.watch(readerRepositoryProvider);
                  Future<void> select(
                    int i, {
                    ReaderChapterEntry at = ReaderChapterEntry.resume,
                  }) async {
                    final next = available[i];
                    if (!ref
                        .read(metadataContentPolicyProvider)
                        .allowsRecordedSource(next.media)) {
                      return;
                    }
                    final request = ++generation;
                    final data = await controller.chapterForReading(next);
                    if (!route.mounted ||
                        !context.mounted ||
                        generation != request) {
                      return;
                    }
                    if (data == null) {
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                        SnackBar(
                          content: Text(
                            context.t(
                              'Download is incomplete or damaged. Retry to repair it.',
                            ),
                          ),
                        ),
                      );
                      return;
                    }
                    update(() {
                      position = i;
                      opened = data;
                      entry = at;
                    });
                  }

                  final previous = chapters.adjacent(current, -1);
                  final next = chapters.adjacent(current, 1);
                  final choices =
                      edition != null && !selected.mediaId.startsWith('addon:')
                      ? ref.watch(resumeChoicesProvider)
                      : null;
                  final pageCount = opened.sizes.length;
                  final chapterNumber = selected.episodeData['trackerChapter'];
                  final tracking = readerTracking(
                    ref,
                    selected.media,
                    chapterNumber is int ? chapterNumber : null,
                  );
                  return AddonPageReader(
                    key: ValueKey((repository, selected.id)),
                    discord: readerDiscord(
                      ref,
                      media: selected.media,
                      sourceTitle: selected.media.title,
                      chapter: selected.chapterNumber,
                    ),
                    onFinish: tracking?.finish,
                    autoFinish: tracking?.enabled ?? false,
                    progressControl: tracking == null
                        ? null
                        : const ReaderAutoProgressSwitch(),
                    repository: repository,
                    source: ReaderSourceAdapter(
                      identity: edition?.identity ?? ep.oldIdentity,
                      title: ep.media.title,
                      chapters: [
                        for (final row in available)
                          ReaderChapter(
                            row.sourceChapter,
                            row.episodeTitle,
                            downloaded: true,
                          ),
                      ],
                      index: current,
                      entry: entry,
                      select: select,
                      offline: true,
                    ),
                    previousChapter: previous
                        ? ({entry = ReaderChapterEntry.resume}) =>
                              select(current - 1, at: entry)
                        : null,
                    nextChapter: next
                        ? ({entry = ReaderChapterEntry.resume}) =>
                              select(current + 1, at: entry)
                        : null,
                    prefetch: true,
                    title: selected.episodeTitle,
                    count: pageCount,
                    rtl: opened.rtl,
                    initialPage:
                        (repository != null && identical(repository, owner)
                            ? reading.pages[selected.id]
                            : null) ??
                        selected.savedPage(preferences, repository) ??
                        0,
                    read: opened.readPage,
                    onPosition: choices == null
                        ? null
                        : (page, fraction) {
                            final choice = selected.readingChoice(
                              page: page,
                              pages: pageCount,
                              progress: fraction,
                              next: next
                                  ? available[current + 1].episodeTitle
                                  : '',
                            );
                            if (choice != null) {
                              choices
                                  .save(
                                    selected.media.type,
                                    selected.mediaId,
                                    choice,
                                  )
                                  .ignore();
                            }
                          },
                    onPage: (index) =>
                        selected.savePage(preferences, repository, index),
                  );
                },
              ),
            ),
          ),
        ),
      );
      if (mounted) ref.invalidate(progress);
      return;
    }
    await _playVideo(
      ProviderScope.containerOf(context, listen: false),
      ep,
      moduleEpisodes,
      startInFullscreen: startInFullscreen,
      startPolicy: startPolicy,
    );
  }

  /// With a [handoff] the page may be gone: the small player goes on alone.
  Future<void> _playVideo(
    ProviderContainer container,
    DownloadedEpisode ep,
    List<DownloadedEpisode> moduleEpisodes, {
    required bool startInFullscreen,
    required PlaybackStartPolicy startPolicy,
    PlayerHandoff? handoff,
  }) async {
    final PlayerHost host = container.read(playerHostProvider.notifier);
    final Object tag = ('offline', ep.id);
    if (handoff == null && host.show(tag)) return;
    final controller = container.read(downloadsProvider.notifier);
    final String? rootPath = controller.rootPath;
    if (rootPath == null ||
        !container
            .read(metadataContentPolicyProvider)
            .allowsRecordedSource(ep.media)) {
      debugPrint('OfflineNext: pushNext=false reason=download-root-missing');
      host.abandon(handoff, failed: true);
      return;
    }
    final intact = await controller.verifyForPlayback(ep);
    if (!intact && handoff != null) {
      host.abandon(handoff, failed: true);
      return;
    }
    if (!mounted && handoff == null) return;
    if (!intact) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            context.t('Download is incomplete or damaged. Retry to repair it.'),
          ),
          action: SnackBarAction(
            label: context.t('Retry'),
            onPressed: () => unawaited(controller.retry(ep.id)),
          ),
        ),
      );
      return;
    }
    final List<DownloadedEpisode> transitionSnapshot = offlineModuleEpisodesFor(
      ep,
      moduleEpisodes,
    );
    final MediaPlaybackItem item = buildOfflinePlaybackItem(
      episode: ep,
      rootPath: rootPath,
      moduleEpisodes: transitionSnapshot,
      startPolicy: startPolicy,
    );
    final args = DirectPlayerRouteArgs(
      item: item,
      startInFullscreen: startInFullscreen,
    );
    unawaited(
      (handoff == null
              ? openPlayer(context, args, tag: tag)
              : host.open(args, tag: tag, handoff: handoff))
          .then(
            (Object? result) async {
              final PlayerHandoff? following = playerHandoffOf(result);
              // Auto-next must see episodes that completed while this player
              // route was open. Manual episode selection remains tied to the
              // immutable list that was exposed by the opened player.
              final bool useLatestDownloads = result is PlayerNextEpisodeResult;
              final List<DownloadedEpisode> continuationSnapshot =
                  useLatestDownloads
                  ? offlineModuleEpisodesFor(
                      ep,
                      container.read(downloadsProvider),
                    )
                  : transitionSnapshot;
              // Resolve before auto-delete removes the current episode from
              // provider state and from the snapshot carried into the next
              // player route.
              final OfflinePlayerContinuation? continuation =
                  offlinePlayerContinuationForResult(
                    result: result,
                    current: ep,
                    moduleEpisodes: continuationSnapshot,
                  );
              debugPrint(
                'OfflineNext: current=S${ep.seasonNumber}E${ep.displayNumber} '
                'result=${result.runtimeType} '
                'snapshot=${useLatestDownloads ? 'latest' : 'transition'} '
                'snapshotEpisodes=${continuationSnapshot.length} '
                'candidate=${continuation == null ? 'none' : 'S${continuation.episode.seasonNumber}E${continuation.episode.displayNumber}'} '
                'continuationFound=${continuation != null}',
              );
              final _OfflineDeleteResult deletion =
                  await _deleteWatchedDownloadIfEnabled(container, ep);
              final List<DownloadedEpisode> nextSnapshot = deletion.deleted
                  ? List<DownloadedEpisode>.unmodifiable(
                      continuationSnapshot.where(
                        (DownloadedEpisode episode) => episode.id != ep.id,
                      ),
                    )
                  : continuationSnapshot;
              debugPrint(
                'OfflineNext: oldResourcesReleased=true '
                'autoDelete=${deletion.enabled} '
                'deleteCurrent=${deletion.reason} '
                'pushNext=${continuation != null} '
                'startFullscreen=${continuation?.startInFullscreen ?? false}',
              );
              if (following != null) {
                if (continuation == null) {
                  host.abandon(following);
                } else {
                  try {
                    await _playVideo(
                      container,
                      continuation.episode,
                      nextSnapshot,
                      startInFullscreen: continuation.startInFullscreen,
                      startPolicy: continuation.startPolicy,
                      handoff: following,
                    );
                  } on Object {
                    host.abandon(following, failed: true);
                    rethrow;
                  }
                }
                if (mounted) setState(() {});
                return;
              }
              if (mounted) {
                _handlePlayerResult(result, continuation, nextSnapshot);
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              debugPrint(
                'OfflineNext: pushNext=false reason=route-error $error',
              );
              if (mounted) setState(() {});
            },
          ),
    );
  }

  Future<_OfflineDeleteResult> _deleteWatchedDownloadIfEnabled(
    ProviderContainer container,
    DownloadedEpisode episode,
  ) async {
    try {
      final bool enabled = await container.read(
        downloadSettingsProvider.future,
      );
      if (!enabled) {
        return const _OfflineDeleteResult(
          enabled: false,
          deleted: false,
          reason: 'disabled',
        );
      }
      // Route teardown can time out while the final checkpoint is still being
      // saved. Query the checkpoint itself because the UI stream can lag it.
      await container
          .read(playbackControllerProvider.notifier)
          .waitForFinalProgressSave();
      final LocalLibraryController library = container.read(
        localLibraryProvider.notifier,
      );
      EpisodeProgress? progress = await library.loadEpisodeProgress(
        episode.mediaId,
        episode.seasonNumber,
        episode.episodeNumber,
      );
      final String? legacyMediaId = legacyJsEpisodeProgressMediaId(
        addonId: episode.addonId,
        episodeHref: episode.episodeHref,
      );
      if (progress == null && legacyMediaId != null) {
        progress = await library.loadEpisodeProgress(
          legacyMediaId,
          episode.seasonNumber,
          episode.episodeNumber,
        );
      }
      if (!shouldAutoDeleteWatchedEpisode(
        enabled: enabled,
        isWatched: progress?.isWatched == true,
      )) {
        return const _OfflineDeleteResult(
          enabled: true,
          deleted: false,
          reason: 'not-watched',
        );
      }
      await container.read(downloadsProvider.notifier).delete(episode.id);
      return const _OfflineDeleteResult(
        enabled: true,
        deleted: true,
        reason: 'success',
      );
    } on Object catch (error) {
      // A preference/filesystem failure must never block next-episode routing.
      debugPrint('OfflineNext: deleteCurrent=failed error=$error');
      return const _OfflineDeleteResult(
        enabled: true,
        deleted: false,
        reason: 'failed',
      );
    }
  }

  Future<void> _exitFullscreen() async {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await _windowChannel.invokeMethod<bool>('setFullscreen', false);
    } on MissingPluginException {
      // Mobile only needs the SystemChrome call above.
    } on PlatformException {
      // The window may already have left fullscreen mode.
    }
  }

  void _handlePlayerResult(
    Object? result,
    OfflinePlayerContinuation? continuation,
    List<DownloadedEpisode> nextSnapshot,
  ) {
    if (continuation != null) {
      if (kDebugMode) {
        debugPrint(
          'OfflineNext: episode=S${continuation.episode.seasonNumber}'
          'E${continuation.episode.displayNumber} '
          'startFullscreen=${continuation.startInFullscreen}.',
        );
      }
      _play(
        continuation.episode,
        nextSnapshot,
        startInFullscreen: continuation.startInFullscreen,
        startPolicy: continuation.startPolicy,
      );
      return;
    }
    final bool preservedButNoNext = switch (result) {
      PlayerNextEpisodeResult(:final startInFullscreen) ||
      PlayerEpisodeSelectionResult(
        :final startInFullscreen,
      ) => startInFullscreen,
      _ => false,
    };
    if (preservedButNoNext) {
      unawaited(_exitFullscreen());
    }
    setState(() {});
  }

  Future<void> _confirmDeleteTitle(DownloadController controller) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text(context.t('Delete all')),
        content: Text(
          context.t('Remove all downloaded episodes for this title?'),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(context.t('Delete')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await controller.deleteTitle(widget.mediaId);
    if (!mounted) return;
    goBackOrGo(context, AppRoutes.library);
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '';
    const List<String> units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
    double size = bytes.toDouble();
    int unit = 0;
    while (size >= 1024 && unit < units.length - 1) {
      size /= 1024;
      unit += 1;
    }
    final int decimals = (size >= 100 || unit == 0) ? 0 : 1;
    return '${size.toStringAsFixed(decimals)} ${units[unit]}';
  }
}

class _OfflineSeasonOption {
  const _OfflineSeasonOption({
    required this.number,
    required this.totalEpisodes,
    required this.localCount,
  });

  final int number;
  final int totalEpisodes;
  final int localCount;
}

class _OfflineEpisodeTile extends StatelessWidget {
  const _OfflineEpisodeTile({
    required this.number,
    required this.header,
    required this.displayTitle,
    required this.imageUrl,
    required this.statusLabel,
    required this.downloadProgress,
    required this.localProgress,
    required this.isEnabled,
    required this.isWatched,
    required this.isChapter,
    required this.isContinue,
    required this.trailing,
    this.onTap,
  });

  final double number;
  final String header;
  final String displayTitle;
  final String imageUrl;
  final String statusLabel;
  final double downloadProgress;
  final EpisodeProgress? localProgress;
  final bool isEnabled;
  final bool isWatched, isChapter;
  final bool isContinue;
  final Widget trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool showDisplayTitle =
        displayTitle.isNotEmpty &&
        displayTitle.toLowerCase() != header.toLowerCase();
    final double playbackFraction = localProgress?.fraction ?? 0;
    final bool showPlaybackProgress =
        isEnabled && playbackFraction > 0.02 && playbackFraction < 0.99;
    final bool showDownloadProgress =
        !isEnabled && downloadProgress > 0 && downloadProgress < 1;

    return InkWell(
      borderRadius: AppRadius.all(AppRadius.lg),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.sm),
        decoration: BoxDecoration(
          borderRadius: AppRadius.all(AppRadius.lg),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: <Widget>[
            ClipRRect(
              borderRadius: AppRadius.all(AppRadius.md),
              child: SizedBox(
                width: 120,
                height: 68,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    imageUrl.isEmpty
                        ? _OfflineEpisodeThumbFallback(number: number)
                        : DownloadedArtworkImage(
                            imageUrl: imageUrl,
                            fit: BoxFit.cover,
                            fallback: _OfflineEpisodeThumbFallback(
                              number: number,
                            ),
                          ),
                    if (number != 0 && (isWatched || isContinue))
                      _OfflineWatchedBadge(
                        isContinue: isContinue,
                        isChapter: isChapter,
                      ),
                    if (showPlaybackProgress || showDownloadProgress)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: showPlaybackProgress
                              ? playbackFraction
                              : downloadProgress,
                          minHeight: 3,
                          backgroundColor: Colors.black38,
                          color: scheme.primary,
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
                  if (showDisplayTitle) ...<Widget>[
                    const SizedBox(height: AppSpacing.xs),
                    AppText(
                      displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                  if (statusLabel.isNotEmpty) ...<Widget>[
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      statusLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            trailing,
          ],
        ),
      ),
    );
  }
}

class _OfflineWatchedBadge extends StatelessWidget {
  const _OfflineWatchedBadge({
    required this.isContinue,
    required this.isChapter,
  });

  final bool isChapter;

  final bool isContinue;

  @override
  Widget build(BuildContext context) {
    final String text = isContinue
        ? context.t('Continue')
        : context.t(isChapter ? 'Chapter read' : 'Watched');
    return Align(
      alignment: Alignment.bottomLeft,
      child: ClipRRect(
        borderRadius: const BorderRadius.only(topRight: Radius.circular(6)),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            color: Colors.black.withValues(alpha: 0.55),
            child: AppText(
              text,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OfflineEpisodeThumbFallback extends StatelessWidget {
  const _OfflineEpisodeThumbFallback({required this.number});

  final double number;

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
      child: Center(
        child: Text(
          number != n
              ? number.toString()
              : n > 0
              ? n.toString().padLeft(2, '0')
              : '▶',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: scheme.primary,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}

class _OfflineHero extends ConsumerWidget {
  const _OfflineHero({required this.media});

  final MediaItem media;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final String image = media.backdropUrl.isNotEmpty
        ? media.backdropUrl
        : media.posterUrl;
    return ClipRRect(
      borderRadius: AppRadius.all(AppRadius.xxl),
      child: SizedBox(
        height: 240,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (image.isEmpty)
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: palette.posterFallbackGradient,
                ),
              )
            else
              DownloadedArtworkImage(
                imageUrl: image,
                fit: BoxFit.cover,
                fallback: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: palette.posterFallbackGradient,
                  ),
                ),
              ),
            const DecoratedBox(
              decoration: BoxDecoration(color: Colors.black54),
            ),
            Positioned(
              top: AppSpacing.md,
              left: AppSpacing.md,
              child: PageBackButton(
                onArtwork: true,
                onPressed: () => goBackOrGo(context, AppRoutes.library),
              ),
            ),
            Positioned(
              left: AppSpacing.xl,
              right: AppSpacing.xl,
              bottom: AppSpacing.xl,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  ClipRRect(
                    borderRadius: AppRadius.all(AppRadius.lg),
                    child: SizedBox(
                      width: 92,
                      height: 138,
                      child: media.posterUrl.isEmpty
                          ? DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: palette.posterFallbackGradient,
                              ),
                            )
                          : DownloadedArtworkImage(
                              imageUrl: media.posterUrl,
                              fit: BoxFit.cover,
                              fallback: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: palette.posterFallbackGradient,
                                ),
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.xs,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.success.withValues(alpha: 0.85),
                            borderRadius: AppRadius.all(AppRadius.sm),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              const Icon(
                                Icons.download_done_rounded,
                                size: 13,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                context.t('Offline'),
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                    ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        AppText(
                          localizedCatalogTitle(ref, media),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(color: Colors.white),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
