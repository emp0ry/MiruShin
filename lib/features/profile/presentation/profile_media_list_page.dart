part of 'profile_page.dart';

typedef _PublicListFolder = ({String name, AniListListStatus? status});

class ProfileMediaListPage extends ConsumerStatefulWidget {
  const ProfileMediaListPage({
    required this.userId,
    required this.anime,
    super.key,
  });

  final int userId;
  final bool anime;

  @override
  ConsumerState<ProfileMediaListPage> createState() =>
      _ProfileMediaListPageState();
}

class _ProfileMediaListPageState extends ConsumerState<ProfileMediaListPage> {
  final _preferences = _ProfileMediaPreferences();
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Profile library search');
  _PublicListFolder? _folder;

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _openFilters(List<MediaItem> items) async {
    final filters = await _showProfileMediaFilters(
      context,
      initial: _preferences.filters,
      choices: Future.value(items),
    );
    if (mounted && filters != null) {
      setState(() => _preferences.filters = filters);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = aniListPublicMediaListProvider((
      userId: widget.userId,
      anime: widget.anime,
    ));
    final list = ref.watch(provider);

    Future<void> refresh() => ref
        .refresh(provider.future)
        .then<void>((_) {}, onError: (Object _, StackTrace _) {});

    return AdaptivePage(
      child: RefreshIndicator(
        onRefresh: refresh,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          clipBehavior: Clip.none,
          slivers: [
            SliverToBoxAdapter(
              child: _ProfileCollectionHeading(
                title: widget.anime ? 'Anime List' : 'Manga List',
                backRoute: AppRoutes.profileUserPath(widget.userId),
                trailing: IconButton(
                  onPressed: list.isLoading ? null : refresh,
                  tooltip: context.t('Refresh'),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
            ...list.when(
              loading: () => [
                const SliverToBoxAdapter(child: _ProfileCollectionProgress()),
              ],
              error: (_, _) => [
                SliverToBoxAdapter(
                  child: _ProfileRetry(
                    label: 'Could not load the list',
                    onRetry: refresh,
                  ),
                ),
              ],
              data: _listSlivers,
            ),
            const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xl)),
          ],
        ),
      ),
    );
  }

  List<Widget> _listSlivers(List<AniListAnimeListFolder> data) {
    final folders = <_PublicListFolder, List<MediaItem>>{};
    final all = <String, MediaItem>{};
    for (final folder in data) {
      final items = [
        for (final entry in folder.entries)
          if (!entry.private) entry.mediaItem,
      ];
      if (items.isEmpty) continue;
      folders[(name: folder.name, status: folder.status)] = items;
      for (final item in items) {
        all[item.id] = item;
      }
    }
    if (all.isEmpty) {
      return [
        const SliverToBoxAdapter(
          child: NeutralPlaceholder(
            title: 'No public titles',
            message: 'This list has no publicly visible entries.',
            icon: Icons.video_library_outlined,
          ),
        ),
      ];
    }

    final current = folders.containsKey(_folder) ? _folder : null;
    final allItems = all.values.toList(growable: false);
    final items = folders[current] ?? allItems;
    final results = _profileMediaResults(items, _preferences);
    final number = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toString(),
    );

    return [
      SliverToBoxAdapter(
        child: _ProfileCollectionToolbar(
          selector: _ProfileCollectionChips<_PublicListFolder?>(
            options: [
              (value: null, label: context.t('All')),
              for (final MapEntry(key: folder, value: items) in folders.entries)
                (
                  value: folder,
                  label:
                      '${folder.status == null ? folder.name : context.t(folder.status!.label)} · ${number.format(items.length)}',
                ),
            ],
            selected: current,
            onSelected: (folder) => setState(() => _folder = folder),
          ),
          search: CatalogSearchField(
            controller: _search,
            focusNode: _searchFocus,
            compact: true,
            onChanged: (value) => setState(() => _preferences.query = value),
          ),
          filtersActive: _preferences.filters.isActive,
          onFilters:
              _preferences.filters.isActive || allItems.any(_hasFilterMetadata)
              ? () => unawaited(_openFilters(allItems))
              : null,
          sort: _preferences.sort,
          direction:
              _preferences.direction ?? _preferences.sort.defaultDirection,
          availableSorts: _availableProfileMediaSorts(allItems),
          onSort: (value) => setState(() => _preferences.changeSort(value)),
        ),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.lg)),
      if (results.isNotEmpty)
        _ProfileCollectionGrid(items: results)
      else
        SliverToBoxAdapter(
          child: NeutralPlaceholder(
            title: 'No results',
            message: 'Try a different title or change your filters.',
            icon: Icons.manage_search_rounded,
            action: TextButton(
              onPressed: () {
                _search.clear();
                setState(() {
                  _preferences.query = '';
                  _preferences.filters = const _ProfileMediaFilters();
                });
              },
              child: Text(context.t('Clear search and filters')),
            ),
          ),
        ),
    ];
  }
}
