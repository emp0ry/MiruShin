import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SliverConstraints;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/deep_links/mirushin_deep_link_service.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/content/catalog_text.dart';
import '../../../core/network/catalog_request_context.dart';
import '../../../core/platform/private_qa.dart';
import '../../../core/platform/tv_platform.dart';
import '../../../core/utils/mirushin_web_opener.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/catalog_search_field.dart';
import '../../../core/widgets/include_exclude_filter_chip.dart';
import '../../../core/widgets/media_poster_card.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/page_heading.dart';
import '../../../core/widgets/tv_directional_focus.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/media_item.dart';
import '../../../shared/utils/title_search.dart';
import '../../addons/presentation/addon_catalog_shelf.dart';
import '../../catalog/application/catalog_library.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../catalog/application/catalog_repository.dart';
import '../../catalog/presentation/catalog_offline_banner.dart';
import '../../library/application/canonical_library_repository.dart'
    show libraryWorkspaceScopeProvider;
import '../../media_details/presentation/catalog_entity_card.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../metadata/data/tmdb_metadata_provider.dart';
import '../../profile/application/anilist_profile_provider.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/data/anilist_api_client.dart';
import '../../tracking/domain/anilist_connections.dart';
import '../../tracking/presentation/anilist_entry_editor.dart';

enum _AniListDiscoveryKind {
  anime('Anime', 'anime'),
  manga('Manga', 'manga'),
  characters('Characters', 'characters', EntityKind.character),
  staff('Staff', 'staff', EntityKind.staff),
  studios('Studios', 'studios', EntityKind.studio);

  const _AniListDiscoveryKind(this.label, this.key, [this.entity]);
  final EntityKind? entity;
  final String label;
  final String key;
}

class _AniListDiscoveryFilter {
  const _AniListDiscoveryFilter({
    this.formatIn = const <String>[],
    this.formatNotIn = const <String>[],
    this.statusIn = const <String>[],
    this.statusNotIn = const <String>[],
    this.sourceIn = const <String>[],
    this.sourceNotIn = const <String>[],
    this.season,
    this.yearFrom,
    this.yearTo,
    this.countryOfOrigin,
    this.genreIn = const <String>[],
    this.genreNotIn = const <String>[],
    this.tagIn = const <String>[],
    this.tagNotIn = const <String>[],
    this.isAdult,
    this.isLicensed,
    this.onList,
  });

  final List<String> formatIn;
  final List<String> formatNotIn;
  final List<String> statusIn;
  final List<String> statusNotIn;
  final List<String> sourceIn;
  final List<String> sourceNotIn;
  final String? season;
  final int? yearFrom;
  final int? yearTo;
  final String? countryOfOrigin;
  final List<String> genreIn;
  final List<String> genreNotIn;
  final List<String> tagIn;
  final List<String> tagNotIn;
  final bool? isAdult;
  final bool? isLicensed;
  final bool? onList;

  bool get hasAnyFilter =>
      formatIn.isNotEmpty ||
      formatNotIn.isNotEmpty ||
      statusIn.isNotEmpty ||
      statusNotIn.isNotEmpty ||
      sourceIn.isNotEmpty ||
      sourceNotIn.isNotEmpty ||
      season != null ||
      yearFrom != null ||
      yearTo != null ||
      countryOfOrigin != null ||
      genreIn.isNotEmpty ||
      genreNotIn.isNotEmpty ||
      tagIn.isNotEmpty ||
      tagNotIn.isNotEmpty ||
      isAdult != null ||
      isLicensed != null ||
      onList != null;

  _AniListDiscoveryFilter copyWith({
    List<String>? formatIn,
    List<String>? formatNotIn,
    List<String>? statusIn,
    List<String>? statusNotIn,
    List<String>? sourceIn,
    List<String>? sourceNotIn,
    Object? season = _sentinel,
    Object? yearFrom = _sentinel,
    Object? yearTo = _sentinel,
    Object? countryOfOrigin = _sentinel,
    List<String>? genreIn,
    List<String>? genreNotIn,
    List<String>? tagIn,
    List<String>? tagNotIn,
    Object? isAdult = _sentinel,
    Object? isLicensed = _sentinel,
    Object? onList = _sentinel,
  }) {
    return _AniListDiscoveryFilter(
      formatIn: formatIn ?? this.formatIn,
      formatNotIn: formatNotIn ?? this.formatNotIn,
      statusIn: statusIn ?? this.statusIn,
      statusNotIn: statusNotIn ?? this.statusNotIn,
      sourceIn: sourceIn ?? this.sourceIn,
      sourceNotIn: sourceNotIn ?? this.sourceNotIn,
      season: season == _sentinel ? this.season : season as String?,
      yearFrom: yearFrom == _sentinel ? this.yearFrom : yearFrom as int?,
      yearTo: yearTo == _sentinel ? this.yearTo : yearTo as int?,
      countryOfOrigin: countryOfOrigin == _sentinel
          ? this.countryOfOrigin
          : countryOfOrigin as String?,
      genreIn: genreIn ?? this.genreIn,
      genreNotIn: genreNotIn ?? this.genreNotIn,
      tagIn: tagIn ?? this.tagIn,
      tagNotIn: tagNotIn ?? this.tagNotIn,
      isAdult: isAdult == _sentinel ? this.isAdult : isAdult as bool?,
      isLicensed: isLicensed == _sentinel
          ? this.isLicensed
          : isLicensed as bool?,
      onList: onList == _sentinel ? this.onList : onList as bool?,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _AniListDiscoveryFilter &&
      _listEq(other.formatIn, formatIn) &&
      _listEq(other.formatNotIn, formatNotIn) &&
      _listEq(other.statusIn, statusIn) &&
      _listEq(other.statusNotIn, statusNotIn) &&
      _listEq(other.sourceIn, sourceIn) &&
      _listEq(other.sourceNotIn, sourceNotIn) &&
      other.season == season &&
      other.yearFrom == yearFrom &&
      other.yearTo == yearTo &&
      other.countryOfOrigin == countryOfOrigin &&
      _listEq(other.genreIn, genreIn) &&
      _listEq(other.genreNotIn, genreNotIn) &&
      _listEq(other.tagIn, tagIn) &&
      _listEq(other.tagNotIn, tagNotIn) &&
      other.isAdult == isAdult &&
      other.isLicensed == isLicensed &&
      other.onList == onList;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    Object.hashAll(formatIn),
    Object.hashAll(formatNotIn),
    Object.hashAll(statusIn),
    Object.hashAll(statusNotIn),
    Object.hashAll(sourceIn),
    Object.hashAll(sourceNotIn),
    season,
    yearFrom,
    yearTo,
    countryOfOrigin,
    Object.hashAll(genreIn),
    Object.hashAll(genreNotIn),
    Object.hashAll(tagIn),
    Object.hashAll(tagNotIn),
    isAdult,
    isLicensed,
    onList,
  ]);

  static bool _listEq(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

const Object _sentinel = Object();

class _TmdbDiscoveryFilter {
  const _TmdbDiscoveryFilter({
    this.genreIds = const <int>[],
    this.genreNotIds = const <int>[],
    this.yearFrom,
    this.yearTo,
    this.minRating,
    this.originalLanguage,
  });

  final List<int> genreIds;
  final List<int> genreNotIds;
  final int? yearFrom;
  final int? yearTo;
  final double? minRating;
  final String? originalLanguage;

  bool get hasAnyFilter =>
      genreIds.isNotEmpty ||
      genreNotIds.isNotEmpty ||
      yearFrom != null ||
      yearTo != null ||
      minRating != null ||
      originalLanguage != null;

  _TmdbDiscoveryFilter copyWith({
    List<int>? genreIds,
    List<int>? genreNotIds,
    Object? yearFrom = _sentinel,
    Object? yearTo = _sentinel,
    Object? minRating = _sentinel,
    Object? originalLanguage = _sentinel,
  }) {
    return _TmdbDiscoveryFilter(
      genreIds: genreIds ?? this.genreIds,
      genreNotIds: genreNotIds ?? this.genreNotIds,
      yearFrom: yearFrom == _sentinel ? this.yearFrom : yearFrom as int?,
      yearTo: yearTo == _sentinel ? this.yearTo : yearTo as int?,
      minRating: minRating == _sentinel ? this.minRating : minRating as double?,
      originalLanguage: originalLanguage == _sentinel
          ? this.originalLanguage
          : originalLanguage as String?,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _TmdbDiscoveryFilter &&
      _intListEq(other.genreIds, genreIds) &&
      _intListEq(other.genreNotIds, genreNotIds) &&
      other.yearFrom == yearFrom &&
      other.yearTo == yearTo &&
      other.minRating == minRating &&
      other.originalLanguage == originalLanguage;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    Object.hashAll(genreIds),
    Object.hashAll(genreNotIds),
    yearFrom,
    yearTo,
    minRating,
    originalLanguage,
  ]);

  static bool _intListEq(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

class DiscoveryPage extends ConsumerStatefulWidget {
  const DiscoveryPage({
    this.initialType,
    this.initialFilter,
    this.initialAniListKind,
    this.focusSearch = false,
    super.key,
  });

  final MediaType? initialType;
  final String? initialFilter;
  final String? initialAniListKind;
  final bool focusSearch;

  @override
  ConsumerState<DiscoveryPage> createState() => _DiscoveryPageState();
}

class _DiscoveryPageState extends ConsumerState<DiscoveryPage> {
  late final ScrollController _scrollController;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode(debugLabel: 'Discovery search');
  Timer? _searchDebounce;
  CatalogRequestContext? _activeRequest;
  MediaType? _selectedType;
  _AniListDiscoveryKind _selectedAniListKind = _AniListDiscoveryKind.anime;
  String _query = '';
  String _filter = 'Trending';
  final List<MediaItem> _items = <MediaItem>[];
  int _page = 0;
  bool _loadingInitial = false;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;
  String? _settingsSignature;
  int _requestSerial = 0;
  int _pageSize = 0;
  int? _pendingPageSize;
  bool? _directoryMore;
  final _tabs =
      <
        _AniListDiscoveryKind,
        ({
          String query,
          String filter,
          _AniListDiscoveryFilter advanced,
          List<MediaItem> items,
          int page,
          bool more,
          double offset,
          int pageSize,
        })
      >{};

  _AniListDiscoveryFilter _advancedFilter = const _AniListDiscoveryFilter();
  List<String> _cachedGenres = <String>[];
  List<AniListMediaTagInfo> _cachedTags = <AniListMediaTagInfo>[];
  _TmdbDiscoveryFilter _tmdbAdvancedFilter = const _TmdbDiscoveryFilter();

  @override
  void initState() {
    super.initState();
    _selectedType = widget.initialType;
    _selectedAniListKind = _aniListKindFromKey(widget.initialAniListKind);
    final String initialFilter = widget.initialFilter?.trim() ?? '';
    _filter = initialFilter.isEmpty
        ? _defaultFilterForKind(_selectedAniListKind)
        : initialFilter;
    _scrollController = ScrollController()..addListener(_onScroll);
    if (widget.focusSearch) _focusSearch();
  }

  @override
  void didUpdateWidget(covariant DiscoveryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focusSearch && !oldWidget.focusSearch) _focusSearch();
    if (widget.initialType == oldWidget.initialType &&
        widget.initialAniListKind == oldWidget.initialAniListKind &&
        widget.initialFilter == oldWidget.initialFilter) {
      return;
    }

    final kind = _aniListKindFromKey(widget.initialAniListKind);
    final requested = widget.initialFilter?.trim() ?? '';
    final filter = requested.isEmpty ? _defaultFilterForKind(kind) : requested;
    if (_selectedType == widget.initialType &&
        _selectedAniListKind == kind &&
        _filter == filter) {
      return;
    }
    if (widget.initialType != _selectedType) {
      _selectedType = widget.initialType;
      _tmdbAdvancedFilter = const _TmdbDiscoveryFilter();
    }
    if (kind != _selectedAniListKind) {
      _setAniListKind(kind, routeFilter: filter);
    } else {
      _filter = filter;
      unawaited(_reload());
    }
  }

  void _publishView() {
    updatePageQuery(context, {
      'kind': _selectedAniListKind == _AniListDiscoveryKind.anime
          ? null
          : _selectedAniListKind.key,
      'type': _selectedType?.name,
      'filter': _filter == _defaultFilterForKind(_selectedAniListKind)
          ? null
          : _filter,
      'focus': null,
    });
  }

  void _focusSearch() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _activeRequest?.cancel();
    _searchController.dispose();
    _searchFocus.dispose();
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients || _loadingInitial || _loadingMore) {
      return;
    }
    final ScrollPosition position = _scrollController.position;
    if (position.maxScrollExtent - position.pixels < 900) {
      unawaited(_loadMore());
    }
  }

  void _schedulePageSize(int pageSize) {
    if (_pageSize == pageSize || _pendingPageSize == pageSize) return;
    _pendingPageSize = pageSize;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pendingPageSize != pageSize) return;
      _pendingPageSize = null;
      if (_pageSize == pageSize) return;
      setState(() => _pageSize = pageSize);
      unawaited(_reload());
    });
  }

  String _settingsKey(SettingsState settings, CatalogMode mode) {
    return Object.hash(
      mode,
      settings.effectiveTmdbReadAccessToken,
      settings.effectiveTmdbLanguage,
      settings.tmdbRegion,
      settings.anilistAccessToken,
      settings.anilistViewerId,
      settings.hasMalSession,
      settings.malViewerId,
      settings.shikimoriViewerId,
      ref.watch(libraryWorkspaceScopeProvider.select((s) => s.workspaceId)),
      ref.watch(aniListEffectiveTitleLanguageProvider),
      ref.watch(
        metadataContentPolicyProvider.select(
          (policy) => (
            policy.allowsTmdbAdult,
            policy.allowsAniListAdult,
            policy.allowsMalGrayMetadata,
            policy.allowsMature,
          ),
        ),
      ),
    ).toString();
  }

  // Keep only catalog records, never raw search terms or shared links.
  final _recent = <String, MediaItem>{};

  void _rememberPage() {
    if (_selectedAniListKind.entity != null) return;
    for (final item in _items.take(256)) {
      _recent.remove(item.id);
      _recent[item.id] = item;
      if (_recent.length > 256) _recent.remove(_recent.keys.first);
    }
  }

  // Read existing Board snapshots without starting a Board request.
  Iterable<MediaItem> _boardTitles() sync* {
    for (final provider in [boardRailsProvider, boardShelvesProvider]) {
      if (!ref.exists(provider)) continue;
      final rails = ref.read(provider).asData?.value;
      if (rails == null) continue;
      yield* rails.recentMovies;
      yield* rails.recentSeries;
      yield* rails.topAnime;
      yield* rails.additionalSections.values.expand((items) => items);
    }
  }

  static final _link = RegExp(
    r'://|[?&](?:code|token|invite)=',
    caseSensitive: false,
  );

  bool _looksLikeLink(String value) => _link.hasMatch(value);

  bool _sharedUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    return uri != null &&
        (uri.scheme == 'mirushin' || isMirushinWebsiteUri(uri));
  }

  Object? _correctionKey;
  String? _cachedCorrection;

  String? _correction(
    TitleSearch search,
    CatalogMode mode,
    CatalogLibrary library,
    List<MediaItem> results,
  ) {
    if (!search.canCorrect || _error != null) return null;
    final policy = ref.read(metadataContentPolicyProvider);
    // A library can contain thousands of titles. Reuse even a negative
    // result while the same request, page, library and permissions are live.
    final key = (_requestSerial, _page, _query, library, policy);
    if (_correctionKey == key) return _cachedCorrection;
    final russian = mode == CatalogMode.anilist
        ? ref.read(shikimoriClientProvider)
        : null;
    final seen = <MediaItem>{};
    Iterable<String> candidates() sync* {
      for (final item
          in results
              .followedBy(_recent.values)
              .followedBy(_boardTitles())
              .followedBy(library.searchItems)) {
        if (!seen.add(item) || !mediaIdBelongsToMode(item.id, mode)) continue;
        if (mode == CatalogMode.anilist
            ? item.isReading !=
                  (_selectedAniListKind == _AniListDiscoveryKind.manga)
            : _selectedType != null && item.type != _selectedType) {
          continue;
        }
        if (!policy.allowsRecommendation(item) ||
            (item.externalIds.containsKey('title_classification') &&
                policy.forDisplay(item).title != item.title)) {
          continue;
        }
        final mal = int.tryParse(item.externalIds['mal'] ?? '');
        yield* searchTitles(
          item,
          russian: mal == null
              ? null
              : russian?.cachedRussianTitle(mal, isManga: item.isReading),
        ).where((title) => !_looksLikeLink(title));
      }
    }

    final title = search.correction(candidates());
    _correctionKey = key;
    return _cachedCorrection =
        title != null && sanitizeCatalogText(title) == title ? title : null;
  }

  void _acceptCorrection(String title) {
    if (_query != _searchController.text ||
        _loadingInitial ||
        _looksLikeLink(title)) {
      return;
    }
    _searchController.value = TextEditingValue(
      text: title,
      selection: TextSelection.collapsed(offset: title.length),
    );
    _query = title;
    unawaited(_reload());
  }

  void _setQuery(String value) {
    // Keep shared links, including private room codes, out of catalog requests.
    if (_looksLikeLink(value)) {
      _searchDebounce?.cancel();
      setState(() {});
      return;
    }
    _cancelRequest();
    setState(() => _query = value);
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      const Duration(milliseconds: 360),
      () => unawaited(_reload()),
    );
  }

  void _setType(MediaType? type) {
    if (_selectedType == type) return;
    setState(() {
      _selectedType = type;
      _tmdbAdvancedFilter = const _TmdbDiscoveryFilter();
    });
    _publishView();
    unawaited(_reload());
  }

  void _setAniListKind(_AniListDiscoveryKind kind, {String? routeFilter}) {
    if (_selectedAniListKind == kind) return;
    final searchPending = _searchDebounce?.isActive == true;
    _searchDebounce?.cancel();
    _cancelRequest();
    final offset = _scrollController.hasClients
        ? _scrollController.offset
        : 0.0;
    _tabs[_selectedAniListKind] = (
      query: _query,
      filter: _filter,
      advanced: _advancedFilter,
      items: [..._items],
      page: _page,
      more: _hasMore,
      offset: offset,
      pageSize: searchPending || _loadingInitial || _error != null
          ? 0
          : _pageSize,
    );
    final saved = _tabs.remove(kind);
    final restore =
        saved != null &&
        (routeFilter == null || routeFilter == saved.filter) &&
        saved.pageSize == _pageSize &&
        saved.page > 0;
    setState(() {
      _selectedAniListKind = kind;
      _filter = routeFilter ?? saved?.filter ?? _defaultFilterForKind(kind);
      _advancedFilter = saved?.advanced ?? const _AniListDiscoveryFilter();
      _query = saved?.query ?? '';
      _searchController.text = _query;
      _items.clear();
      _error = null;
      _loadingInitial = _loadingMore = false;
      _directoryMore = null;
      if (restore) {
        _items.addAll(saved.items);
        _page = saved.page;
        _hasMore = saved.more;
      }
    });
    if (routeFilter == null) _publishView();
    if (!restore) unawaited(_reload());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _selectedAniListKind == kind &&
          _scrollController.hasClients) {
        _scrollController.jumpTo(
          (restore ? saved.offset : 0.0).clamp(
            0.0,
            _scrollController.position.maxScrollExtent,
          ),
        );
      }
    });
  }

  void _setFilter(String value) {
    if (_filter == value) return;
    setState(() => _filter = value);
    _publishView();
    unawaited(_reload());
  }

  void _clearAdvancedFilter() {
    setState(() => _advancedFilter = const _AniListDiscoveryFilter());
    unawaited(_reload());
  }

  void _clearTmdbAdvancedFilter() {
    setState(() => _tmdbAdvancedFilter = const _TmdbDiscoveryFilter());
    unawaited(_reload());
  }

  Future<void> _openTmdbFilterSheet() async {
    if (!mounted) return;
    final _TmdbDiscoveryFilter? result =
        await showModalBottomSheet<_TmdbDiscoveryFilter>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (BuildContext context) => _TmdbDiscoveryFilterSheet(
            initial: _tmdbAdvancedFilter,
            selectedType: _selectedType,
          ),
        );
    if (result != null && mounted) {
      setState(() => _tmdbAdvancedFilter = result);
      unawaited(_reload());
    }
  }

  Future<void> _openFilterSheet() async {
    final client = ref.read(aniListProfileClientProvider);
    final genres = _cachedGenres.isNotEmpty
        ? Future.value(_cachedGenres)
        : client
              .fetchGenres()
              .then((values) => _cachedGenres = values)
              .catchError((Object _) => _cachedGenres);
    final tags = _cachedTags.isNotEmpty
        ? Future.value(_cachedTags)
        : client
              .fetchMediaTags()
              .then((values) => _cachedTags = values)
              .catchError((Object _) => _cachedTags);
    final kind = _selectedAniListKind;
    final initial = _advancedFilter;
    final result = await showModalBottomSheet<_AniListDiscoveryFilter>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => FutureBuilder<List<String>>(
        future: genres,
        initialData: _cachedGenres,
        builder: (context, genres) => FutureBuilder<List<AniListMediaTagInfo>>(
          future: tags,
          initialData: _cachedTags,
          builder: (context, tags) => _DiscoveryAdvancedFilterSheet(
            initial: initial,
            genres: genres.data ?? const [],
            tags: tags.data ?? const [],
            kind: kind,
            loadingGenres: genres.connectionState == ConnectionState.waiting,
            loadingTags: tags.connectionState == ConnectionState.waiting,
          ),
        ),
      ),
    );

    if (result != null && mounted) {
      setState(() => _advancedFilter = result);
      unawaited(_reload());
    }
  }

  void _cancelRequest() {
    _requestSerial++;
    _correctionKey = null;
    _cachedCorrection = null;
    _activeRequest?.cancel();
    _activeRequest = null;
  }

  CatalogRequestContext _newRequest(int requestId) {
    return _activeRequest = CatalogRequestContext(
      onItemsUpdated: (updates) {
        if (!mounted || requestId != _requestSerial) return;
        _correctionKey = null;
        final byId = {for (final item in updates) item.id: item};
        setState(() {
          for (var i = 0; i < _items.length; i++) {
            _items[i] = byId[_items[i].id] ?? _items[i];
          }
        });
      },
    );
  }

  Future<void> _reload({bool refresh = false}) async {
    if (!mounted || _pageSize < 1) return;
    _searchDebounce?.cancel();
    _cancelRequest();
    final int requestId = _requestSerial;
    final request = _newRequest(requestId);
    setState(() {
      _loadingInitial = !refresh || _items.isEmpty;
      _loadingMore = !_loadingInitial;
      _hasMore = true;
      _error = null;
      if (!refresh) {
        _rememberPage();
        _page = 0;
        _items.clear();
      }
    });
    final List<MediaItem> firstPage = await CatalogRequestContext.withRefresh(
      refresh,
      () => _fetchPage(1, request, requestId),
    );
    if (!mounted || requestId != _requestSerial) return;
    if (PrivateQa.isolated) {
      final policy = ref.read(metadataContentPolicyProvider);
      final visible =
          _selectedAniListKind.entity != null &&
              ref.read(catalogModeProvider) == CatalogMode.anilist
          ? _dedupe(
              firstPage,
            ).map(CatalogEntity.fromPoster).whereType<CatalogEntity>().length
          : _dedupe(firstPage).where(policy.allowsMedia).length;
      debugPrint(
        'CatalogQA profile=${policy.distribution.name} '
        'mature=${policy.allowsMature} optIn=${policy.adultMetadataEnabled} '
        'aniList=${policy.allowsAniListAdult} cache=${request.cacheHit} '
        'returned=${request.providerCount ?? "unknown"} parsed=${firstPage.length} visible=$visible',
      );
    }
    setState(() {
      _loadingMore = false;
      if (refresh && _error != null && _items.isNotEmpty) {
        _loadingInitial = false;
        return;
      }
      _correctionKey = null;
      _items
        ..clear()
        ..addAll(_dedupe(firstPage));
      _page = firstPage.isEmpty ? 0 : 1;
      _hasMore = _directoryMore ?? firstPage.isNotEmpty;
      _loadingInitial = false;
    });
  }

  Future<void> _loadMore() async {
    if (!_hasMore || _loadingMore || _loadingInitial) return;
    final int requestId = _requestSerial;
    _activeRequest?.cancel();
    final request = _newRequest(requestId);
    setState(() {
      _loadingMore = true;
      _error = null;
    });
    final int nextPage = _page + 1;
    final List<MediaItem> nextItems = await _fetchPage(
      nextPage,
      request,
      requestId,
    );
    if (!mounted || requestId != _requestSerial) return;
    setState(() {
      final List<MediaItem> merged = _dedupe(<MediaItem>[
        ..._items,
        ...nextItems,
      ]);
      _items
        ..clear()
        ..addAll(merged);
      _page = nextItems.isEmpty ? _page : nextPage;
      _hasMore = _error != null || (_directoryMore ?? nextItems.isNotEmpty);
      _loadingMore = false;
    });
  }

  Future<List<MediaItem>> _fetchPage(
    int page,
    CatalogRequestContext request,
    int requestId,
  ) async {
    final mode = ref.read(catalogModeProvider);
    try {
      // Provider initialization may start unrelated account/settings work.
      // Give that work its own lifetime before entering this UI request zone.
      _directoryMore = null;
      if (mode == CatalogMode.anilist && _selectedAniListKind.entity != null) {
        final client = ref.read(aniListProfileClientProvider);
        final kind = _selectedAniListKind.entity!;
        final search = _query.trim();
        final results = await request.run(
          () => client.directoryPage(
            kind: kind,
            search: search,
            page: page,
            perPage: _pageSize,
          ),
        );
        if (!mounted || requestId != _requestSerial) return const [];
        _directoryMore = results.hasNextPage;
        return results.items;
      }
      if (mode == CatalogMode.anilist &&
          _advancedFilter.hasAnyFilter &&
          _query.trim().isEmpty) {
        ref.read(aniListProfileClientProvider);
      } else {
        ref.read(activeCatalogRepositoryProvider);
      }
      final items = await request.run(() => _fetchPageData(page));
      return request.enrichedItems ?? items;
    } on CatalogRequestCancelled {
      return const [];
    } catch (error) {
      if (mounted && requestId == _requestSerial) {
        final retryAt = request.retryAt;
        setState(
          () => _error = retryAt != null && retryAt.isAfter(DateTime.now())
              ? context.tf('AniList is busy. Try again in {seconds}s.', {
                  'seconds': retryAt.difference(DateTime.now()).inSeconds + 1,
                })
              : error is CatalogRequestTimeout
              ? context.t('Search took too long. Please try again.')
              : context.t('Could not load search results. Please try again.'),
        );
      }
      return const [];
    }
  }

  Future<List<MediaItem>> _fetchPageData(int page) async {
    final int pageSize = _pageSize;
    if (pageSize < 1) return const <MediaItem>[];
    final String search = _query.trim();
    final CatalogMode mode = ref.read(catalogModeProvider);

    if (mode == CatalogMode.tmdb &&
        _tmdbAdvancedFilter.hasAnyFilter &&
        search.isEmpty) {
      final TmdbMetadataProvider? tmdb = ref.read(tmdbProviderProvider);
      if (tmdb == null) return const <MediaItem>[];
      return loadLogicalMediaPage(
        page: page,
        pageSize: pageSize,
        fetchPage: (int sourcePage) => tmdb.discoverPageAdvanced(
          filter: _filter,
          type: _selectedType,
          page: sourcePage,
          genreIds: _tmdbAdvancedFilter.genreIds.isEmpty
              ? null
              : _tmdbAdvancedFilter.genreIds,
          withoutGenreIds: _tmdbAdvancedFilter.genreNotIds.isEmpty
              ? null
              : _tmdbAdvancedFilter.genreNotIds,
          yearFrom: _tmdbAdvancedFilter.yearFrom,
          yearTo: _tmdbAdvancedFilter.yearTo,
          minRating: _tmdbAdvancedFilter.minRating,
          originalLanguage: _tmdbAdvancedFilter.originalLanguage,
        ),
      );
    }

    if (mode == CatalogMode.anilist &&
        _advancedFilter.hasAnyFilter &&
        search.isEmpty) {
      final String type = _selectedAniListKind == _AniListDiscoveryKind.manga
          ? 'MANGA'
          : 'ANIME';
      final List<String> sourceIn = _effectiveAniListSourceIn(_advancedFilter);
      if (_aniListSourceFilterHasNoMatches(_advancedFilter)) {
        return const <MediaItem>[];
      }
      return ref
          .read(aniListProfileClientProvider)
          .getAdvancedFilteredCatalog(
            type: type,
            sort: _sortStringForFilter(_filter),
            formatIn: _advancedFilter.formatIn.isEmpty
                ? null
                : _advancedFilter.formatIn,
            formatNotIn: _advancedFilter.formatNotIn.isEmpty
                ? null
                : _advancedFilter.formatNotIn,
            statusIn: _advancedFilter.statusIn.isEmpty
                ? null
                : _advancedFilter.statusIn,
            statusNotIn: _advancedFilter.statusNotIn.isEmpty
                ? null
                : _advancedFilter.statusNotIn,
            sourceIn: sourceIn.isEmpty ? null : sourceIn,
            season: _advancedFilter.season,
            startDateGreater: _advancedFilter.yearFrom != null
                ? int.parse('${_advancedFilter.yearFrom}0101')
                : null,
            startDateLesser: _advancedFilter.yearTo != null
                ? int.parse('${_advancedFilter.yearTo}1231')
                : null,
            countryOfOrigin: _advancedFilter.countryOfOrigin,
            genreIn: _advancedFilter.genreIn.isEmpty
                ? null
                : _advancedFilter.genreIn,
            genreNotIn: _advancedFilter.genreNotIn.isEmpty
                ? null
                : _advancedFilter.genreNotIn,
            tagIn: _advancedFilter.tagIn.isEmpty ? null : _advancedFilter.tagIn,
            tagNotIn: _advancedFilter.tagNotIn.isEmpty
                ? null
                : _advancedFilter.tagNotIn,
            isAdult: _advancedFilter.isAdult,
            isLicensed: _advancedFilter.isLicensed,
            onList: _advancedFilter.onList,
            page: page,
            perPage: pageSize,
          );
    }

    final CatalogRepository? repository = ref.read(
      activeCatalogRepositoryProvider,
    );
    if (repository == null) return const <MediaItem>[];
    return repository.discover(
      search: search,
      filter: _filter,
      type: mode == CatalogMode.tmdb ? _selectedType : null,
      page: page,
      pageSize: pageSize,
      anilistKind: mode == CatalogMode.anilist
          ? _selectedAniListKind.key
          : null,
    );
  }

  static String _sortStringForFilter(String filter) {
    return switch (filter.trim().toLowerCase()) {
      'trending' => 'TRENDING_DESC',
      'popular' => 'POPULARITY_DESC',
      'top rated' => 'SCORE_DESC',
      'favorites' => 'FAVOURITES_DESC',
      'newest' => 'START_DATE_DESC',
      'airing' => 'TRENDING_DESC',
      'upcoming' => 'START_DATE',
      'finished' => 'POPULARITY_DESC',
      'recently updated' => 'UPDATED_AT_DESC',
      _ => 'POPULARITY_DESC',
    };
  }

  static _AniListDiscoveryKind _aniListKindFromKey(String? key) {
    for (final _AniListDiscoveryKind kind in _AniListDiscoveryKind.values) {
      if (kind.key == key) {
        return kind;
      }
    }
    return _AniListDiscoveryKind.anime;
  }

  static String _defaultFilterForKind(_AniListDiscoveryKind kind) {
    return kind == _AniListDiscoveryKind.manga ? 'Popular' : 'Trending';
  }

  List<MediaItem> _dedupe(List<MediaItem> items) {
    final Map<String, MediaItem> byId = <String, MediaItem>{};
    for (final MediaItem item in items) {
      byId.putIfAbsent(item.id, () => item);
    }
    return byId.values.toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final SettingsState settings = ref.watch(settingsProvider);
    final CatalogMode mode = ref.watch(catalogModeProvider);
    final String settingsKey = _settingsKey(settings, mode);
    if (_settingsSignature != settingsKey) {
      _cancelRequest();
      _settingsSignature = settingsKey;
      _tabs.clear();
      _recent.clear();
      _directoryMore = null;
      // Never paint the last account's result page during the reload frame.
      _items.clear();
      if (!ref.read(metadataContentPolicyProvider).allowsAniListAdult) {
        final hidden = {
          for (final tag in _cachedTags)
            if (tag.isAdult) tag.name,
        };
        _advancedFilter = _advancedFilter.copyWith(
          isAdult: null,
          tagIn: _advancedFilter.tagIn
              .where((tag) => !hidden.contains(tag))
              .toList(),
          tagNotIn: _advancedFilter.tagNotIn
              .where((tag) => !hidden.contains(tag))
              .toList(),
        );
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
    }
    final policy = ref.watch(metadataContentPolicyProvider);
    final directory = mode == CatalogMode.anilist
        ? _selectedAniListKind.entity
        : null;
    final titleSearch =
        directory == null &&
            _query.trim().isNotEmpty &&
            _query == _searchController.text &&
            _searchDebounce?.isActive != true &&
            !_loadingInitial
        ? TitleSearch(_query)
        : null;
    final visible = directory == null
        ? _items.where(policy.allowsMedia).toList()
        : const <MediaItem>[];
    final items =
        titleSearch?.ranked(
          visible,
          titles: searchTitles,
          keepUnmatched: true,
        ) ??
        visible;
    final entities = directory == null
        ? const <CatalogEntity>[]
        : _items
              .map(CatalogEntity.fromPoster)
              .whereType<CatalogEntity>()
              .where((entity) => entity.key.kind == directory)
              .toList(growable: false);
    final itemCount = directory == null ? items.length : entities.length;
    final library = directory != null
        ? null
        : ref.watch(
            catalogLibraryProvider(
              _selectedAniListKind == _AniListDiscoveryKind.manga
                  ? CatalogLibraryScope.manga
                  : CatalogLibraryScope.anime,
            ),
          );
    final correction = titleSearch == null || library == null
        ? null
        : _correction(titleSearch, mode, library, items);
    final bool hasAdvancedFilters = mode == CatalogMode.anilist
        ? _advancedFilter.hasAnyFilter
        : _tmdbAdvancedFilter.hasAnyFilter;
    final Widget advancedFilterActions = Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        if (hasAdvancedFilters)
          OutlinedButton.icon(
            onPressed: mode == CatalogMode.anilist
                ? _clearAdvancedFilter
                : _clearTmdbAdvancedFilter,
            icon: const Icon(Icons.filter_list_off_rounded, size: 18),
            label: Text(context.t('Clear filters')),
          ),
        OutlinedButton.icon(
          key: const ValueKey<String>('discovery-filters-button'),
          style: hasAdvancedFilters
              ? OutlinedButton.styleFrom(
                  backgroundColor: Theme.of(
                    context,
                  ).colorScheme.secondaryContainer,
                  foregroundColor: Theme.of(
                    context,
                  ).colorScheme.onSecondaryContainer,
                )
              : null,
          onPressed: mode == CatalogMode.anilist
              ? _openFilterSheet
              : _openTmdbFilterSheet,
          icon: Icon(
            hasAdvancedFilters
                ? Icons.filter_alt_rounded
                : Icons.filter_alt_outlined,
            size: 18,
          ),
          label: Text(
            hasAdvancedFilters
                ? context.t('Filters (active)')
                : context.t('Filters'),
          ),
        ),
      ],
    );
    final Widget search = CatalogSearchField(
      hintText: directory == null ? 'Search titles' : 'Search by name',
      controller: _searchController,
      focusNode: _searchFocus,
      onChanged: _setQuery,
      onSubmitted: (value) {
        _searchDebounce?.cancel();
        if (_looksLikeLink(value)) {
          if (_sharedUrl(value) &&
              MiruShinDeepLinkService.instance.openSharedLink(value)) {
            if (!mounted) return;
            _searchController.clear();
            _searchFocus.unfocus();
          } else {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(context.t('Invalid MiruShin link.'))),
            );
          }
          return;
        }
        unawaited(_reload());
      },
    );
    final Widget page = AdaptivePage(
      onRefresh: () => _reload(refresh: true),
      child: CustomScrollView(
        physics: AdaptivePage.refreshPhysics,
        key: const ValueKey<String>('discovery-page-scroll-view'),
        controller: _scrollController,
        clipBehavior: Clip.none,
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const CatalogOfflineBanner(),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final heading = PageHeading(
                      context.t('Discovery'),
                      showBackIfPushed: true,
                    );
                    if (constraints.maxWidth < 680) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [heading, const SizedBox(height: 12), search],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: heading),
                        SizedBox(width: 312, child: search),
                      ],
                    );
                  },
                ),
                if (correction != null)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      key: const ValueKey('discovery-correction'),
                      onPressed: () => _acceptCorrection(correction),
                      icon: const Icon(Icons.manage_search_rounded),
                      label: Text(
                        context.tf('Did you mean “{title}”?', {
                          'title': correction,
                        }),
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                OverflowBar(
                  key: const ValueKey<String>('discovery-primary-controls'),
                  alignment: MainAxisAlignment.spaceBetween,
                  spacing: 8,
                  overflowAlignment: OverflowBarAlignment.start,
                  children: [
                    _TypeTabs(
                      mode: mode,
                      selectedType: _selectedType,
                      selectedAniListKind: _selectedAniListKind,
                      onTypeChanged: _setType,
                      onAniListKindChanged: _setAniListKind,
                    ),
                    if (directory == null)
                      Wrap(
                        spacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _FilterBar(
                            mode: mode,
                            selected: _filter,
                            onSelected: _setFilter,
                          ),
                          advancedFilterActions,
                        ],
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                const SizedBox(height: 16),
              ],
            ),
          ),
          if (directory == null)
            SliverToBoxAdapter(child: AddonCatalogShelf(query: _query)),
          SliverLayoutBuilder(
            builder: (BuildContext context, SliverConstraints constraints) {
              final grid = MediaPosterCard.gridDelegateFor(
                context,
                constraints.crossAxisExtent,
              );
              _schedulePageSize(grid.crossAxisCount * 4);
              if (_loadingInitial || _pageSize == 0) {
                return SliverGrid(
                  key: const ValueKey<String>('discovery-skeleton-grid'),
                  gridDelegate: grid,
                  delegate: SliverChildBuilderDelegate(
                    (_, _) => const MediaPosterCardSkeleton(),
                    childCount: grid.crossAxisCount * 2,
                  ),
                );
              }
              if (_error != null && itemCount == 0) {
                return SliverToBoxAdapter(
                  child: NeutralPlaceholder(
                    icon: Icons.cloud_off_rounded,
                    title: context.t('Discovery is offline'),
                    message: _error!,
                    height: 320,
                    action: TextButton(
                      onPressed: _reload,
                      child: Text(context.t('Retry')),
                    ),
                  ),
                );
              }
              if (itemCount == 0) {
                return SliverToBoxAdapter(
                  child: NeutralPlaceholder(
                    icon: Icons.manage_search_rounded,
                    title: context.t('No Results Yet'),
                    message: context.t(
                      directory != null
                          ? (RegExp(r'[А-Яа-яЁё]').hasMatch(_query)
                                ? 'Try the name in Latin letters.'
                                : 'Try another name.')
                          : _query.trim().isEmpty
                          ? 'Configure a metadata source in Settings to browse content.'
                          : 'Try a different title or change your filters.',
                    ),
                    height: 296,
                    action: _query.isEmpty
                        ? null
                        : TextButton(
                            onPressed: () {
                              _searchController.clear();
                              _setQuery('');
                              _focusSearch();
                            },
                            child: Text(context.t('Clear search')),
                          ),
                  ),
                );
              }
              return SliverMainAxisGroup(
                slivers: [
                  SliverGrid(
                    key: const ValueKey<String>('discovery-grid'),
                    gridDelegate: grid,
                    delegate: SliverChildBuilderDelegate((
                      BuildContext context,
                      int index,
                    ) {
                      if (directory != null) {
                        final entity = entities[index];
                        return CatalogEntityCard(
                          entity,
                          key: ValueKey(entity.key.encoded),
                        );
                      }
                      final MediaItem item = items[index];
                      final saved = library!.lookup(item);
                      final VoidCallback? editAniListEntry =
                          mode == CatalogMode.anilist
                          ? () => unawaited(
                              _openAniListEntryEditor(
                                context,
                                ref,
                                item: item,
                                entry: saved.entry,
                              ),
                            )
                          : null;
                      return MediaPosterCard(
                        key: ValueKey(item.id),
                        item: item,
                        statusBadgeLabel: saved.status == null
                            ? null
                            : context.t(saved.status!),
                        ratingStarColor: AppColors.warning,
                        onTap: () => context.push(
                          AppRoutes.mediaDetailsPath(item.id),
                          extra: item,
                        ),
                        onLongPress: editAniListEntry,
                        onSecondaryTap: editAniListEntry,
                      );
                    }, childCount: itemCount),
                  ),
                  const SliverToBoxAdapter(
                    child: SizedBox(height: AppSpacing.xl),
                  ),
                  SliverToBoxAdapter(
                    child: _error != null
                        ? Column(
                            children: [
                              Text(_error!),
                              TextButton(
                                onPressed: _loadMore,
                                child: Text(context.t('Retry')),
                              ),
                            ],
                          )
                        : _DiscoveryFooter(
                            loadingMore: _loadingMore,
                            hasMore: _hasMore,
                            onLoadMore: _loadMore,
                          ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
    return TvPlatform.isAndroidTv ? TvDirectionalFocus(child: page) : page;
  }
}

Future<void> _openAniListEntryEditor(
  BuildContext context,
  WidgetRef ref, {
  required MediaItem item,
  required AniListAnimeListEntry? entry,
}) async {
  final AniListAnimeListEntry editableEntry =
      entry ??
      AniListAnimeListEntry(
        id: 0,
        status: AniListListStatus.planning,
        progress: 0,
        mediaItem: item,
      );
  final AniListEntryEditDraft? draft = await showAniListEntryEditor(
    context,
    ref: ref,
    entry: editableEntry,
    status: editableEntry.status,
    progress: editableEntry.progress,
    score: editableEntry.score,
    notes: editableEntry.notes,
    repeat: editableEntry.repeat,
    scoreFormat: ref.read(aniListEffectiveScoreFormatProvider),
    allowRemove: entry != null,
  );
  if (draft == null || !context.mounted) return;
  if (draft.remove && entry != null) {
    await deleteAniListEntry(context: context, entry: entry);
    return;
  }
  await saveAniListEntryEdit(
    context: context,
    entry: editableEntry,
    draft: draft,
  );
}

List<String> _effectiveAniListSourceIn(_AniListDiscoveryFilter filter) {
  final Set<String> included = filter.sourceIn.toSet();
  final Set<String> excluded = filter.sourceNotIn.toSet();
  if (included.isEmpty && excluded.isEmpty) return const <String>[];
  final Set<String> sourceValues = included.isEmpty
      ? _DiscoveryAdvancedFilterSheetState._sources
            .map((source) => source.value)
            .toSet()
      : included;
  sourceValues.removeAll(excluded);
  return sourceValues.toList()..sort();
}

bool _aniListSourceFilterHasNoMatches(_AniListDiscoveryFilter filter) {
  if (filter.sourceIn.isEmpty && filter.sourceNotIn.isEmpty) return false;
  return _effectiveAniListSourceIn(filter).isEmpty;
}

const Set<String> _aniListTagCategoryPrefixes = <String>{
  'Cast',
  'Demographic',
  'Setting',
  'Sexual Content',
  'Technical',
  'Theme',
};

const List<String> _aniListTagCategoryLeaves = <String>[
  'Card & Board Game',
  'Sexual Content',
  'Slice of Life',
  'Main Cast',
  'Organisations',
  'Organizations',
  'Technical',
  'Demographic',
  'Universe',
  'Vehicle',
  'Fantasy',
  'Romance',
  'Comedy',
  'Action',
  'Drama',
  'Scene',
  'Traits',
  'Sci-Fi',
  'Mecha',
  'Other',
  'Sport',
  'Music',
  'Arts',
  'Game',
  'Time',
  'Cast',
  'Theme',
];

int _compareDisplayTagCategories(String a, String b) {
  final String displayA = _displayTagCategory(a);
  final String displayB = _displayTagCategory(b);
  final bool otherA = displayA.toLowerCase() == 'other';
  final bool otherB = displayB.toLowerCase() == 'other';
  if (otherA != otherB) return otherA ? 1 : -1;
  return displayA.toLowerCase().compareTo(displayB.toLowerCase());
}

String _displayTagCategory(String raw) {
  final String trimmed = raw.trim();
  if (trimmed.isEmpty) return 'Other';
  for (final String leaf in _aniListTagCategoryLeaves) {
    if (trimmed == leaf || trimmed.endsWith('-$leaf')) return leaf;
  }
  final int dash = trimmed.indexOf('-');
  if (dash <= 0) return trimmed;
  final String prefix = trimmed.substring(0, dash).trim();
  final String suffix = trimmed.substring(dash + 1).trim();
  if (_aniListTagCategoryPrefixes.contains(prefix) && suffix.isNotEmpty) {
    return suffix;
  }
  return trimmed;
}

class _DiscoveryFooter extends StatelessWidget {
  const _DiscoveryFooter({
    required this.loadingMore,
    required this.hasMore,
    required this.onLoadMore,
  });

  final bool loadingMore;
  final bool hasMore;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        child: loadingMore
            ? const SizedBox(
                key: ValueKey<String>('loading-more'),
                width: 34,
                height: 34,
                child: CircularProgressIndicator(strokeWidth: 3),
              )
            : hasMore
            ? OutlinedButton.icon(
                key: const ValueKey<String>('load-more'),
                onPressed: onLoadMore,
                icon: const Icon(Icons.expand_more_rounded),
                label: Text(context.t('Load more')),
              )
            : Text(
                key: const ValueKey<String>('end'),
                context.t('All caught up'),
                style: Theme.of(context).textTheme.labelLarge,
              ),
      ),
    );
  }
}

class _TypeTabs extends StatelessWidget {
  const _TypeTabs({
    required this.mode,
    required this.selectedType,
    required this.selectedAniListKind,
    required this.onTypeChanged,
    required this.onAniListKindChanged,
  });

  final CatalogMode mode;
  final MediaType? selectedType;
  final _AniListDiscoveryKind selectedAniListKind;
  final ValueChanged<MediaType?> onTypeChanged;
  final ValueChanged<_AniListDiscoveryKind> onAniListKindChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget tab(String label, bool active, VoidCallback select) {
      return Semantics(
        selected: active,
        button: true,
        child: InkWell(
          onTap: select,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            margin: const EdgeInsets.symmetric(vertical: 3),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: active ? theme.colorScheme.primaryContainer : null,
            ),
            child: Align(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                context.t(label),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: active
                      ? theme.colorScheme.onSurface
                      : theme.colorScheme.onSurfaceVariant,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (mode == CatalogMode.anilist) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final kind in _AniListDiscoveryKind.values)
              tab(
                kind.label,
                selectedAniListKind == kind,
                () => onAniListKindChanged(kind),
              ),
          ],
        ),
      );
    }
    return Wrap(
      children: [
        tab('All', selectedType == null, () => onTypeChanged(null)),
        for (final entry in const {
          'Movies': MediaType.movie,
          'Series': MediaType.series,
          'Anime': MediaType.anime,
        }.entries)
          tab(
            entry.key,
            selectedType == entry.value,
            () => onTypeChanged(entry.value),
          ),
      ],
    );
  }
}

class _FilterBar extends StatelessWidget {
  const _FilterBar({
    required this.mode,
    required this.selected,
    required this.onSelected,
  });

  final CatalogMode mode;
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final List<String> filters = mode == CatalogMode.anilist
        ? _anilistFilters()
        : const <String>[
            'Trending',
            'Popular',
            'Top Rated',
            'New Releases',
            'Coming Soon',
          ];

    return PopupMenuButton<String>(
      key: const ValueKey('discovery-browse-menu'),
      initialValue: selected,
      tooltip: context.t('Browse by'),
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final filter in filters)
          CheckedPopupMenuItem(
            value: filter,
            checked: selected == filter,
            child: Text(context.t(filter)),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                context.t(selected),
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.expand_more_rounded, size: 16),
          ],
        ),
      ),
    );
  }

  List<String> _anilistFilters() {
    return const <String>[
      'Trending',
      'Popular',
      'Top Rated',
      'Favorites',
      'Airing',
      'Upcoming',
      'Finished',
      'Newest',
      'Recently Updated',
    ];
  }
}

// Advanced filter sheet

class _DiscoveryAdvancedFilterSheet extends ConsumerStatefulWidget {
  const _DiscoveryAdvancedFilterSheet({
    required this.initial,
    required this.genres,
    required this.tags,
    required this.kind,
    required this.loadingGenres,
    required this.loadingTags,
  });

  final bool loadingGenres;
  final bool loadingTags;
  final _AniListDiscoveryFilter initial;
  final List<String> genres;
  final List<AniListMediaTagInfo> tags;
  final _AniListDiscoveryKind kind;

  @override
  ConsumerState<_DiscoveryAdvancedFilterSheet> createState() =>
      _DiscoveryAdvancedFilterSheetState();
}

class _DiscoveryAdvancedFilterSheetState
    extends ConsumerState<_DiscoveryAdvancedFilterSheet> {
  late _AniListDiscoveryFilter _draft;
  final TextEditingController _tagSearch = TextEditingController();

  static const List<({String value, String label})> _animeFormats =
      <({String value, String label})>[
        (value: 'TV', label: 'TV'),
        (value: 'MOVIE', label: 'Movie'),
        (value: 'TV_SHORT', label: 'TV Short'),
        (value: 'OVA', label: 'OVA'),
        (value: 'ONA', label: 'ONA'),
        (value: 'SPECIAL', label: 'Special'),
        (value: 'MUSIC', label: 'Music'),
      ];

  static const List<({String value, String label})> _mangaFormats =
      <({String value, String label})>[
        (value: 'MANGA', label: 'Manga'),
        (value: 'ONE_SHOT', label: 'One Shot'),
        (value: 'NOVEL', label: 'Novel'),
      ];

  static const List<({String value, String label})> _statuses =
      <({String value, String label})>[
        (value: 'RELEASING', label: 'Releasing'),
        (value: 'FINISHED', label: 'Finished'),
        (value: 'NOT_YET_RELEASED', label: 'Not Yet Released'),
        (value: 'CANCELLED', label: 'Cancelled'),
        (value: 'HIATUS', label: 'Hiatus'),
      ];

  static const List<({String value, String label})> _sources =
      <({String value, String label})>[
        (value: 'ORIGINAL', label: 'Original'),
        (value: 'ANIME', label: 'Anime'),
        (value: 'MANGA', label: 'Manga'),
        (value: 'LIGHT_NOVEL', label: 'Light Novel'),
        (value: 'NOVEL', label: 'Novel'),
        (value: 'WEB_NOVEL', label: 'Web Novel'),
        (value: 'VISUAL_NOVEL', label: 'Visual Novel'),
        (value: 'VIDEO_GAME', label: 'Video Game'),
        (value: 'GAME', label: 'Game'),
        (value: 'COMIC', label: 'Comic'),
        (value: 'DOUJINSHI', label: 'Doujinshi'),
        (value: 'LIVE_ACTION', label: 'Live Action'),
        (value: 'MULTIMEDIA_PROJECT', label: 'Multimedia Project'),
        (value: 'PICTURE_BOOK', label: 'Picture Book'),
        (value: 'OTHER', label: 'Other'),
      ];

  static const List<({String value, String label})> _seasons =
      <({String value, String label})>[
        (value: 'WINTER', label: 'Winter'),
        (value: 'SPRING', label: 'Spring'),
        (value: 'SUMMER', label: 'Summer'),
        (value: 'FALL', label: 'Fall'),
      ];

  static const List<({String value, String label})> _countries =
      <({String value, String label})>[
        (value: 'JP', label: 'Japan'),
        (value: 'CN', label: 'China'),
        (value: 'KR', label: 'Korea'),
        (value: 'TW', label: 'Taiwan'),
      ];

  @override
  void initState() {
    super.initState();
    _draft = widget.initial;
  }

  @override
  void dispose() {
    _tagSearch.dispose();
    super.dispose();
  }

  IncludeExcludeState _boolState(bool? value) {
    return switch (value) {
      true => IncludeExcludeState.included,
      false => IncludeExcludeState.excluded,
      null => IncludeExcludeState.neutral,
    };
  }

  Map<String, List<AniListMediaTagInfo>> _tagsByCategory() {
    final String query = _tagSearch.text.trim().toLowerCase();
    final Set<String> selectedTags = <String>{
      ..._draft.tagIn,
      ..._draft.tagNotIn,
    };
    final includeAdult = ref
        .watch(metadataContentPolicyProvider)
        .allowsAniListAdult;
    final List<AniListMediaTagInfo> tags = widget.tags
        .where((AniListMediaTagInfo tag) {
          if (tag.isAdult && !includeAdult) return false;
          if (selectedTags.contains(tag.name)) return true;
          if (query.isEmpty) return true;
          return tag.name.toLowerCase().contains(query) ||
              tag.category.toLowerCase().contains(query) ||
              _displayTagCategory(tag.category).toLowerCase().contains(query);
        })
        .toList(growable: false);
    final Map<String, List<AniListMediaTagInfo>> grouped =
        <String, List<AniListMediaTagInfo>>{};
    for (final AniListMediaTagInfo tag in tags) {
      final String category = tag.category.trim().isEmpty
          ? 'Other'
          : tag.category.trim();
      grouped.putIfAbsent(category, () => <AniListMediaTagInfo>[]).add(tag);
    }
    for (final List<AniListMediaTagInfo> group in grouped.values) {
      group.sort(
        (AniListMediaTagInfo a, AniListMediaTagInfo b) =>
            a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
    }
    return Map<String, List<AniListMediaTagInfo>>.fromEntries(
      grouped.entries.toList()..sort(
        (
          MapEntry<String, List<AniListMediaTagInfo>> a,
          MapEntry<String, List<AniListMediaTagInfo>> b,
        ) => _compareDisplayTagCategories(a.key, b.key),
      ),
    );
  }

  Widget _buildTagControls(BuildContext context) {
    final groups = _tagsByCategory();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        TextField(
          key: const PageStorageKey<String>('discovery-tag-search'),
          controller: _tagSearch,
          decoration: InputDecoration(
            hintText: context.t('Search tags'),
            prefixIcon: const Icon(Icons.search_rounded),
            isDense: true,
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (groups.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Text(context.t('No tags found')),
          )
        else
          ...groups.entries.map((
            MapEntry<String, List<AniListMediaTagInfo>> entry,
          ) {
            final bool hasSelected = entry.value.any(
              (AniListMediaTagInfo tag) =>
                  _draft.tagIn.contains(tag.name) ||
                  _draft.tagNotIn.contains(tag.name),
            );
            return ExpansionTile(
              key: PageStorageKey<String>(
                'discovery-tag-category-${entry.key}',
              ),
              tilePadding: EdgeInsets.zero,
              initiallyExpanded:
                  hasSelected || _tagSearch.text.trim().isNotEmpty,
              title: Text(context.t(_displayTagCategory(entry.key))),
              children: <Widget>[
                Align(
                  alignment: Alignment.centerLeft,
                  child: IncludeExcludeFilterGroup<String>(
                    runSpacing: AppSpacing.xs,
                    options: entry.value.map((AniListMediaTagInfo tag) {
                      final String label = context.t(tag.name);
                      return (
                        value: tag.name,
                        label: tag.isAdult ? '$label  18+' : label,
                      );
                    }).toList(),
                    included: _draft.tagIn.toSet(),
                    excluded: _draft.tagNotIn.toSet(),
                    onChanged: (Set<String> included, Set<String> excluded) {
                      setState(() {
                        _draft = _draft.copyWith(
                          tagIn: included.toList()..sort(),
                          tagNotIn: excluded.toList()..sort(),
                        );
                      });
                    },
                  ),
                ),
              ],
            );
          }),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isAnime = widget.kind == _AniListDiscoveryKind.anime;
    final List<({String value, String label})> formats = isAnime
        ? _animeFormats
        : _mangaFormats;
    final int currentYear = DateTime.now().year;
    final List<int?> years = <int?>[
      null,
      ...List<int>.generate(
        currentYear + 2 - 1960 + 1,
        (int i) => currentYear + 2 - i,
      ),
    ];

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (BuildContext context, ScrollController controller) {
        return ListView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.xl,
          ),
          children: <Widget>[
            // Format
            CatalogFilterSectionHeader(context.t('Format')),
            IncludeExcludeFilterGroup<String>(
              runSpacing: AppSpacing.xs,
              options: formats,
              included: _draft.formatIn.toSet(),
              excluded: _draft.formatNotIn.toSet(),
              onChanged: (Set<String> included, Set<String> excluded) {
                setState(() {
                  _draft = _draft.copyWith(
                    formatIn: included.toList()..sort(),
                    formatNotIn: excluded.toList()..sort(),
                  );
                });
              },
            ),
            const SizedBox(height: AppSpacing.lg),

            // Status
            CatalogFilterSectionHeader(context.t('Status')),
            IncludeExcludeFilterGroup<String>(
              runSpacing: AppSpacing.xs,
              options: _statuses,
              included: _draft.statusIn.toSet(),
              excluded: _draft.statusNotIn.toSet(),
              onChanged: (Set<String> included, Set<String> excluded) {
                setState(() {
                  _draft = _draft.copyWith(
                    statusIn: included.toList()..sort(),
                    statusNotIn: excluded.toList()..sort(),
                  );
                });
              },
            ),
            const SizedBox(height: AppSpacing.lg),

            // Source
            CatalogFilterSectionHeader(context.t('Source')),
            IncludeExcludeFilterGroup<String>(
              runSpacing: AppSpacing.xs,
              options: _sources,
              included: _draft.sourceIn.toSet(),
              excluded: _draft.sourceNotIn.toSet(),
              onChanged: (Set<String> included, Set<String> excluded) {
                setState(() {
                  _draft = _draft.copyWith(
                    sourceIn: included.toList()..sort(),
                    sourceNotIn: excluded.toList()..sort(),
                  );
                });
              },
            ),
            const SizedBox(height: AppSpacing.lg),

            // Season (anime only)
            if (isAnime) ...<Widget>[
              CatalogFilterSectionHeader(context.t('Season')),
              _SingleSelectChips(
                options: _seasons,
                selected: _draft.season,
                onChanged: (String? val) =>
                    setState(() => _draft = _draft.copyWith(season: val)),
              ),
              const SizedBox(height: AppSpacing.lg),
            ],

            // Year range
            CatalogFilterSectionHeader(context.t('Year Range')),
            Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        context.t('From'),
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                      DropdownButton<int?>(
                        isExpanded: true,
                        value: _draft.yearFrom,
                        items: years
                            .map(
                              (int? y) => DropdownMenuItem<int?>(
                                value: y,
                                child: Text(y?.toString() ?? context.t('Any')),
                              ),
                            )
                            .toList(),
                        onChanged: (int? val) => setState(
                          () => _draft = _draft.copyWith(yearFrom: val),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        context.t('To'),
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                      DropdownButton<int?>(
                        isExpanded: true,
                        value: _draft.yearTo,
                        items: years
                            .map(
                              (int? y) => DropdownMenuItem<int?>(
                                value: y,
                                child: Text(y?.toString() ?? context.t('Any')),
                              ),
                            )
                            .toList(),
                        onChanged: (int? val) => setState(
                          () => _draft = _draft.copyWith(yearTo: val),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),

            // Country
            CatalogFilterSectionHeader(context.t('Country of Origin')),
            _SingleSelectChips(
              options: _countries,
              selected: _draft.countryOfOrigin,
              onChanged: (String? val) => setState(
                () => _draft = _draft.copyWith(countryOfOrigin: val),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),

            if (widget.loadingGenres) ...[
              CatalogFilterSectionHeader(context.t('Genres')),
              const LinearProgressIndicator(),
            ],
            if (widget.genres.isNotEmpty) ...<Widget>[
              CatalogFilterSectionHeader(context.t('Genres')),
              IncludeExcludeFilterGroup<String>(
                runSpacing: AppSpacing.xs,
                options: widget.genres
                    .map((String g) => (value: g, label: g))
                    .toList(),
                included: _draft.genreIn.toSet(),
                excluded: _draft.genreNotIn.toSet(),
                onChanged: (Set<String> included, Set<String> excluded) {
                  setState(() {
                    _draft = _draft.copyWith(
                      genreIn: included.toList()..sort(),
                      genreNotIn: excluded.toList()..sort(),
                    );
                  });
                },
              ),
              const SizedBox(height: AppSpacing.lg),
            ],

            // Flags
            CatalogFilterSectionHeader(context.t('Flags')),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: <Widget>[
                if (ref.watch(metadataContentPolicyProvider).allowsAniListAdult)
                  IncludeExcludeFilterChip(
                    label: context.t('Adult'),
                    state: _boolState(_draft.isAdult),
                    onInclude: () =>
                        setState(() => _draft = _draft.copyWith(isAdult: true)),
                    onExclude: () => setState(
                      () => _draft = _draft.copyWith(isAdult: false),
                    ),
                    onClear: () =>
                        setState(() => _draft = _draft.copyWith(isAdult: null)),
                  ),
                IncludeExcludeFilterChip(
                  label: context.t('Licensed'),
                  state: _boolState(_draft.isLicensed),
                  onInclude: () => setState(
                    () => _draft = _draft.copyWith(isLicensed: true),
                  ),
                  onExclude: () => setState(
                    () => _draft = _draft.copyWith(isLicensed: false),
                  ),
                  onClear: () => setState(
                    () => _draft = _draft.copyWith(isLicensed: null),
                  ),
                ),
                IncludeExcludeFilterChip(
                  label: context.t('In my list'),
                  state: _boolState(_draft.onList),
                  onInclude: () =>
                      setState(() => _draft = _draft.copyWith(onList: true)),
                  onExclude: () =>
                      setState(() => _draft = _draft.copyWith(onList: false)),
                  onClear: () =>
                      setState(() => _draft = _draft.copyWith(onList: null)),
                ),
              ],
            ),

            // Tags stay at the bottom because this can be the longest section.
            if (widget.loadingTags || widget.tags.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.lg),
              ExpansionTile(
                key: const PageStorageKey<String>('discovery-tag-filters'),
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: AppSpacing.sm),
                title: Text(context.t('Tags')),
                children: <Widget>[
                  if (widget.loadingTags) const LinearProgressIndicator(),
                  if (widget.tags.isNotEmpty)
                    Builder(builder: _buildTagControls),
                ],
              ),
            ],
            const SizedBox(height: AppSpacing.xl),

            Row(
              children: <Widget>[
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(
                      context,
                    ).pop(const _AniListDiscoveryFilter()),
                    child: Text(context.t('Reset')),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(_draft),
                    child: Text(context.t('Apply')),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _SingleSelectChips extends StatelessWidget {
  const _SingleSelectChips({
    required this.options,
    required this.selected,
    required this.onChanged,
  });

  final List<({String value, String label})> options;
  final String? selected;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.xs,
      children: options
          .map(
            (({String value, String label}) opt) => ChoiceChip(
              label: Text(context.t(opt.label)),
              selected: selected == opt.value,
              onSelected: (bool on) => onChanged(on ? opt.value : null),
            ),
          )
          .toList(),
    );
  }
}

// TMDB advanced filter sheet

class _TmdbDiscoveryFilterSheet extends StatefulWidget {
  const _TmdbDiscoveryFilterSheet({
    required this.initial,
    required this.selectedType,
  });

  final _TmdbDiscoveryFilter initial;
  final MediaType? selectedType;

  @override
  State<_TmdbDiscoveryFilterSheet> createState() =>
      _TmdbDiscoveryFilterSheetState();
}

class _TmdbDiscoveryFilterSheetState extends State<_TmdbDiscoveryFilterSheet> {
  late _TmdbDiscoveryFilter _draft;

  static const List<({int id, String label})> _movieGenres =
      <({int id, String label})>[
        (id: 28, label: 'Action'),
        (id: 12, label: 'Adventure'),
        (id: 16, label: 'Animation'),
        (id: 35, label: 'Comedy'),
        (id: 80, label: 'Crime'),
        (id: 99, label: 'Documentary'),
        (id: 18, label: 'Drama'),
        (id: 10751, label: 'Family'),
        (id: 14, label: 'Fantasy'),
        (id: 27, label: 'Horror'),
        (id: 9648, label: 'Mystery'),
        (id: 10749, label: 'Romance'),
        (id: 878, label: 'Science Fiction'),
        (id: 53, label: 'Thriller'),
        (id: 10752, label: 'War'),
        (id: 37, label: 'Western'),
      ];

  static const List<({int id, String label})> _tvGenres =
      <({int id, String label})>[
        (id: 10759, label: 'Action & Adventure'),
        (id: 16, label: 'Animation'),
        (id: 35, label: 'Comedy'),
        (id: 80, label: 'Crime'),
        (id: 99, label: 'Documentary'),
        (id: 18, label: 'Drama'),
        (id: 10751, label: 'Family'),
        (id: 10762, label: 'Kids'),
        (id: 9648, label: 'Mystery'),
        (id: 10765, label: 'Sci-Fi & Fantasy'),
        (id: 10768, label: 'War & Politics'),
        (id: 37, label: 'Western'),
      ];

  static const List<({String value, String label})> _languages =
      <({String value, String label})>[
        (value: 'en', label: 'English'),
        (value: 'ja', label: 'Japanese'),
        (value: 'ko', label: 'Korean'),
        (value: 'zh', label: 'Chinese'),
        (value: 'fr', label: 'French'),
        (value: 'de', label: 'German'),
        (value: 'es', label: 'Spanish'),
        (value: 'it', label: 'Italian'),
        (value: 'pt', label: 'Portuguese'),
        (value: 'ru', label: 'Russian'),
        (value: 'hi', label: 'Hindi'),
      ];

  static const List<({double? value, String label})> _ratingOptions =
      <({double? value, String label})>[
        (value: null, label: 'Any'),
        (value: 5.0, label: '5+'),
        (value: 6.0, label: '6+'),
        (value: 7.0, label: '7+'),
        (value: 7.5, label: '7.5+'),
        (value: 8.0, label: '8+'),
        (value: 9.0, label: '9+'),
      ];

  List<({int id, String label})> _genresForType(MediaType? type) {
    return switch (type) {
      MediaType.movie => _movieGenres,
      MediaType.anime =>
        _tvGenres.where((({int id, String label}) g) => g.id != 16).toList(),
      MediaType.manga => const <({int id, String label})>[],
      MediaType.series => _tvGenres,
      null => <({int id, String label})>[
        ..._movieGenres,
        ..._tvGenres.where(
          (({int id, String label}) g) =>
              _movieGenres.every((({int id, String label}) m) => m.id != g.id),
        ),
      ],
    };
  }

  @override
  void initState() {
    super.initState();
    _draft = widget.initial;
  }

  @override
  Widget build(BuildContext context) {
    final List<({int id, String label})> genres = _genresForType(
      widget.selectedType,
    );
    final bool showLanguage = widget.selectedType != MediaType.anime;
    final int currentYear = DateTime.now().year;
    final List<int?> years = <int?>[
      null,
      ...List<int>.generate(
        currentYear + 1 - 1900 + 1,
        (int i) => currentYear + 1 - i,
      ),
    ];

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (BuildContext context, ScrollController controller) {
        return ListView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.xl,
          ),
          children: <Widget>[
            // Genres
            CatalogFilterSectionHeader(context.t('Genres')),
            IncludeExcludeFilterGroup<int>(
              runSpacing: AppSpacing.xs,
              options: genres
                  .map(
                    (({int id, String label}) g) =>
                        (value: g.id, label: g.label),
                  )
                  .toList(),
              included: _draft.genreIds.toSet(),
              excluded: _draft.genreNotIds.toSet(),
              onChanged: (Set<int> included, Set<int> excluded) {
                setState(() {
                  _draft = _draft.copyWith(
                    genreIds: included.toList()..sort(),
                    genreNotIds: excluded.toList()..sort(),
                  );
                });
              },
            ),
            const SizedBox(height: AppSpacing.lg),

            // Min Rating
            CatalogFilterSectionHeader(context.t('Min Rating')),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: _ratingOptions
                  .map(
                    (({double? value, String label}) opt) => ChoiceChip(
                      label: Text(context.t(opt.label)),
                      selected: _draft.minRating == opt.value,
                      onSelected: (bool on) => setState(
                        () => _draft = _draft.copyWith(
                          minRating: on ? opt.value : null,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: AppSpacing.lg),

            // Year range
            CatalogFilterSectionHeader(context.t('Year Range')),
            Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        context.t('From'),
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                      DropdownButton<int?>(
                        isExpanded: true,
                        value: _draft.yearFrom,
                        items: years
                            .map(
                              (int? y) => DropdownMenuItem<int?>(
                                value: y,
                                child: Text(y?.toString() ?? context.t('Any')),
                              ),
                            )
                            .toList(),
                        onChanged: (int? val) => setState(
                          () => _draft = _draft.copyWith(yearFrom: val),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        context.t('To'),
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                      DropdownButton<int?>(
                        isExpanded: true,
                        value: _draft.yearTo,
                        items: years
                            .map(
                              (int? y) => DropdownMenuItem<int?>(
                                value: y,
                                child: Text(y?.toString() ?? context.t('Any')),
                              ),
                            )
                            .toList(),
                        onChanged: (int? val) => setState(
                          () => _draft = _draft.copyWith(yearTo: val),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),

            // Language (not for anime type)
            if (showLanguage) ...<Widget>[
              CatalogFilterSectionHeader(context.t('Original Language')),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: _languages
                    .map(
                      (({String value, String label}) lang) => ChoiceChip(
                        label: Text(context.t(lang.label)),
                        selected: _draft.originalLanguage == lang.value,
                        onSelected: (bool on) => setState(
                          () => _draft = _draft.copyWith(
                            originalLanguage: on ? lang.value : null,
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: AppSpacing.lg),
            ],

            Row(
              children: <Widget>[
                Expanded(
                  child: OutlinedButton(
                    onPressed: () =>
                        Navigator.of(context).pop(const _TmdbDiscoveryFilter()),
                    child: Text(context.t('Reset')),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(_draft),
                    child: Text(context.t('Apply')),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
