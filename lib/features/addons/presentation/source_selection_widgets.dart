import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_fonts.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/page_back_button.dart';
import '../../../core/widgets/tv_text_field_focus.dart';
import '../../../shared/models/media_item.dart';
import '../../../shared/utils/media_duration_label.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../metadata/application/metadata_providers.dart'
    show localizedCatalogTitle;
import '../application/addon_capabilities.dart';
import 'addon_artwork.dart';

class SourceSelectionTabs extends StatelessWidget {
  const SourceSelectionTabs({
    super.key,
    required this.selectedTab,
    required this.hasEpisodes,
    required this.onTabSelected,
    this.reading = false,
  });

  final int selectedTab;
  final bool hasEpisodes;
  final ValueChanged<int> onTabSelected;
  final bool reading;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: [
        for (final (index, (label, icon)) in [
          ('Find Sources', Icons.search_rounded),
          (reading ? 'Choose Chapter' : 'Choose Episode', Icons.list_rounded),
        ].indexed)
          ChoiceChip(
            label: Text(context.t(label)),
            labelStyle: Theme.of(context).textTheme.labelLarge,
            avatar: Icon(icon, size: 18),
            showCheckmark: false,
            selected: selectedTab == index,
            side: BorderSide.none,
            backgroundColor: scheme.surface,
            disabledColor: scheme.surface.withValues(alpha: 0.6),
            onSelected: index == 0 || hasEpisodes
                ? (_) => onTabSelected(index)
                : null,
          ),
      ],
    );
  }
}

class SourceSelectionTile extends StatelessWidget {
  const SourceSelectionTile({
    super.key,
    required this.selected,
    required this.onTap,
    required this.child,
  });

  final bool selected;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected
            ? Color.alphaBlend(
                scheme.primary.withValues(alpha: 0.18),
                scheme.surfaceContainerHigh,
              )
            : scheme.surface,
        borderRadius: AppRadius.all(AppRadius.md),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          focusColor: scheme.primary.withValues(alpha: 0.23),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Identical card geometry for episodes and chapters, including compact screens.
class SourceEntryTile extends StatelessWidget {
  const SourceEntryTile({
    super.key,
    required this.header,
    this.subtitle = '',
    required this.thumbnail,
    required this.onTap,
    this.selected = false,
    this.trailing,
  });
  final String header, subtitle;
  final Widget thumbnail;
  final Widget? trailing;
  final bool selected;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 520;
    return SourceSelectionTile(
      selected: selected,
      onTap: onTap,
      child: Row(
        children: <Widget>[
          ClipRRect(
            borderRadius: AppRadius.all(AppRadius.md),
            child: SizedBox(
              width: compact ? 88 : 112,
              height: compact ? 50 : 63,
              child: thumbnail,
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
                if (subtitle.isNotEmpty) ...<Widget>[
                  const SizedBox(height: AppSpacing.xs),
                  AppText(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          trailing ?? const Icon(Icons.chevron_right, size: 20),
        ],
      ),
    );
  }
}

class SourceEntryNumber extends StatelessWidget {
  const SourceEntryNumber({
    super.key,
    required this.number,
    this.hasBadge = false,
  });

  final String number;
  final bool hasBadge;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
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
      child: hasBadge
          ? null
          : Center(
              child: Text(
                number,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
    );
  }
}

class SourceChapterTile extends StatelessWidget {
  const SourceChapterTile({
    super.key,
    required this.label,
    required this.number,
    required this.onTap,
    this.resume = false,
    this.read = false,
    this.selected = false,
    this.trailing,
  });
  final String label;
  final String number;
  final VoidCallback? onTap;
  final bool resume, read, selected;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final separated = label.split(' — ');
    return SourceEntryTile(
      header: label == number
          ? context.tf('Chapter {n}', {'n': number})
          : separated.first,
      subtitle: separated.skip(1).join(' — '),
      selected: resume || selected,
      thumbnail: Stack(
        fit: StackFit.expand,
        children: [
          SourceEntryNumber(
            number: number.padLeft(2, '0'),
            hasBadge: read || resume,
          ),
          if (read || resume)
            Align(
              alignment: AlignmentDirectional.bottomEnd,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs,
                ),
                decoration: const BoxDecoration(
                  color: Color(0xB8000000),
                  borderRadius: BorderRadiusDirectional.only(
                    topStart: Radius.circular(6),
                  ),
                ),
                child: Text(
                  context.t(resume ? 'Continue' : 'Chapter read'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
      trailing: trailing,
      onTap: onTap,
    );
  }
}

class SourceMediaHeader extends ConsumerWidget {
  const SourceMediaHeader({super.key, required this.item, this.detailsItem});

  final MediaItem item;
  // A season-specific poster and title are only used in the picker.
  final MediaItem? detailsItem;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final CatalogMode mode = ref.watch(catalogModeProvider);
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final TextTheme type = Theme.of(context).textTheme;
    final List<String> facts = <String>[
      if (mode != CatalogMode.anilist) context.t(item.type.labelKey),
      if (item.year > 0) item.year.toString(),
      if (isReadingMedia(item)) ...[
        if (item.episodeCount case final int count)
          context.tf(count == 1 ? '{count} chapter' : '{count} chapters', {
            'count': count,
          }),
      ] else if (item.episodeCount != null || item.runtimeMinutes != null)
        mediaDurationLabel(context, item),
    ];
    return Row(
      children: <Widget>[
        PageBackButton(
          onPressed: () =>
              goBackOrGo(context, AppRoutes.mediaDetailsPath(item.id)),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Semantics(
            button: true,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: AppRadius.all(AppRadius.md),
                hoverColor: Colors.transparent,
                onTap: () {
                  final target = detailsItem ?? item;
                  context.push(
                    AppRoutes.mediaDetailsPath(target.id),
                    extra: target,
                  );
                },
                child: Row(
                  children: [
                    if (item.posterUrl.isNotEmpty) ...<Widget>[
                      ClipRRect(
                        borderRadius: AppRadius.all(AppRadius.md),
                        child: SizedBox(
                          width: 48,
                          height: 72,
                          child: CachedNetworkImage(
                            imageUrl: item.posterUrl,
                            fit: BoxFit.cover,
                            memCacheWidth:
                                (48 * MediaQuery.devicePixelRatioOf(context))
                                    .ceil(),
                            errorWidget: (_, _, _) =>
                                ColoredBox(color: palette.surfaceSoftColor),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            header: true,
                            child: AppText(
                              localizedCatalogTitle(ref, item),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: AppFonts.forMediaTitle(
                                item,
                                type.headlineMedium,
                              ),
                            ),
                          ),
                          if (facts.isNotEmpty) ...[
                            const SizedBox(height: AppSpacing.xs),
                            Text(facts.join(' · '), style: type.bodyMedium),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: palette.textSecondaryColor,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class AddonSearchHeader extends StatefulWidget {
  const AddonSearchHeader({
    required this.name,
    required this.iconUrl,
    super.key,
    this.onSearch,
    this.onRetry,
    this.status,
  });
  final String name;
  final String iconUrl;
  final ValueChanged<String>? onSearch;
  final VoidCallback? onRetry;
  final String? status;

  @override
  State<AddonSearchHeader> createState() => _AddonSearchHeaderState();
}

class _AddonSearchHeaderState extends State<AddonSearchHeader> {
  final _controller = TextEditingController();
  bool _editing = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final query = _controller.text.trim();
    if (query.isEmpty) return;
    setState(() => _editing = false);
    widget.onSearch?.call(query);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        AddonLogo(url: widget.iconUrl, name: widget.name),
        const SizedBox(width: AppSpacing.sm),
        if (_editing) ...[
          Expanded(
            child: TvTextFieldFocus(
              releaseHorizontal: true,
              child: TextField(
                autofocus: true,
                controller: _controller,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: context.t('Custom search…'),
                  isDense: true,
                ),
                onSubmitted: (_) => _submit(),
              ),
            ),
          ),
          IconButton(
            tooltip: context.t('Search'),
            icon: const Icon(Icons.search_rounded, size: 20),
            onPressed: _submit,
          ),
          IconButton(
            tooltip: MaterialLocalizations.of(context).cancelButtonLabel,
            icon: const Icon(Icons.close_rounded, size: 20),
            onPressed: () {
              _controller.clear();
              setState(() => _editing = false);
            },
          ),
        ] else ...[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.name, style: theme.textTheme.titleSmall),
                if (widget.status case final String status)
                  Text(
                    status,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          if (widget.onRetry != null)
            IconButton(
              tooltip: context.t('Retry'),
              icon: const Icon(Icons.refresh_rounded, size: 20),
              onPressed: widget.onRetry,
            ),
          if (widget.onSearch != null &&
              widget.onRetry != null &&
              MediaQuery.sizeOf(context).width < 600)
            IconButton(
              tooltip: context.t('Custom Search'),
              icon: const Icon(Icons.manage_search_rounded, size: 20),
              onPressed: () => setState(() => _editing = true),
            )
          else if (widget.onSearch != null)
            TextButton.icon(
              onPressed: () => setState(() => _editing = true),
              icon: const Icon(Icons.manage_search_rounded, size: 18),
              label: Text(context.t('Custom Search')),
            ),
        ],
      ],
    );
  }
}

Widget _sourceArtwork(Widget child) =>
    kIsWeb && defaultTargetPlatform == TargetPlatform.iOS
    ? SourceArtworkWindow(child: child)
    : child;

/// A source search lays out every row so that addons keep searching while
/// off screen. Only mount HTML images within two rows of the viewport.
/// The parent reserves a fixed size, so swapping the image cannot move a row.
class SourceArtworkWindow extends StatefulWidget {
  const SourceArtworkWindow({super.key, required this.child});
  final Widget child;

  @override
  State<SourceArtworkWindow> createState() => _SourceArtworkWindowState();
}

class _SourceArtworkWindowState extends State<SourceArtworkWindow> {
  ScrollNotificationObserverState? _observer;
  ScrollableState? _scrollable;
  bool _visible = false;
  bool _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrollable = Scrollable.maybeOf(context);
    final observer = ScrollNotificationObserver.maybeOf(context);
    if (observer != _observer) {
      _observer?.removeListener(_schedule);
      _observer = observer;
      observer?.addListener(_schedule);
    }
    _schedule();
  }

  @override
  void dispose() {
    _observer?.removeListener(_schedule);
    super.dispose();
  }

  void _schedule([ScrollNotification? notification]) {
    if (_scheduled || _observer == null) return;
    // Avoid mounting and disposing rows on every frame of a fling. The
    // observer also sends a final event when scrolling settles.
    if (notification != null &&
        notification is! ScrollEndNotification &&
        _scrollable?.position.isScrollingNotifier.value == true) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final top = box.localToGlobal(Offset.zero).dy;
      const buffer = 144.0;
      final visible =
          top + box.size.height >= -buffer &&
          top <= MediaQuery.sizeOf(context).height + buffer;
      if (visible != _visible) setState(() => _visible = visible);
    });
  }

  @override
  Widget build(BuildContext context) =>
      _observer == null || _visible ? widget.child : const SizedBox.expand();
}

class AddonLogo extends StatelessWidget {
  const AddonLogo({super.key, required this.url, this.name = ''});

  final String url;
  final String name;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 28,
    child: _sourceArtwork(
      AddonIcon(url: url, size: 28, name: name, round: true, sourceRow: true),
    ),
  );
}

class SourceResultTile extends StatelessWidget {
  const SourceResultTile({
    super.key,
    required this.title,
    this.image = '',
    this.readerCover = false,
    this.score,
    this.languageCode = '',
    this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String title, image, languageCode;
  final bool readerCover;
  final double? score;
  final String? subtitle;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: SourceSelectionTile(
        selected: selected,
        onTap: onTap,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final bool narrow =
                constraints.maxWidth <
                360 * MediaQuery.textScalerOf(context).scale(14) / 14;
            final badge = score == null
                ? null
                : _ScoreBadge(score: score!, languageCode: languageCode);
            final scheme = Theme.of(context).colorScheme;
            return Row(
              children: [
                ClipRRect(
                  borderRadius: AppRadius.all(AppRadius.md),
                  child: SizedBox(
                    width: narrow ? 60 : 72,
                    height: narrow ? 42 : 48,
                    child: _sourceArtwork(
                      addonArtwork(
                        image,
                        _ThumbnailFallback(title: title),
                        readerCover: readerCover,
                        sourceRow: true,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      if (subtitle case final info?)
                        Text(
                          info,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      if (narrow && badge != null) ...[
                        const SizedBox(height: AppSpacing.xs),
                        badge,
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                if (!narrow && badge != null) ...[
                  badge,
                  const SizedBox(width: AppSpacing.sm),
                ],
                Icon(
                  selected
                      ? Icons.check_circle_rounded
                      : Icons.chevron_right_rounded,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                  size: 20,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ScoreBadge extends StatelessWidget {
  const _ScoreBadge({required this.score, required this.languageCode});

  final double score;
  final String languageCode;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final strong = score >= 0.8;
    final color = strong ? scheme.primary : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: strong
            ? color.withValues(alpha: 0.12)
            : scheme.surfaceContainerHighest,
        borderRadius: AppRadius.all(AppRadius.sm),
      ),
      child: Text(
        '${_languageFlag(languageCode)} ${(score * 100).round()}%'.trim(),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

String _languageFlag(String languageCode) {
  final String countryCode = switch (languageCode.toLowerCase()) {
    'ja' => 'JP',
    'ru' => 'RU',
    'en' => 'US',
    _ => '',
  };
  if (countryCode.isEmpty) return '';
  const int base = 0x1F1E6;
  return String.fromCharCodes(
    countryCode.codeUnits.map((int unit) => base + unit - 65),
  );
}

class _ThumbnailFallback extends StatelessWidget {
  const _ThumbnailFallback({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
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
          title.isNotEmpty ? title.characters.first.toUpperCase() : '?',
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
            color: scheme.primary,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}
