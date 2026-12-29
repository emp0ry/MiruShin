part of 'profile_page.dart';

class ProfileFavouritesPage extends ConsumerWidget {
  const ProfileFavouritesPage({this.userId, this.initialCategory, super.key});

  final int? userId;
  final String? initialCategory;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final viewerId = ref.watch(aniListViewerIdProvider);
    if (viewerId == null && userId == null) {
      return const _SignedOutProfilePage(title: 'Favourites');
    }
    final target = userId ?? viewerId!;
    return _FavouritesView(
      key: ValueKey((
        target,
        viewerId,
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
  Future<void>? pendingEntries;
  Map<int, AniListAnimeListEntry>? entries;
  bool entriesFailed = false;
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
  late final AniListFavouriteKind? _defaultKind;
  AniListFavouriteKind? _requestedKind;
  AniListFavouriteKind? _shownKind;
  bool _refreshing = true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _defaultKind = _preferences.kind;
    _requestedKind = _preferences.kind = widget.initialCategory ?? _defaultKind;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
  }

  @override
  void didUpdateWidget(_FavouritesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialCategory == widget.initialCategory) return;
    final kind = widget.initialCategory ?? _defaultKind;
    if (kind == _requestedKind) return;
    _requestedKind = _preferences.kind = kind;
    _scheduleSelectionUpdate();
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

  List<MediaItem> _currentItems(AniListFavouriteKind kind) => _itemsFor(
    kind,
    widget.own ? ref.read(anilistFavoriteProvider) : const {},
    widget.own ? ref.read(aniListRecentlyFavouritedItemsProvider) : const {},
  );

  Iterable<LibraryTitle> _titles(
    AniListFavouriteKind kind,
    List<MediaItem> items,
  ) sync* {
    final entries = _collections[kind]!.entries;
    for (final item in items) {
      final score = widget.own
          ? int.tryParse(
              item.externalIds[aniListFavouritePersonalScoreKey] ?? '',
            )
          : null;
      yield LibraryTitle(
        item,
        entry: entries?[aniListMediaIdOf(item)],
        favouriteScore: score == null ? null : score / 10,
      );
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
  ) => visible.containsKey(_requestedKind)
      ? _requestedKind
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
        _currentItems(kind).isEmpty) {
      await _loadPage(kind);
    }
    if (mounted && identical(_collections[kind], collection)) {
      _updateSearchAfterLoading();
    }
  }

  void _updateSearchAfterLoading() {
    final selected = _selectedKind(
      _visibleCategories(
        widget.own ? ref.read(anilistFavoriteProvider) : const {},
        widget.own
            ? ref.read(aniListRecentlyFavouritedItemsProvider)
            : const {},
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
    setState(() => _requestedKind = _preferences.kind = kind);
    _updateVisibleCategory();
    updatePageQuery(context, {'category': kind.name});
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

  // The mediaListEntry on an AniList favourite belongs to the viewer.
  // Only join progress from the target profile, and only when it is needed.
  Future<void> _loadEntries(
    AniListFavouriteKind kind,
    _FavouriteCollection collection,
  ) async {
    try {
      final entries = await ref
          .read(aniListProfileClientProvider)
          .fetchFavouriteListEntries(
            userId: widget.userId,
            anime: kind == AniListFavouriteKind.anime,
          );
      if (!mounted || !identical(_collections[kind], collection)) return;
      collection.entries = {
        for (final entry in entries)
          if ((widget.own || !entry.private) &&
              aniListMediaIdOf(entry.mediaItem) != null)
            aniListMediaIdOf(entry.mediaItem)!: entry,
      };
    } catch (_) {
      collection.entriesFailed = true;
    } finally {
      collection.pendingEntries = null;
      if (mounted && identical(_collections[kind], collection)) setState(() {});
    }
  }

  Future<void> _completeCategory(
    AniListFavouriteKind kind, {
    bool forFilters = false,
  }) async {
    final collection = _collections[kind]!;
    final preferences = _preferences.forKind(kind);
    if (kind.isMedia &&
        (forFilters || preferences.needsEntry) &&
        collection.entries == null &&
        !collection.entriesFailed) {
      collection.pendingEntries ??= _loadEntries(kind, collection);
    }
    while (mounted &&
        _shownKind == kind &&
        identical(_collections[kind], collection) &&
        collection.hasMore &&
        !collection.failed &&
        (forFilters || _preferences.forKind(kind).isRefining)) {
      await _loadPage(kind);
    }
    await collection.pendingEntries;
  }

  void _updateQuery(AniListFavouriteKind kind, String value) {
    setState(() => _preferences.forKind(kind).query = value);
    if (value.trim().isNotEmpty) unawaited(_completeCategory(kind));
  }

  Future<void> _openFilters(AniListFavouriteKind kind) async {
    final preferences = _preferences.forKind(kind);
    final choices = _completeCategory(kind, forFilters: true).then((_) {
      if (!mounted) return const <LibraryTitle>[];
      return _titles(kind, _currentItems(kind)).toList();
    });
    final result = await showLibraryFilters(
      context,
      initial: preferences.filters,
      choices: choices,
      profile: true,
      manga: kind == AniListFavouriteKind.manga,
    );
    if (result == null || !mounted) return;
    setState(() => preferences.filters = result);
    if (preferences.isRefining) unawaited(_completeCategory(kind));
  }

  void _changeSort(AniListFavouriteKind kind, LibrarySort? value) {
    final preferences = _preferences.forKind(kind);
    setState(() => preferences.sort = value);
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
      ref.listen(entityWritesProvider, (previous, current) {
        if (previous == null) return;
        for (final key in previous.difference(current)) {
          final kind = switch (key.kind) {
            EntityKind.character => AniListFavouriteKind.characters,
            EntityKind.staff => AniListFavouriteKind.staff,
            EntityKind.studio => AniListFavouriteKind.studios,
          };
          final old = _collections[kind]!;
          _collections[kind] = _FavouriteCollection(previous: old.items);
          unawaited(
            _loadPage(kind).then((_) {
              if (mounted) _updateVisibleCategory();
            }),
          );
        }
      });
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
    final results = kind == null
        ? items
        : preferences!.results(_titles(kind, items));
    final waitingForEntries =
        preferences?.needsEntry == true && collection?.pendingEntries != null;
    final anyFailure = _collections.values.any(
      (collection) => collection.failed,
    );
    final findingCategories =
        _refreshing ||
        _collections.values.any((collection) => collection.pending != null);
    return AdaptivePage(
      child: PageRefreshIndicator(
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
                      search: CatalogSearchField(
                        controller: _search,
                        focusNode: _searchFocus,
                        compact: true,
                        onChanged: (value) => _updateQuery(kind, value),
                      ),
                      actions: LibraryCollectionActions(
                        orderLabel: 'Favourite order',
                        media: kind.isMedia,
                        manga: kind == AniListFavouriteKind.manga,
                        sort: preferences!.sort,
                        onSorted: (value) => _changeSort(kind, value),
                        filters: preferences.filters,
                        onFilter: () => _openFilters(kind),
                      ),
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
              else if (!collection!.hasMore &&
                  !waitingForEntries &&
                  !collection.entriesFailed)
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
                          preferences.filters = LibraryFilters();
                        });
                      },
                      child: Text(context.t('Clear search and filters')),
                    ),
                  ),
                ),
              if (waitingForEntries ||
                  collection!.pending != null ||
                  (collection.hasMore &&
                      !collection.failed &&
                      preferences!.isRefining))
                const SliverToBoxAdapter(child: _ProfileCollectionProgress())
              else if (collection.failed ||
                  collection.entriesFailed ||
                  anyFailure)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.md,
                    ),
                    child: Center(
                      child: TextButton.icon(
                        onPressed: collection.entriesFailed
                            ? () async {
                                setState(
                                  () => collection.entriesFailed = false,
                                );
                                await _completeCategory(kind, forFilters: true);
                              }
                            : collection.failed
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
