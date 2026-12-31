import 'package:flutter/material.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/widgets/include_exclude_filter_chip.dart';
import '../../../core/widgets/sheet_list.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/utils/media_status_formatter.dart';
import '../../../shared/utils/score_label.dart';
import '../../tracking/presentation/anilist_entry_editor.dart';
import 'library_collection.dart';

class LibraryCollectionActions extends StatelessWidget {
  const LibraryCollectionActions({
    required this.sort,
    required this.onSorted,
    required this.filters,
    required this.onFilter,
    required this.manga,
    this.orderLabel,
    this.media = true,
    super.key,
  });

  final LibrarySort? sort;
  final ValueChanged<LibrarySort?> onSorted;
  final LibraryFilters filters;
  final VoidCallback onFilter;
  final bool manga;
  final bool media;
  final String? orderLabel;

  @override
  Widget build(BuildContext context) {
    final active = filters.count > 0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        LibraryActionButton(
          icon: Icons.sort_rounded,
          tooltip: context.t('Sort'),
          onTap: () => _openSortSheet(context),
          active: orderLabel != null && sort != null,
        ),
        if (media) ...[
          const SizedBox(width: AppSpacing.xs),
          Badge(
            isLabelVisible: active,
            label: Text(filters.count.toString()),
            backgroundColor: Theme.of(context).colorScheme.primary,
            child: LibraryActionButton(
              icon: Icons.filter_list_rounded,
              tooltip: context.t('Filter'),
              active: active,
              onTap: onFilter,
            ),
          ),
        ],
      ],
    );
  }

  void _openSortSheet(BuildContext context) {
    String label(LibrarySort option) {
      if (option.profileOnly) {
        return '${context.t(option.label)} ${option.descending ? '↓' : '↑'}';
      }
      if (manga &&
          (option == LibrarySort.repeatHigh ||
              option == LibrarySort.repeatLow)) {
        return context.t(option.descending ? 'Rereads ↓' : 'Rereads ↑');
      }
      return context.t(option.label);
    }

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.62),
      builder: (ctx) {
        Widget tile(LibrarySort? value, String title) => ListTile(
          title: Text(title),
          trailing: sort == value
              ? Icon(
                  Icons.check_rounded,
                  color: Theme.of(ctx).colorScheme.primary,
                )
              : null,
          onTap: () {
            Navigator.pop(ctx);
            onSorted(value);
          },
        );
        return AniListSheetSurface(
          child: SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.82,
              ),
              child: SheetList(
                children: [
                  if (orderLabel case final order?)
                    tile(null, context.t(order)),
                  for (final option in LibrarySort.values)
                    if ((media ||
                            option == LibrarySort.titleAZ ||
                            option == LibrarySort.titleZA) &&
                        (!manga || option != LibrarySort.airingNearest) &&
                        (orderLabel != null || !option.profileOnly))
                      tile(option, label(option)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

Future<LibraryFilters?> showLibraryFilters(
  BuildContext context, {
  required LibraryFilters initial,
  required Future<List<LibraryTitle>> choices,
  required bool manga,
  bool profile = false,
}) => showModalBottomSheet<LibraryFilters>(
  context: context,
  isScrollControlled: true,
  backgroundColor: Colors.transparent,
  barrierColor: Colors.black.withValues(alpha: 0.62),
  builder: (context) => AniListSheetSurface(
    child: FutureBuilder<List<LibraryTitle>>(
      future: choices,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Text(context.t('Could not load the list')),
            ),
          );
        }
        if (!snapshot.hasData) {
          return const SizedBox(
            height: 160,
            child: Center(child: CircularProgressIndicator()),
          );
        }
        return _FilterPanel(
          initial: initial,
          titles: snapshot.requireData,
          manga: manga,
          profile: profile,
        );
      },
    ),
  ),
);

class _FilterPanel extends StatefulWidget {
  const _FilterPanel({
    required this.initial,
    required this.titles,
    required this.manga,
    required this.profile,
  });
  final LibraryFilters initial;
  final List<LibraryTitle> titles;
  final bool manga;
  final bool profile;

  @override
  State<_FilterPanel> createState() => _FilterPanelState();
}

class _FilterPanelState extends State<_FilterPanel> {
  late LibraryFilters draft = LibraryFilters.copy(widget.initial);
  late final titles = widget.titles;
  late final allTags = {
    for (final name in widget.initial.tags.included.followedBy(
      widget.initial.tags.excluded,
    ))
      name: 'Other',
    for (final title in titles)
      for (final tag in anilistTagInfos(title.item)) tag.name: tag.category,
  };
  String tagQuery = '';

  Widget _group<T>(
    String label,
    LibrarySelection<T> selection,
    Iterable<T> values, {
    String Function(T)? display,
    bool collapse = false,
  }) {
    final options = {...values, ...selection.included, ...selection.excluded};
    if (options.isEmpty) return const SizedBox.shrink();
    final chips = IncludeExcludeFilterGroup<T>(
      options: [
        for (final value in options)
          (value: value, label: display?.call(value) ?? value.toString()),
      ],
      included: selection.included,
      excluded: selection.excluded,
      onChanged: (included, excluded) => setState(() {
        selection.included
          ..clear()
          ..addAll(included);
        selection.excluded
          ..clear()
          ..addAll(excluded);
      }),
    );
    final heading = Text(
      context.t(label),
      style: Theme.of(context).textTheme.labelLarge,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: collapse
          ? ExpansionTile(
              tilePadding: EdgeInsets.zero,
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              initiallyExpanded: selection.count > 0,
              title: heading,
              children: [chips],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                heading,
                const SizedBox(height: AppSpacing.xs),
                chips,
              ],
            ),
    );
  }

  Widget _tagControls() {
    final groups = _groupAniListTags(
      allTags.entries
          .where(
            (tag) =>
                tag.key.toLowerCase().contains(tagQuery) ||
                tag.value.toLowerCase().contains(tagQuery) ||
                draft.tags.included.contains(tag.key) ||
                draft.tags.excluded.contains(tag.key),
          )
          .map((tag) => (name: tag.key, category: tag.value)),
    );
    return ExpansionTile(
      key: const PageStorageKey('library-tag-filters'),
      tilePadding: EdgeInsets.zero,
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: Text(context.t('Tags')),
      children: [
        TextField(
          key: const PageStorageKey('library-tag-search'),
          decoration: InputDecoration(
            hintText: context.t('Search tags'),
            prefixIcon: const Icon(Icons.search_rounded),
            isDense: true,
          ),
          onChanged: (value) =>
              setState(() => tagQuery = value.trim().toLowerCase()),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (groups.isEmpty) Text(context.t('No tags found')),
        for (final group in groups.entries)
          ExpansionTile(
            key: PageStorageKey((
              'library-tag-category',
              group.key,
              tagQuery.isNotEmpty,
            )),
            tilePadding: EdgeInsets.zero,
            initiallyExpanded:
                tagQuery.isNotEmpty ||
                group.value.any(
                  (tag) =>
                      draft.tags.included.contains(tag.name) ||
                      draft.tags.excluded.contains(tag.name),
                ),
            title: Text(context.t(displayAniListTagCategory(group.key))),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              IncludeExcludeFilterGroup<String>(
                options: [
                  for (final tag in group.value)
                    (value: tag.name, label: tag.name),
                ],
                included: draft.tags.included,
                excluded: draft.tags.excluded,
                onChanged: (included, excluded) => setState(() {
                  draft.tags.included
                    ..clear()
                    ..addAll(included);
                  draft.tags.excluded
                    ..clear()
                    ..addAll(excluded);
                }),
              ),
            ],
          ),
      ],
    );
  }

  Widget _minimum(String label, double score, ValueChanged<double> onChanged) {
    final value = score <= 0 ? context.t('Any') : scoreLabel(context, score);
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                context.t(label),
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            Text(value),
          ],
        ),
        Slider(
          value: score,
          max: 10,
          divisions: 20,
          label: value,
          onChanged: (value) => setState(() => onChanged(value)),
        ),
      ],
    );
  }

  Widget _toggle(String label, bool? value, ValueChanged<bool?> onChanged) =>
      IncludeExcludeFilterChip(
        label: context.t(label),
        state: switch (value) {
          true => IncludeExcludeState.included,
          false => IncludeExcludeState.excluded,
          null => IncludeExcludeState.neutral,
        },
        onInclude: () => setState(() => onChanged(true)),
        onExclude: () => setState(() => onChanged(false)),
        onClear: () => setState(() => onChanged(null)),
      );

  late final statuses = titles.map((t) => t.entry?.status).nonNulls.toSet();
  late final genres = (titles.expand((t) => t.item.genres).toSet().toList()
    ..sort());
  late final formats = titles.map((t) => t.format).nonNulls.toSet().toList()
    ..sort();
  late final sources =
      titles.map((t) => t.source).where((s) => s.isNotEmpty).toSet().toList()
        ..sort(
          (a, b) =>
              humanizeAniListSource(a).compareTo(humanizeAniListSource(b)),
        );
  late final mediaStatuses =
      titles
          .map((t) => t.mediaStatus)
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
  late final years =
      titles.map((t) => t.item.year).where((year) => year > 0).toSet().toList()
        ..sort((a, b) => b.compareTo(a));
  late final countries =
      titles
          .map((t) => t.item.externalIds['anilist_country'])
          .nonNulls
          .toSet()
          .toList()
        ..sort((a, b) => mediaCountryLabel(a).compareTo(mediaCountryLabel(b)));
  late final hasScores =
      statuses.isNotEmpty || titles.any((title) => title.score != null);
  late final flags = [
    for (final flag in LibraryFlag.values)
      if (switch (flag) {
        LibraryFlag.airingSoon => !widget.manga,
        LibraryFlag.behind => !widget.manga && statuses.isNotEmpty,
        LibraryFlag.unscored => hasScores,
        _ => statuses.isNotEmpty,
      })
        flag,
  ];

  @override
  Widget build(BuildContext context) {
    final palette = AppThemeExtension.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: .75,
        minChildSize: .3,
        maxChildSize: .95,
        builder: (context, controller) => SafeArea(
          top: false,
          child: Column(
            children: [
              const SizedBox(height: AppSpacing.sm),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: palette.textMutedColor,
                  borderRadius: AppRadius.all(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.md,
                  AppSpacing.xs,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.t('Filters'),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => draft = LibraryFilters()),
                      child: Text(context.t('Clear all')),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, draft),
                      child: Text(context.t('Apply')),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  controller: controller,
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    AppSpacing.sm,
                    AppSpacing.lg,
                    AppSpacing.xl,
                  ),
                  children: [
                    if (statuses.length > 1 || draft.statuses.count > 0)
                      _group(
                        'List status',
                        draft.statuses,
                        libraryStatusOrder.where(statuses.contains),
                        display: (status) =>
                            status.labelFor(manga: widget.manga),
                      ),
                    _group('Media status', draft.mediaStatuses, mediaStatuses),
                    _group(
                      'Format',
                      draft.formats,
                      formats,
                      display: mediaFormatLabel,
                    ),
                    _group(
                      'Source',
                      draft.sources,
                      sources,
                      display: humanizeAniListSource,
                    ),
                    _group('Genre', draft.genres, genres),
                    _group(
                      'Progress and metadata',
                      draft.flags,
                      flags,
                      display: (flag) => flag.label,
                    ),
                    Text(
                      context.t('Age and licensing'),
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Wrap(
                      spacing: AppSpacing.sm,
                      children: [
                        _toggle(
                          'Adult',
                          draft.adultFilter,
                          (value) => draft.adultFilter = value,
                        ),
                        _toggle(
                          'Licensed',
                          draft.licensedFilter,
                          (value) => draft.licensedFilter = value,
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.md),
                    if (hasScores || draft.minScore > 0)
                      _minimum(
                        'Minimum score',
                        draft.minScore,
                        (value) => draft.minScore = value,
                      ),
                    if (widget.profile) ...[
                      _minimum(
                        'Minimum rating',
                        draft.minRating,
                        (value) => draft.minRating = value,
                      ),
                      _group(
                        'Release year',
                        draft.years,
                        years,
                        collapse: years.length > 12,
                      ),
                      _group(
                        'Country of Origin',
                        draft.countries,
                        countries,
                        display: mediaCountryLabel,
                      ),
                    ],
                    if (allTags.isNotEmpty) _tagControls(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Map<String, List<({String category, String name})>> _groupAniListTags(
  Iterable<({String category, String name})> tags,
) {
  final Map<String, List<({String category, String name})>> grouped =
      <String, List<({String category, String name})>>{};
  for (final ({String category, String name}) tag in tags) {
    final String category = tag.category.trim().isEmpty
        ? 'Other'
        : tag.category.trim();
    grouped.putIfAbsent(category, () => <({String category, String name})>[]);
    grouped[category]!.add(tag);
  }
  for (final List<({String category, String name})> group in grouped.values) {
    group.sort(compareAniListTags);
  }
  return Map<String, List<({String category, String name})>>.fromEntries(
    grouped.entries.toList()..sort(
      (
        MapEntry<String, List<({String category, String name})>> a,
        MapEntry<String, List<({String category, String name})>> b,
      ) => compareAniListTagCategories(a.key, b.key),
    ),
  );
}

class LibraryActionButton extends StatelessWidget {
  const LibraryActionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final AppThemeExtension palette = AppThemeExtension.of(context);
    return IconButton(
      style: IconButton.styleFrom(
        backgroundColor: active
            ? cs.primaryContainer
            : palette.surfaceSoftColor,
        foregroundColor: active
            ? cs.onPrimaryContainer
            : palette.textSecondaryColor,
        side: BorderSide(
          color: active ? Colors.transparent : palette.borderColor,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.all(AppRadius.md),
        ),
      ),
      tooltip: tooltip,
      icon: Icon(icon, size: 20),
      onPressed: onTap,
    );
  }
}
