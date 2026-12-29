import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation/overlay_observer.dart';
import '../../../app/router.dart' show ContinueRouteArgs;
import '../../../app/theme/app_animations.dart';
import '../../../app/theme/app_fonts.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/content/content_safety_policy.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/poster_image.dart';
import '../../../shared/models/media_item.dart';
import '../../../shared/utils/media_duration_label.dart';
import '../../addons/application/addon_capabilities.dart';
import '../../addons/presentation/addon_catalog_shelf.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../../player/application/player_host.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../application/resume_choice.dart';
import 'resume_sheet.dart';

/// The title used last and what it goes on with: an episode or a chapter.
typedef LastResume = ({
  MediaItem item,
  ResumeOffer? episode,
  ResumeChoice? chapter,
});

/// Null when nothing was opened yet, or that title has nothing to go on with.
Future<LastResume?> findLastResume(WidgetRef ref) async {
  final item = await _lastTitle(ref);
  if (item == null ||
      !ref.context.mounted ||
      !ref.read(metadataContentPolicyProvider).allowsSources(item)) {
    return null;
  }
  if (isReadingMedia(item)) {
    final found = await findReadingResume(ref, item);
    return found == null
        ? null
        : (item: item, episode: null, chapter: found.choice);
  }
  final offer = await findVideoResume(ref, item);
  return offer == null ? null : (item: item, episode: offer, chapter: null);
}

Future<MediaItem?> _lastTitle(WidgetRef ref) async {
  final choices = ref.read(resumeChoicesProvider);
  final here = await choices.newestHere();
  if (!ref.context.mounted) return null;
  final own = here == null
      ? null
      : await ref.read(mediaDetailsProvider(here.id).future);
  final other = choices.newestInAccount;
  if (other == null ||
      (here != null && here.saved >= other.saved) ||
      (own != null && resumeTitle(own).key == other.key) ||
      !ref.context.mounted) {
    return own;
  }
  final found = await _titleOf(ref, other.key);
  if (found == null || !ref.context.mounted) return own;
  return await ref.read(mediaDetailsProvider(found.id).future) ?? found;
}

/// The title with this [resumeKey]. The account knows no more of it.
Future<MediaItem?> _titleOf(WidgetRef ref, String key) async {
  final [_, provider, type, id] = key.split('.');
  final manga = type == MediaType.manga.name;
  try {
    final library = await ref
        .read(
          (manga
                  ? trackerLocalMangaLibraryProvider
                  : trackerLocalAnimeLibraryProvider)
              .future,
        )
        .timeout(const Duration(seconds: 2));
    for (final folder in library.folders) {
      for (final entry in folder.entries) {
        if (resumeTitle(entry.mediaItem).key == key) return entry.mediaItem;
      }
    }
  } on Object {
    // The catalog knows the title too.
  }
  if (!ref.context.mounted) return null;
  final client = ref.read(anilistApiClientProvider);
  final item = await switch (provider) {
    'mal' when manga => client.resolveMangaByMalId(int.parse(id)),
    'mal' => client.resolveAnimeByMalId(int.parse(id)),
    'anilist' => ref.read(
      mediaDetailsProvider(manga ? 'anilist:manga:$id' : 'anilist:$id').future,
    ),
    'tmdb' => ref.read(
      mediaDetailsProvider(
        type == MediaType.movie.name ? 'tmdb:movie:$id' : 'tmdb:tv:$id',
      ).future,
    ),
    _ => Future<MediaItem?>.value(),
  };
  return item != null && resumeTitle(item).key == key ? item : null;
}

// The app's ProviderScope outlives the navigation shell. Claim the attempt
// before looking up a title, even if this launch has nothing to offer.
final _resumeLaunchProvider = Provider((_) => _ResumeLaunch());

class _ResumeLaunch {
  final _elapsed = clock.stopwatch()..start();
  bool _claimed = false;

  Duration get remaining => const Duration(seconds: 10) - _elapsed.elapsed;

  bool claim() {
    if (_claimed || remaining <= Duration.zero) return false;
    _claimed = true;
    return true;
  }
}

/// Offers the last title once on the initial tab. Playback always requires a tap.
class LastResumePopup extends ConsumerStatefulWidget {
  const LastResumePopup({super.key, required this.location});

  final String location;

  /// Start the clock even when the initial route is outside the shell.
  static void startLaunchWindow(WidgetRef ref) {
    ref.read(_resumeLaunchProvider);
  }

  @override
  ConsumerState<LastResumePopup> createState() => _LastResumePopupState();
}

const double _headerHeight = 60;

class _LastResumePopupState extends ConsumerState<LastResumePopup> {
  late final _ResumeLaunch _launch;
  AppLifecycleListener? _lifecycle;
  LastResume? _last;
  bool _dismissed = false;

  @override
  void initState() {
    super.initState();
    _launch = ref.read(_resumeLaunchProvider);
    if (!_launch.claim() ||
        !_onTab ||
        OverlayObserver.anyOpen.value ||
        ref.read(playerHostProvider).active) {
      return;
    }
    OverlayObserver.anyOpen.addListener(_overlayChanged);
    _lifecycle = AppLifecycleListener(onHide: _dismiss);
    ref.listenManual(playerHostProvider.select((host) => host.active), (
      _,
      active,
    ) {
      if (active) _dismiss();
    });
    ref.listenManual(metadataContentPolicyProvider, (_, policy) {
      final last = _last;
      if (last != null && !policy.allowsSources(last.item)) _dismiss();
    });
    unawaited(_look());
  }

  @override
  void didUpdateWidget(LastResumePopup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.location != widget.location) _hide();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) _hide();
  }

  @override
  void dispose() {
    OverlayObserver.anyOpen.removeListener(_overlayChanged);
    _lifecycle?.dispose();
    super.dispose();
  }

  bool get _onTab => appNavigationItemsForMode(
    ref.read(catalogModeProvider),
  ).any((item) => item.path == widget.location);

  // A sheet in the nested navigator leaves the shell's route current.
  void _overlayChanged() {
    if (_dismissed || !OverlayObserver.anyOpen.value) return;
    if (_last == null) {
      _hide();
      return;
    }
    // The navigator can notify observers while it is building.
    scheduleMicrotask(() {
      if (mounted) _dismiss();
    });
  }

  void _dismiss() {
    if (!_dismissed) setState(_hide);
  }

  void _hide() {
    _dismissed = true;
    _last = null;
  }

  bool get _looking =>
      mounted &&
      !_dismissed &&
      _launch.remaining > Duration.zero &&
      ModalRoute.isCurrentOf(context) != false;

  Future<void> _look() async {
    LastResume? last;
    try {
      // Let the account start its initial sync before checking its state.
      await Future<void>.delayed(Duration.zero);
      if (!_looking) return;
      await ref.read(settingsProvider.notifier).ready;
      if (!_looking) return;
      await _accountSynced();
      if (!_looking) return;
      last = await findLastResume(ref).timeout(_launch.remaining);
    } on Object {
      return; // Every title still has its own button to continue.
    }
    if (last == null ||
        !_looking ||
        !_onTab ||
        ref.read(playerHostProvider).active ||
        !ref.read(metadataContentPolicyProvider).allowsSources(last.item)) {
      return;
    }
    setState(() => _last = last);
  }

  /// What the other devices did arrives with the first sync.
  Future<void> _accountSynced() async {
    if (!mounted) return;
    final account = ref.read(mirushinIdProvider);
    if (account == null) return;
    if (!account.syncing) return account.refreshForResume();
    final done = Completer<void>();
    void listen() {
      if (!account.syncing && !done.isCompleted) done.complete();
    }

    account.addListener(listen);
    await done.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    account.removeListener(listen);
  }

  void _continue(MediaItem item) {
    setState(_hide);
    unawaited(
      context.push(
        AppRoutes.watchPath(item.id),
        extra: ContinueRouteArgs(item),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final last = _last;
    final compact = MediaQuery.sizeOf(context).width < 460;
    final gap = compact ? AppSpacing.md : AppSpacing.xl;
    return AnimatedSwitcher(
      duration: AppAnimations.duration(context, AppAnimations.medium),
      switchInCurve: AppAnimations.standard,
      switchOutCurve: AppAnimations.exit,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(.08, 0),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
      child: last == null
          ? const SizedBox(width: double.infinity)
          : Padding(
              key: ValueKey(last.item.id),
              // Below the header, whose search button stays in reach.
              padding: EdgeInsets.fromLTRB(gap, _headerHeight, gap, 0),
              child: Align(
                alignment: AlignmentDirectional.topEnd,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  child: _LastResumeCard(
                    last: last,
                    onContinue: () => _continue(last.item),
                    onClose: _dismiss,
                  ),
                ),
              ),
            ),
    );
  }
}

class _LastResumeCard extends ConsumerWidget {
  const _LastResumeCard({
    required this.last,
    required this.onContinue,
    required this.onClose,
  });

  final LastResume last;
  final VoidCallback onContinue;
  final VoidCallback onClose;

  (String, double?) _place(BuildContext context) {
    if (last.chapter case final chapter?) {
      return (
        resumeChapterLabel(context, chapter),
        chapter.chapterFinished || chapter.read <= 0 ? null : chapter.read,
      );
    }
    final offer = last.episode!;
    final progress = offer.progress;
    final length = progress?.durationSeconds ?? 0;
    return (
      [
        resumeOfferLabel(context, last.item, offer, timeLeft: false),
        if (progress != null)
          [
            clockLabel(progress.positionSeconds),
            if (length > 0 && !offer.estimated) clockLabel(length),
          ].join(' / '),
      ].join(' · '),
      progress?.fraction,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppThemeExtension.of(context);
    final theme = Theme.of(context);
    final policy = ref.watch(metadataContentPolicyProvider);
    final item = policy.forDisplay(last.item, supportsBlur: true);
    final reading = last.chapter != null;
    final (label, progress) = _place(context);
    return Semantics(
      container: true,
      liveRegion: true,
      child: GestureDetector(
        // A flick to the side puts it away, like a notification.
        onHorizontalDragEnd: (drag) {
          if ((drag.primaryVelocity ?? 0).abs() > 300) onClose();
        },
        child: Material(
          color: palette.surfaceColor,
          elevation: 12,
          shadowColor: Colors.black54,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.all(AppRadius.lg),
            side: BorderSide(color: palette.borderColor),
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              children: [
                if (item.posterUrl.isNotEmpty) ...[
                  ClipRRect(
                    borderRadius: AppRadius.all(AppRadius.sm),
                    child: SizedBox(
                      width: 88,
                      height: 130,
                      child: SensitiveArtworkBlur(
                        enabled:
                            policy.artworkFor(last.item) ==
                            ArtworkVisibility.blurred,
                        child: PosterImage(
                          imageUrl: item.posterUrl,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) =>
                              ColoredBox(color: palette.surfaceSoftColor),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              context.t(
                                reading
                                    ? 'Continue Reading'
                                    : 'Continue Watching',
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: theme.colorScheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: context.t('Close'),
                            onPressed: onClose,
                            iconSize: 18,
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(
                              width: 32,
                              height: 32,
                            ),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                      AppText(
                        localizedCatalogTitle(ref, item),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppFonts.forMediaTitle(
                          item,
                          theme.textTheme.titleSmall,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: palette.textSecondaryColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (progress != null) ...[
                        const SizedBox(height: AppSpacing.sm),
                        ExcludeSemantics(
                          child: LinearProgressIndicator(
                            value: progress.clamp(0.0, 1.0),
                            minHeight: 4,
                            borderRadius: BorderRadius.circular(2),
                            backgroundColor: palette.borderColor,
                          ),
                        ),
                      ],
                      const SizedBox(height: AppSpacing.md),
                      FilledButton.icon(
                        onPressed: onContinue,
                        icon: Icon(
                          reading
                              ? Icons.auto_stories_outlined
                              : Icons.play_arrow_rounded,
                          size: reading ? 18 : 22,
                        ),
                        label: Text(context.t('Continue')),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
