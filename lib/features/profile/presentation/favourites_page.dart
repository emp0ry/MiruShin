part of 'profile_page.dart';

class ProfileFavouritesPage extends ConsumerWidget {
  const ProfileFavouritesPage({this.userId, this.initialCategory, super.key});

  final int? userId;
  final String? initialCategory;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final viewerId = ref.watch(aniListViewerIdProvider);
    if (viewerId == null) {
      return const _SignedOutProfilePage(title: 'Favourites');
    }
    final target = userId ?? viewerId;
    return _FavouritesView(
      key: ValueKey((
        target,
        viewerId,
        initialCategory,
        policy.adultEligible,
        policy.allowsAniListAdult,
      )),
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
  final Map<AniListFavouriteKind, _ProfileMediaPreferences> categories = {};

  _ProfileMediaPreferences forKind(AniListFavouriteKind kind) =>
      categories.putIfAbsent(kind, _ProfileMediaPreferences.new);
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
    final policy = ref.read(metadataContentPolicyProvider);
    if (!kind.isMedia) return items.values.toList(growable: false);
    final remoteIds = additions.isEmpty
        ? const <int?>{}
        : items.values.map(aniListMediaIdOf).toSet();
    return [
      for (final item in items.values)
        if (policy.allowsMedia(item) && _localFavourite(item, local) != false)
          item,
      for (final item in additions.values)
        if (policy.allowsMedia(item) &&
            isAniListMangaItem(item) == (kind == AniListFavouriteKind.manga) &&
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
    final result = await _showProfileMediaFilters(
      context,
      initial: preferences.filters,
      choices: choices,
    );
    if (result == null || !mounted) return;
    setState(() => preferences.filters = result);
    if (result.isActive) unawaited(_completeCategory(kind));
  }

  void _changeSort(AniListFavouriteKind kind, Object value) {
    final preferences = _preferences.forKind(kind);
    setState(() => preferences.changeSort(value));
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
        : _profileMediaResults(items, preferences);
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
                  _ProfileCollectionHeading(
                    title: 'Favourites',
                    backRoute: widget.own
                        ? AppRoutes.profile
                        : AppRoutes.profileUserPath(widget.userId),
                  ),
                  if (kind != null) ...[
                    const SizedBox(height: AppSpacing.md),
                    _ProfileCollectionToolbar(
                      selector: visible.length > 1
                          ? _ProfileCollectionChips(
                              options: [
                                for (final category in visible.keys)
                                  (
                                    value: category,
                                    label: context.t(category.label),
                                  ),
                              ],
                              selected: kind,
                              onSelected: _select,
                            )
                          : null,
                      sourceOrderLabel: 'Favourite order',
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
                      availableSorts: _availableProfileMediaSorts(
                        items,
                        media: kind.isMedia,
                        hasMore: collection!.hasMore,
                        includePersonalScore: widget.own,
                      ),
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
                    ? const _ProfileCollectionProgress()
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
                _ProfileCollectionGrid(
                  key: const ValueKey('favourites-grid'),
                  items: results,
                  showMediaFacts: kind.isMedia,
                  placeholderIcon: kind.placeholderIcon,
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
                          preferences.filters = const _ProfileMediaFilters();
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
                const SliverToBoxAdapter(child: _ProfileCollectionProgress())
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
