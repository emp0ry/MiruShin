import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../../app/localization/app_localizations.dart';
import '../../app/theme/app_animations.dart';
import '../../app/theme/app_fonts.dart';
import '../../app/theme/app_radius.dart';
import '../../app/theme/app_theme_extension.dart';
import '../../features/catalog/application/catalog_mode.dart';
import '../../shared/models/media_item.dart';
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
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.autofocus = false,
    super.key,
  });

  final MediaItem item;
  final bool compact;
  final double? watchProgress;
  final String? statusBadgeLabel;
  final Color ratingStarColor;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final bool autofocus;

  static double extentFor(BuildContext context, double width) {
    final TextScaler scale = MediaQuery.textScalerOf(context);
    return width * 1.48 + 7 + _titleHeight(scale);
  }

  static double _titleHeight(TextScaler scale) => scale.scale(14) * 2.65;

  @override
  ConsumerState<MediaPosterCard> createState() => _MediaPosterCardState();
}

class _MediaPosterCardState extends ConsumerState<MediaPosterCard> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final CatalogMode mode = ref.watch(catalogModeProvider);
    final MediaItem item = widget.item;
    final Color accent = Theme.of(context).colorScheme.primary;
    final Duration motionDuration = AppAnimations.duration(
      context,
      AppAnimations.quick,
    );
    final theme = Theme.of(context);
    final String locale = Localizations.localeOf(context).toString();
    final bool rated = item.rating > 0 && item.rating <= 10;
    final bool hasYear = item.year > 0;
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
            const _PosterFallback()
          else
            PosterImage(
              imageUrl: item.posterUrl,
              fit: BoxFit.cover,
              placeholder: (_, _) => const SkeletonBox(radius: _posterCorner),
              errorWidget: (_, _, _) => const _PosterFallback(),
            ),
          if (hasYear || rated)
            Positioned(
              left: 6,
              right: 6,
              bottom: widget.watchProgress == null ? 6 : 9,
              child: LayoutBuilder(
                builder: (context, box) {
                  final metadata = <Widget>[
                    if (hasYear)
                      _PosterFact(
                        label: NumberFormat('0', locale).format(item.year),
                        color: overlay,
                      ),
                    if (rated)
                      _PosterFact(
                        label: NumberFormat('0.0', locale).format(item.rating),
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
    return TvFocusable(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      autofocus: widget.autofocus,
      borderRadius: BorderRadius.circular(_posterCorner),
      interactPointer: false,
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
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(child: art),
              const SizedBox(height: 7),
              SizedBox(
                height: MediaPosterCard._titleHeight(
                  MediaQuery.textScalerOf(context),
                ),
                child: AppText(
                  item.title,
                  semanticsLabel: mode == CatalogMode.anilist
                      ? null
                      : '${item.title}, ${context.t(item.type.labelKey)}',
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
          maxLines: 1,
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
  const _PosterFallback();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Icon(
        Icons.image_outlined,
        size: 26,
        color: AppThemeExtension.of(context).textMutedColor,
      ),
    );
  }
}
