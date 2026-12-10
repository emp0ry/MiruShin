import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_fonts.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/page_back_button.dart';
import '../../../shared/models/media_item.dart';
import '../../catalog/application/catalog_mode.dart';
import '../application/addon_capabilities.dart';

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

class SourceMediaHeader extends ConsumerWidget {
  const SourceMediaHeader({super.key, required this.item});

  final MediaItem item;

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
        item.durationLabel,
    ];
    return Row(
      children: <Widget>[
        PageBackButton(
          onPressed: () =>
              goBackOrGo(context, AppRoutes.mediaDetailsPath(item.id)),
        ),
        const SizedBox(width: AppSpacing.sm),
        if (item.posterUrl.isNotEmpty) ...<Widget>[
          ClipRRect(
            borderRadius: AppRadius.all(AppRadius.md),
            child: SizedBox(
              width: 48,
              height: 72,
              child: CachedNetworkImage(
                imageUrl: item.posterUrl,
                fit: BoxFit.cover,
                memCacheWidth: (48 * MediaQuery.devicePixelRatioOf(context))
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
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: AppText(
                  item.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppFonts.forMediaTitle(item, type.headlineMedium),
                ),
              ),
              if (facts.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(facts.join(' · '), style: type.bodyMedium),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
