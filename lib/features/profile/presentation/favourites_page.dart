part of 'profile_page.dart';

class ProfileFavouritesPage extends ConsumerWidget {
  const ProfileFavouritesPage({this.userId, this.initialCategory, super.key});

  final int? userId;
  final String? initialCategory;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final viewerId = ref.watch(aniListViewerIdProvider);
    if (viewerId == null) {
      return const _SignedOutProfilePage(title: 'Favourites');
    }
    final target = userId ?? viewerId;
    return _FavouritesView(
      key: ValueKey((target, viewerId, initialCategory)),
      userId: target,
      own: target == viewerId,
      initialCategory: AniListFavouriteKind.values
          .where((kind) => kind.name == initialCategory)
          .firstOrNull,
    );
  }
}

final _favouritesPreferencesProvider =
    Provider.family<_FavouritePreferences, int>(
      (ref, viewerId) => _FavouritePreferences(),
    );

class _FavouritePreferences {
  AniListFavouriteKind? kind;
  final Map<AniListFavouriteKind, _FavouriteCategoryPreferences> categories =
      {};

  _FavouriteCategoryPreferences forKind(AniListFavouriteKind kind) =>
      categories.putIfAbsent(kind, _FavouriteCategoryPreferences.new);
}

class _FavouriteCategoryPreferences {
  String query = '';
  _FavouriteFilters filters = const _FavouriteFilters();
  _FavouriteSort sort = _FavouriteSort.favouriteOrder;
  _FavouriteDirection? direction;

  bool get isRefining =>
      query.trim().isNotEmpty ||
      filters.isActive ||
      sort != _FavouriteSort.favouriteOrder;
}

enum _FavouriteSort {
  favouriteOrder('Favourite order'),
  title('Title'),
  releaseDate('Release date'),
  averageScore('Average score'),
  personalScore('Personal score'),
  popularity('Popularity');

  const _FavouriteSort(this.label);
  final String label;

  _FavouriteDirection get defaultDirection => this == title
      ? _FavouriteDirection.ascending
      : _FavouriteDirection.descending;
}

enum _FavouriteDirection {
  ascending('Ascending'),
  descending('Descending');

  const _FavouriteDirection(this.label);
  final String label;
}

extension on AniListFavouriteKind {
  bool get isMedia =>
      this == AniListFavouriteKind.anime || this == AniListFavouriteKind.manga;

  IconData get placeholderIcon => switch (this) {
    AniListFavouriteKind.characters ||
    AniListFavouriteKind.staff => Icons.person_outline_rounded,
    AniListFavouriteKind.studios => Icons.apartment_rounded,
    _ => Icons.image_outlined,
  };
}

class _FavouriteCollection {
  _FavouriteCollection({Map<String, MediaItem>? previous})
    : items = {...?previous};

  final Map<String, MediaItem> items;
  int page = 0;
  bool hasMore = true;
  bool failed = false;
  Future<void>? pending;
}

class _FavouritesView extends ConsumerStatefulWidget {
  const _FavouritesView({
    required this.userId,
    required this.own,
    this.initialCategory,
    super.key,
  });

  final int userId;
  final bool own;
  final AniListFavouriteKind? initialCategory;

  @override
  ConsumerState<_FavouritesView> createState() => _FavouritesViewState();
}

class _FavouritesViewState extends ConsumerState<_FavouritesView> {
  late final _FavouritePreferences _preferences = ref.read(
    _favouritesPreferencesProvider(widget.userId),
  );
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Favourites search');
  final _scroll = ScrollController();
  final Map<AniListFavouriteKind, _FavouriteCollection> _collections = {
    for (final kind in AniListFavouriteKind.values)
      kind: _FavouriteCollection(),
  };
  AniListFavouriteKind? _shownKind;
  bool _refreshing = true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    if (widget.initialCategory != null) {
      _preferences.kind = widget.initialCategory;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() {
      _refreshing = true;
      for (final kind in AniListFavouriteKind.values) {
        _collections[kind] = _FavouriteCollection(
          previous: _collections[kind]!.items,
        );
      }
    });
    final collections = _collections.values.toList();
    await Future.wait(AniListFavouriteKind.values.map(_loadPage));
    if (!mounted || !identical(collections.first, _collections.values.first)) {
      return;
    }
    setState(() => _refreshing = false);
    _updateVisibleCategory();
  }

  Future<void> _loadPage(AniListFavouriteKind kind) {
    final collection = _collections[kind]!;
    if (!collection.hasMore) return Future<void>.value();
    return collection.pending ??= Future<void>.microtask(() async {
      if (!mounted || !identical(_collections[kind], collection)) return;
      await _fetchPage(kind, collection);
    });
  }

  Future<void> _fetchPage(
    AniListFavouriteKind kind,
    _FavouriteCollection collection,
  ) async {
    setState(() => collection.failed = false);
    try {
      final page = await ref
          .read(aniListProfileClientProvider)
          .fetchFavouritePage(
            userId: widget.userId,
            kind: kind,
            page: collection.page + 1,
          );
      if (!mounted || !identical(_collections[kind], collection)) return;
      if (collection.page == 0) collection.items.clear();
      for (final item in page.items) {
        collection.items[item.id] = item;
      }
      collection.page++;
      collection.hasMore = page.hasNextPage && page.items.isNotEmpty;
    } catch (_) {
      if (mounted && identical(_collections[kind], collection)) {
        collection.failed = true;
      }
    } finally {
      collection.pending = null;
      if (mounted && identical(_collections[kind], collection)) setState(() {});
    }
  }

  List<MediaItem> _itemsFor(
    AniListFavouriteKind kind,
    Map<String, bool> local,
    Map<String, MediaItem> additions,
  ) {
    final items = _collections[kind]!.items;
    if (!kind.isMedia) return items.values.toList(growable: false);
    final remoteIds = additions.isEmpty
        ? const <int?>{}
        : items.values.map(aniListMediaIdOf).toSet();
    return [
      for (final item in items.values)
        if (_localFavourite(item, local) != false) item,
      for (final item in additions.values)
        if (isAniListMangaItem(item) == (kind == AniListFavouriteKind.manga) &&
            !remoteIds.contains(aniListMediaIdOf(item)) &&
            _localFavourite(item, local) != false)
          item,
    ];
  }

  bool? _localFavourite(MediaItem item, Map<String, bool> local) =>
      localFavoriteFor(
        local,
        MediaIdentity.fromExternalIds(item.externalIds, mediaId: item.id),
      );

  Map<AniListFavouriteKind, List<MediaItem>> _visibleCategories(
    Map<String, bool> local,
    Map<String, MediaItem> additions,
  ) {
    return {
      for (final kind in AniListFavouriteKind.values)
        if (_itemsFor(kind, local, additions) case final items
            when items.isNotEmpty)
          kind: items,
    };
  }

  AniListFavouriteKind? _selectedKind(
    Map<AniListFavouriteKind, List<MediaItem>> visible,
  ) => visible.containsKey(_preferences.kind)
      ? _preferences.kind
      : visible.keys.firstOrNull;

  void _updateVisibleCategory() {
    final local = widget.own
        ? ref.read(anilistFavoriteProvider)
        : const <String, bool>{};
    final additions = widget.own
        ? ref.read(aniListRecentlyFavouritedItemsProvider)
        : const <String, MediaItem>{};
    final visible = _visibleCategories(local, additions);
    final selected = _selectedKind(visible);
    if (_shownKind != selected) {
      _shownKind = selected;
      _search.text = selected == null
          ? ''
          : _preferences.forKind(selected).query;
    }
    for (final kind in AniListFavouriteKind.values) {
      final collection = _collections[kind]!;
      if (collection.page > 0 &&
          !visible.containsKey(kind) &&
          collection.hasMore) {
        // The last visible entry may have been removed while later pages exist.
        unawaited(_loadUntilVisible(kind, collection));
      }
    }
    if (selected != null && _preferences.forKind(selected).isRefining) {
      unawaited(_completeCategory(selected));
    }
  }

  Future<void> _loadUntilVisible(
    AniListFavouriteKind kind,
    _FavouriteCollection collection,
  ) async {
    while (mounted &&
        identical(_collections[kind], collection) &&
        collection.hasMore &&
        !collection.failed &&
        _itemsFor(
          kind,
          ref.read(anilistFavoriteProvider),
          ref.read(aniListRecentlyFavouritedItemsProvider),
        ).isEmpty) {
      await _loadPage(kind);
    }
    if (mounted && identical(_collections[kind], collection)) {
      _updateSearchAfterLoading();
    }
  }

  void _updateSearchAfterLoading() {
    final selected = _selectedKind(
      _visibleCategories(
        ref.read(anilistFavoriteProvider),
        ref.read(aniListRecentlyFavouritedItemsProvider),
      ),
    );
    if (selected == _shownKind) return;
    _shownKind = selected;
    _search.text = selected == null ? '' : _preferences.forKind(selected).query;
    if (selected != null && _preferences.forKind(selected).isRefining) {
      unawaited(_completeCategory(selected));
    }
  }

  void _select(AniListFavouriteKind kind) {
    setState(() => _preferences.kind = kind);
    _updateVisibleCategory();
  }

  void _onScroll() {
    final kind = _shownKind;
    if (kind == null ||
        !_scroll.hasClients ||
        _scroll.position.extentAfter > 350) {
      return;
    }
    if (!_collections[kind]!.failed) unawaited(_loadPage(kind));
  }

  Future<void> _completeCategory(
    AniListFavouriteKind kind, {
    bool forFilters = false,
  }) async {
    final collection = _collections[kind]!;
    while (mounted &&
        _shownKind == kind &&
        identical(_collections[kind], collection) &&
        collection.hasMore &&
        !collection.failed &&
        (forFilters || _preferences.forKind(kind).isRefining)) {
      await _loadPage(kind);
    }
  }

  void _updateQuery(AniListFavouriteKind kind, String value) {
    setState(() => _preferences.forKind(kind).query = value);
    if (value.trim().isNotEmpty) unawaited(_completeCategory(kind));
  }

  Future<void> _openFilters(AniListFavouriteKind kind) async {
    final preferences = _preferences.forKind(kind);
    final choices = _completeCategory(kind, forFilters: true).then((_) {
      if (!mounted) return const <MediaItem>[];
      return _itemsFor(
        kind,
        ref.read(anilistFavoriteProvider),
        ref.read(aniListRecentlyFavouritedItemsProvider),
      );
    });
    final sheet = _FavouriteFilterPanel(
      initial: preferences.filters,
      choices: choices,
    );
    final route = MediaQuery.sizeOf(context).width < 600
        ? showModalBottomSheet<_FavouriteFilters>(
            context: context,
            useSafeArea: true,
            isScrollControlled: true,
            showDragHandle: true,
            builder: (_) => sheet,
          )
        : showDialog<_FavouriteFilters>(
            context: context,
            builder: (_) => Dialog(child: sheet),
          );
    final result = await route;
    if (result == null || !mounted) return;
    setState(() => preferences.filters = result);
    if (result.isActive) unawaited(_completeCategory(kind));
  }

  void _changeSort(AniListFavouriteKind kind, Object value) {
    final preferences = _preferences.forKind(kind);
    setState(() {
      switch (value) {
        case final _FavouriteSort sort:
          if (sort != preferences.sort) preferences.direction = null;
          preferences.sort = sort;
        case final _FavouriteDirection direction:
          preferences.direction = direction;
      }
    });
    if (preferences.isRefining) unawaited(_completeCategory(kind));
  }

  @override
  Widget build(BuildContext context) {
    final local = widget.own
        ? ref.watch(anilistFavoriteProvider)
        : const <String, bool>{};
    final additions = widget.own
        ? ref.watch(aniListRecentlyFavouritedItemsProvider)
        : const <String, MediaItem>{};
    if (widget.own) {
      ref.listen(anilistFavoriteProvider, (_, _) => _scheduleSelectionUpdate());
      ref.listen(
        aniListRecentlyFavouritedItemsProvider,
        (_, _) => _scheduleSelectionUpdate(),
      );
    }
    ref.listen(aniListProfileClientProvider, (_, _) {
      unawaited(
        Future<void>.microtask(() async {
          if (mounted) await _refresh();
        }),
      );
    });
    final visible = _visibleCategories(local, additions);
    final kind = _selectedKind(visible);
    final collection = kind == null ? null : _collections[kind]!;
    final preferences = kind == null ? null : _preferences.forKind(kind);
    final items = kind == null ? const <MediaItem>[] : visible[kind]!;
    final results = preferences == null
        ? items
        : _favouriteResults(items, preferences);
    final anyFailure = _collections.values.any(
      (collection) => collection.failed,
    );
    final findingCategories =
        _refreshing ||
        _collections.values.any((collection) => collection.pending != null);
    final canFilter =
        kind?.isMedia == true &&
        (preferences!.filters.isActive ||
            collection!.hasMore ||
            items.any(_hasFilterMetadata));

    return AdaptivePage(
      child: RefreshIndicator(
        onRefresh: _refresh,
        child: CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          clipBehavior: Clip.none,
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      PageBackButton(
                        onPressed: () => goBackOrGo(
                          context,
                          widget.own
                              ? AppRoutes.profile
                              : AppRoutes.profileUserPath(widget.userId),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(child: PageHeading(context.t('Favourites'))),
                      IconButton(
                        onPressed: _refreshing ? null : _refresh,
                        tooltip: context.t('Refresh'),
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    ],
                  ),
                  if (kind != null) ...[
                    const SizedBox(height: AppSpacing.md),
                    _FavouriteToolbar(
                      categories: visible.keys.toList(growable: false),
                      kind: kind,
                      onCategory: _select,
                      search: CatalogSearchField(
                        controller: _search,
                        focusNode: _searchFocus,
                        compact: true,
                        onChanged: (value) => _updateQuery(kind, value),
                      ),
                      filtersActive: preferences!.filters.isActive,
                      onFilters: canFilter
                          ? () => unawaited(_openFilters(kind))
                          : null,
                      sort: preferences.sort,
                      direction:
                          preferences.direction ??
                          preferences.sort.defaultDirection,
                      availableSorts:
                          _availableSorts(
                                kind,
                                items,
                                hasMore: collection!.hasMore,
                              )
                              .where(
                                (option) =>
                                    widget.own ||
                                    option != _FavouriteSort.personalScore,
                              )
                              .toList(),
                      onSort: (sort) => _changeSort(kind, sort),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.lg),
                ],
              ),
            ),
            if (kind == null)
              SliverToBoxAdapter(
                child: findingCategories
                    ? const _FavouriteProgress()
                    : anyFailure
                    ? NeutralPlaceholder(
                        title: 'Could not load favourites',
                        message: 'Try again to load your AniList favourites.',
                        action: TextButton(
                          onPressed: _refresh,
                          child: Text(context.t('Retry')),
                        ),
                      )
                    : const NeutralPlaceholder(
                        title: 'No favourites yet',
                        message:
                            'Favourites you add on MiruShin or AniList will appear here.',
                        icon: Icons.favorite_border_rounded,
                      ),
              )
            else ...[
              if (results.isNotEmpty)
                SliverLayoutBuilder(
                  builder: (context, constraints) => SliverGrid(
                    key: const ValueKey('favourites-grid'),
                    gridDelegate: MediaPosterCard.gridDelegateFor(
                      context,
                      constraints.crossAxisExtent,
                    ),
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final item = results[index];
                      return MediaPosterCard(
                        key: ValueKey(item.id),
                        item: item,
                        showMediaFacts: kind.isMedia,
                        placeholderIcon: kind.placeholderIcon,
                        onTap: () => context.push(
                          AppRoutes.mediaDetailsPath(item.id),
                          extra: item,
                        ),
                      );
                    }, childCount: results.length),
                  ),
                )
              else if (!collection!.hasMore)
                SliverToBoxAdapter(
                  child: NeutralPlaceholder(
                    title: 'No matching favourites',
                    message: 'Try a different title or change your filters.',
                    icon: Icons.manage_search_rounded,
                    action: TextButton(
                      onPressed: () {
                        _search.clear();
                        setState(() {
                          preferences!.query = '';
                          preferences.filters = const _FavouriteFilters();
                        });
                      },
                      child: Text(context.t('Clear search and filters')),
                    ),
                  ),
                ),
              if (collection!.pending != null ||
                  (collection.hasMore &&
                      !collection.failed &&
                      preferences!.isRefining))
                const SliverToBoxAdapter(child: _FavouriteProgress())
              else if (collection.failed || anyFailure)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.md,
                    ),
                    child: Center(
                      child: TextButton.icon(
                        onPressed: collection.failed
                            ? () async {
                                await _loadPage(kind);
                                if (mounted) _updateVisibleCategory();
                              }
                            : _refresh,
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: Text(context.t('Retry loading favourites')),
                      ),
                    ),
                  ),
                )
              else if (collection.hasMore)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.md,
                    ),
                    child: Center(
                      child: OutlinedButton(
                        onPressed: () => unawaited(_loadPage(kind)),
                        child: Text(context.t('Load more')),
                      ),
                    ),
                  ),
                ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xl)),
          ],
        ),
      ),
    );
  }

  void _scheduleSelectionUpdate() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateVisibleCategory();
    });
  }
}

class _FavouriteProgress extends StatelessWidget {
  const _FavouriteProgress();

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

class _FavouriteToolbar extends StatelessWidget {
  const _FavouriteToolbar({
    required this.categories,
    required this.kind,
    required this.onCategory,
    required this.search,
    required this.filtersActive,
    required this.onFilters,
    required this.sort,
    required this.direction,
    required this.availableSorts,
    required this.onSort,
  });

  final List<AniListFavouriteKind> categories;
  final AniListFavouriteKind kind;
  final ValueChanged<AniListFavouriteKind> onCategory;
  final Widget search;
  final bool filtersActive;
  final VoidCallback? onFilters;
  final _FavouriteSort sort;
  final _FavouriteDirection direction;
  final List<_FavouriteSort> availableSorts;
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
            color: sort == _FavouriteSort.favouriteOrder
                ? null
                : Theme.of(context).colorScheme.primary,
          ),
          onSelected: onSort,
          itemBuilder: (context) => [
            for (final option in availableSorts)
              CheckedPopupMenuItem(
                value: option,
                checked: sort == option,
                child: Text(context.t(option.label)),
              ),
            if (sort != _FavouriteSort.favouriteOrder) ...[
              const PopupMenuDivider(),
              for (final order in _FavouriteDirection.values)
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
    if (categories.length == 1) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: controls,
        ),
      );
    }
    final selector = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final category in categories) ...[
            ChoiceChip(
              label: Text(context.t(category.label)),
              selected: category == kind,
              showCheckmark: false,
              onSelected: (_) => onCategory(category),
            ),
            if (category != categories.last)
              const SizedBox(width: AppSpacing.sm),
          ],
        ],
      ),
    );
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

enum _FavouriteFacet {
  genre('Genres'),
  year('Release year'),
  format('Format'),
  status('Status'),
  country('Country of Origin');

  const _FavouriteFacet(this.label);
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

typedef _FavouriteFilterSelection = ({
  Set<String> included,
  Set<String> excluded,
});

class _FavouriteFilters {
  const _FavouriteFilters({this.facets = const {}, this.minimumScore = 0});

  final Map<_FavouriteFacet, _FavouriteFilterSelection> facets;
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
    _FavouriteFacet.values.any((facet) => facet.valuesFor(item).isNotEmpty);

class _FavouriteFilterPanel extends StatefulWidget {
  const _FavouriteFilterPanel({required this.initial, required this.choices});

  final _FavouriteFilters initial;
  final Future<List<MediaItem>> choices;

  @override
  State<_FavouriteFilterPanel> createState() => _FavouriteFilterPanelState();
}

class _FavouriteFilterPanelState extends State<_FavouriteFilterPanel> {
  late final _facets = Map<_FavouriteFacet, _FavouriteFilterSelection>.of(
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
                      if (!snapshot.hasData) return const _FavouriteProgress();
                      final items = snapshot.data!;
                      return SingleChildScrollView(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: AppSpacing.sm,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final facet in _FavouriteFacet.values)
                                if (_optionsFor(context, facet, items)
                                    case final options when options.isNotEmpty)
                                  _FavouriteFilterGroup(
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
                      _FavouriteFilters(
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
    _FavouriteFacet facet,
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
      facet == _FavouriteFacet.year
          ? (a, b) => int.parse(b).compareTo(int.parse(a))
          : (a, b) => facet
                .localizedValue(context, a)
                .compareTo(facet.localizedValue(context, b)),
    );
    return options;
  }
}

class _FavouriteFilterGroup extends StatelessWidget {
  const _FavouriteFilterGroup({
    required this.facet,
    required this.options,
    required this.selection,
    required this.onChanged,
  });

  final _FavouriteFacet facet;
  final List<String> options;
  final _FavouriteFilterSelection? selection;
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
    if (facet == _FavouriteFacet.year && options.length > 12) {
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

List<_FavouriteSort> _availableSorts(
  AniListFavouriteKind kind,
  List<MediaItem> items, {
  required bool hasMore,
}) => [
  _FavouriteSort.favouriteOrder,
  _FavouriteSort.title,
  if (kind.isMedia)
    for (final sort in _FavouriteSort.values.skip(2))
      if (hasMore || items.any((item) => _sortKey(item, sort) != null)) sort,
];

Comparable<dynamic>? _sortKey(MediaItem item, _FavouriteSort sort) =>
    switch (sort) {
      _FavouriteSort.favouriteOrder => null,
      _FavouriteSort.title => item.title.toLowerCase(),
      _FavouriteSort.releaseDate =>
        item.externalIds['anilist_start_date'] ??
            (item.year > 0 ? item.year.toString() : null),
      _FavouriteSort.averageScore => item.rating > 0 ? item.rating : null,
      _FavouriteSort.personalScore => int.tryParse(
        item.externalIds[aniListFavouritePersonalScoreKey] ?? '',
      ),
      _FavouriteSort.popularity => int.tryParse(
        item.externalIds['anilist_popularity'] ?? '',
      ),
    };

List<MediaItem> _favouriteResults(
  List<MediaItem> items,
  _FavouriteCategoryPreferences preferences,
) {
  final terms = preferences.query.toLowerCase().trim().split(RegExp(r'\s+'));
  final result = <(int, MediaItem)>[
    for (final (index, item) in items.indexed)
      if (preferences.filters.accepts(item) &&
          (terms.first.isEmpty || _matchesFavouriteSearch(item, terms)))
        (index, item),
  ];
  final sort = preferences.sort;
  if (sort != _FavouriteSort.favouriteOrder) {
    final ascending =
        (preferences.direction ?? sort.defaultDirection) ==
        _FavouriteDirection.ascending;
    result.sort((a, b) {
      final left = _sortKey(a.$2, sort);
      final right = _sortKey(b.$2, sort);
      if (left == null) return right == null ? a.$1.compareTo(b.$1) : 1;
      if (right == null) return -1;
      final order = left.compareTo(right);
      return order == 0 ? a.$1.compareTo(b.$1) : (ascending ? order : -order);
    });
  }
  return [for (final entry in result) entry.$2];
}

bool _matchesFavouriteSearch(MediaItem item, List<String> terms) {
  return [item.title, item.originalTitle, ...item.aliases].any((title) {
    final normalized = title.toLowerCase();
    return terms.every(normalized.contains);
  });
}
