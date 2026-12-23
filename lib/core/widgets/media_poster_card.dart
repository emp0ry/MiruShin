import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../../app/localization/app_localizations.dart';
import '../../app/theme/app_animations.dart';
import '../../app/theme/app_fonts.dart';
import '../../app/theme/app_radius.dart';
import '../../app/theme/app_spacing.dart';
import '../../app/theme/app_theme_extension.dart';
import '../../features/catalog/application/catalog_mode.dart';
import '../../features/metadata/application/metadata_content_policy.dart';
import '../../features/metadata/application/metadata_providers.dart'
    show localizedCatalogItem;
import '../../shared/models/media_item.dart';
import '../content/content_safety_policy.dart';
import '../responsive/browser_input.dart';
import '../responsive/responsive_grid.dart';
import 'app_text.dart';
import 'poster_image.dart';
import 'skeleton_box.dart';
import 'tv_focusable.dart';

const double _posterCorner = 6;

class MediaPosterCard extends ConsumerStatefulWidget {
  const MediaPosterCard({
    required this.item,
    this.compact = false,
    this.watchProgress,
    this.statusBadgeLabel,
    this.ratingStarColor = Colors.white,
    this.showMediaFacts = true,
    this.placeholderIcon = Icons.image_outlined,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.onContinue,
    this.autofocus = false,
    super.key,
  });

  final MediaItem item;
  final bool compact;
  final double? watchProgress;

  /// A line break makes it two lines, otherwise it stays on one.
  final String? statusBadgeLabel;
  final Color ratingStarColor;
  final bool showMediaFacts;
  final IconData placeholderIcon;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;

  /// Adds a button that goes on from where the title was left. It takes the
  /// corner of the rating.
  final VoidCallback? onContinue;
  final bool autofocus;

  static double extentFor(BuildContext context, double width) {
    final TextScaler scale = MediaQuery.textScalerOf(context);
    return width * 1.48 + 7 + _titleHeight(scale);
  }

  static int maxGridColumns(double width) {
    const posterWidth = 166.0;
    const spacing = AppSpacing.lg;
    if (width >= 8 * posterWidth + 7 * spacing) return 8;
    if (width >= 7 * posterWidth + 6 * spacing) return 7;
    return 6;
  }

  static SliverGridDelegateWithFixedCrossAxisCount gridDelegateFor(
    BuildContext context,
    double width,
  ) {
    final columns = responsiveGridColumnCount(
      availableWidth: width,
      minItemWidth: width < 350 ? 126 : 168,
      maxColumns: 8,
      maxColumnsForWidth: maxGridColumns,
    );
    const spacing = AppSpacing.lg;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: spacing,
      mainAxisSpacing: spacing,
      mainAxisExtent: extentFor(
        context,
        (width - (columns - 1) * spacing) / columns,
      ),
    );
  }

  static double _titleHeight(TextScaler scale) => scale.scale(14) * 2.65;

  @override
  ConsumerState<MediaPosterCard> createState() => _MediaPosterCardState();
}

class _MediaPosterCardState extends ConsumerState<MediaPosterCard> {
  static final _formats = <String, ({NumberFormat year, NumberFormat score})>{};
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final CatalogMode mode = ref.watch(catalogModeProvider);
    final policy = ref.watch(metadataContentPolicyProvider);
    final MediaItem item = policy.forDisplay(
      policy.allowsMedia(widget.item)
          ? localizedCatalogItem(ref, widget.item, titleOnly: true)
          : widget.item,
      supportsBlur: true,
    );
    final title = policy.isProviderDesignated(widget.item)
        ? context.t(item.title)
        : item.title;
    final blurred = policy.artworkFor(widget.item) == ArtworkVisibility.blurred;
    final Color accent = Theme.of(context).colorScheme.primary;
    final Duration motionDuration = AppAnimations.duration(
      context,
      AppAnimations.quick,
    );
    final theme = Theme.of(context);
    final String locale = Localizations.localeOf(context).toString();
    final bool rated =
        widget.showMediaFacts &&
        widget.onContinue == null &&
        item.rating > 0 &&
        item.rating <= 10;
    final bool hasYear = widget.showMediaFacts && item.year > 0;
    final Color overlay = Colors.black.withValues(alpha: .66);
    final Widget art = ClipRRect(
      key: const ValueKey<String>('media-poster-clip'),
      borderRadius: BorderRadius.circular(_posterCorner),
      clipBehavior: Clip.hardEdge,
      child: Stack(
        key: const ValueKey<String>('media-poster-stack'),
        fit: StackFit.expand,
        clipBehavior: Clip.hardEdge,
        children: <Widget>[
          ColoredBox(color: theme.colorScheme.surfaceContainerHigh),
          if (item.posterUrl.isEmpty)
            _PosterFallback(icon: widget.placeholderIcon)
          else
            SensitiveArtworkBlur(
              enabled: blurred,
              child: PosterImage(
                imageUrl: item.posterUrl,
                fit: BoxFit.cover,
                placeholder: (_, _) => const SkeletonBox(radius: _posterCorner),
                errorWidget: (_, _, _) =>
                    _PosterFallback(icon: widget.placeholderIcon),
              ),
            ),
          if (hasYear || rated)
            Positioned(
              left: 6,
              right: 6,
              bottom: widget.watchProgress == null ? 6 : 9,
              child: LayoutBuilder(
                builder: (context, box) {
                  final formats = _formats.putIfAbsent(
                    locale,
                    () => (
                      year: NumberFormat('0', locale),
                      score: NumberFormat('0.0', locale),
                    ),
                  );
                  final metadata = <Widget>[
                    if (hasYear)
                      _PosterFact(
                        label: formats.year.format(item.year),
                        color: overlay,
                      ),
                    if (rated)
                      _PosterFact(
                        label: formats.score.format(item.rating),
                        color: overlay,
                        ratingStarColor: widget.ratingStarColor,
                      ),
                  ];
                  if (box.maxWidth <
                      92 * MediaQuery.textScalerOf(context).scale(11) / 11) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (hasYear)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: metadata.first,
                          ),
                        if (rated)
                          Align(
                            alignment: Alignment.centerRight,
                            child: metadata.last,
                          ),
                      ],
                    );
                  }
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    textDirection: TextDirection.ltr,
                    children: [
                      if (hasYear) metadata.first else const SizedBox.shrink(),
                      if (rated) metadata.last,
                    ],
                  );
                },
              ),
            ),
          if (widget.watchProgress != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _ProgressBar(progress: widget.watchProgress!),
            ),
          if (widget.onContinue case final onContinue?)
            PositionedDirectional(
              end: 0,
              bottom: widget.watchProgress == null ? 0 : 3,
              child: ExcludeFocus(
                child: IconButton(
                  tooltip: context.t('Continue'),
                  constraints: const BoxConstraints.tightFor(
                    width: 48,
                    height: 48,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: onContinue,
                  icon: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: accent,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      item.type == MediaType.manga
                          ? Icons.auto_stories_rounded
                          : Icons.play_arrow_rounded,
                      size: item.type == MediaType.manga ? 18 : 24,
                      color: theme.colorScheme.onPrimary,
                    ),
                  ),
                ),
              ),
            ),
          if (widget.statusBadgeLabel?.trim().isNotEmpty == true)
            PositionedDirectional(
              start: 6,
              end: 6,
              top: 6,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: _PosterStatusBadge(
                  label: widget.statusBadgeLabel!.trim(),
                ),
              ),
            ),
          if (!browserTouch)
            IgnorePointer(
              child: AnimatedContainer(
                duration: motionDuration,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(_posterCorner),
                  border: Border.all(
                    color: _hovered ? accent : Colors.transparent,
                    width: 2,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(child: art),
        const SizedBox(height: 7),
        SizedBox(
          height: MediaPosterCard._titleHeight(
            MediaQuery.textScalerOf(context),
          ),
          child: AppText(
            title,
            semanticsLabel:
                !widget.showMediaFacts || mode == CatalogMode.anilist
                ? null
                : '$title, ${context.t(item.type.labelKey)}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppFonts.forMediaTitle(
              item,
              theme.textTheme.titleSmall?.copyWith(
                color: _hovered ? accent : theme.colorScheme.onSurface,
                fontWeight: FontWeight.w500,
                fontSize: 14,
                height: 1.25,
                letterSpacing: -0.15,
              ),
            ),
          ),
        ),
      ],
    );
    // Touch scrolling needs neither a TV focus animation nor hover and
    // scale controllers on every tile. InkWell retains tap, focus and hold.
    if (browserTouch) {
      return Semantics(
        button: widget.onTap != null,
        child: InkWell(
          onTap: widget.onTap,
          autofocus: widget.autofocus,
          onLongPress: widget.onLongPress,
          onSecondaryTap: widget.onSecondaryTap,
          borderRadius: BorderRadius.circular(_posterCorner),
          splashFactory: NoSplash.splashFactory,
          child: content,
        ),
      );
    }
    return TvFocusable(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      autofocus: widget.autofocus,
      borderRadius: BorderRadius.circular(_posterCorner),
      interactPointer: false,
      child: Semantics(
        button: widget.onTap != null,
        child: InkWell(
          canRequestFocus: false,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          onSecondaryTap: widget.onSecondaryTap,
          borderRadius: BorderRadius.circular(_posterCorner),
          splashFactory: NoSplash.splashFactory,
          onHover: (value) => setState(() => _hovered = value),
          onHighlightChanged: (value) => setState(() => _pressed = value),
          child: AnimatedScale(
            duration: motionDuration,
            scale: _pressed ? 0.99 : 1,
            child: content,
          ),
        ),
      ),
    );
  }
}

class _PosterStatusBadge extends StatelessWidget {
  const _PosterStatusBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.62),
        borderRadius: AppRadius.all(AppRadius.sm),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: AppText(
          label,
          maxLines: label.contains('\n') ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: Colors.white,
            fontWeight: FontWeight.w600,
            letterSpacing: 0,
          ),
        ),
      ),
    );
  }
}

class _PosterFact extends StatelessWidget {
  const _PosterFact({
    required this.label,
    required this.color,
    this.ratingStarColor,
  });

  final String label;
  final Color color;
  final Color? ratingStarColor;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(color: color, shape: const StadiumBorder()),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (ratingStarColor != null) ...[
            Icon(Icons.star_rounded, color: ratingStarColor, size: 11),
            const SizedBox(width: 2),
          ],
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: Colors.white,
              fontSize: 11,
              height: 1.15,
              letterSpacing: 0,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    ),
  );
}

class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.progress});

  final double progress;

  @override
  Widget build(BuildContext context) {
    final Color accent = Theme.of(context).colorScheme.primary;
    return SizedBox(
      height: 4,
      child: Row(
        children: <Widget>[
          Flexible(
            flex: (progress * 1000).round(),
            child: Container(color: accent),
          ),
          Flexible(
            flex: ((1 - progress) * 1000).round(),
            child: Container(color: Colors.black.withValues(alpha: 0.45)),
          ),
        ],
      ),
    );
  }
}

class _PosterFallback extends StatelessWidget {
  const _PosterFallback({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Icon(
        icon,
        size: 26,
        color: AppThemeExtension.of(context).textMutedColor,
      ),
    );
  }
}

class MediaPosterCardSkeleton extends StatelessWidget {
  const MediaPosterCardSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Expanded(child: SkeletonBox(radius: _posterCorner)),
        const SizedBox(height: 7),
        SizedBox(
          height: MediaPosterCard._titleHeight(
            MediaQuery.textScalerOf(context),
          ),
          child: const Align(
            alignment: AlignmentDirectional.topStart,
            child: FractionallySizedBox(
              widthFactor: .7,
              child: SkeletonBox(radius: 3, height: 11),
            ),
          ),
        ),
      ],
    );
  }
}
