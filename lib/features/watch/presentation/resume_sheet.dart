import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/poster_image.dart';
import '../../../shared/models/anime_airing.dart';
import '../../../shared/models/media_item.dart';
import '../../addons/application/addon_capabilities.dart';
import '../../addons/application/legacy_addon_access.dart';
import '../../addons/application/legacy_js_addons_provider.dart';
import '../../addons/application/universal_addons.dart';
import '../../addons/presentation/library_addon_sources_page.dart';
import '../../addons/protocol/addon_protocol.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../library/application/episode_progress_provider.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../application/episode_resume.dart';
import '../application/resume_choice.dart';
import '../domain/normalized_models.dart';
import 'resume_title.dart';
import 'watch_episode_tile.dart';

/// The choice to offer when [item] is opened for watching. Null when nothing
/// was played yet, the addon is gone, or all is watched.
Future<ResumeOffer?> findVideoResume(WidgetRef ref, MediaItem item) async {
  final account = ref.read(mirushinIdProvider);
  if (account != null) {
    await account.refreshForResume();
    if (!ref.context.mounted) return null;
  }
  final choice = await readResumeChoice(ref, item);
  if (choice == null || !ref.context.mounted) return null;

  if (choice.isLegacy) {
    await ref.read(legacyJsAddonsProvider.notifier).ensureLoaded();
    if (!ref.context.mounted) return null;
    final access = await ref.read(legacyAddonAccessProvider.future);
    if (!ref.context.mounted) return null;
    final addon = ref.read(legacyJsAddonsProvider).byId(choice.addon);
    if (addon == null || !addon.enabled || !access.allows(addon.id)) {
      return null;
    }
  } else {
    final installed = await ref.read(universalAddonsProvider.future);
    if (!ref.context.mounted) return null;
    final title = choice.title;
    final addons = compatibleLibraryVideoAddons(
      item,
      installed,
      policy: AddonContentPolicy.fromPolicy(
        ref.read(metadataContentPolicyProvider),
      ),
    );
    if (!addons.any(
      (addon) =>
          addon.key == choice.addon &&
          (title == null || addon.canStream(title.type)),
    )) {
      return null;
    }
  }

  // A title picked by hand in a network catalog numbers its episodes itself.
  final own = !choice.isLegacy && (choice.title != null || choice.titleMissing);
  final tracked =
      !own &&
      item.type == MediaType.anime &&
      ref.read(catalogModeProvider) == CatalogMode.anilist;
  final progress = tracked ? await readTrackerProgress(ref, item) : 0;
  if (!ref.context.mounted) return null;
  final local = await _checkpoints(
    ref,
    choice.progressId.isEmpty ? item.id : choice.progressId,
  );
  if (!ref.context.mounted) return null;
  final checkpoints = ref
      .read(resumeChoicesProvider)
      .withAccount(local, resumeTitle(item).key);
  final target = resumeEpisode(
    checkpoints: checkpoints,
    trackerProgress: progress,
    season: choice.season,
    last: choice.number,
    available: own ? null : _availableEpisodes(item, choice.season),
  );
  return target == null
      ? null
      : ResumeOffer(
          choice,
          number: target.number,
          progress: target.progress,
          estimated: !identical(
            target.progress,
            local[(choice.season, target.number)],
          ),
        );
}

Future<Map<(int, double), EpisodeProgress>> _checkpoints(
  WidgetRef ref,
  String mediaId,
) async {
  final provider = mediaEpisodeProgressProvider(mediaId);
  final subscription = ref.listenManual(provider, (_, _) {});
  try {
    return await ref.read(provider.future).timeout(const Duration(seconds: 2));
  } on Object {
    return const {};
  } finally {
    subscription.close();
  }
}

int? _availableEpisodes(MediaItem item, int season) {
  if (item.type == MediaType.movie) return 1;
  if (item.type == MediaType.anime && !item.id.startsWith('tmdb:')) {
    return ongoingAnimeAvailability(item, now: clock.now())?.aired ??
        item.episodeCount;
  }
  final count = item.seasons
      .where((entry) => entry.seasonNumber == season)
      .firstOrNull
      ?.episodeCount;
  return count != null && count > 0 ? count : null;
}

/// "Episode 4 · 3 min left"
String resumeEpisodeLabel(
  BuildContext context, {
  required double number,
  EpisodeProgress? progress,
  String name = '',
  int? season,
}) {
  final duration = progress?.durationSeconds ?? 0;
  final left = duration - (progress?.positionSeconds ?? 0);
  return [
    if (season != null && season > 0)
      context.tf('Season {season}', {'season': season}),
    if (name.isNotEmpty)
      name
    else if (number > 0)
      context.tf('Episode {n}', {
        'n': number == number.roundToDouble() ? number.round() : number,
      }),
    if (progress != null && duration > 0 && left > 0)
      context.tf('{n} min left', {'n': (left / 60).ceil()}),
  ].join(' · ');
}

/// "Season 2 · Episode 4", or "Movie", and the time left unless [timeLeft] is
/// false.
String resumeOfferLabel(
  BuildContext context,
  MediaItem item,
  ResumeOffer offer, {
  bool timeLeft = true,
}) {
  final movie = item.type == MediaType.movie;
  return resumeEpisodeLabel(
    context,
    number: movie ? 0 : offer.number,
    name: movie
        ? context.t('Movie')
        : offer.number > 0
        ? ''
        : offer.choice.label,
    season: movie || item.type == MediaType.anime ? null : offer.choice.season,
    progress: timeLeft ? offer.progress : null,
  );
}

/// "Chapter 12 · page 5 of 40", or "Chapter 12 · 30%" for text.
String resumeChapterLabel(
  BuildContext context,
  ResumeChoice choice, {
  String separator = ' · ',
}) => [
  choice.chapterFinished ? choice.next : choice.label,
  if (!choice.chapterFinished && choice.text)
    '${(choice.read * 100).floor()}%'
  else if (!choice.chapterFinished && choice.pages > 0)
    context.tf('page {page} of {pages}', {
      'page': choice.page + 1,
      'pages': choice.pages,
    }),
].join(separator);

/// The addon of [choice] is here, but the title from the other device is not.
void showResumeTitleMissing(BuildContext context, ResumeChoice choice) =>
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          context.tf('Not found in {addon}. Choose a source.', {
            'addon': choice.addonName,
          }),
        ),
      ),
    );

/// Shows what [choice] would open. True only when the user accepts it: closing
/// the sheet in any other way leaves the usual choice of a source.
Future<bool> showResumeSheet(
  BuildContext context, {
  required MediaItem item,
  required ResumeChoice choice,
  required String label,
  double? progress,
  bool reading = false,
}) async {
  // Rising over a page that is still sliding in looks like a glitch.
  final entrance = ModalRoute.of(context)?.animation;
  if (entrance != null && entrance.isAnimating) {
    final settled = Completer<void>();
    void listen(AnimationStatus status) {
      if (!status.isAnimating && !settled.isCompleted) settled.complete();
    }

    entrance.addStatusListener(listen);
    await settled.future;
    entrance.removeStatusListener(listen);
  }
  if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
    return false;
  }
  final accepted = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black54,
    elevation: 0,
    showDragHandle: false,
    builder: (_) => ResumeSheet(
      item: item,
      choice: choice,
      label: label,
      progress: progress,
      reading: reading,
    ),
  );
  return accepted ?? false;
}

class ResumeSheet extends ConsumerWidget {
  const ResumeSheet({
    super.key,
    required this.item,
    required this.choice,
    required this.label,
    this.progress,
    this.reading = false,
  });

  final MediaItem item;
  final ResumeChoice choice;

  /// The episode or chapter and the place in it.
  final String label;
  final double? progress;
  final bool reading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppThemeExtension.of(context);
    final theme = Theme.of(context);
    final title = localizedCatalogTitle(ref, item);
    final source = choice.sourceTitle;
    final details = <(IconData, String, String)>[
      (
        Icons.extension_outlined,
        'Addon',
        [
          choice.addonName,
          // The found edition can be another one than the name suggests.
          if (source.isNotEmpty && source != title && source != item.title)
            source,
        ].join('\n'),
      ),
      if (choice.voiceover.isNotEmpty)
        (Icons.mic_none_rounded, 'Voiceover', choice.voiceover),
      if (choice.stream.isNotEmpty &&
          choice.stream != choice.addonName &&
          choice.stream != choice.voiceover)
        (Icons.dns_outlined, 'Stream', context.l10n.numbered(choice.stream)),
      if (choice.quality.isNotEmpty)
        (Icons.high_quality_outlined, 'Quality', choice.quality),
    ];
    return SafeArea(
      child: Container(
        margin: const EdgeInsets.all(AppSpacing.md),
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          color: palette.surfaceColor,
          borderRadius: AppRadius.all(AppRadius.xxl),
          border: Border.all(color: palette.borderColor),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    reading
                        ? Icons.menu_book_outlined
                        : Icons.play_circle_outline_rounded,
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Text(
                      context.t(
                        reading ? 'Continue Reading' : 'Continue Watching',
                      ),
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: context.t('Close'),
                    onPressed: () => Navigator.of(context).pop(false),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (item.posterUrl.isNotEmpty) ...[
                    ClipRRect(
                      borderRadius: AppRadius.all(AppRadius.md),
                      child: SizedBox(
                        width: 64,
                        height: 94,
                        child: PosterImage(
                          imageUrl: item.posterUrl,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) =>
                              ColoredBox(color: palette.surfaceSoftColor),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AppText(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                        if (label.isNotEmpty) ...[
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            label,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: palette.textSecondaryColor,
                            ),
                          ),
                        ],
                        if (progress case final value?) ...[
                          const SizedBox(height: AppSpacing.sm),
                          ExcludeSemantics(
                            child: LinearProgressIndicator(
                              value: value.clamp(0.0, 1.0),
                              minHeight: 4,
                              borderRadius: BorderRadius.circular(2),
                              backgroundColor: palette.borderColor,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: palette.surfaceSoftColor,
                  borderRadius: AppRadius.all(AppRadius.lg),
                ),
                child: Column(
                  children: [
                    for (final (icon, name, value) in details)
                      _ResumeDetail(icon: icon, name: name, value: value),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              SizedBox(
                height: 48,
                child: FilledButton.icon(
                  autofocus: true,
                  onPressed: () => Navigator.of(context).pop(true),
                  icon: Icon(
                    reading
                        ? Icons.auto_stories_outlined
                        : Icons.play_arrow_rounded,
                  ),
                  label: Text(context.t('Continue')),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              SizedBox(
                height: 48,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: Text(context.t('Choose manually')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ResumeDetail extends StatelessWidget {
  const _ResumeDetail({
    required this.icon,
    required this.name,
    required this.value,
  });

  final IconData icon;
  final String name;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = AppThemeExtension.of(context);
    final type = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Row(
          children: [
            Icon(icon, size: 18, color: palette.textSecondaryColor),
            const SizedBox(width: AppSpacing.sm),
            Text(
              context.t(name),
              style: type.bodyMedium?.copyWith(
                color: palette.textSecondaryColor,
              ),
            ),
            const SizedBox(width: AppSpacing.lg),
            Expanded(
              child: AppText(
                value,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: type.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
