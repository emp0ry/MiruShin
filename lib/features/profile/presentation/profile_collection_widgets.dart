part of 'profile_page.dart';

class _ProfileCollectionHeading extends StatelessWidget {
  const _ProfileCollectionHeading({
    required this.title,
    required this.backRoute,
    this.trailing,
  });

  final String title;
  final String backRoute;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      PageBackButton(onPressed: () => goBackOrGo(context, backRoute)),
      const SizedBox(width: AppSpacing.sm),
      Expanded(child: PageHeading(context.t(title))),
      ?trailing,
    ],
  );
}

class _ProfileCollectionChips<T> extends StatelessWidget {
  const _ProfileCollectionChips({
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  final List<({T value, String label})> options;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      spacing: AppSpacing.sm,
      children: [
        for (final option in options)
          ChoiceChip(
            label: Text(option.label),
            selected: option.value == selected,
            showCheckmark: false,
            onSelected: (_) => onSelected(option.value),
          ),
      ],
    ),
  );
}

class _ProfileCollectionGrid extends StatelessWidget {
  const _ProfileCollectionGrid({
    required this.items,
    this.showMediaFacts = true,
    this.placeholderIcon = Icons.image_outlined,
    super.key,
  });

  final List<MediaItem> items;
  final bool showMediaFacts;
  final IconData placeholderIcon;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) => SliverGrid.builder(
      gridDelegate: MediaPosterCard.gridDelegateFor(
        context,
        constraints.crossAxisExtent,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return MediaPosterCard(
          key: ValueKey(item.id),
          item: item,
          showMediaFacts: showMediaFacts,
          placeholderIcon: placeholderIcon,
          onTap: () =>
              context.push(AppRoutes.mediaDetailsPath(item.id), extra: item),
        );
      },
    ),
  );
}

class _ProfileMediaPreferences {
  String query = '';
  _ProfileMediaFilters filters = const _ProfileMediaFilters();
  _ProfileMediaSort sort = _ProfileMediaSort.sourceOrder;
  _ProfileMediaDirection? direction;

  void changeSort(Object value) {
    switch (value) {
      case final _ProfileMediaSort selected:
        if (selected != sort) direction = null;
        sort = selected;
      case final _ProfileMediaDirection selected:
        direction = selected;
    }
  }

  bool get isRefining =>
      query.trim().isNotEmpty ||
      filters.isActive ||
      sort != _ProfileMediaSort.sourceOrder;
}

enum _ProfileMediaSort {
  sourceOrder('Default'),
  title('Title'),
  releaseDate('Release date'),
  averageScore('Average score'),
  personalScore('Personal score'),
  popularity('Popularity');

  const _ProfileMediaSort(this.label);
  final String label;

  _ProfileMediaDirection get defaultDirection => this == title
      ? _ProfileMediaDirection.ascending
      : _ProfileMediaDirection.descending;
}

enum _ProfileMediaDirection {
  ascending('Ascending'),
  descending('Descending');

  const _ProfileMediaDirection(this.label);
  final String label;
}

class _ProfileCollectionProgress extends StatelessWidget {
  const _ProfileCollectionProgress();

  @override
  Widget build(BuildContext context) => const Center(
    child: Padding(
      padding: EdgeInsets.all(AppSpacing.lg),
      child: SizedBox.square(
        dimension: 24,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    ),
  );
}

class _ProfileCollectionToolbar extends StatelessWidget {
  const _ProfileCollectionToolbar({
    required this.search,
    required this.filtersActive,
    required this.onFilters,
    required this.sort,
    required this.direction,
    required this.availableSorts,
    required this.onSort,
    this.selector,
    this.sourceOrderLabel = 'Default',
  });

  final Widget? selector;
  final String sourceOrderLabel;
  final Widget search;
  final bool filtersActive;
  final VoidCallback? onFilters;
  final _ProfileMediaSort sort;
  final _ProfileMediaDirection direction;
  final List<_ProfileMediaSort> availableSorts;
  final ValueChanged<Object> onSort;

  @override
  Widget build(BuildContext context) {
    final sortLabel = context.t('Sort by');
    final controls = Row(
      children: [
        Expanded(child: search),
        if (onFilters != null) ...[
          const SizedBox(width: AppSpacing.xs),
          if (filtersActive)
            IconButton.filledTonal(
              tooltip: context.t('Filters (active)'),
              onPressed: onFilters,
              icon: const Icon(Icons.filter_alt_rounded, size: 20),
            )
          else
            IconButton(
              tooltip: context.t('Filters'),
              onPressed: onFilters,
              icon: const Icon(Icons.filter_alt_outlined, size: 20),
            ),
        ],
        const SizedBox(width: AppSpacing.xs),
        PopupMenuButton<Object>(
          tooltip: sortLabel,
          icon: Icon(
            Icons.sort_rounded,
            size: 20,
            color: sort == _ProfileMediaSort.sourceOrder
                ? null
                : Theme.of(context).colorScheme.primary,
          ),
          onSelected: onSort,
          itemBuilder: (context) => [
            for (final option in availableSorts)
              CheckedPopupMenuItem(
                value: option,
                checked: sort == option,
                child: Text(
                  context.t(
                    option == _ProfileMediaSort.sourceOrder
                        ? sourceOrderLabel
                        : option.label,
                  ),
                ),
              ),
            if (sort != _ProfileMediaSort.sourceOrder) ...[
              const PopupMenuDivider(),
              for (final order in _ProfileMediaDirection.values)
                CheckedPopupMenuItem(
                  value: order,
                  checked: direction == order,
                  child: Text(context.t(order.label)),
                ),
            ],
          ],
        ),
      ],
    );
    final selector = this.selector;
    if (selector == null) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: controls,
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth >= 840
          ? Row(
              children: [
                Expanded(child: selector),
                const SizedBox(width: AppSpacing.lg),
                SizedBox(width: 360, child: controls),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                selector,
                const SizedBox(height: AppSpacing.sm),
                controls,
              ],
            ),
    );
  }
}

enum _ProfileMediaFacet {
  genre('Genres'),
  year('Release year'),
  format('Format'),
  status('Status'),
  country('Country of Origin');

  const _ProfileMediaFacet(this.label);
  final String label;

  Iterable<String> valuesFor(MediaItem item) sync* {
    final value = switch (this) {
      genre => null,
      year => item.year > 0 ? item.year.toString() : null,
      format => item.externalIds['anilist_format'],
      status => humanReadableMediaStatus(item.statusLabel),
      country => item.externalIds['anilist_country'],
    };
    if (this == genre) {
      yield* item.genres.where((genre) => genre.trim().isNotEmpty);
    } else if (value != null && value.trim().isNotEmpty) {
      yield value;
    }
  }

  String localizedValue(BuildContext context, String value) => switch (this) {
    year => NumberFormat(
      '0',
      Localizations.localeOf(context).toString(),
    ).format(int.parse(value)),
    format => context.t(mediaFormatLabel(value)),
    country => context.t(mediaCountryLabel(value)),
    _ => context.t(value),
  };
}

typedef _ProfileMediaFilterSelection = ({
  Set<String> included,
  Set<String> excluded,
});

class _ProfileMediaFilters {
  const _ProfileMediaFilters({this.facets = const {}, this.minimumScore = 0});

  final Map<_ProfileMediaFacet, _ProfileMediaFilterSelection> facets;
  final double minimumScore;

  bool get isActive => facets.isNotEmpty || minimumScore > 0;

  bool accepts(MediaItem item) =>
      item.rating >= minimumScore &&
      facets.entries.every((filter) {
        final values = filter.key.valuesFor(item);
        final (:included, :excluded) = filter.value;
        return (included.isEmpty || values.any(included.contains)) &&
            !values.any(excluded.contains);
      });
}

bool _hasFilterMetadata(MediaItem item) =>
    item.rating > 0 ||
    _ProfileMediaFacet.values.any((facet) => facet.valuesFor(item).isNotEmpty);

Future<_ProfileMediaFilters?> _showProfileMediaFilters(
  BuildContext context, {
  required _ProfileMediaFilters initial,
  required Future<List<MediaItem>> choices,
}) {
  final panel = _ProfileMediaFilterPanel(initial: initial, choices: choices);
  if (MediaQuery.sizeOf(context).width < 600) {
    return showModalBottomSheet<_ProfileMediaFilters>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => panel,
    );
  }
  return showDialog<_ProfileMediaFilters>(
    context: context,
    builder: (_) => Dialog(child: panel),
  );
}

class _ProfileMediaFilterPanel extends StatefulWidget {
  const _ProfileMediaFilterPanel({
    required this.initial,
    required this.choices,
  });

  final _ProfileMediaFilters initial;
  final Future<List<MediaItem>> choices;

  @override
  State<_ProfileMediaFilterPanel> createState() =>
      _ProfileMediaFilterPanelState();
}

class _ProfileMediaFilterPanelState extends State<_ProfileMediaFilterPanel> {
  late final _facets = Map<_ProfileMediaFacet, _ProfileMediaFilterSelection>.of(
    widget.initial.facets,
  );
  late double _minimumScore = widget.initial.minimumScore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).toString();
    return SizedBox(
      width: 510,
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .78,
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.t('Filters'),
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    TextButton(
                      onPressed: _facets.isEmpty && _minimumScore == 0
                          ? null
                          : () => setState(() {
                              _facets.clear();
                              _minimumScore = 0;
                            }),
                      child: Text(context.t('Reset')),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                Flexible(
                  child: FutureBuilder<List<MediaItem>>(
                    future: widget.choices,
                    builder: (context, snapshot) {
                      if (!snapshot.hasData) {
                        return const _ProfileCollectionProgress();
                      }
                      final items = snapshot.data!;
                      return SingleChildScrollView(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: AppSpacing.sm,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final facet in _ProfileMediaFacet.values)
                                if (_optionsFor(context, facet, items)
                                    case final options when options.isNotEmpty)
                                  _ProfileMediaFilterGroup(
                                    facet: facet,
                                    options: options,
                                    selection: _facets[facet],
                                    onChanged: (included, excluded) =>
                                        setState(() {
                                          if (included.isEmpty &&
                                              excluded.isEmpty) {
                                            _facets.remove(facet);
                                          } else {
                                            _facets[facet] = (
                                              included: included,
                                              excluded: excluded,
                                            );
                                          }
                                        }),
                                  ),
                              if (_minimumScore > 0 ||
                                  items.any((item) => item.rating > 0)) ...[
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.xs,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          context.t('Minimum rating'),
                                        ),
                                      ),
                                      Text(
                                        _minimumScore == 0
                                            ? context.t('Any')
                                            : NumberFormat(
                                                '0.#',
                                                locale,
                                              ).format(_minimumScore),
                                      ),
                                    ],
                                  ),
                                ),
                                Slider(
                                  value: _minimumScore,
                                  max: 10,
                                  divisions: 20,
                                  onChanged: (value) =>
                                      setState(() => _minimumScore = value),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(
                      context,
                      _ProfileMediaFilters(
                        facets: Map.unmodifiable(_facets),
                        minimumScore: _minimumScore,
                      ),
                    ),
                    child: Text(context.t('Apply')),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<String> _optionsFor(
    BuildContext context,
    _ProfileMediaFacet facet,
    List<MediaItem> items,
  ) {
    final options = {
      for (final item in items) ...facet.valuesFor(item),
      if (_facets[facet] case final selection?) ...{
        ...selection.included,
        ...selection.excluded,
      },
    }.toList();
    options.sort(
      facet == _ProfileMediaFacet.year
          ? (a, b) => int.parse(b).compareTo(int.parse(a))
          : (a, b) => facet
                .localizedValue(context, a)
                .compareTo(facet.localizedValue(context, b)),
    );
    return options;
  }
}

class _ProfileMediaFilterGroup extends StatelessWidget {
  const _ProfileMediaFilterGroup({
    required this.facet,
    required this.options,
    required this.selection,
    required this.onChanged,
  });

  final _ProfileMediaFacet facet;
  final List<String> options;
  final _ProfileMediaFilterSelection? selection;
  final void Function(Set<String>, Set<String>) onChanged;

  @override
  Widget build(BuildContext context) {
    final title = context.t(facet.label);
    final chips = IncludeExcludeFilterGroup<String>(
      options: [
        for (final value in options)
          (value: value, label: facet.localizedValue(context, value)),
      ],
      included: selection?.included ?? const {},
      excluded: selection?.excluded ?? const {},
      runSpacing: AppSpacing.xs,
      onChanged: onChanged,
    );
    if (facet == _ProfileMediaFacet.year && options.length > 12) {
      return ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: AppSpacing.md),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        initiallyExpanded: selection != null,
        title: CatalogFilterSectionHeader(title),
        children: [chips],
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [CatalogFilterSectionHeader(title), chips],
      ),
    );
  }
}

List<_ProfileMediaSort> _availableProfileMediaSorts(
  List<MediaItem> items, {
  bool media = true,
  bool hasMore = false,
  bool includePersonalScore = false,
}) => [
  _ProfileMediaSort.sourceOrder,
  _ProfileMediaSort.title,
  if (media)
    for (final sort in _ProfileMediaSort.values.skip(2))
      if ((includePersonalScore || sort != _ProfileMediaSort.personalScore) &&
          (hasMore ||
              items.any((item) => _profileMediaSortKey(item, sort) != null)))
        sort,
];

Comparable<dynamic>? _profileMediaSortKey(
  MediaItem item,
  _ProfileMediaSort sort,
) => switch (sort) {
  _ProfileMediaSort.sourceOrder => null,
  _ProfileMediaSort.title => item.title.toLowerCase(),
  _ProfileMediaSort.releaseDate =>
    item.externalIds['anilist_start_date'] ??
        (item.year > 0 ? item.year.toString() : null),
  _ProfileMediaSort.averageScore => item.rating > 0 ? item.rating : null,
  _ProfileMediaSort.personalScore => int.tryParse(
    item.externalIds[aniListFavouritePersonalScoreKey] ?? '',
  ),
  _ProfileMediaSort.popularity => int.tryParse(
    item.externalIds['anilist_popularity'] ?? '',
  ),
};

List<MediaItem> _profileMediaResults(
  List<MediaItem> items,
  _ProfileMediaPreferences preferences,
) {
  final terms = preferences.query.toLowerCase().trim().split(RegExp(r'\s+'));
  final result = <(int, MediaItem)>[
    for (final (index, item) in items.indexed)
      if (preferences.filters.accepts(item) &&
          (terms.first.isEmpty || _matchesProfileMediaSearch(item, terms)))
        (index, item),
  ];
  final sort = preferences.sort;
  if (sort != _ProfileMediaSort.sourceOrder) {
    final ascending =
        (preferences.direction ?? sort.defaultDirection) ==
        _ProfileMediaDirection.ascending;
    result.sort((a, b) {
      final left = _profileMediaSortKey(a.$2, sort);
      final right = _profileMediaSortKey(b.$2, sort);
      if (left == null) return right == null ? a.$1.compareTo(b.$1) : 1;
      if (right == null) return -1;
      final order = left.compareTo(right);
      return order == 0 ? a.$1.compareTo(b.$1) : (ascending ? order : -order);
    });
  }
  return [for (final entry in result) entry.$2];
}

bool _matchesProfileMediaSearch(MediaItem item, List<String> terms) {
  return [item.title, item.originalTitle, ...item.aliases].any((title) {
    final normalized = title.toLowerCase();
    return terms.every(normalized.contains);
  });
}
