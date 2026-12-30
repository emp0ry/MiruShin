part of 'discovery_page.dart';

/// A snapshot of Discovery's filters. The option lists can be reused, but
/// edits in the picker must never change the results underneath it.
class DiscoveryRandomFilters {
  const DiscoveryRandomFilters._(
    this.scope,
    this._aniList,
    this._tmdb,
    this._options,
  );

  final String scope;
  final _AniListDiscoveryFilter _aniList;
  final _TmdbDiscoveryFilter _tmdb;
  final _DiscoveryFilterOptions _options;
}

class DiscoveryRandomPage extends ConsumerStatefulWidget {
  const DiscoveryRandomPage({
    super.key,
    this.initialType,
    this.initialManga = false,
    this.initialFilters,
  });

  final MediaType? initialType;
  final bool initialManga;
  final DiscoveryRandomFilters? initialFilters;

  @override
  ConsumerState<DiscoveryRandomPage> createState() =>
      _DiscoveryRandomPageState();
}

class _DiscoveryRandomPageState extends ConsumerState<DiscoveryRandomPage> {
  late _AniListDiscoveryKind _kind = widget.initialManga
      ? _AniListDiscoveryKind.manga
      : _AniListDiscoveryKind.anime;
  late MediaType? _type = widget.initialType == MediaType.manga
      ? null
      : widget.initialType;
  var _options = _DiscoveryFilterOptions();
  var _aniList = const _AniListDiscoveryFilter();
  var _tmdb = const _TmdbDiscoveryFilter();
  String? _scope;

  final _random = Random();
  final _remaining = <MediaItem>[];
  final _seen = <String>{};
  final _pages = <int>[];
  String _sort = 'POPULARITY_DESC';
  CatalogRequestContext? _request;
  int _generation = 0;
  bool _busy = false;
  String? _error;

  bool get _exhausted =>
      _pages.isEmpty && _remaining.isEmpty && _seen.isNotEmpty;

  // The scheduler also observes requests from the details page.
  bool _coolingDown() {
    if (ref.read(aniListSchedulerProvider).catalogRetryAt == null) return false;
    ref.invalidate(aniListDetailsRetrySecondsProvider);
    return true;
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  void _reset() {
    _generation++;
    _request?.cancel();
    _request = null;
    _busy = false;
    _error = null;
    _remaining.clear();
    _seen.clear();
    _pages.clear();
  }

  void _change(VoidCallback update) {
    setState(() {
      _reset();
      update();
    });
  }

  Future<void> _editFilters(bool animeCatalog) async {
    final scope = _scope;
    if (animeCatalog) {
      final filter = await _options.pickAniList(
        context,
        ref.read(aniListProfileClientProvider),
        _aniList,
        _kind,
      );
      if (mounted && scope == _scope && filter != null && filter != _aniList) {
        _change(() => _aniList = filter);
      }
    } else {
      final filter = await _options.pickTmdb(context, _tmdb, _type);
      if (mounted && scope == _scope && filter != null && filter != _tmdb) {
        _change(() => _tmdb = filter);
      }
    }
  }

  // A broad search can start far beyond the first few popular titles.
  // For narrow filters start on page one to avoid probing empty pages.
  void _preparePages(bool animeCatalog) {
    final filtered = animeCatalog ? _aniList.hasAnyFilter : _tmdb.hasAnyFilter;
    const sorts = [
      'POPULARITY_DESC',
      'SCORE_DESC',
      'TRENDING_DESC',
      'FAVOURITES_DESC',
    ];
    _sort = sorts[_random.nextInt(sorts.length)];
    // AniList permits 5,000 entries at 50 per page.
    for (var page = animeCatalog ? 100 : 500; page > 0; page--) {
      _pages.add(page);
    }
    if (!filtered) _pages.shuffle(_random);
  }

  Future<void> _loadBatch(bool animeCatalog) async {
    final client = animeCatalog ? ref.read(aniListProfileClientProvider) : null;
    final tmdb = animeCatalog ? null : ref.read(tmdbProviderProvider);
    if (client == null && tmdb == null) {
      _error = 'Configure a metadata source in Settings to browse content.';
      return;
    }
    _request?.cancel();
    final request = _request = CatalogRequestContext();
    final page = _pages.last;
    final items = await request.run(
      () => client != null
          ? _aniList
                .copyWith(isAdult: false)
                .fetchPage(
                  client,
                  kind: _kind,
                  sort: _sort,
                  page: page,
                  pageSize: 50,
                )
          : _tmdb.fetchPage(
              tmdb!,
              filter: 'Popular',
              type: _type,
              page: page,
              includeAdult: false,
            ),
    );
    if (!mounted || request != _request) return;
    _pages.removeLast();
    // Visibility filtering can remove an entire page even when more follow.
    final last = animeCatalog
        ? (request.providerCount ?? items.length) < 50
        : items.isEmpty;
    if (last) {
      _pages.removeWhere((value) => value > page);
    }
    final policy = ref.read(metadataContentPolicyProvider);
    final ids = <String>{};
    _remaining.addAll(
      items.where(
        (item) =>
            policy.allowsRecommendation(item) &&
            !_seen.contains(item.id) &&
            ids.add(item.id),
      ),
    );
    _remaining.shuffle(_random);
  }

  Future<void> _roll(bool animeCatalog) async {
    if (_busy || ModalRoute.isCurrentOf(context) != true) return;
    if (animeCatalog && _coolingDown()) return;
    if (_exhausted) _reset();
    final generation = _generation;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_remaining.isEmpty) {
        if (_pages.isEmpty) _preparePages(animeCatalog);
        await _loadBatch(animeCatalog);
        if (!mounted || generation != _generation || _error != null) return;
        if (animeCatalog && _coolingDown()) return;
        // A sparse catalogue may not extend to a randomly chosen page.
        if (_remaining.isEmpty && _pages.remove(1)) {
          _pages.add(1);
          await _loadBatch(animeCatalog);
        }
      }
      if (!mounted ||
          generation != _generation ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      if (animeCatalog && _coolingDown()) return;
      if (_remaining.isEmpty) {
        _error = 'No matches in this batch. Try again or change your filters.';
        return;
      }
      final item = _remaining.removeLast();
      _seen.add(item.id);
      // Browser Back restores the route without completing the push future.
      // Guard double taps through this frame, not the whole details visit.
      unawaited(
        context.push<void>(AppRoutes.mediaDetailsPath(item.id), extra: item),
      );
      await WidgetsBinding.instance.endOfFrame;
    } on CatalogRequestCancelled {
      return;
    } catch (_) {
      if (mounted &&
          generation == _generation &&
          !(animeCatalog && _coolingDown())) {
        _error = 'Could not load search results. Please try again.';
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(catalogModeProvider);
    final scope = _discoverySettingsKey(ref, ref.watch(settingsProvider), mode);
    if (_scope != scope) {
      final seed = _scope == null && widget.initialFilters?.scope == scope
          ? widget.initialFilters
          : null;
      _scope = scope;
      _reset();
      _options = seed?._options ?? _DiscoveryFilterOptions();
      _aniList = seed?._aniList ?? const _AniListDiscoveryFilter();
      _tmdb = seed?._tmdb ?? const _TmdbDiscoveryFilter();
    }
    final animeCatalog = mode == CatalogMode.anilist;
    final from = animeCatalog ? _aniList.yearFrom : _tmdb.yearFrom;
    final to = animeCatalog ? _aniList.yearTo : _tmdb.yearTo;
    final filtered = animeCatalog ? _aniList.hasAnyFilter : _tmdb.hasAnyFilter;
    final invalid = from != null && to != null && from > to;
    final wait = animeCatalog
        ? ref.watch(aniListDetailsRetrySecondsProvider)
        : 0;
    final incompatible = animeCatalog && _aniList.isAdult == true;
    final message = incompatible
        ? context.t('Remove the 18+ filter to pick a random title.')
        : invalid
        ? context.t('The start year must not be later than the end year.')
        : wait > 0
        ? context.tf('AniList is busy. Try again in {seconds}s.', {
            'seconds': wait,
          })
        : _exhausted
        ? context.t(
            'You’ve seen all matches. Change filters or roll again to start over.',
          )
        : _error == null
        ? null
        : context.t(_error!);
    final theme = Theme.of(context);
    final page = AdaptivePage(
      maxWidth: 540,
      child: ListView(
        padding: const EdgeInsets.only(bottom: AppSpacing.xl),
        children: [
          Row(
            children: [
              PageBackButton(
                onPressed: () => goBackOrGo(context, AppRoutes.discovery),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(child: PageHeading(context.t('Random title'))),
            ],
          ),
          const SizedBox(height: AppSpacing.xl),
          _TypeTabs(
            mode: mode,
            selectedType: _type,
            selectedAniListKind: _kind,
            titlesOnly: true,
            onTypeChanged: (type) {
              if (type == _type) return;
              _change(() {
                _type = type;
                _tmdb = const _TmdbDiscoveryFilter();
              });
            },
            onAniListKindChanged: (kind) {
              if (_kind == kind) return;
              _change(() {
                _kind = kind;
                _aniList = const _AniListDiscoveryFilter();
              });
            },
          ),
          const SizedBox(height: AppSpacing.lg),
          _DiscoveryYearRange(
            animeCatalog: animeCatalog,
            from: from,
            to: to,
            onFrom: (value) {
              if (value == from) return;
              _change(() {
                if (animeCatalog) {
                  _aniList = _aniList.copyWith(yearFrom: value);
                } else {
                  _tmdb = _tmdb.copyWith(yearFrom: value);
                }
              });
            },
            onTo: (value) {
              if (value == to) return;
              _change(() {
                if (animeCatalog) {
                  _aniList = _aniList.copyWith(yearTo: value);
                } else {
                  _tmdb = _tmdb.copyWith(yearTo: value);
                }
              });
            },
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('random-filters'),
                onPressed: _busy ? null : () => _editFilters(animeCatalog),
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: Text(
                  context.t(filtered ? 'Filters (active)' : 'Filters'),
                ),
              ),
              if (filtered)
                TextButton(
                  onPressed: () => _change(() {
                    _aniList = const _AniListDiscoveryFilter();
                    _tmdb = const _TmdbDiscoveryFilter();
                  }),
                  child: Text(context.t('Reset')),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xl),
          FilledButton(
            key: const ValueKey('random-roll'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(156),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
              ),
            ),
            onPressed: _busy || invalid || incompatible || wait > 0
                ? null
                : () => _roll(animeCatalog),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_busy)
                  const SizedBox.square(
                    dimension: 44,
                    child: CircularProgressIndicator(),
                  )
                else
                  const Icon(Icons.casino_rounded, size: 60),
                const SizedBox(height: AppSpacing.sm),
                Text(context.t(_seen.isEmpty ? 'Roll the dice' : 'Roll again')),
              ],
            ),
          ),
          if (message != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.lg),
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
            ),
        ],
      ),
    );
    return TvPlatform.isAndroidTv ? TvDirectionalFocus(child: page) : page;
  }
}
