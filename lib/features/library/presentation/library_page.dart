import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_animations.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_fonts.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/content/content_safety_policy.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/include_exclude_filter_chip.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/page_heading.dart';
import '../../../core/widgets/page_refresh_indicator.dart';
import '../../../core/widgets/poster_image.dart';
import '../../../core/widgets/sheet_list.dart';
import '../../../core/widgets/tv_focusable.dart';
import '../../../core/widgets/tv_text_field_focus.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/anime_airing.dart';
import '../../../shared/models/library_item.dart';
import '../../../shared/models/media_item.dart';
import '../../../shared/utils/media_status_formatter.dart';
import '../../../shared/utils/score_label.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../catalog/application/catalog_status.dart';
import '../../catalog/presentation/catalog_offline_banner.dart';
import '../../downloads/application/downloads_provider.dart';
import '../../downloads/presentation/downloaded_tab.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart'
    show localizedCatalogTitle;
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../settings/application/settings_state.dart';
import '../../settings/data/workspace_preferences_store.dart';
import '../../tracking/application/anilist_favorite_provider.dart';
import '../../tracking/application/anilist_library_provider.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../../tracking/application/tracker_sync_coordinator.dart';
import '../../tracking/domain/tracker_models.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../../tracking/presentation/anilist_entry_editor.dart';
import '../application/canonical_library_repository.dart';
import '../application/library_refresh_controller.dart';
import '../application/local_library_provider.dart';
import 'library_collection.dart';
import 'library_collection_controls.dart';
import 'local_library_editor.dart';

// Constants

const Duration _kSlowFullListThreshold = Duration(seconds: 4);

const Set<AniListListStatus> _kPreviewStatuses = <AniListListStatus>{
  AniListListStatus.current,
  AniListListStatus.repeating,
};

List<AniListAnimeListFolder> _orderedFolders(List<AniListAnimeListFolder> src) {
  final Map<AniListListStatus, AniListAnimeListFolder> byStatus =
      <AniListListStatus, AniListAnimeListFolder>{};
  for (final AniListAnimeListFolder f in src) {
    if (f.status != null) byStatus[f.status!] = f;
  }
  final List<AniListAnimeListFolder> ordered = libraryStatusOrder
      .where(byStatus.containsKey)
      .map((AniListListStatus s) => byStatus[s]!)
      .where((AniListAnimeListFolder f) => f.entries.isNotEmpty)
      .toList(growable: false);
  final List<AniListAnimeListFolder> extras = src
      .where(
        (AniListAnimeListFolder folder) =>
            folder.entries.isNotEmpty &&
            (folder.status == null ||
                !libraryStatusOrder.contains(folder.status)),
      )
      .toList(growable: false);
  if (extras.isEmpty) {
    return ordered;
  }
  return <AniListAnimeListFolder>[...ordered, ...extras];
}

bool _hasAnyEntries(List<AniListAnimeListFolder> folders) {
  return folders.any(
    (AniListAnimeListFolder folder) => folder.entries.isNotEmpty,
  );
}

bool _isRenderableLibraryEntry(AniListAnimeListEntry entry) {
  final String title = entry.mediaItem.title.trim();
  if (title.isEmpty || title.toLowerCase() == 'saved media') return false;
  return !RegExp(
    r'^(anime|manga)\s*#\d+$',
    caseSensitive: false,
  ).hasMatch(title);
}

({
  List<AniListAnimeListFolder> folders,
  List<AniListAnimeListEntry> hiddenEntries,
})
_filterRenderableLibraryFolders(
  List<AniListAnimeListFolder> folders,
  bool Function(MediaItem) allowsMedia,
) {
  final Map<String, AniListAnimeListEntry> hidden =
      <String, AniListAnimeListEntry>{};
  final List<AniListAnimeListFolder> filtered = folders
      .map((AniListAnimeListFolder folder) {
        final List<AniListAnimeListEntry> entries = folder.entries
            .where((AniListAnimeListEntry entry) {
              if (!allowsMedia(entry.mediaItem)) return false;
              if (_isRenderableLibraryEntry(entry)) return true;
              final MediaIdentity identity = MediaIdentity.fromExternalIds(
                entry.mediaItem.externalIds,
                mediaId: entry.mediaItem.id,
              );
              hidden.putIfAbsent(jsonEncode(identity.toJson()), () => entry);
              return false;
            })
            .toList(growable: false);
        return AniListAnimeListFolder(
          name: folder.name,
          status: folder.status,
          entries: entries,
        );
      })
      .where((AniListAnimeListFolder folder) => folder.entries.isNotEmpty)
      .toList(growable: false);
  return (folders: filtered, hiddenEntries: hidden.values.toList());
}

String _unavailableEntryKey(AniListAnimeListEntry entry) => jsonEncode(
  MediaIdentity.fromExternalIds(
    entry.mediaItem.externalIds,
    mediaId: entry.mediaItem.id,
  ).toJson(),
);

enum _AniListTabPhase { loading, content, previewEmpty, empty, offline }

class _AniListStatusBannerState {
  const _AniListStatusBannerState({
    required this.message,
    this.isLoading = false,
    this.actionLabel,
    this.onAction,
    this.unavailableEntries = const <AniListAnimeListEntry>[],
    this.onIgnoreUnavailable,
  });

  final String message;
  final bool isLoading;
  final String? actionLabel;
  final Future<void> Function()? onAction;
  final List<AniListAnimeListEntry> unavailableEntries;
  final VoidCallback? onIgnoreUnavailable;
}

class _AniListTabViewState {
  const _AniListTabViewState({
    required this.phase,
    this.folders = const <AniListAnimeListFolder>[],
    this.loadingTitle,
    this.loadingMessage,
    this.offlineTitle,
    this.offlineMessage,
    this.banner,
    this.onRetry,
  });

  final _AniListTabPhase phase;
  final List<AniListAnimeListFolder> folders;
  final String? loadingTitle;
  final String? loadingMessage;
  final String? offlineTitle;
  final String? offlineMessage;
  final _AniListStatusBannerState? banner;
  final Future<void> Function()? onRetry;
}

bool _hasLibraryDownloads(WidgetRef ref, {required bool manga}) => ref.watch(
  downloadedTitlesProvider((
    catalog: CatalogMode.anilist,
    manga: manga,
  )).select((titles) => titles.isNotEmpty),
);

// Root page

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({this.initialManga, super.key});

  final bool? initialManga;

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage>
    with SingleTickerProviderStateMixin {
  TabController? _tabs;
  TabController get _mediaTabs => _tabs ??= TabController(
    length: 2,
    vsync: this,
    initialIndex: widget.initialManga == true ? 1 : 0,
    animationDuration: AppAnimations.duration(context, AppAnimations.quick),
  )..addListener(_mediaTabChanged);

  void _mediaTabChanged() {
    if (_mediaTabs.indexIsChanging ||
        _mediaTabs.index == (widget.initialManga == true ? 1 : 0)) {
      return;
    }
    updatePageQuery(context, {
      'type': _mediaTabs.index == 1 ? 'manga' : 'anime',
    });
  }

  @override
  void didUpdateWidget(LibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialManga != widget.initialManga) {
      _tabs?.index = widget.initialManga == true ? 1 : 0;
    }
  }

  late final AppLifecycleListener _lifecycle;
  bool _foreground = true;
  final _manualRefreshes = <String, LibraryRefreshRequest>{};
  LibraryRefreshController? _openedWorkspace;
  bool _firstRefreshPending = false;

  // A restored browser session can finish signing in after the initial
  // reconciliation ran. Join any running refresh and re-read each tab as
  // soon as it finishes, without waiting for the other trackers.
  void _refreshOnFirstOpen(LibraryRefreshController controller) {
    if (identical(controller, _openedWorkspace)) return;
    _openedWorkspace = controller;
    _firstRefreshPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await ref.read(settingsProvider.notifier).ready;
      bool current() =>
          mounted &&
          identical(_openedWorkspace, controller) &&
          identical(ref.read(libraryRefreshControllerProvider), controller) &&
          ref.read(catalogModeProvider) == CatalogMode.anilist;
      if (!current()) return;
      try {
        await Future.wait([
          for (final kind in ['anime', 'manga'])
            controller.refreshInBackground(kind, force: false).then((_) {
              if (!current()) return;
              ref.invalidate(
                kind == 'anime'
                    ? trackerLocalAnimeLibraryProvider
                    : trackerLocalMangaLibraryProvider,
              );
            }),
        ]);
      } finally {
        if (current()) setState(() => _firstRefreshPending = false);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () => _foreground = true,
      onPause: () => _foreground = false,
    );
  }

  Future<void> _refreshLibrary(String kind) async {
    if (!mounted || !_foreground) return;
    if (ref.read(catalogModeProvider) != CatalogMode.anilist) return;
    final refresh = ref.read(libraryRefreshControllerProvider);
    final request = refresh.refresh(kind);
    final firstGesture = !identical(_manualRefreshes[kind], request);
    _manualRefreshes[kind] = request;

    bool isCurrent() =>
        mounted &&
        identical(_manualRefreshes[kind], request) &&
        identical(ref.read(libraryRefreshControllerProvider), refresh) &&
        ModalRoute.of(context)?.isCurrent != false;

    if (firstGesture) {
      unawaited(
        request.result.then((issue) {
          if (isCurrent() && issue != null) {
            _showLibraryRefreshMessage(kind, issue);
          }
          if (identical(_manualRefreshes[kind], request)) {
            _manualRefreshes.remove(kind);
          }
        }),
      );
    }
    final finished = await request.waitForForeground();
    if (mounted && firstGesture && !finished && isCurrent()) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            context.t('Library refresh is still running in the background…'),
          ),
        ),
      );
    }
  }

  void _showLibraryRefreshMessage(
    String kind,
    TrackerLibraryRefreshIssue issue,
  ) {
    if (issue == TrackerLibraryRefreshIssue.unavailable &&
        kind == 'anime' &&
        ref.read(libraryOfflineNoticeProvider) != null) {
      return;
    }
    final message = switch (issue) {
      TrackerLibraryRefreshIssue.accountApproval =>
        'Review the catalog account to import its library.',
      TrackerLibraryRefreshIssue.authentication =>
        'Reconnect the selected catalog account to refresh your library.',
      TrackerLibraryRefreshIssue.rateLimited =>
        'The catalog is limiting requests. Try refreshing again later.',
      TrackerLibraryRefreshIssue.unavailable =>
        'Could not update the library from the catalog.',
      TrackerLibraryRefreshIssue.noSource =>
        'Connect a catalog to refresh your library.',
    };
    final action = switch (issue) {
      TrackerLibraryRefreshIssue.accountApproval => (
        title: 'Import library',
        route: AppRoutes.libraryImport,
      ),
      TrackerLibraryRefreshIssue.authentication ||
      TrackerLibraryRefreshIssue.noSource => (
        title: 'Settings',
        route: AppRoutes.settingsConnections,
      ),
      _ => null,
    };
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(context.t(message)),
        action: action == null
            ? null
            : SnackBarAction(
                label: context.t(action.title),
                onPressed: () => context.push(action.route),
              ),
      ),
    );
  }

  Widget _refreshable(String kind, Widget child) => _LibraryRefreshScope(
    onRefresh: () => _refreshLibrary(kind),
    child: child,
  );

  @override
  void dispose() {
    _tabs?.dispose();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final CatalogMode mode = ref.watch(catalogModeProvider);
    final SettingsState settings = ref.watch(settingsProvider);
    final String workspaceId = ref.watch(
      libraryWorkspaceScopeProvider.select(
        (LibraryWorkspaceScope value) => value.workspaceId,
      ),
    );

    if (mode == CatalogMode.tmdb) {
      _openedWorkspace = null;
      _firstRefreshPending = false;
      final localLibrary = ref
          .watch(localLibraryProvider)
          .where(
            (LibraryItem item) =>
                item.mediaItem.id.startsWith('tmdb:') &&
                policy.allowsMedia(item.mediaItem),
          )
          .toList(growable: false);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const _LibraryHeading(),
          Expanded(
            child: _LocalLibraryView(
              key: ValueKey<String>('local-library:$workspaceId'),
              items: localLibrary,
            ),
          ),
        ],
      );
    }

    if (kIsWeb &&
        (settings.hasAniListSession ||
            settings.hasMalSession ||
            settings.hasShikimoriSession)) {
      _refreshOnFirstOpen(ref.watch(libraryRefreshControllerProvider));
    } else {
      _openedWorkspace = null;
      _firstRefreshPending = false;
    }

    // The visible Library is always the reactive canonical SQLite view.
    // Connected trackers reconcile into it in the background; they never own
    // page loading or replace the currently rendered collection.
    // Check the whole collection, independent of the selected folder, query
    // and filters. Keep the last snapshot during a background refresh.
    bool hasTitles(AsyncValue<TrackerLocalAnimeLibrary> snapshot) =>
        snapshot.value?.folders.any(
          (folder) => folder.entries.any(
            (entry) => policy.allowsMedia(entry.mediaItem),
          ),
        ) ??
        false;

    // Add-on downloads can exist without any corresponding tracker entries.
    final hasAnime =
        ref.watch(trackerLocalAnimeLibraryProvider.select(hasTitles)) ||
        _hasLibraryDownloads(ref, manga: false);
    final hasManga =
        ref.watch(trackerLocalMangaLibraryProvider.select(hasTitles)) ||
        _hasLibraryDownloads(ref, manga: true);
    // Never cover cached titles. An empty local snapshot alone does not
    // mean the selected tracker has returned an empty list.
    final waitingForList = _firstRefreshPending && !hasAnime && !hasManga;
    final showTabs = hasAnime && hasManga;
    final preferManga = widget.initialManga == true;

    Widget library({required bool manga}) {
      final kind = manga ? 'manga' : 'anime';
      return _refreshable(
        kind,
        _AniListDataTab(
          key: ValueKey<String>('$kind-library:$workspaceId'),
          connected: false,
          waitingForList: waitingForList,
          mediaType: manga ? 'MANGA' : 'ANIME',
          defaultPage: settings.anilistLibraryDefaultPage,
          emptyMessage: manga
              ? 'Add manga to your MiruShin Library to see it here.'
              : 'Add anime to your MiruShin Library to see it here.',
        ),
      );
    }

    // Do not wrap the tab views in a NestedScrollView. Its shared inner
    // controller is attached to every kept-alive folder view; desktop's
    // interactive Scrollbar requires exactly one ScrollPosition per
    // controller and otherwise throws as soon as any folder is scrolled.
    // The library header is static, so independent folder scroll views are the
    // correct ownership model here and retain native desktop scrollbars.
    final page = Column(
      key: const ValueKey<String>('library-page-scroll-view'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _LibraryHeading(),
        CatalogOfflineBanner(
          horizontalInset: AppSpacing.lg,
          noticeProvider: libraryOfflineNoticeProvider,
        ),
        if (!waitingForList) const _LibraryAccountReviewBanner(),
        if (showTabs)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              0,
              AppSpacing.lg,
              AppSpacing.sm,
            ),
            child: TabBar(
              controller: _mediaTabs,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              dividerColor: Theme.of(context).dividerColor,
              tabs: <Widget>[
                Tab(text: context.t('Anime')),
                Tab(text: context.t('Manga')),
              ],
            ),
          ),
        Expanded(
          child: showTabs
              ? TabBarView(
                  controller: _mediaTabs,
                  children: [library(manga: false), library(manga: true)],
                )
              : library(manga: hasManga || (!hasAnime && preferManga)),
        ),
      ],
    );
    return page;
  }
}

class _LibraryAccountReviewBanner extends ConsumerWidget {
  const _LibraryAccountReviewBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final source = settings.effectivePrimaryTrackerSource;
    final int? accountId = switch (source) {
      TrackerSource.anilist =>
        settings.hasAniListSession ? settings.anilistViewerId : null,
      TrackerSource.mal => settings.hasMalSession ? settings.malViewerId : null,
      TrackerSource.shikimori =>
        settings.hasShikimoriSession ? settings.shikimoriViewerId : null,
    };
    if (accountId == null) return const SizedBox.shrink();
    final previews = ref
        .watch(pendingProviderAccountPreviewsProvider)
        .asData
        ?.value;
    final pending = previews?.any(
      (preview) =>
          preview.provider == source.name && preview.accountId == '$accountId',
    );
    if (pending != true) return const SizedBox.shrink();
    return MaterialBanner(
      leading: const Icon(Icons.shield_outlined),
      content: Text(
        context.t('Review the catalog account to import its library.'),
      ),
      actions: [
        TextButton(
          onPressed: () => context.push(AppRoutes.libraryImport),
          child: Text(context.t('Import library')),
        ),
      ],
    );
  }
}

class _LibraryHeading extends StatelessWidget {
  const _LibraryHeading();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
    child: PageHeading(context.t('Library'), showBackIfPushed: true),
  );
}

class _AniListDataTab extends ConsumerStatefulWidget {
  const _AniListDataTab({
    super.key,
    required this.connected,
    required this.waitingForList,
    required this.mediaType,
    required this.defaultPage,
    required this.emptyMessage,
  });

  final bool connected;
  final bool waitingForList;
  final String mediaType;
  final AniListLibraryDefaultPage defaultPage;
  final String emptyMessage;

  @override
  ConsumerState<_AniListDataTab> createState() => _AniListDataTabState();
}

class _AniListDataTabState extends ConsumerState<_AniListDataTab>
    with AutomaticKeepAliveClientMixin {
  Timer? _slowFullListTimer;
  DateTime? _fullListPendingSince;
  bool _showSlowFullList = false;
  late final String _ignoredUnavailableKey;
  Set<String> _ignoredUnavailable = <String>{};

  @override
  void initState() {
    super.initState();
    final String workspace = ref
        .read(libraryWorkspaceScopeProvider)
        .workspaceId;
    _ignoredUnavailableKey =
        'library.unavailableNoticeIgnored.v1.$workspace.${widget.mediaType.toLowerCase()}';
    unawaited(_loadIgnoredUnavailable());
  }

  Future<void> _loadIgnoredUnavailable() async {
    try {
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _ignoredUnavailable = <String>{
          ..._ignoredUnavailable,
          ...?preferences.getStringList(_ignoredUnavailableKey),
        };
      });
    } on Object catch (error) {
      debugPrint('Could not read ignored Library notices: $error');
    }
  }

  List<AniListAnimeListEntry> _visibleUnavailable(
    List<AniListAnimeListEntry> entries,
  ) => entries
      .where(
        (AniListAnimeListEntry entry) =>
            !_ignoredUnavailable.contains(_unavailableEntryKey(entry)),
      )
      .toList(growable: false);

  void _ignoreUnavailable(List<AniListAnimeListEntry> entries) {
    setState(() {
      _ignoredUnavailable = <String>{
        ..._ignoredUnavailable,
        ...entries.map(_unavailableEntryKey),
      };
    });
    unawaited(_saveIgnoredUnavailable());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          context.t('Notice hidden. The entries and sync are unchanged.'),
        ),
      ),
    );
  }

  Future<void> _saveIgnoredUnavailable() async {
    try {
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      await preferences.setStringList(
        _ignoredUnavailableKey,
        _ignoredUnavailable.toList(growable: false),
      );
    } on Object catch (error) {
      debugPrint('Could not save ignored Library notices: $error');
    }
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _slowFullListTimer?.cancel();
    super.dispose();
  }

  void _syncSlowFullListState(bool waitingForFirstFullResult) {
    if (!waitingForFirstFullResult) {
      _slowFullListTimer?.cancel();
      _slowFullListTimer = null;
      _fullListPendingSince = null;
      _showSlowFullList = false;
      return;
    }

    _fullListPendingSince ??= DateTime.now();
    if (_showSlowFullList) {
      return;
    }

    final Duration elapsed = DateTime.now().difference(_fullListPendingSince!);
    if (elapsed >= _kSlowFullListThreshold) {
      _showSlowFullList = true;
      _slowFullListTimer?.cancel();
      _slowFullListTimer = null;
      return;
    }

    _slowFullListTimer ??= Timer(_kSlowFullListThreshold - elapsed, () {
      if (!mounted) return;
      setState(() {
        _showSlowFullList = true;
        _slowFullListTimer = null;
      });
    });
  }

  String get _previewLoadingTitle => widget.mediaType == 'MANGA'
      ? 'Loading your AniList manga library...'
      : 'Loading your AniList anime library...';

  String get _previewLoadingMessage => widget.mediaType == 'MANGA'
      ? 'Fetching reading and rereading first.'
      : 'Fetching watching and rewatching first.';

  String get _fullListBannerMessage => widget.mediaType == 'MANGA'
      ? _showSlowFullList
            ? 'Still loading full list. Showing Reading and Rereading while AniList catches up.'
            : 'Loading full list in the background. Showing Reading and Rereading first.'
      : _showSlowFullList
      ? 'Still loading full list. Showing Watching and Rewatching while AniList catches up.'
      : 'Loading full list in the background. Showing Watching and Rewatching first.';

  String get _fullListUnavailableMessage => widget.mediaType == 'MANGA'
      ? 'Full list unavailable right now. Showing Reading and Rereading only.'
      : 'Full list unavailable right now. Showing Watching and Rewatching only.';

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // Library rendering is local-first and never requires an AniList session.
    // Provider APIs only reconcile changes into this canonical SQLite view.
    if (!widget.connected) {
      final AsyncValue<TrackerLocalAnimeLibrary> local = ref.watch(
        widget.mediaType == 'MANGA'
            ? trackerLocalMangaLibraryProvider
            : trackerLocalAnimeLibraryProvider,
      );
      final List<TrackerLibraryOptimisticMutation> optimisticMutations =
          widget.mediaType == 'MANGA'
          ? const <TrackerLibraryOptimisticMutation>[]
          : ref.watch(trackerLibraryOptimisticMutationsProvider);
      return local.when(
        skipLoadingOnReload: true,
        loading: () =>
            _AniListLoadingState(title: context.t('Loading library…')),
        error: (Object error, StackTrace stackTrace) => _AniListTabContent(
          state: _AniListTabViewState(
            phase: _AniListTabPhase.offline,
            offlineTitle: 'Local Library is unavailable',
            offlineMessage: context.t(
              error is TimeoutException
                  ? 'The local library is taking too long to open. Try closing any other MiruShin tabs, then retry.'
                  : 'Could not read the local library. Try again.',
            ),
            onRetry: () async {
              retryLocalLibrary(ref);
            },
          ),
          mediaType: widget.mediaType,
          defaultPage: widget.defaultPage,
          emptyMessage: widget.emptyMessage,
        ),
        data: (TrackerLocalAnimeLibrary value) {
          final List<AniListAnimeListFolder> effectiveFolders =
              effectiveTrackerAnimeLibrary(
                providerFolders: const <AniListAnimeListFolder>[],
                local: value,
                optimistic: optimisticMutations,
                useLocalFallback: true,
              );
          final filtered = _filterRenderableLibraryFolders(
            effectiveFolders,
            ref.watch(metadataContentPolicyProvider).allowsMedia,
          );
          if (filtered.folders.isEmpty &&
              (widget.waitingForList || (kIsWeb && local.isLoading))) {
            return _AniListLoadingState(title: context.t('Loading library…'));
          }
          final List<AniListAnimeListEntry> unavailable = _visibleUnavailable(
            filtered.hiddenEntries,
          );
          final _AniListStatusBannerState? banner = unavailable.isEmpty
              ? null
              : _AniListStatusBannerState(
                  message: context.tf(
                    'Some library entries are temporarily unavailable ({count}). Metadata will retry automatically.',
                    <String, Object?>{'count': unavailable.length},
                  ),
                  actionLabel: 'Retry',
                  onAction: () => refreshAniListLibraryForMediaType(
                    ProviderScope.containerOf(context, listen: false),
                    mediaType: widget.mediaType,
                  ),
                  unavailableEntries: unavailable,
                  onIgnoreUnavailable: () => _ignoreUnavailable(unavailable),
                );
          return _AniListTabContent(
            state: _AniListTabViewState(
              phase: filtered.folders.isEmpty
                  ? _AniListTabPhase.empty
                  : _AniListTabPhase.content,
              folders: _orderedFolders(filtered.folders),
              banner: banner,
            ),
            mediaType: widget.mediaType,
            defaultPage: widget.defaultPage,
            emptyMessage: widget.mediaType == 'MANGA'
                ? 'Add manga to your MiruShin Library to see it here.'
                : 'Add anime to your MiruShin Library to see it here.',
          );
        },
      );
    }

    final CatalogOfflineNotice? offlineNotice = ref.watch(
      catalogOfflineNoticeProvider,
    );
    final CatalogOfflineNotice? anilistOfflineNotice =
        offlineNotice?.mode == CatalogMode.anilist ? offlineNotice : null;
    final bool isMangaTab = widget.mediaType == 'MANGA';
    final bool wantsRussianTitles =
        ref.watch(aniListEffectiveTitleLanguageProvider) == 'RUSSIAN';

    // AniList keeps its richer presentation when connected. Without AniList,
    // the provider-neutral snapshot supplies the view from MAL/Shikimori.
    // Every connected provider is reconciled independently in either path.
    final bool useTrackerSource = ref.watch(
      settingsProvider.select((SettingsState s) => !s.hasAniListSession),
    );

    final AsyncValue<List<AniListAnimeListFolder>> previewLists =
        widget.mediaType == 'MANGA'
        ? useTrackerSource
              ? ref.watch(trackerMangaListProvider)
              : ref.watch(anilistMangaPreviewListProvider)
        : useTrackerSource
        ? ref.watch(trackerAnimeListProvider)
        : ref.watch(anilistAnimePreviewListProvider);
    final List<AniListAnimeListFolder> previewFolders = previewLists.maybeWhen(
      skipLoadingOnReload: true,
      data: (List<AniListAnimeListFolder> value) => _orderedFolders(value),
      orElse: () => const <AniListAnimeListFolder>[],
    );
    final AniListLibraryLoadStatus fullLoadStatus =
        watchAniListLibraryLoadStatus(ref, mediaType: widget.mediaType);
    final AsyncValue<List<AniListAnimeListFolder>> fullLists =
        widget.mediaType == 'MANGA'
        ? useTrackerSource
              ? ref.watch(trackerMangaListProvider)
              : ref.watch(anilistMangaListProvider)
        : useTrackerSource
        ? ref.watch(trackerAnimeListProvider)
        : ref.watch(anilistAnimeListProvider);
    final List<AniListAnimeListFolder> fullFolders =
        fullLists.maybeWhen(
          skipLoadingOnReload: true,
          data: (List<AniListAnimeListFolder> value) => _orderedFolders(value),
          orElse: () => const <AniListAnimeListFolder>[],
        ) ??
        const <AniListAnimeListFolder>[];

    final AsyncValue<List<AniListAnimeListFolder>>? previewRussianLists =
        wantsRussianTitles && !useTrackerSource
        ? ref.watch(
            isMangaTab
                ? anilistMangaPreviewRussianListProvider
                : anilistAnimePreviewRussianListProvider,
          )
        : null;
    final AsyncValue<List<AniListAnimeListFolder>>? fullRussianLists =
        wantsRussianTitles && !useTrackerSource && fullLists.hasValue
        ? ref.watch(
            isMangaTab
                ? anilistMangaRussianListProvider
                : anilistAnimeRussianListProvider,
          )
        : null;

    final List<AniListAnimeListFolder> basePreviewDisplayFolders =
        previewRussianLists?.maybeWhen(
          skipLoadingOnReload: true,
          data: (List<AniListAnimeListFolder> value) => _orderedFolders(value),
          orElse: () => previewFolders,
        ) ??
        previewFolders;
    final List<AniListAnimeListFolder> baseFullDisplayFolders =
        fullRussianLists?.maybeWhen(
          skipLoadingOnReload: true,
          data: (List<AniListAnimeListFolder> value) => _orderedFolders(value),
          orElse: () => fullFolders,
        ) ??
        fullFolders;
    final TrackerLocalAnimeLibrary? localAnimeLibrary = ref
        .watch(
          widget.mediaType == 'MANGA'
              ? trackerLocalMangaLibraryProvider
              : trackerLocalAnimeLibraryProvider,
        )
        .maybeWhen(
          skipLoadingOnReload: true,
          data: (TrackerLocalAnimeLibrary value) => value,
          orElse: () => null,
        );
    final List<TrackerLibraryOptimisticMutation> optimisticMutations =
        widget.mediaType == 'MANGA'
        ? const <TrackerLibraryOptimisticMutation>[]
        : ref.watch(trackerLibraryOptimisticMutationsProvider);
    final List<AniListAnimeListFolder> previewDisplayFolders = _orderedFolders(
      effectiveTrackerAnimeLibrary(
        providerFolders: basePreviewDisplayFolders,
        local: localAnimeLibrary,
        optimistic: optimisticMutations,
        useLocalFallback: !previewLists.hasValue,
        statuses: _kPreviewStatuses,
      ),
    );
    final List<AniListAnimeListFolder> fullDisplayFolders = _orderedFolders(
      effectiveTrackerAnimeLibrary(
        providerFolders: baseFullDisplayFolders,
        local: localAnimeLibrary,
        optimistic: optimisticMutations,
        useLocalFallback:
            !fullLists.hasValue ||
            (!useTrackerSource && fullLoadStatus.isFailed),
      ),
    );

    final bool fullResolved = fullLists.hasValue || fullLists.hasError;
    final bool fullSucceeded =
        fullLoadStatus.phase == AniListLibraryLoadPhase.success;
    final bool previewRussianPending =
        wantsRussianTitles &&
        previewRussianLists != null &&
        previewRussianLists.isLoading &&
        !previewRussianLists.hasValue;
    final bool fullRussianPending =
        wantsRussianTitles &&
        fullRussianLists != null &&
        fullRussianLists.isLoading &&
        !fullRussianLists.hasValue;
    final bool hasPreviewContent = previewDisplayFolders.isNotEmpty;
    final bool hasFullContent = fullDisplayFolders.isNotEmpty;
    // Spinner while no content yet and at least one provider is doing its first load
    final bool waitingForInitialPreview =
        !hasPreviewContent &&
        !hasFullContent &&
        ((previewLists.isLoading && !previewLists.hasValue) ||
            (fullLists.isLoading && !fullLists.hasValue));
    // Banner while preview has content but full list hasn't produced results yet
    final bool waitingForFirstFullResult =
        hasPreviewContent &&
        !hasFullContent &&
        fullLists.isLoading &&
        !fullLists.hasValue;
    _syncSlowFullListState(waitingForFirstFullResult);

    final List<AniListAnimeListFolder> rawDisplayFolders = hasFullContent
        ? fullDisplayFolders
        : hasPreviewContent
        ? previewDisplayFolders
        : const <AniListAnimeListFolder>[];
    final filteredDisplay = _filterRenderableLibraryFolders(
      rawDisplayFolders,
      ref.watch(metadataContentPolicyProvider).allowsMedia,
    );
    final List<AniListAnimeListFolder> displayFolders = filteredDisplay.folders;
    final bool fullUnavailable =
        hasPreviewContent && !hasFullContent && fullLoadStatus.isFailed;
    final bool showOfflinePlaceholder =
        displayFolders.isEmpty &&
        fullLoadStatus.isFailed &&
        !fullLists.isLoading;
    final bool showEmptyPlaceholder =
        displayFolders.isEmpty &&
        fullSucceeded &&
        fullResolved &&
        !fullLists.isLoading &&
        !fullLoadStatus.isFailed &&
        !_hasAnyEntries(previewDisplayFolders) &&
        !_hasAnyEntries(fullDisplayFolders);

    _AniListStatusBannerState? banner;
    if (waitingForFirstFullResult) {
      banner = _AniListStatusBannerState(
        message: context.t(_fullListBannerMessage),
        isLoading: true,
      );
    } else if (fullUnavailable) {
      final String? errorDetail = anilistOfflineNotice?.detail;
      banner = _AniListStatusBannerState(
        message: errorDetail != null
            ? '${context.t(_fullListUnavailableMessage)}\n'
                  '${context.tf('Error: {error}', {'error': context.l10n.message(errorDetail)})}'
            : context.t(_fullListUnavailableMessage),
        actionLabel: 'Retry',
        onAction: () => retryAniListFullListForMediaType(
          ProviderScope.containerOf(context, listen: false),
          mediaType: widget.mediaType,
        ),
      );
    } else if ((hasFullContent && fullRussianPending) ||
        (!hasFullContent && hasPreviewContent && previewRussianPending)) {
      banner = _AniListStatusBannerState(
        message: context.t('Updating Russian titles in the background.'),
        isLoading: true,
      );
    }
    final List<AniListAnimeListEntry> unavailable = _visibleUnavailable(
      filteredDisplay.hiddenEntries,
    );
    if (unavailable.isNotEmpty) {
      final String unavailableMessage = context.tf(
        'Some library entries are temporarily unavailable ({count}). Metadata will retry automatically.',
        <String, Object?>{'count': unavailable.length},
      );
      banner = _AniListStatusBannerState(
        message: banner == null
            ? unavailableMessage
            : '${banner.message}\n$unavailableMessage',
        isLoading: banner?.isLoading ?? false,
        actionLabel: 'Retry',
        onAction: () => refreshAniListLibraryForMediaType(
          ProviderScope.containerOf(context, listen: false),
          mediaType: widget.mediaType,
        ),
        unavailableEntries: unavailable,
        onIgnoreUnavailable: () => _ignoreUnavailable(unavailable),
      );
    }

    final _AniListTabViewState state;
    if (waitingForInitialPreview) {
      state = _AniListTabViewState(
        phase: _AniListTabPhase.loading,
        loadingTitle: _previewLoadingTitle,
        loadingMessage: _previewLoadingMessage,
      );
    } else if (showOfflinePlaceholder) {
      state = _AniListTabViewState(
        phase: _AniListTabPhase.offline,
        offlineTitle: anilistOfflineNotice == null
            ? 'AniList is temporarily unavailable'
            : context.tf(anilistOfflineNotice.titleKey, {
                'source': anilistOfflineNotice.sourceName,
              }),
        offlineMessage: anilistOfflineNotice == null
            ? 'MiruShin cannot load this page yet because the AniList full list request failed. Please try again later.'
            : context.tf(anilistOfflineNotice.messageKey, {
                'source': anilistOfflineNotice.sourceName,
                'fallback': anilistOfflineNotice.fallbackSourceName,
              }),
        onRetry: () => refreshAniListLibraryForMediaType(
          ProviderScope.containerOf(context, listen: false),
          mediaType: widget.mediaType,
        ),
      );
    } else if (showEmptyPlaceholder) {
      state = const _AniListTabViewState(phase: _AniListTabPhase.empty);
    } else {
      state = _AniListTabViewState(
        phase: _AniListTabPhase.content,
        folders: displayFolders,
        banner: banner,
      );
    }

    return _AniListTabContent(
      state: state,
      mediaType: widget.mediaType,
      defaultPage: widget.defaultPage,
      emptyMessage: widget.emptyMessage,
    );
  }
}

// AniList tab content

class _AniListTabContent extends ConsumerWidget {
  const _AniListTabContent({
    required this.state,
    required this.mediaType,
    required this.defaultPage,
    required this.emptyMessage,
  });

  final _AniListTabViewState state;
  final String mediaType;
  final AniListLibraryDefaultPage defaultPage;
  final String emptyMessage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final content = _buildContent(context);
    if ((state.phase == _AniListTabPhase.empty ||
            state.phase == _AniListTabPhase.offline) &&
        _hasLibraryDownloads(ref, manga: mediaType == 'MANGA')) {
      // Start on local files, keeping discovery or retry available under All.
      return _AniListView(
        folders: const [],
        mediaType: mediaType,
        defaultPage: defaultPage,
        emptyView: content,
      );
    }
    return content;
  }

  Widget _buildContent(BuildContext context) {
    if (state.phase == _AniListTabPhase.loading) {
      return _AniListLoadingState(
        title: state.loadingTitle!,
        message: state.loadingMessage,
      );
    }
    if (state.phase == _AniListTabPhase.offline &&
        state.offlineTitle != null &&
        state.offlineMessage != null) {
      return NeutralPlaceholder(
        title: state.offlineTitle!,
        message: state.offlineMessage!,
        icon: Icons.cloud_off_rounded,
        height: 300,
        action: FilledButton.icon(
          onPressed: () {
            final Future<void> Function()? onRetry = state.onRetry;
            if (onRetry != null) {
              unawaited(onRetry());
            }
          },
          icon: const Icon(Icons.refresh_rounded),
          label: Text(context.t('Retry')),
        ),
      );
    }
    if (state.phase == _AniListTabPhase.previewEmpty) {
      return Column(
        children: <Widget>[
          if (state.banner != null) _AniListBannerBox(banner: state.banner!),
          Expanded(
            child: NeutralPlaceholder(
              title: state.loadingTitle ?? 'Preview list is empty',
              message: state.loadingMessage ?? '',
              icon: Icons.playlist_add_check_rounded,
              height: 300,
            ),
          ),
        ],
      );
    }
    if (state.phase == _AniListTabPhase.empty) {
      final Widget placeholder = _LibraryRefreshScope.wrap(
        context,
        CustomScrollView(
          physics: AdaptivePage.refreshPhysics,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.sm,
                AppSpacing.lg,
                AppSpacing.xl,
              ),
              sliver: SliverToBoxAdapter(
                child: NeutralPlaceholder(
                  title: 'Library is empty',
                  message: emptyMessage,
                  icon: Icons.video_library_outlined,
                  height: 300,
                  action: FilledButton.tonalIcon(
                    onPressed: () => context.push(
                      AppRoutes.discoveryPath(
                        anilistKind: mediaType.toLowerCase(),
                      ),
                    ),
                    icon: const Icon(Icons.explore_outlined),
                    label: Text(context.t('Discovery')),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
      if (state.banner == null) return placeholder;
      return Column(
        children: <Widget>[
          _AniListBannerBox(banner: state.banner!),
          Expanded(child: placeholder),
        ],
      );
    }
    final Widget libraryView = _AniListView(
      folders: state.folders,
      mediaType: mediaType,
      defaultPage: defaultPage,
    );
    if (state.banner == null) {
      return libraryView;
    }
    return Column(
      children: <Widget>[
        _AniListBannerBox(banner: state.banner!),
        Expanded(child: libraryView),
      ],
    );
  }
}

class _AniListBannerBox extends StatelessWidget {
  const _AniListBannerBox({required this.banner});

  final _AniListStatusBannerState banner;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        child: _AniListStatusBanner(banner: banner),
      ),
    );
  }
}

class _AniListStatusBanner extends StatelessWidget {
  const _AniListStatusBanner({required this.banner});

  final _AniListStatusBannerState banner;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (banner.isLoading)
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2.4),
              ),
            )
          else
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(Icons.info_outline_rounded, size: 18),
            ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  banner.message,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                if (banner.actionLabel != null ||
                    banner.unavailableEntries.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.xs,
                      children: <Widget>[
                        if (banner.actionLabel != null &&
                            banner.onAction != null)
                          TextButton.icon(
                            onPressed: () => unawaited(banner.onAction!.call()),
                            icon: const Icon(Icons.refresh_rounded, size: 16),
                            label: Text(context.t(banner.actionLabel!)),
                          ),
                        if (banner.unavailableEntries.isNotEmpty)
                          TextButton.icon(
                            onPressed: () => _showUnavailableDetails(
                              context,
                              banner.unavailableEntries,
                            ),
                            icon: const Icon(
                              Icons.info_outline_rounded,
                              size: 16,
                            ),
                            label: Text(context.t('More details')),
                          ),
                        if (banner.onIgnoreUnavailable != null)
                          TextButton.icon(
                            onPressed: banner.onIgnoreUnavailable,
                            icon: const Icon(
                              Icons.visibility_off_outlined,
                              size: 16,
                            ),
                            label: Text(context.t('Ignore')),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> _showUnavailableDetails(
  BuildContext context,
  List<AniListAnimeListEntry> entries,
) => showDialog<void>(
  context: context,
  builder: (BuildContext dialogContext) => AlertDialog(
    title: Text(dialogContext.t('Unavailable library entries')),
    content: SizedBox(
      width: 520,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              dialogContext.t(
                'These entries are saved locally, but their titles are missing or only contain placeholder text. They stay in your library and continue syncing.',
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            for (final AniListAnimeListEntry entry in entries)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  entry.mediaItem.title.trim().isEmpty
                      ? dialogContext.t('Unnamed entry')
                      : entry.mediaItem.title,
                ),
                subtitle: Text(
                  '${dialogContext.t(libraryStatusLabel(entry.status, manga: entry.mediaItem.isReading))} · '
                  '${_unavailableEntryIds(entry)}',
                ),
              ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              dialogContext.t(
                'Retry asks trackers for metadata again. Ignore only hides this notice on this device; it does not delete entries or stop sync.',
              ),
              style: Theme.of(dialogContext).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    ),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.of(dialogContext).pop(),
        child: Text(dialogContext.t('Close')),
      ),
    ],
  ),
);

String _unavailableEntryIds(AniListAnimeListEntry entry) {
  final List<String> ids = <String>[
    for (final String provider in <String>['anilist', 'mal', 'shikimori'])
      if ((entry.mediaItem.externalIds[provider] ?? '').trim().isNotEmpty)
        '$provider: ${entry.mediaItem.externalIds[provider]}',
  ];
  return ids.isEmpty ? entry.mediaItem.id : ids.join(' · ');
}

class _AniListLoadingState extends StatelessWidget {
  const _AniListLoadingState({required this.title, this.message});

  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SizedBox(
            width: 36,
            height: 36,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
          const SizedBox(height: AppSpacing.md),
          AppText(
            context.t(title),
            style: Theme.of(context).textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          if (message != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              context.t(message!),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: AppThemeExtension.of(context).textMutedColor,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }
}

// AniList tabbed view

class _AniListView extends ConsumerStatefulWidget {
  const _AniListView({
    required this.folders,
    required this.mediaType,
    required this.defaultPage,
    this.emptyView,
  });

  final List<AniListAnimeListFolder> folders;
  final String mediaType;
  final AniListLibraryDefaultPage defaultPage;
  final Widget? emptyView;

  @override
  ConsumerState<_AniListView> createState() => _AniListViewState();
}

class _AniListViewState extends ConsumerState<_AniListView>
    with TickerProviderStateMixin {
  TabController? _tabController;
  TabController get _tab => _tabController!;
  int _activeTabIndex = 0;

  int get _extraTabCount => offlineDownloadsAvailable ? 1 : 0;

  List<AniListAnimeListFolder> get _viewFolders {
    final List<AniListAnimeListEntry> uniqueEntries = <AniListAnimeListEntry>[];
    for (final AniListAnimeListFolder folder in widget.folders) {
      for (final AniListAnimeListEntry entry in folder.entries) {
        final MediaIdentity identity = MediaIdentity.fromExternalIds(
          entry.mediaItem.externalIds,
          mediaId: entry.mediaItem.id,
        );
        final int existingIndex = uniqueEntries.indexWhere(
          (AniListAnimeListEntry existing) => MediaIdentity.fromExternalIds(
            existing.mediaItem.externalIds,
            mediaId: existing.mediaItem.id,
          ).matches(identity),
        );
        if (existingIndex < 0) {
          uniqueEntries.add(entry);
        } else {
          uniqueEntries[existingIndex] = entry;
        }
      }
    }
    return <AniListAnimeListFolder>[
      AniListAnimeListFolder(name: 'All', status: null, entries: uniqueEntries),
      ...widget.folders,
    ];
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final duration = AppAnimations.duration(context, AppAnimations.quick);
    final previous = _tabController;
    if (previous?.animationDuration == duration) return;
    final folders = _viewFolders;
    _replaceTabController(
      length: folders.length + _extraTabCount,
      index:
          previous?.index ?? _defaultFolderIndex(folders, widget.defaultPage),
      duration: duration,
    );
  }

  @override
  void didUpdateWidget(_AniListView old) {
    super.didUpdateWidget(old);
    final folders = _viewFolders;
    final nextLength = folders.length + _extraTabCount;
    final defaultChanged = old.defaultPage != widget.defaultPage;
    if (_tab.length != nextLength) {
      _replaceTabController(
        length: nextLength,
        index: defaultChanged || widget.emptyView != null
            ? _defaultFolderIndex(folders, widget.defaultPage)
            : offlineDownloadsAvailable && _tab.index == _tab.length - 1
            ? nextLength - 1
            : _tab.index.clamp(0, nextLength - 1),
        duration: _tab.animationDuration,
      );
    } else if (defaultChanged) {
      _tab.animateTo(_defaultFolderIndex(folders, widget.defaultPage));
    }
  }

  void _replaceTabController({
    required int length,
    required int index,
    required Duration duration,
  }) {
    _tabController
      ?..removeListener(_handleTabChanged)
      ..dispose();
    _tabController = TabController(
      length: length,
      vsync: this,
      initialIndex: index,
      animationDuration: duration,
    )..addListener(_handleTabChanged);
    _activeTabIndex = index;
  }

  @override
  void dispose() {
    _tab.removeListener(_handleTabChanged);
    _tab.dispose();
    super.dispose();
  }

  void _handleTabChanged() {
    final int next = _tab.index;
    if (next == _activeTabIndex || !mounted) return;
    setState(() => _activeTabIndex = next);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final List<AniListAnimeListFolder> folders = _viewFolders;
    final String workspaceId = ref.watch(
      libraryWorkspaceScopeProvider.select(
        (LibraryWorkspaceScope value) => value.workspaceId,
      ),
    );

    final manga = widget.mediaType == 'MANGA';
    final downloadCount = ref.watch(
      downloadedTitlesProvider((
        catalog: CatalogMode.anilist,
        manga: manga,
      )).select((titles) => titles.length),
    );

    final List<Widget> tabs = <Widget>[
      ...folders.map((f) {
        final String name = context.t(_folderLabel(f));
        return Tab(text: '$name  ${f.entries.length}');
      }),
      if (offlineDownloadsAvailable)
        Tab(text: '${context.t('Downloaded')}  $downloadCount'),
    ];

    final List<Widget> views = <Widget>[
      ...folders.asMap().entries.map((entry) {
        if (entry.key == 0 && widget.emptyView != null) {
          return widget.emptyView!;
        }
        final AniListAnimeListFolder folder = entry.value;
        final String pageId = entry.key == 0
            ? 'all'
            : folder.status == null
            ? 'custom:${folder.name}'
            : 'status:${folder.status!.name}';
        return _FolderView(
          key: ValueKey<String>(
            'library-folder:$workspaceId:${widget.mediaType}:$pageId',
          ),
          folder: folder,
          mediaType: widget.mediaType,
          enableRussianAliasLoad: entry.key == _activeTabIndex,
        );
      }),
      if (offlineDownloadsAvailable)
        DownloadedTab(catalog: CatalogMode.anilist, manga: manga),
    ];

    return Column(
      children: <Widget>[
        TabBar(
          controller: _tab,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          indicatorColor: cs.primary,
          labelColor: cs.primary,
          unselectedLabelColor: palette.textMutedColor,
          dividerColor: Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          tabs: tabs,
        ),
        Expanded(
          child: TabBarView(controller: _tab, children: views),
        ),
      ],
    );
  }

  String _folderLabel(AniListAnimeListFolder folder) {
    return switch (folder.status) {
      AniListListStatus.current =>
        widget.mediaType == 'MANGA' ? 'Reading' : 'Watching',
      AniListListStatus.repeating =>
        widget.mediaType == 'MANGA' ? 'Rereading' : 'Rewatching',
      null => folder.name,
      _ => folder.status!.label,
    };
  }

  int _defaultFolderIndex(
    List<AniListAnimeListFolder> folders,
    AniListLibraryDefaultPage defaultPage,
  ) {
    if (widget.emptyView != null) return folders.length;
    final AniListListStatus? status = defaultPage.status;
    if (status == null) return 0;
    final int index = folders.indexWhere(
      (AniListAnimeListFolder folder) =>
          folder.status == status && folder.entries.isNotEmpty,
    );
    return index < 0 ? 0 : index;
  }
}

// Per-status folder view

class _FolderView extends ConsumerStatefulWidget {
  const _FolderView({
    super.key,
    required this.folder,
    required this.mediaType,
    required this.enableRussianAliasLoad,
  });

  final AniListAnimeListFolder folder;
  final String mediaType;
  final bool enableRussianAliasLoad;

  @override
  ConsumerState<_FolderView> createState() => _FolderViewState();
}

class _FolderViewState extends ConsumerState<_FolderView>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  final TextEditingController _search = TextEditingController();
  LibrarySort _sort = LibrarySort.titleAZ;
  LibraryFilters _filters = LibraryFilters();
  bool _isGrid = false;
  int _preferenceLoadGeneration = 0;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadSavedPreferences());
  }

  @override
  void didUpdateWidget(covariant _FolderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_preferencesPrefixFor(oldWidget.folder, oldWidget.mediaType) !=
        _preferencesPrefix) {
      unawaited(_loadSavedPreferences());
    }
  }

  String get _preferencesPrefix {
    return _preferencesPrefixFor(widget.folder, widget.mediaType);
  }

  String get _folderDisplayName {
    return switch (widget.folder.status) {
      AniListListStatus.current =>
        widget.mediaType == 'MANGA' ? 'Reading' : 'Watching',
      AniListListStatus.repeating =>
        widget.mediaType == 'MANGA' ? 'Rereading' : 'Rewatching',
      null => widget.folder.name,
      _ => widget.folder.status!.label,
    };
  }

  String _emptyEntriesMessage(bool filterActive) {
    if (widget.folder.entries.isEmpty) {
      return context.tf('No entries in {folder} yet.', <String, Object?>{
        'folder': context.t(_folderDisplayName),
      });
    }
    if (filterActive || _search.text.trim().isNotEmpty) {
      return context.t('No matching entries.');
    }
    return context.t('No entries here yet.');
  }

  String _preferencesPrefixFor(
    AniListAnimeListFolder folder,
    String mediaType,
  ) {
    final String workspaceId = ref.read(
      libraryWorkspaceScopeProvider.select(
        (LibraryWorkspaceScope value) => value.workspaceId,
      ),
    );
    return workspacePreferenceKey(
      workspaceId,
      _legacyPreferencesPrefixFor(folder, mediaType),
    );
  }

  String _legacyPreferencesPrefixFor(
    AniListAnimeListFolder folder,
    String mediaType,
  ) {
    final String status = folder.status?.name ?? folder.name;
    return 'library.anilist.$mediaType.$status';
  }

  Future<void> _loadSavedPreferences() async {
    final int generation = ++_preferenceLoadGeneration;
    final String prefix = _preferencesPrefix;
    final String legacyPrefix = _legacyPreferencesPrefixFor(
      widget.folder,
      widget.mediaType,
    );
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!mounted || generation != _preferenceLoadGeneration) return;
    if (widget.folder.status == null && widget.folder.name != 'All') {
      ref.read(libraryTabsProvider.notifier).opened(prefix);
    }
    T? savedValue<T>(String suffix) {
      final String scopedKey = '$prefix.$suffix';
      final String legacyKey = '$legacyPrefix.$suffix';
      final Object? value = prefs.containsKey(scopedKey)
          ? prefs.get(scopedKey)
          : prefs.get(legacyKey);
      return value is T ? value : null;
    }

    List<String> savedStringList(String suffix) {
      final String scopedKey = '$prefix.$suffix';
      final String legacyKey = '$legacyPrefix.$suffix';
      return prefs.getStringList(
            prefs.containsKey(scopedKey) ? scopedKey : legacyKey,
          ) ??
          const <String>[];
    }

    final String? sortName = savedValue<String>('sort');
    final LibrarySort savedSort = LibrarySort.values.firstWhere(
      (LibrarySort sort) => sort.name == sortName,
      orElse: () => _sort,
    );
    final List<String> savedGenres = savedStringList('genres');
    final List<String> savedGenreExcludes = savedStringList('genres.excluded');
    final List<String> savedFormats = savedStringList('formats');
    final List<String> savedFormatExcludes = savedStringList(
      'formats.excluded',
    );
    final List<String> savedStatuses = savedStringList('statuses');
    final List<String> savedStatusExcludes = savedStringList(
      'statuses.excluded',
    );
    final List<String> savedMediaStatuses = savedStringList('mediaStatuses');
    final List<String> savedMediaStatusExcludes = savedStringList(
      'mediaStatuses.excluded',
    );
    final List<String> savedSources = savedStringList('sources');
    final List<String> savedSourceExcludes = savedStringList(
      'sources.excluded',
    );
    final List<String> savedTags = savedStringList('tags');
    final List<String> savedTagExcludes = savedStringList('tags.excluded');
    final List<String> savedFlags = savedStringList('flags');
    final List<String> savedFlagExcludes = savedStringList('flags.excluded');
    final bool? savedAdultFilter = _boolFilterFromPref(
      savedValue<String>('adultFilter'),
    );
    final bool? savedLicensedFilter = _boolFilterFromPref(
      savedValue<String>('licensedFilter'),
    );
    final double savedMinScore = savedValue<double>('minScore') ?? 0;
    final bool savedGrid = savedValue<bool>('grid') ?? _isGrid;
    if (!mounted || generation != _preferenceLoadGeneration) return;
    setState(() {
      _sort = savedSort;
      _isGrid = savedGrid;
      _filters = LibraryFilters();
      _filters.statuses.included.addAll(
        savedStatuses.map(_statusFromName).whereType<AniListListStatus>(),
      );
      _filters.statuses.excluded.addAll(
        savedStatusExcludes.map(_statusFromName).whereType<AniListListStatus>(),
      );
      _filters.mediaStatuses.included.addAll(savedMediaStatuses);
      _filters.mediaStatuses.excluded.addAll(savedMediaStatusExcludes);
      _filters.genres.included.addAll(savedGenres);
      _filters.genres.excluded.addAll(savedGenreExcludes);
      _filters.formats.included.addAll(savedFormats);
      _filters.formats.excluded.addAll(savedFormatExcludes);
      _filters.sources.included.addAll(savedSources);
      _filters.sources.excluded.addAll(savedSourceExcludes);
      _filters.tags.included.addAll(savedTags);
      _filters.tags.excluded.addAll(savedTagExcludes);
      _filters.flags.included.addAll(
        savedFlags.map(_flagFromName).whereType<LibraryFlag>(),
      );
      _filters.flags.excluded.addAll(
        savedFlagExcludes.map(_flagFromName).whereType<LibraryFlag>(),
      );
      _filters.adultFilter = savedAdultFilter;
      _filters.licensedFilter = savedLicensedFilter;
      _filters.minScore = savedMinScore.clamp(0, 10).toDouble();
    });
  }

  Future<void> _savePreferences() async {
    final String prefix = _preferencesPrefix;
    final WorkspacePreferencesRevision revision = ref.read(
      workspacePreferencesRevisionProvider.notifier,
    );
    final Map<String, Object?> snapshot = <String, Object?>{
      '$prefix.sort': _sort.name,
      '$prefix.grid': _isGrid,
      '$prefix.statuses':
          _filters.statuses.included
              .map((AniListListStatus value) => value.name)
              .toList()
            ..sort(),
      '$prefix.statuses.excluded':
          _filters.statuses.excluded
              .map((AniListListStatus value) => value.name)
              .toList()
            ..sort(),
      '$prefix.mediaStatuses': _filters.mediaStatuses.included.toList()..sort(),
      '$prefix.mediaStatuses.excluded': _filters.mediaStatuses.excluded.toList()
        ..sort(),
      '$prefix.genres': _filters.genres.included.toList()..sort(),
      '$prefix.genres.excluded': _filters.genres.excluded.toList()..sort(),
      '$prefix.formats': _filters.formats.included.toList()..sort(),
      '$prefix.formats.excluded': _filters.formats.excluded.toList()..sort(),
      '$prefix.sources': _filters.sources.included.toList()..sort(),
      '$prefix.sources.excluded': _filters.sources.excluded.toList()..sort(),
      '$prefix.tags': _filters.tags.included.toList()..sort(),
      '$prefix.tags.excluded': _filters.tags.excluded.toList()..sort(),
      '$prefix.flags':
          _filters.flags.included
              .map((LibraryFlag value) => value.name)
              .toList()
            ..sort(),
      '$prefix.flags.excluded':
          _filters.flags.excluded
              .map((LibraryFlag value) => value.name)
              .toList()
            ..sort(),
      '$prefix.adultFilter': _filters.adultFilter == null
          ? 'any'
          : (_filters.adultFilter! ? 'include' : 'exclude'),
      '$prefix.licensedFilter': _filters.licensedFilter == null
          ? 'any'
          : (_filters.licensedFilter! ? 'include' : 'exclude'),
      '$prefix.minScore': _DoublePreferenceValue(_filters.minScore),
    };
    await writeLibraryPreferences(() async {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await _writePreferenceSnapshot(prefs, snapshot);
      if (mounted) revision.changed();
    }).onError((Object error, StackTrace stackTrace) {
      debugPrint('Could not save Library page preferences: $error');
    });
  }

  List<AniListAnimeListEntry>? _cachedEntries;
  Map<int, String>? _cachedAliases;
  (String, LibrarySort, LibraryFilters, int?)? _cachedFilterKey;
  List<AniListAnimeListEntry>? _cachedFiltered;

  List<AniListAnimeListEntry> get _filtered {
    final String q = _search.text.toLowerCase().trim();
    final Map<int, String> russianAliasesByMalId = _russianAliasesByMalId;
    final filterKey = (
      q,
      _sort,
      _filters,
      _sort == LibrarySort.airingNearest || _filters.flags.count > 0
          ? DateTime.now().millisecondsSinceEpoch ~/ 60000
          : null,
    );
    if (identical(_cachedEntries, widget.folder.entries) &&
        identical(_cachedAliases, russianAliasesByMalId) &&
        _cachedFilterKey == filterKey) {
      return _cachedFiltered!;
    }
    List<AniListAnimeListEntry> list = widget.folder.entries;

    if (q.isNotEmpty) {
      list = list
          .where((e) {
            final int? malId = _malIdForMediaItem(e.mediaItem);
            final String russianAlias = malId == null
                ? ''
                : russianAliasesByMalId[malId] ?? '';
            final List<String> searchable = <String>[
              e.mediaItem.title,
              e.mediaItem.originalTitle,
              ...e.mediaItem.aliases,
              russianAlias,
              ...e.mediaItem.genres,
              humanizeAniListSource(LibraryTitle.fromEntry(e).source),
              ...LibraryTitle.fromEntry(e).tags,
              e.format ?? '',
              libraryStatusLabel(e.status, manga: e.mediaItem.isReading),
              _humanizeMediaStatus(e.mediaItem.statusLabel),
            ];
            return searchable.any(
              (String value) => value.toLowerCase().contains(q),
            );
          })
          .toList(growable: false);
    }

    final titles = list.map(LibraryTitle.fromEntry);
    list = [
      for (final title in _sort.sorted(
        _filters.count == 0 ? titles : titles.where(_filters.accepts),
      ))
        title.entry!,
    ];
    _cachedEntries = widget.folder.entries;
    _cachedAliases = russianAliasesByMalId;
    _cachedFilterKey = filterKey;
    return _cachedFiltered = list;
  }

  Map<int, String> get _russianAliasesByMalId {
    if (widget.mediaType != 'ANIME' || !widget.enableRussianAliasLoad) {
      return const <int, String>{};
    }

    final bool isAllTab = widget.folder.status == null;
    final bool hasRussianSearch = _hasCyrillic(_search.text);
    final bool loadNetwork = !isAllTab || hasRussianSearch;
    final int? viewerId = ref.watch(
      settingsProvider.select(
        (SettingsState settings) => settings.anilistViewerId,
      ),
    );
    return ref
        .watch(
          anilistRussianAliasProvider(
            AniListRussianAliasRequest(
              viewerId: viewerId,
              mediaType: widget.mediaType,
              statusKey: widget.folder.status?.name ?? 'all',
              malIds: widget.folder.entries
                  .map(
                    (AniListAnimeListEntry entry) =>
                        _malIdForMediaItem(entry.mediaItem),
                  )
                  .whereType<int>(),
              loadNetwork: loadNetwork,
            ),
          ),
        )
        .maybeWhen(
          skipLoadingOnReload: true,
          data: (Map<int, String> value) => value,
          orElse: () => const <int, String>{},
        );
  }

  List<AniListAnimeListEntry> _upcomingEntries(
    List<AniListAnimeListEntry> entries,
  ) => libraryUpcomingEntries(entries);

  Future<void> _openFilterSheet() async {
    final result = await showLibraryFilters(
      context,
      initial: _filters,
      choices: Future.value(
        widget.folder.entries.map(LibraryTitle.fromEntry).toList(),
      ),
      manga: widget.mediaType == 'MANGA',
    );
    if (!mounted || result == null) return;
    setState(() => _filters = result);
    unawaited(_savePreferences());
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    ref.listen<int>(workspacePreferencesRevisionProvider, (
      int? previous,
      int next,
    ) {
      if (previous == null || previous == next) return;
      unawaited(_loadSavedPreferences());
    });
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final List<AniListAnimeListEntry> entries = _filtered;
    final bool filterActive = _filters.count > 0;
    final List<AniListAnimeListEntry> upcoming = _upcomingEntries(entries);

    return _LibraryRefreshScope.wrap(
      context,
      CustomScrollView(
        physics: AdaptivePage.refreshPhysics,
        slivers: <Widget>[
          SliverToBoxAdapter(child: _buildActionBar(context, palette: palette)),
          // _LibrarySummaryBar(
          //   entries: entries,
          //   totalCount: widget.folder.entries.length,
          // ),
          if (upcoming.isNotEmpty)
            SliverToBoxAdapter(child: _AiringSoonStrip(entries: upcoming)),
          // Entry list / grid
          if (entries.isEmpty)
            _buildEmptySliver(context, palette, filterActive)
          else if (_isGrid)
            _buildGrid(entries)
          else
            _buildList(entries),
        ],
      ),
    );
  }

  Widget _buildActionBar(
    BuildContext context, {
    required AppThemeExtension palette,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: TvTextFieldFocus(
              releaseHorizontal: true,
              child: TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: context.t('Search'),
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _search.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear_rounded, size: 18),
                          onPressed: () {
                            _search.clear();
                            setState(() {});
                          },
                        )
                      : null,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: AppRadius.all(AppRadius.md),
                    borderSide: BorderSide.none,
                  ),
                  filled: true,
                  fillColor: palette.surfaceSoftColor,
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          LibraryActionButton(
            icon: _isGrid ? Icons.view_list_rounded : Icons.grid_view_rounded,
            tooltip: _isGrid ? context.t('List view') : context.t('Grid view'),
            onTap: () {
              setState(() => _isGrid = !_isGrid);
              unawaited(_savePreferences());
            },
          ),
          const SizedBox(width: AppSpacing.xs),
          LibraryCollectionActions(
            sort: _sort,
            onSorted: (sort) {
              if (sort == null) return;
              setState(() => _sort = sort);
              unawaited(_savePreferences());
            },
            filters: _filters,
            onFilter: _openFilterSheet,
            manga: widget.mediaType == 'MANGA',
          ),
        ],
      ),
    );
  }

  Widget _buildEmptySliver(
    BuildContext context,
    AppThemeExtension palette,
    bool filterActive,
  ) {
    return SliverFillRemaining(
      hasScrollBody: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.xxl,
          AppSpacing.lg,
          AppSpacing.xl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.search_off_rounded,
              size: 40,
              color: palette.textMutedColor,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              _emptyEntriesMessage(filterActive),
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: palette.textMutedColor),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildList(List<AniListAnimeListEntry> entries) {
    final List<ValueKey<String>> keys = entries
        .map(
          (AniListAnimeListEntry entry) => ValueKey<String>(
            'library-list:${_libraryEntryIdentityKey(entry)}',
          ),
        )
        .toList(growable: false);
    final Map<Key, int> indices = <Key, int>{
      for (int i = 0; i < keys.length; i++) keys[i]: i,
    };
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xs,
        AppSpacing.lg,
        AppSpacing.xl,
      ),
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate(
          (_, i) {
            final AniListAnimeListEntry entry = entries[i];
            return Padding(
              key: keys[i],
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: _CollectionTile(
                key: ValueKey<String>(
                  'library-tile:${_libraryEntryIdentityKey(entry)}',
                ),
                entry: entry,
              ),
            );
          },
          childCount: entries.length,
          findChildIndexCallback: (Key key) => indices[key],
        ),
      ),
    );
  }

  Widget _buildGrid(List<AniListAnimeListEntry> entries) {
    final List<ValueKey<String>> keys = entries
        .map(
          (AniListAnimeListEntry entry) => ValueKey<String>(
            'library-grid:${_libraryEntryIdentityKey(entry)}',
          ),
        )
        .toList(growable: false);
    final Map<Key, int> indices = <Key, int>{
      for (int i = 0; i < keys.length; i++) keys[i]: i,
    };
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xs,
        AppSpacing.lg,
        AppSpacing.xl,
      ),
      sliver: SliverGrid(
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 160,
          childAspectRatio: 0.65,
          crossAxisSpacing: AppSpacing.sm,
          mainAxisSpacing: AppSpacing.sm,
        ),
        delegate: SliverChildBuilderDelegate(
          (_, i) => _GridCell(key: keys[i], entry: entries[i]),
          childCount: entries.length,
          findChildIndexCallback: (Key key) => indices[key],
        ),
      ),
    );
  }
}

// ignore: unused_element
class _LibrarySummaryBar extends StatelessWidget {
  const _LibrarySummaryBar({required this.entries, required this.totalCount});

  final List<AniListAnimeListEntry> entries;
  final int totalCount;

  @override
  Widget build(BuildContext context) {
    final int progressTotal = entries.fold<int>(
      0,
      (int total, AniListAnimeListEntry entry) => total + entry.progress,
    );
    final int scored = entries
        .where((AniListAnimeListEntry entry) => (entry.score ?? 0) > 0)
        .length;
    final int airing = entries
        .where((AniListAnimeListEntry entry) => entry.airingAt != null)
        .length;
    final int behind = entries
        .where(
          (AniListAnimeListEntry entry) => libraryEpisodesBehind(entry) != null,
        )
        .length;
    final int hidden = totalCount - entries.length;

    return SizedBox(
      height: 42,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        children: <Widget>[
          _SummaryPill(
            icon: Icons.collections_bookmark_rounded,
            label: 'Shown',
            value: hidden > 0
                ? '${entries.length}/$totalCount'
                : '${entries.length}',
          ),
          _SummaryPill(
            icon: Icons.done_all_rounded,
            label: 'Progress',
            value: progressTotal.toString(),
          ),
          _SummaryPill(
            icon: Icons.star_half_rounded,
            label: 'Scored',
            value: scored.toString(),
          ),
          _SummaryPill(
            icon: Icons.schedule_rounded,
            label: 'Airing',
            value: airing.toString(),
          ),
          _SummaryPill(
            icon: Icons.notifications_active_rounded,
            label: 'Behind',
            value: behind.toString(),
          ),
        ],
      ),
    );
  }
}

class _SummaryPill extends StatelessWidget {
  const _SummaryPill({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final AppThemeExtension palette = AppThemeExtension.of(context);
    return Container(
      margin: const EdgeInsets.only(right: AppSpacing.sm),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: palette.surfaceSoftColor,
        borderRadius: AppRadius.all(AppRadius.md),
        border: Border.all(color: palette.borderColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 14, color: cs.primary),
          const SizedBox(width: 5),
          Text(
            '${context.t(label)} $value',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: palette.textSecondaryColor,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _AiringSoonStrip extends ConsumerWidget {
  const _AiringSoonStrip({required this.entries});

  final List<AniListAnimeListEntry> entries;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final AppThemeExtension palette = AppThemeExtension.of(context);
    return SizedBox(
      height: 86,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.xs,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        itemCount: entries.length,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
        itemBuilder: (BuildContext context, int index) {
          final AniListAnimeListEntry entry = entries[index];
          final media = policy.forDisplay(entry.mediaItem);
          final String? label = libraryNextAiringLabel(
            context.l10n,
            nextEpisode: entry.nextEpisode,
            airingAt: entry.airingAt,
          );
          return InkWell(
            borderRadius: AppRadius.all(AppRadius.md),
            onTap: () => context.push(
              AppRoutes.mediaDetailsPath(media.id),
              extra: media,
            ),
            child: Container(
              width: 260,
              decoration: BoxDecoration(
                color: palette.surfaceSoftColor,
                borderRadius: AppRadius.all(AppRadius.md),
                border: Border.all(color: palette.borderColor),
              ),
              clipBehavior: Clip.antiAlias,
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 52,
                    height: double.infinity,
                    child: _LibraryCover(
                      item: entry.mediaItem,
                      title: media.title,
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpacing.sm),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          AppText(
                            media.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppFonts.forMediaTitle(
                              media,
                              Theme.of(context).textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          const SizedBox(height: 5),
                          if (label != null)
                            _AiringBadge(label: label)
                          else
                            Text(
                              context.t('Airing soon'),
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(color: palette.textMutedColor),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

String _libraryEntryIdentityKey(AniListAnimeListEntry entry) {
  final Map<String, String> ids = entry.mediaItem.externalIds;
  for (final String provider in const <String>['anilist', 'mal', 'shikimori']) {
    final int? id = int.tryParse(ids[provider] ?? '');
    if (id != null && id > 0) return '$provider:$id';
  }
  final String mediaId = entry.mediaItem.id.trim();
  if (mediaId.isNotEmpty) return 'media:$mediaId';
  return 'entry:${entry.id}';
}

/// A library entry row that adjusts progress on a horizontal swipe.
class _CollectionTile extends ConsumerStatefulWidget {
  const _CollectionTile({super.key, required this.entry});
  final AniListAnimeListEntry entry;

  @override
  ConsumerState<_CollectionTile> createState() => _CollectionTileState();
}

class _CollectionTileState extends ConsumerState<_CollectionTile> {
  late int _progress;
  late AniListListStatus _status;
  double? _score;
  late String _notes;
  late int _repeat;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _resetFromEntry();
  }

  void _resetFromEntry() {
    _progress = widget.entry.progress;
    _status = widget.entry.status;
    _score = widget.entry.score;
    _notes = widget.entry.notes;
    _repeat = widget.entry.repeat;
  }

  @override
  void didUpdateWidget(_CollectionTile old) {
    super.didUpdateWidget(old);
    if (_libraryEntryIdentityKey(old.entry) !=
        _libraryEntryIdentityKey(widget.entry)) {
      // Defensive reset in case an ancestor ever rebuilds without preserving
      // the sliver key. A tile must never carry another anime's draft state.
      _syncing = false;
      _resetFromEntry();
      return;
    }
    if (!_syncing &&
        (old.entry.progress != widget.entry.progress ||
            old.entry.status != widget.entry.status ||
            old.entry.score != widget.entry.score ||
            old.entry.notes != widget.entry.notes ||
            old.entry.repeat != widget.entry.repeat)) {
      _progress = widget.entry.progress;
      _status = widget.entry.status;
      _score = widget.entry.score;
      _notes = widget.entry.notes;
      _repeat = widget.entry.repeat;
    }
  }

  int? get _total => widget.entry.mediaItem.episodeCount;
  bool get _canInc => _total == null || _progress < _total!;
  bool get _canDec => _progress > 0;

  Future<void> _adjust(int delta) async {
    if (delta > 0 && !_canInc) return;
    if (delta < 0 && !_canDec) return;

    final AniListAnimeListEntry operationEntry = widget.entry;
    final String operationIdentity = _libraryEntryIdentityKey(operationEntry);
    final int nextProgress = _progress + delta;

    // Reaching the final episode marks the entry completed only when the
    // total episode count is actually known. For an unknown count (shown as
    // "?") "12 of ?" never means finished, so leave the status untouched.
    final int? total = _total;
    AniListListStatus nextStatus = _status;
    if (delta > 0 &&
        total != null &&
        total > 0 &&
        nextProgress >= total &&
        _status != AniListListStatus.completed &&
        _status != AniListListStatus.repeating) {
      nextStatus = AniListListStatus.completed;
    }

    setState(() {
      _syncing = true;
      _progress = nextProgress;
      _status = nextStatus;
    });

    try {
      final AniListEntrySaveResult result = await saveAniListEntryEdit(
        context: context,
        entry: operationEntry,
        draft: AniListEntryEditDraft(
          status: nextStatus,
          progress: nextProgress,
          score: _score,
          notes: _notes,
          repeat: _repeat,
        ),
        showSuccessSnack: false,
      );
      if (_stillRepresents(operationIdentity) &&
          result == AniListEntrySaveResult.failed) {
        setState(() {
          _progress = operationEntry.progress;
          _status = operationEntry.status;
        });
      }
    } finally {
      if (_stillRepresents(operationIdentity)) {
        setState(() => _syncing = false);
      }
    }
  }

  Future<void> _openEditSheet() async {
    final AniListAnimeListEntry operationEntry = widget.entry;
    final String operationIdentity = _libraryEntryIdentityKey(operationEntry);
    final String scoreFormat = ref.read(aniListEffectiveScoreFormatProvider);
    final AniListEntryEditDraft? draft = await showAniListEntryEditor(
      context,
      ref: ref,
      entry: operationEntry,
      status: _status,
      progress: _progress,
      score: _score,
      notes: _notes,
      repeat: _repeat,
      scoreFormat: scoreFormat,
    );
    if (draft == null ||
        !mounted ||
        _libraryEntryIdentityKey(widget.entry) != operationIdentity) {
      return;
    }

    if (draft.remove) {
      setState(() => _syncing = true);
      try {
        await deleteAniListEntry(context: context, entry: operationEntry);
      } finally {
        if (_stillRepresents(operationIdentity)) {
          setState(() => _syncing = false);
        }
      }
      return;
    }

    setState(() {
      _syncing = true;
      _status = draft.status ?? _status;
      _progress = draft.progress;
      _score = draft.score;
      _notes = draft.notes;
      _repeat = draft.repeat;
    });
    try {
      final AniListEntrySaveResult result = await saveAniListEntryEdit(
        context: context,
        entry: operationEntry,
        draft: draft,
      );
      if (_stillRepresents(operationIdentity) &&
          result == AniListEntrySaveResult.failed) {
        setState(() {
          _status = operationEntry.status;
          _progress = operationEntry.progress;
          _score = operationEntry.score;
          _notes = operationEntry.notes;
          _repeat = operationEntry.repeat;
        });
      }
    } finally {
      if (_stillRepresents(operationIdentity)) {
        setState(() => _syncing = false);
      }
    }
  }

  bool _stillRepresents(String identity) =>
      mounted && _libraryEntryIdentityKey(widget.entry) == identity;

  @override
  Widget build(BuildContext context) {
    final media = ref
        .watch(metadataContentPolicyProvider)
        .forDisplay(widget.entry.mediaItem);
    final String actionLabel = media.isReading ? 'Read' : 'Watch';
    final int? total = _total;
    final hasTotal = total != null && total > 0;
    final double? score = _score;
    final bool hasScore = score != null && score > 0;
    final identity = MediaIdentity.fromExternalIds(
      media.externalIds,
      mediaId: media.id,
    );
    final bool favorite = _watchLibraryFavorite(ref, media, identity);

    // TextRail items
    final Map<String, bool> railItems = <String, bool>{};
    final String? format = widget.entry.format;
    if (format != null) {
      railItems[context.t(mediaFormatLabel(format))] = false;
    }
    final String statusLabel = media.statusLabel;
    if (statusLabel.isNotEmpty &&
        statusLabel != 'AniList' &&
        statusLabel != 'FINISHED') {
      railItems[context.t(_humanizeMediaStatus(statusLabel))] = false;
    }
    if (media.genres.isNotEmpty) {
      railItems[context.t(media.genres.first)] = false;
    }
    if (_repeat > 0) {
      railItems['↩ $_repeat×'] = true;
    }
    final schedule = _libraryAiringSchedule(widget.entry);
    final int? nextEp = schedule.nextEpisode;
    final DateTime? airingAt = schedule.airingAt;
    final String? airingLabel = libraryNextAiringLabel(
      context.l10n,
      nextEpisode: nextEp,
      airingAt: airingAt,
    );
    // Episodes aired but not yet watched.
    final int? behindCount = libraryEpisodesBehind(
      widget.entry,
      progress: _progress,
    );
    final int? avgScore = widget.entry.avgScore;
    final String notes = _notes;

    final fmt = ref.watch(aniListEffectiveScoreFormatProvider);
    final statusInfo = <Widget>[
      if (favorite || hasScore)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (favorite) const _LibraryFavoriteHeart(),
            if (favorite && hasScore) const SizedBox(width: AppSpacing.xs),
            if (hasScore)
              Tooltip(
                message: context.t('Score'),
                child: fmt == 'SMILEY' || fmt == 'POINT_3'
                    ? Icon(aniListSmileyScoreIcon(score), size: 16)
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.star_half_rounded, size: 15),
                          const SizedBox(width: 3),
                          Text(
                            formatAniListScore(score, fmt, context: context),
                          ),
                        ],
                      ),
              ),
          ],
        ),
      if (notes.isNotEmpty)
        Tooltip(
          message: notes,
          child: const Icon(Icons.sticky_note_2_outlined, size: 15),
        ),
      if (behindCount != null)
        Text(
          context.tf('{count} ep behind', {'count': behindCount}),
          style: TextStyle(
            color: Theme.of(context).colorScheme.primary,
            fontWeight: FontWeight.bold,
          ),
        ),
      if (airingLabel != null) _AiringBadge(label: airingLabel),
    ];
    return Dismissible(
      key: ValueKey<String>(identity.localId),
      direction: DismissDirection.horizontal,
      dismissThresholds: const <DismissDirection, double>{
        DismissDirection.startToEnd: 0.25,
        DismissDirection.endToStart: 0.25,
      },
      confirmDismiss: (DismissDirection dir) async {
        HapticFeedback.mediumImpact();
        if (dir == DismissDirection.startToEnd) {
          unawaited(_adjust(-1));
        } else {
          unawaited(_adjust(1));
        }
        return false;
      },
      background: _SwipeBg(
        color: AppColors.danger.withValues(alpha: 0.9),
        icon: Icons.remove_rounded,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: AppSpacing.xl),
      ),
      secondaryBackground: _SwipeBg(
        color: AppColors.success.withValues(alpha: 0.9),
        icon: Icons.add_rounded,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: AppSpacing.xl),
      ),
      child: _LibraryLine(
        media: media,
        artworkItem: widget.entry.mediaItem,
        metadata: railItems,
        rating: avgScore != null && avgScore > 0 ? avgScore / 10 : null,
        progress: _LibraryProgress(
          current: '$_progress',
          total: hasTotal ? '$total' : '?',
          value: hasTotal ? (_progress / total).clamp(0.0, 1.0) : 0,
        ),
        statusInfo: statusInfo,
        actionLabel: actionLabel,
        onEdit: _openEditSheet,
      ),
    );
  }
}

AniListListStatus? _statusFromName(String name) {
  for (final AniListListStatus status in AniListListStatus.values) {
    if (status.name == name) return status;
  }
  return null;
}

LibraryFlag? _flagFromName(String name) {
  for (final LibraryFlag flag in LibraryFlag.values) {
    if (flag.name == name) return flag;
  }
  return null;
}

LibraryStatus? _libraryStatusFromName(String name) {
  for (final LibraryStatus status in LibraryStatus.values) {
    if (status.name == name) return status;
  }
  return null;
}

String _mediaTypeFilterValue(MediaItem item) {
  return switch (item.type) {
    MediaType.movie => 'Movie',
    MediaType.series => 'Series',
    MediaType.anime => 'Anime',
    MediaType.manga => 'Manga',
  };
}

String _providerFilterValue(MediaItem item) {
  return item.sourceProvider.trim();
}

bool? _boolFilterFromPref(String? value) {
  return switch (value) {
    'include' => true,
    'exclude' => false,
    _ => null,
  };
}

Future<void> _writePreferenceSnapshot(
  SharedPreferences prefs,
  Map<String, Object?> values,
) async {
  for (final MapEntry<String, Object?> entry in values.entries) {
    final Object? value = entry.value;
    if (value == null) {
      await prefs.remove(entry.key);
    } else if (value is String) {
      await prefs.setString(entry.key, value);
    } else if (value is bool) {
      await prefs.setBool(entry.key, value);
    } else if (value is _DoublePreferenceValue) {
      await prefs.setDouble(entry.key, value.value);
    } else if (value is List<String>) {
      await prefs.setStringList(entry.key, value);
    } else {
      throw ArgumentError.value(value, entry.key, 'Unsupported preference');
    }
  }
}

class _DoublePreferenceValue {
  const _DoublePreferenceValue(this.value);

  final double value;
}

String _humanizeMediaStatus(String raw) {
  return humanReadableMediaStatus(raw);
}

bool _hasCyrillic(String value) => RegExp(r'[а-яёА-ЯЁ]').hasMatch(value);

AnimeAiringSchedule _libraryAiringSchedule(
  AniListAnimeListEntry entry, {
  DateTime? now,
}) => AnimeAiringSchedule.forLibrary(
  entry.mediaItem,
  nextEpisode: entry.nextEpisode,
  airingAt: entry.airingAt,
  now: now,
);

@visibleForTesting
int? libraryEpisodesBehind(
  AniListAnimeListEntry entry, {
  int? progress,
  DateTime? now,
}) => animeEpisodesBehind(
  entry.mediaItem,
  progress: progress ?? entry.progress,
  nextEpisode: entry.nextEpisode,
  airingAt: entry.airingAt,
  now: now,
);

@visibleForTesting
List<AniListAnimeListEntry> libraryUpcomingEntries(
  List<AniListAnimeListEntry> entries, {
  DateTime? now,
  int limit = 10,
}) {
  final at = now ?? DateTime.now();
  final upcoming = <AniListAnimeListEntry>[];
  for (final entry in entries) {
    final airing = _libraryAiringSchedule(entry, now: at);
    if (airing.isUpcoming(at)) {
      upcoming.add(
        entry.copyWith(
          nextEpisode: airing.nextEpisode,
          airingAt: airing.airingAt,
        ),
      );
    }
  }
  upcoming.sort((a, b) => a.airingAt!.compareTo(b.airingAt!));
  return upcoming.take(limit).toList(growable: false);
}

int? _malIdForMediaItem(MediaItem item) {
  final int? malId = int.tryParse(item.externalIds['mal'] ?? '');
  return malId != null && malId > 0 ? malId : null;
}

@visibleForTesting
String? libraryNextAiringLabel(
  AppLocalizations l10n, {
  required int? nextEpisode,
  required DateTime? airingAt,
  DateTime? now,
}) {
  if (nextEpisode == null || nextEpisode <= 0 || airingAt == null) return null;
  final Duration diff = airingAt.difference(now ?? DateTime.now());
  // MAL has no next-airing schedule. During an AniList outage the merged MAL
  // fallback can therefore retain the last AniList timestamp after that
  // episode has already aired. Treat it as expired instead of rendering the
  // nonsensical, permanently-stuck `Ep N in soon` badge.
  if (diff <= Duration.zero) return null;
  final String when = diff.inDays > 0
      ? l10n.tf('{count}d', {'count': diff.inDays})
      : diff.inHours > 0
      ? l10n.tf('{count}h', {'count': diff.inHours})
      : diff.inMinutes > 0
      ? l10n.tf('{count}m', {'count': diff.inMinutes})
      : '';
  return when.isEmpty
      ? l10n.tf('Ep {episode} airing soon', {'episode': nextEpisode})
      : l10n.tf('Ep {episode} in {time}', {
          'episode': nextEpisode,
          'time': when,
        });
}

class _AiringBadge extends StatelessWidget {
  const _AiringBadge({required this.label, this.overlay = false});

  final String label;
  final bool overlay;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
        color: overlay ? Colors.white : cs.onPrimaryContainer,
        fontWeight: FontWeight.w800,
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: overlay
            ? Colors.black.withValues(alpha: 0.62)
            : cs.primaryContainer.withValues(alpha: 0.74),
        borderRadius: AppRadius.all(AppRadius.sm),
        border: Border.all(
          color: overlay
              ? Colors.white.withValues(alpha: 0.18)
              : cs.primary.withValues(alpha: 0.28),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.schedule_rounded,
              size: 12,
              color: overlay ? Colors.white : cs.onPrimaryContainer,
            ),
            const SizedBox(width: 4),
            // Covers can be narrower than the label in some languages.
            if (overlay) Flexible(child: text) else text,
          ],
        ),
      ),
    );
  }
}

// Grid cell

class _GridCell extends ConsumerWidget {
  const _GridCell({super.key, required this.entry});
  final AniListAnimeListEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final media = ref
        .watch(metadataContentPolicyProvider)
        .forDisplay(entry.mediaItem);
    final double? score = entry.score;
    final bool hasScore = score != null && score > 0;
    final bool favorite = _watchLibraryFavorite(
      ref,
      media,
      MediaIdentity.fromExternalIds(media.externalIds, mediaId: media.id),
    );
    final int? total = media.episodeCount;
    final int progress = entry.progress;
    final String fmt = ref.watch(aniListEffectiveScoreFormatProvider);
    final schedule = _libraryAiringSchedule(entry);
    final String? airingLabel = libraryNextAiringLabel(
      context.l10n,
      nextEpisode: schedule.nextEpisode,
      airingAt: schedule.airingAt,
    );
    final double frac = total != null && total > 0
        ? (progress / total).clamp(0.0, 1.0)
        : progress > 0
        ? 1.0
        : 0.0;

    Future<void> openEditor() async {
      final AniListEntryEditDraft? draft = await showAniListEntryEditor(
        context,
        ref: ref,
        entry: entry,
        status: entry.status,
        progress: entry.progress,
        score: entry.score,
        notes: entry.notes,
        repeat: entry.repeat,
        scoreFormat: ref.read(aniListEffectiveScoreFormatProvider),
      );
      if (draft == null || !context.mounted) return;
      if (draft.remove) {
        await deleteAniListEntry(context: context, entry: entry);
        return;
      }
      await saveAniListEntryEdit(context: context, entry: entry, draft: draft);
    }

    // TvFocusable instead of a bare GestureDetector: same pointer handling,
    // but D-pad focusable, and holding OK long-presses (AniList editor).
    return TvFocusable(
      onTap: () =>
          context.push(AppRoutes.mediaDetailsPath(media.id), extra: media),
      onLongPress: openEditor,
      onSecondaryTap: openEditor,
      borderRadius: AppRadius.all(AppRadius.md),
      child: ClipRRect(
        borderRadius: AppRadius.all(AppRadius.md),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // Poster
            _LibraryCover(item: entry.mediaItem, title: media.title),
            // Bottom gradient + title + progress
            if (airingLabel != null)
              Positioned(
                left: AppSpacing.xs,
                right: AppSpacing.xs,
                top: AppSpacing.xs,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: _AiringBadge(label: airingLabel, overlay: true),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: <Color>[Colors.black87, Colors.transparent],
                  ),
                ),
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.sm,
                  AppSpacing.xl,
                  AppSpacing.sm,
                  AppSpacing.xs,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    AppText(
                      localizedCatalogTitle(ref, media),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.forMediaTitle(
                        media,
                        Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    // Progress bar
                    if (frac > 0)
                      ClipRRect(
                        borderRadius: AppRadius.all(2),
                        child: LinearProgressIndicator(
                          value: frac,
                          minHeight: 3,
                          backgroundColor: Colors.white24,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                    const SizedBox(height: 2),
                    Text(
                      '$progress / ${total ?? "?"}',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Colors.white70,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (favorite || hasScore)
              Positioned(
                top: AppSpacing.xs,
                right: AppSpacing.xs,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: AppRadius.all(4),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (favorite) const _LibraryFavoriteHeart(onPoster: true),
                      if (favorite && hasScore)
                        const SizedBox(width: AppSpacing.xs),
                      if (hasScore)
                        if (fmt == 'SMILEY' || fmt == 'POINT_3')
                          Icon(
                            aniListSmileyScoreIcon(score),
                            size: 14,
                            color: Colors.white,
                          )
                        else ...[
                          const Icon(
                            Icons.star_rounded,
                            size: 11,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 2),
                          Text(
                            score % 1 == 0
                                ? score.toInt().toString()
                                : scoreLabel(context, score),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

bool _watchLibraryFavorite(
  WidgetRef ref,
  MediaItem media,
  MediaIdentity identity,
) {
  return ref.watch(
        anilistFavoriteProvider.select(
          (favorites) => localFavoriteFor(favorites, identity),
        ),
      ) ??
      aniListItemIsFavourite(media);
}

class _LibraryFavoriteHeart extends StatelessWidget {
  const _LibraryFavoriteHeart({this.onPoster = false});

  final bool onPoster;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: context.t('Favorites'),
      child: Icon(
        Icons.favorite_rounded,
        size: 14,
        color: onPoster || theme.brightness == Brightness.dark
            ? Colors.redAccent.shade100
            : theme.colorScheme.error,
      ),
    );
  }
}

class _LibraryProgress extends StatelessWidget {
  const _LibraryProgress({
    required this.current,
    required this.value,
    this.total,
  });

  final String current;
  final String? total;
  final double value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final muted = AppThemeExtension.of(context).textMutedColor;
    const fontSize = 13.0;
    final scale = MediaQuery.textScalerOf(context).scale(fontSize) / fontSize;
    final style = theme.textTheme.labelLarge!.copyWith(
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
      color: value > 0 ? colors.onSurface : muted,
    );
    final total = this.total;

    // Equal slots keep the slash centered even for four-digit chapter counts.
    Widget count(String text, Alignment alignment, TextStyle style) => Expanded(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: alignment,
        child: Text(text, style: style),
      ),
    );

    return Semantics(
      label: total == null ? current : '$current / $total',
      excludeSemantics: true,
      child: SizedBox(
        width: 80 * scale,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (total == null)
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(current, style: style),
              )
            else
              Row(
                textDirection: TextDirection.ltr,
                children: [
                  count(current, Alignment.centerRight, style),
                  Text(' / ', style: style.copyWith(color: muted)),
                  count(
                    total,
                    Alignment.centerLeft,
                    style.copyWith(
                      color: value > 0 ? colors.onSurfaceVariant : muted,
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 5),
            LinearProgressIndicator(
              value: value,
              minHeight: 4,
              borderRadius: BorderRadius.circular(2),
              backgroundColor: colors.surfaceContainerHighest,
              color: colors.primary,
              stopIndicatorRadius: 0,
              trackGap: 0,
            ),
          ],
        ),
      ),
    );
  }
}

class _LibraryLine extends ConsumerWidget {
  const _LibraryLine({
    required this.media,
    required this.artworkItem,
    required this.metadata,
    required this.progress,
    required this.statusInfo,
    required this.actionLabel,
    required this.onEdit,
    this.rating,
  });
  final MediaItem media;
  final MediaItem artworkItem;
  final Map<String, bool> metadata;
  final Widget progress;
  final double? rating;
  final String actionLabel;
  final List<Widget> statusInfo;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final icon = actionLabel == 'Read'
        ? Icons.menu_book_rounded
        : Icons.play_arrow_rounded;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () =>
            context.push(AppRoutes.mediaDetailsPath(media.id), extra: media),
        onLongPress: onEdit,
        onSecondaryTap: onEdit,
        child: LayoutBuilder(
          builder: (context, box) {
            final narrow =
                box.maxWidth < 590 ||
                MediaQuery.textScalerOf(context).scale(14) > 21;
            final facts = <String, bool>{
              if (media.year > 0) media.year.toString(): false,
              ...metadata,
            };
            final copy = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                AppText(
                  localizedCatalogTitle(ref, media),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppFonts.forMediaTitle(
                    media,
                    theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (facts.isNotEmpty || rating != null) ...[
                  const SizedBox(height: 3),
                  _TextRail(facts, rating: rating),
                ],
                if (statusInfo.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  DefaultTextStyle(
                    style: theme.textTheme.labelSmall!.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: statusInfo,
                    ),
                  ),
                ],
                if (narrow)
                  Tooltip(
                    message: context.t('Edit'),
                    child: TextButton.icon(
                      onPressed: onEdit,
                      style: TextButton.styleFrom(
                        foregroundColor: theme.colorScheme.onSurface,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(48, 32),
                      ),
                      icon: const Icon(Icons.edit_outlined, size: 14),
                      label: progress,
                    ),
                  ),
              ],
            );
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(7),
                    child: SizedBox(
                      width: 48,
                      height: 68,
                      child: _LibraryCover(
                        item: artworkItem,
                        title: media.title,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: copy),
                  const SizedBox(width: 4),
                  if (!narrow) ...[progress, const SizedBox(width: 12)],
                  IconButton(
                    tooltip: context.t(actionLabel),
                    icon: Icon(icon),
                    onPressed: () => context.push(
                      AppRoutes.watchPath(media.id),
                      extra: media,
                    ),
                  ),
                  if (!narrow)
                    IconButton(
                      tooltip: context.t('Edit'),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 19,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      onPressed: onEdit,
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Entry facts on one line, separated by dots, with an optional rating.
class _TextRail extends StatelessWidget {
  const _TextRail(this.items, {this.rating});

  final double? rating;
  final Map<String, bool> items;

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final theme = Theme.of(context);
    final base = theme.textTheme.labelSmall?.copyWith(
      color: palette.textSecondaryColor,
    );
    final highlight = base?.copyWith(color: theme.colorScheme.primary);
    const dot = TextSpan(text: ' • ');
    final keys = items.keys.toList();
    final rating = this.rating;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (keys.isNotEmpty)
          Flexible(
            child: Text.rich(
              TextSpan(
                style: base,
                children: [
                  for (final (index, key) in keys.indexed) ...[
                    if (index > 0) dot,
                    TextSpan(text: key, style: items[key]! ? highlight : null),
                  ],
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        if (rating != null) ...[
          if (keys.isNotEmpty) Text(' • ', style: base),
          Tooltip(
            message: context.t('Rating'),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.star_rounded,
                  size: 14,
                  color: theme.brightness == Brightness.dark
                      ? Colors.white
                      : theme.colorScheme.onSurface,
                ),
                const SizedBox(width: 3),
                Text(scoreLabel(context, rating), style: base),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

// Swipe action background

class _SwipeBg extends StatelessWidget {
  const _SwipeBg({
    required this.color,
    required this.icon,
    required this.alignment,
    required this.padding,
  });

  final Color color;
  final IconData icon;
  final Alignment alignment;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final Color foreground = color.computeLuminance() > 0.45
        ? Colors.black
        : Colors.white;
    return Container(
      decoration: BoxDecoration(
        color: color,
        borderRadius: AppRadius.all(AppRadius.md),
      ),
      alignment: alignment,
      padding: padding,
      child: Icon(icon, color: foreground, size: 26),
    );
  }
}

// Cover fallback

class _LibraryCover extends ConsumerWidget {
  const _LibraryCover({required this.item, required this.title});

  final MediaItem item;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final visibility = ref
        .watch(metadataContentPolicyProvider)
        .artworkFor(item);
    if (visibility == ArtworkVisibility.placeholder || item.posterUrl.isEmpty) {
      return _CoverFallback(title);
    }
    return SensitiveArtworkBlur(
      enabled: visibility == ArtworkVisibility.blurred,
      child: PosterImage(
        imageUrl: item.posterUrl,
        errorWidget: (_, _, _) => _CoverFallback(title),
      ),
    );
  }
}

class _CoverFallback extends StatelessWidget {
  const _CoverFallback(this.title);
  final String title;

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: Text(
        title.isNotEmpty ? title.characters.first.toUpperCase() : '?',
        style: Theme.of(
          context,
        ).textTheme.headlineMedium?.copyWith(color: palette.textMutedColor),
      ),
    );
  }
}

// Bar icon button

// Local library view

const List<LibraryStatus> _kLocalStatuses = <LibraryStatus>[
  LibraryStatus.planned,
  LibraryStatus.watching,
  LibraryStatus.completed,
  LibraryStatus.dropped,
  LibraryStatus.favorite,
];

class _LocalLibraryView extends ConsumerStatefulWidget {
  const _LocalLibraryView({super.key, required this.items});
  final List<LibraryItem> items;

  @override
  ConsumerState<_LocalLibraryView> createState() => _LocalLibraryViewState();
}

class _LocalLibraryViewState extends ConsumerState<_LocalLibraryView> {
  String get _preferencesPrefix {
    final String workspaceId = ref.read(
      libraryWorkspaceScopeProvider.select(
        (LibraryWorkspaceScope value) => value.workspaceId,
      ),
    );
    return workspacePreferenceKey(workspaceId, 'library.local');
  }

  final TextEditingController _search = TextEditingController();
  LibrarySort _sort = LibrarySort.addedNewest;
  LibraryStatus? _selectedStatus;
  final Set<LibraryStatus> _statusFilters = <LibraryStatus>{};
  final Set<LibraryStatus> _statusExcludes = <LibraryStatus>{};
  final Set<String> _typeFilters = <String>{};
  final Set<String> _typeExcludes = <String>{};
  final Set<String> _providerFilters = <String>{};
  final Set<String> _providerExcludes = <String>{};
  final Set<String> _genreFilters = <String>{};
  final Set<String> _genreExcludes = <String>{};
  double _minRating = 0;
  bool _showDownloads = false;
  bool _isGrid = false;
  int _preferenceLoadGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSavedPreferences());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadSavedPreferences() async {
    final int generation = ++_preferenceLoadGeneration;
    final String prefix = _preferencesPrefix;
    const String legacyPrefix = 'library.local';
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!mounted || generation != _preferenceLoadGeneration) return;
    T? savedValue<T>(String suffix) {
      final String scopedKey = '$prefix.$suffix';
      final String legacyKey = '$legacyPrefix.$suffix';
      final Object? value = prefs.containsKey(scopedKey)
          ? prefs.get(scopedKey)
          : prefs.get(legacyKey);
      return value is T ? value : null;
    }

    List<String> savedStringList(String suffix) {
      final String scopedKey = '$prefix.$suffix';
      final String legacyKey = '$legacyPrefix.$suffix';
      return prefs.getStringList(
            prefs.containsKey(scopedKey) ? scopedKey : legacyKey,
          ) ??
          const <String>[];
    }

    final String? sortName = savedValue<String>('sort');
    final LibrarySort savedSort = LibrarySort.values.firstWhere(
      (LibrarySort sort) => sort.name == sortName,
      orElse: () => _sort,
    );
    final bool savedGrid = savedValue<bool>('grid') ?? false;
    final List<String> savedStatuses = savedStringList('statuses');
    final List<String> savedStatusExcludes = savedStringList(
      'statuses.excluded',
    );
    final List<String> savedTypes = savedStringList('types');
    final List<String> savedTypeExcludes = savedStringList('types.excluded');
    final List<String> savedProviders = savedStringList('providers');
    final List<String> savedProviderExcludes = savedStringList(
      'providers.excluded',
    );
    final List<String> savedGenres = savedStringList('genres');
    final List<String> savedGenreExcludes = savedStringList('genres.excluded');
    final double savedMinRating = savedValue<double>('minRating') ?? 0;
    if (!mounted || generation != _preferenceLoadGeneration) return;
    setState(() {
      _sort = savedSort;
      _isGrid = savedGrid;
      _statusFilters
        ..clear()
        ..addAll(
          savedStatuses.map(_libraryStatusFromName).whereType<LibraryStatus>(),
        );
      _statusExcludes
        ..clear()
        ..addAll(
          savedStatusExcludes
              .map(_libraryStatusFromName)
              .whereType<LibraryStatus>(),
        );
      _typeFilters
        ..clear()
        ..addAll(savedTypes);
      _typeExcludes
        ..clear()
        ..addAll(savedTypeExcludes);
      _providerFilters
        ..clear()
        ..addAll(savedProviders);
      _providerExcludes
        ..clear()
        ..addAll(savedProviderExcludes);
      _genreFilters
        ..clear()
        ..addAll(savedGenres);
      _genreExcludes
        ..clear()
        ..addAll(savedGenreExcludes);
      _minRating = savedMinRating.clamp(0, 10).toDouble();
    });
  }

  Future<void> _savePreferences() async {
    final String prefix = _preferencesPrefix;
    final WorkspacePreferencesRevision revision = ref.read(
      workspacePreferencesRevisionProvider.notifier,
    );
    final Map<String, Object?> snapshot = <String, Object?>{
      '$prefix.sort': _sort.name,
      '$prefix.grid': _isGrid,
      '$prefix.statuses':
          _statusFilters.map((LibraryStatus value) => value.name).toList()
            ..sort(),
      '$prefix.statuses.excluded':
          _statusExcludes.map((LibraryStatus value) => value.name).toList()
            ..sort(),
      '$prefix.types': _typeFilters.toList()..sort(),
      '$prefix.types.excluded': _typeExcludes.toList()..sort(),
      '$prefix.providers': _providerFilters.toList()..sort(),
      '$prefix.providers.excluded': _providerExcludes.toList()..sort(),
      '$prefix.genres': _genreFilters.toList()..sort(),
      '$prefix.genres.excluded': _genreExcludes.toList()..sort(),
      '$prefix.minRating': _DoublePreferenceValue(_minRating),
    };
    await writeLibraryPreferences(() async {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await _writePreferenceSnapshot(prefs, snapshot);
      if (mounted) revision.changed();
    }).onError((Object error, StackTrace stackTrace) {
      debugPrint('Could not save local Library preferences: $error');
    });
  }

  List<LibraryStatus> get _presentStatuses {
    final Set<LibraryStatus> found = <LibraryStatus>{};
    for (final LibraryItem item in widget.items) {
      if (_kLocalStatuses.contains(item.status)) found.add(item.status);
    }
    return _kLocalStatuses
        .where((LibraryStatus s) => found.contains(s))
        .toList(growable: false);
  }

  List<LibraryItem> get _filtered {
    final String q = _search.text.toLowerCase().trim();
    List<LibraryItem> list = widget.items;

    if (_selectedStatus != null) {
      list = list
          .where((LibraryItem i) => i.status == _selectedStatus)
          .toList(growable: false);
    }

    if (q.isNotEmpty) {
      list = list
          .where(
            (LibraryItem i) =>
                i.mediaItem.title.toLowerCase().contains(q) ||
                i.mediaItem.originalTitle.toLowerCase().contains(q) ||
                i.mediaItem.genres.any(
                  (String g) => g.toLowerCase().contains(q),
                ) ||
                _mediaTypeFilterValue(i.mediaItem).toLowerCase().contains(q) ||
                i.mediaItem.sourceProvider.toLowerCase().contains(q),
          )
          .toList(growable: false);
    }

    if (_statusFilters.isNotEmpty) {
      list = list
          .where((LibraryItem i) => _statusFilters.contains(i.status))
          .toList(growable: false);
    }
    if (_statusExcludes.isNotEmpty) {
      list = list
          .where((LibraryItem i) => !_statusExcludes.contains(i.status))
          .toList(growable: false);
    }
    if (_typeFilters.isNotEmpty) {
      list = list
          .where(
            (LibraryItem i) =>
                _typeFilters.contains(_mediaTypeFilterValue(i.mediaItem)),
          )
          .toList(growable: false);
    }
    if (_typeExcludes.isNotEmpty) {
      list = list
          .where(
            (LibraryItem i) =>
                !_typeExcludes.contains(_mediaTypeFilterValue(i.mediaItem)),
          )
          .toList(growable: false);
    }
    if (_providerFilters.isNotEmpty) {
      list = list
          .where(
            (LibraryItem i) =>
                _providerFilters.contains(_providerFilterValue(i.mediaItem)),
          )
          .toList(growable: false);
    }
    if (_providerExcludes.isNotEmpty) {
      list = list
          .where(
            (LibraryItem i) =>
                !_providerExcludes.contains(_providerFilterValue(i.mediaItem)),
          )
          .toList(growable: false);
    }
    if (_genreFilters.isNotEmpty) {
      list = list
          .where(
            (LibraryItem i) => _genreFilters.any(i.mediaItem.genres.contains),
          )
          .toList(growable: false);
    }
    if (_genreExcludes.isNotEmpty) {
      list = list
          .where(
            (LibraryItem i) => !_genreExcludes.any(i.mediaItem.genres.contains),
          )
          .toList(growable: false);
    }
    if (_minRating > 0) {
      list = list
          .where((LibraryItem i) => i.mediaItem.rating >= _minRating)
          .toList(growable: false);
    }

    list = List<LibraryItem>.from(list);
    switch (_sort) {
      case LibrarySort.titleAZ:
        list.sort((a, b) => a.mediaItem.title.compareTo(b.mediaItem.title));
      case LibrarySort.titleZA:
        list.sort((a, b) => b.mediaItem.title.compareTo(a.mediaItem.title));
      case LibrarySort.progressHigh:
        list.sort((a, b) => b.progress.compareTo(a.progress));
      case LibrarySort.progressLow:
        list.sort((a, b) => a.progress.compareTo(b.progress));
      case LibrarySort.addedNewest:
        list.sort((a, b) => b.addedAt.compareTo(a.addedAt));
      case LibrarySort.addedOldest:
        list.sort((a, b) => a.addedAt.compareTo(b.addedAt));
      case LibrarySort.updatedNewest:
        list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      case LibrarySort.updatedOldest:
        list.sort((a, b) => a.updatedAt.compareTo(b.updatedAt));
      case LibrarySort.avgScoreHigh:
        list.sort((a, b) => b.mediaItem.rating.compareTo(a.mediaItem.rating));
      case LibrarySort.avgScoreLow:
        list.sort((a, b) => a.mediaItem.rating.compareTo(b.mediaItem.rating));
      default:
        break;
    }
    return list;
  }

  int get _activeFilterCount {
    int count =
        _statusFilters.length +
        _statusExcludes.length +
        _typeFilters.length +
        _typeExcludes.length +
        _providerFilters.length +
        _providerExcludes.length +
        _genreFilters.length +
        _genreExcludes.length;
    if (_minRating > 0) count += 1;
    return count;
  }

  void _openSort() {
    const List<LibrarySort> opts = <LibrarySort>[
      LibrarySort.addedNewest,
      LibrarySort.addedOldest,
      LibrarySort.updatedNewest,
      LibrarySort.updatedOldest,
      LibrarySort.titleAZ,
      LibrarySort.titleZA,
      LibrarySort.progressHigh,
      LibrarySort.progressLow,
      LibrarySort.avgScoreHigh,
      LibrarySort.avgScoreLow,
    ];
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.62),
      builder: (BuildContext ctx) => AniListSheetSurface(
        child: SafeArea(
          child: SheetList(
            children: opts
                .map(
                  (LibrarySort s) => ListTile(
                    title: Text(context.t(s.label)),
                    trailing: _sort == s
                        ? Icon(
                            Icons.check_rounded,
                            color: Theme.of(context).colorScheme.primary,
                          )
                        : null,
                    onTap: () {
                      setState(() => _sort = s);
                      unawaited(_savePreferences());
                      Navigator.pop(ctx);
                    },
                  ),
                )
                .toList(),
          ),
        ),
      ),
    );
  }

  void _openFilter() {
    final List<LibraryStatus> allStatuses = _presentStatuses;
    final List<String> allTypes = ({
      for (final LibraryItem item in widget.items)
        _mediaTypeFilterValue(item.mediaItem),
    }.toList()..sort());
    final List<String> allProviders =
        ({
          for (final LibraryItem item in widget.items)
            if (_providerFilterValue(item.mediaItem).isNotEmpty)
              _providerFilterValue(item.mediaItem),
        }.toList()..sort(
          (String a, String b) => a.toLowerCase().compareTo(b.toLowerCase()),
        ));
    final List<String> allGenres =
        ({
          for (final LibraryItem item in widget.items) ...item.mediaItem.genres,
        }.toList()..sort(
          (String a, String b) => a.toLowerCase().compareTo(b.toLowerCase()),
        ));

    final Set<LibraryStatus> tmpStatuses = Set<LibraryStatus>.from(
      _statusFilters,
    );
    final Set<LibraryStatus> tmpStatusExcludes = Set<LibraryStatus>.from(
      _statusExcludes,
    );
    final Set<String> tmpTypes = Set<String>.from(_typeFilters);
    final Set<String> tmpTypeExcludes = Set<String>.from(_typeExcludes);
    final Set<String> tmpProviders = Set<String>.from(_providerFilters);
    final Set<String> tmpProviderExcludes = Set<String>.from(_providerExcludes);
    final Set<String> tmpGenres = Set<String>.from(_genreFilters);
    final Set<String> tmpGenreExcludes = Set<String>.from(_genreExcludes);
    double tmpMinRating = _minRating;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.62),
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setLocal) =>
            AniListSheetSurface(
              child: DraggableScrollableSheet(
                expand: false,
                initialChildSize: 0.75,
                minChildSize: 0.3,
                maxChildSize: 0.95,
                builder: (BuildContext ctx, ScrollController ctrl) => Column(
                  children: <Widget>[
                    const SizedBox(height: AppSpacing.sm),
                    Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: AppThemeExtension.of(context).textMutedColor,
                        borderRadius: AppRadius.all(2),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.lg,
                        AppSpacing.md,
                        AppSpacing.sm,
                        AppSpacing.xs,
                      ),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              context.t('Filters'),
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          OutlinedButton(
                            onPressed: () => setLocal(() {
                              tmpStatuses.clear();
                              tmpStatusExcludes.clear();
                              tmpTypes.clear();
                              tmpTypeExcludes.clear();
                              tmpProviders.clear();
                              tmpProviderExcludes.clear();
                              tmpGenres.clear();
                              tmpGenreExcludes.clear();
                              tmpMinRating = 0;
                            }),
                            child: Text(context.t('Clear all')),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          FilledButton(
                            onPressed: () {
                              setState(() {
                                _statusFilters
                                  ..clear()
                                  ..addAll(tmpStatuses);
                                _statusExcludes
                                  ..clear()
                                  ..addAll(tmpStatusExcludes);
                                _typeFilters
                                  ..clear()
                                  ..addAll(tmpTypes);
                                _typeExcludes
                                  ..clear()
                                  ..addAll(tmpTypeExcludes);
                                _providerFilters
                                  ..clear()
                                  ..addAll(tmpProviders);
                                _providerExcludes
                                  ..clear()
                                  ..addAll(tmpProviderExcludes);
                                _genreFilters
                                  ..clear()
                                  ..addAll(tmpGenres);
                                _genreExcludes
                                  ..clear()
                                  ..addAll(tmpGenreExcludes);
                                _minRating = tmpMinRating;
                              });
                              unawaited(_savePreferences());
                              Navigator.pop(ctx);
                            },
                            child: Text(context.t('Apply')),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        controller: ctrl,
                        padding: const EdgeInsets.fromLTRB(
                          AppSpacing.lg,
                          AppSpacing.sm,
                          AppSpacing.lg,
                          AppSpacing.xl,
                        ),
                        children: <Widget>[
                          if (allStatuses.isNotEmpty) ...<Widget>[
                            Text(
                              context.t('Status'),
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                            const SizedBox(height: AppSpacing.xs),
                            IncludeExcludeFilterGroup<LibraryStatus>(
                              options: allStatuses
                                  .map(
                                    (LibraryStatus status) =>
                                        (value: status, label: status.label),
                                  )
                                  .toList(),
                              included: tmpStatuses,
                              excluded: tmpStatusExcludes,
                              onChanged:
                                  (
                                    Set<LibraryStatus> included,
                                    Set<LibraryStatus> excluded,
                                  ) => setLocal(() {
                                    tmpStatuses
                                      ..clear()
                                      ..addAll(included);
                                    tmpStatusExcludes
                                      ..clear()
                                      ..addAll(excluded);
                                  }),
                            ),
                            const SizedBox(height: AppSpacing.md),
                          ],
                          if (allTypes.isNotEmpty) ...<Widget>[
                            Text(
                              context.t('Type'),
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                            const SizedBox(height: AppSpacing.xs),
                            IncludeExcludeFilterGroup<String>(
                              options: allTypes
                                  .map(
                                    (String type) => (value: type, label: type),
                                  )
                                  .toList(),
                              included: tmpTypes,
                              excluded: tmpTypeExcludes,
                              onChanged:
                                  (
                                    Set<String> included,
                                    Set<String> excluded,
                                  ) => setLocal(() {
                                    tmpTypes
                                      ..clear()
                                      ..addAll(included);
                                    tmpTypeExcludes
                                      ..clear()
                                      ..addAll(excluded);
                                  }),
                            ),
                            const SizedBox(height: AppSpacing.md),
                          ],
                          if (allProviders.isNotEmpty) ...<Widget>[
                            Text(
                              context.t('Source'),
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                            const SizedBox(height: AppSpacing.xs),
                            IncludeExcludeFilterGroup<String>(
                              options: allProviders
                                  .map(
                                    (String provider) =>
                                        (value: provider, label: provider),
                                  )
                                  .toList(),
                              included: tmpProviders,
                              excluded: tmpProviderExcludes,
                              onChanged:
                                  (
                                    Set<String> included,
                                    Set<String> excluded,
                                  ) => setLocal(() {
                                    tmpProviders
                                      ..clear()
                                      ..addAll(included);
                                    tmpProviderExcludes
                                      ..clear()
                                      ..addAll(excluded);
                                  }),
                            ),
                            const SizedBox(height: AppSpacing.md),
                          ],
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  context.t('Minimum rating'),
                                  style: Theme.of(context).textTheme.labelLarge,
                                ),
                              ),
                              Text(
                                tmpMinRating <= 0
                                    ? context.t('Any')
                                    : scoreLabel(context, tmpMinRating),
                                style: Theme.of(context).textTheme.labelLarge,
                              ),
                            ],
                          ),
                          Slider(
                            value: tmpMinRating,
                            min: 0,
                            max: 10,
                            divisions: 20,
                            label: tmpMinRating <= 0
                                ? context.t('Any')
                                : scoreLabel(context, tmpMinRating),
                            onChanged: (double value) =>
                                setLocal(() => tmpMinRating = value),
                          ),
                          if (allGenres.isNotEmpty) ...<Widget>[
                            const SizedBox(height: AppSpacing.sm),
                            Text(
                              context.t('Genre'),
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                            const SizedBox(height: AppSpacing.xs),
                            IncludeExcludeFilterGroup<String>(
                              options: allGenres
                                  .map(
                                    (String genre) =>
                                        (value: genre, label: genre),
                                  )
                                  .toList(),
                              included: tmpGenres,
                              excluded: tmpGenreExcludes,
                              onChanged:
                                  (
                                    Set<String> included,
                                    Set<String> excluded,
                                  ) => setLocal(() {
                                    tmpGenres
                                      ..clear()
                                      ..addAll(included);
                                    tmpGenreExcludes
                                      ..clear()
                                      ..addAll(excluded);
                                  }),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(workspacePreferencesRevisionProvider, (
      int? previous,
      int next,
    ) {
      if (previous == null || previous == next) return;
      unawaited(_loadSavedPreferences());
    });
    final AppThemeExtension palette = AppThemeExtension.of(context);

    final downloadCount = ref.watch(
      downloadedTitlesProvider((
        catalog: CatalogMode.tmdb,
        manga: false,
      )).select((titles) => titles.length),
    );
    final bool hasDownloads = downloadCount > 0;

    if (widget.items.isEmpty && !hasDownloads) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Align(
          alignment: Alignment.topCenter,
          child: NeutralPlaceholder(
            title: 'Library is empty',
            message: 'Browse titles and add them here.',
            icon: Icons.video_library_outlined,
            height: 300,
            action: FilledButton.tonalIcon(
              onPressed: () => context.push(AppRoutes.discovery),
              icon: const Icon(Icons.explore_outlined),
              label: Text(context.t('Discovery')),
            ),
          ),
        ),
      );
    }

    final List<LibraryStatus> presentStatuses = _presentStatuses;
    final int activeFilterCount = _activeFilterCount;
    // With no local items but existing downloads, default to the downloads view.
    final bool showDownloads = _showDownloads || widget.items.isEmpty;
    final List<LibraryItem> items = _filtered;

    return Column(
      children: <Widget>[
        // Search / grid / sort bar
        if (!showDownloads)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.sm,
              AppSpacing.lg,
              AppSpacing.sm,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: TvTextFieldFocus(
                    releaseHorizontal: true,
                    child: TextField(
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: context.t('Search library…'),
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                        suffixIcon: _search.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded, size: 18),
                                tooltip: context.t('Clear search'),
                                onPressed: () {
                                  _search.clear();
                                  setState(() {});
                                },
                              )
                            : null,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md,
                          vertical: AppSpacing.sm,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: AppRadius.all(AppRadius.md),
                          borderSide: BorderSide.none,
                        ),
                        filled: true,
                        fillColor: palette.surfaceSoftColor,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                LibraryActionButton(
                  icon: _isGrid
                      ? Icons.view_list_rounded
                      : Icons.grid_view_rounded,
                  tooltip: _isGrid ? 'List view' : 'Grid view',
                  onTap: () {
                    setState(() => _isGrid = !_isGrid);
                    unawaited(_savePreferences());
                  },
                ),
                const SizedBox(width: AppSpacing.xs),
                LibraryActionButton(
                  icon: Icons.sort_rounded,
                  tooltip: context.t('Sort'),
                  onTap: _openSort,
                ),
                const SizedBox(width: AppSpacing.xs),
                Badge(
                  isLabelVisible: activeFilterCount > 0,
                  label: Text(activeFilterCount.toString()),
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  child: LibraryActionButton(
                    icon: Icons.filter_list_rounded,
                    tooltip: context.t('Filter'),
                    active: activeFilterCount > 0,
                    onTap: _openFilter,
                  ),
                ),
              ],
            ),
          ),

        // Status filter chips (+ Downloaded)
        if (presentStatuses.length > 1 || hasDownloads)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              children: <Widget>[
                if (widget.items.isNotEmpty) ...<Widget>[
                  ChoiceChip(
                    label: Text(context.t('All')),
                    selected: !showDownloads && _selectedStatus == null,
                    onSelected: (_) => setState(() {
                      _selectedStatus = null;
                      _showDownloads = false;
                    }),
                  ),
                  ...presentStatuses.map(
                    (LibraryStatus s) => Padding(
                      padding: const EdgeInsets.only(left: AppSpacing.sm),
                      child: ChoiceChip(
                        label: Text(context.t(s.label)),
                        selected: !showDownloads && _selectedStatus == s,
                        onSelected: (_) => setState(() {
                          _selectedStatus = s;
                          _showDownloads = false;
                        }),
                      ),
                    ),
                  ),
                ],
                if (hasDownloads)
                  Padding(
                    padding: EdgeInsets.only(
                      left: widget.items.isNotEmpty ? AppSpacing.sm : 0,
                    ),
                    child: ChoiceChip(
                      label: Text('${context.t('Downloaded')}  $downloadCount'),
                      selected: showDownloads,
                      onSelected: (_) => setState(() => _showDownloads = true),
                    ),
                  ),
              ],
            ),
          ),

        // Content
        if (showDownloads)
          const Expanded(child: DownloadedTab(catalog: CatalogMode.tmdb))
        else if (items.isEmpty)
          Expanded(child: Center(child: Text(context.t('No results'))))
        else if (_isGrid)
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.xs,
                AppSpacing.lg,
                AppSpacing.xl,
              ),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 160,
                childAspectRatio: 0.65,
                crossAxisSpacing: AppSpacing.sm,
                mainAxisSpacing: AppSpacing.sm,
              ),
              itemCount: items.length,
              itemBuilder: (_, int i) => _LocalGridCell(item: items[i]),
            ),
          )
        else
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.xs,
                AppSpacing.lg,
                AppSpacing.xl,
              ),
              itemCount: items.length,
              itemBuilder: (_, int i) => Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: _LocalTile(item: items[i]),
              ),
            ),
          ),
      ],
    );
  }
}

// Local tile

class _LocalTile extends ConsumerStatefulWidget {
  const _LocalTile({required this.item});
  final LibraryItem item;

  @override
  ConsumerState<_LocalTile> createState() => _LocalTileState();
}

class _LocalTileState extends ConsumerState<_LocalTile> {
  Future<void> _openEditor() async {
    final LocalLibraryEditResult? result = await showLocalLibraryEditor(
      context,
      item: widget.item.mediaItem,
      current: widget.item.status,
    );
    if (result == null || !mounted) return;
    final LocalLibraryController controller = ref.read(
      localLibraryProvider.notifier,
    );
    if (result.remove) {
      await controller.remove(widget.item.mediaItem.id);
    } else {
      await controller.addToLibrary(
        widget.item.mediaItem,
        status: result.status,
        progress: widget.item.progress,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final MediaItem media = ref
        .watch(metadataContentPolicyProvider)
        .forDisplay(widget.item.mediaItem);
    final double frac = widget.item.progress.clamp(0.0, 1.0);

    final Map<String, bool> rail = <String, bool>{};
    final String typeLabel = switch (media.type) {
      MediaType.movie => 'Movie',
      MediaType.series => 'Series',
      MediaType.anime => 'Anime',
      MediaType.manga => 'Manga',
    };
    rail[typeLabel] = false;
    if (media.year > 0) rail[media.year.toString()] = false;

    return Dismissible(
      key: ValueKey<String>(widget.item.id),
      direction: DismissDirection.horizontal,
      dismissThresholds: const <DismissDirection, double>{
        DismissDirection.startToEnd: 0.3,
        DismissDirection.endToStart: 0.3,
      },
      confirmDismiss: (DismissDirection dir) async {
        final LocalLibraryController controller = ref.read(
          localLibraryProvider.notifier,
        );
        if (dir == DismissDirection.startToEnd) {
          await controller.markWatched(widget.item.mediaItem);
        } else {
          await controller.remove(media.id);
        }
        return false;
      },
      background: _SwipeBg(
        color: AppColors.success.withValues(alpha: 0.9),
        icon: Icons.check_circle_outline_rounded,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: AppSpacing.xl),
      ),
      secondaryBackground: _SwipeBg(
        color: AppColors.danger.withValues(alpha: 0.9),
        icon: Icons.delete_outline_rounded,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: AppSpacing.xl),
      ),
      child: _LibraryLine(
        media: media,
        artworkItem: widget.item.mediaItem,
        metadata: rail,
        rating: media.rating > 0 ? media.rating : null,
        progress: _LibraryProgress(
          current: '${(frac * 100).round()}%',
          value: frac,
        ),
        statusInfo: [Text(context.t(widget.item.status.label))],
        actionLabel: 'Watch',
        onEdit: _openEditor,
      ),
    );
  }
}

// Local grid cell

class _LocalGridCell extends ConsumerWidget {
  const _LocalGridCell({required this.item});
  final LibraryItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final MediaItem media = ref
        .watch(metadataContentPolicyProvider)
        .forDisplay(item.mediaItem);
    final double frac = item.progress.clamp(0.0, 1.0);

    Future<void> openEditor() async {
      final LocalLibraryEditResult? result = await showLocalLibraryEditor(
        context,
        item: media,
        current: item.status,
      );
      if (result == null || !context.mounted) return;
      final LocalLibraryController controller = ref.read(
        localLibraryProvider.notifier,
      );
      if (result.remove) {
        await controller.remove(media.id);
      } else {
        await controller.addToLibrary(
          item.mediaItem,
          status: result.status,
          progress: item.progress,
        );
      }
    }

    // TvFocusable instead of a bare GestureDetector: same pointer handling,
    // but D-pad focusable, and holding OK long-presses (AniList editor).
    return TvFocusable(
      onTap: () =>
          context.push(AppRoutes.mediaDetailsPath(media.id), extra: media),
      onLongPress: openEditor,
      onSecondaryTap: openEditor,
      borderRadius: AppRadius.all(AppRadius.md),
      child: ClipRRect(
        borderRadius: AppRadius.all(AppRadius.md),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            _LibraryCover(item: item.mediaItem, title: media.title),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: <Color>[Colors.black87, Colors.transparent],
                  ),
                ),
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.sm,
                  AppSpacing.xl,
                  AppSpacing.sm,
                  AppSpacing.xs,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    AppText(
                      localizedCatalogTitle(ref, media),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.forMediaTitle(
                        media,
                        Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    if (frac > 0)
                      ClipRRect(
                        borderRadius: AppRadius.all(2),
                        child: LinearProgressIndicator(
                          value: frac,
                          minHeight: 3,
                          backgroundColor: Colors.white24,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                    const SizedBox(height: 2),
                    Text(
                      context.t(item.status.label),
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Colors.white70,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LibraryRefreshScope extends InheritedWidget {
  const _LibraryRefreshScope({required this.onRefresh, required super.child});
  final Future<void> Function() onRefresh;

  static Widget wrap(BuildContext context, Widget scrollView) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_LibraryRefreshScope>();
    return scope == null
        ? scrollView
        : PageRefreshIndicator(onRefresh: scope.onRefresh, child: scrollView);
  }

  @override
  bool updateShouldNotify(_LibraryRefreshScope oldWidget) =>
      onRefresh != oldWidget.onRefresh;
}
