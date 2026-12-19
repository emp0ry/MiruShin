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
        if (CatalogEntity.fromPoster(item) case final entity?
            when !showMediaFacts) {
          return CatalogEntityCard(entity, key: ValueKey(item.id));
        }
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
  LibraryFilters filters = LibraryFilters();
  LibrarySort? sort;

  bool get isRefining =>
      query.trim().isNotEmpty || filters.count > 0 || sort != null;
  bool get needsEntry => filters.needsEntry || sort?.needsEntry == true;

  List<MediaItem> results(Iterable<LibraryTitle> items) {
    final terms = query.toLowerCase().trim().split(RegExp(r'\s+'));
    final filtered = items.where(
      (title) =>
          filters.accepts(title) &&
          (terms.first.isEmpty ||
              _matchesProfileMediaSearch(title.item, terms)),
    );
    return [for (final title in sort?.sorted(filtered) ?? filtered) title.item];
  }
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
    required this.actions,
    this.selector,
  });

  final Widget? selector;
  final Widget search;
  final LibraryCollectionActions actions;

  @override
  Widget build(BuildContext context) {
    final controls = Row(
      children: [
        Expanded(child: search),
        const SizedBox(width: AppSpacing.sm),
        actions,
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

bool _matchesProfileMediaSearch(MediaItem item, List<String> terms) {
  return [item.title, item.originalTitle, ...item.aliases].any((title) {
    final normalized = title.toLowerCase();
    return terms.every(normalized.contains);
  });
}
