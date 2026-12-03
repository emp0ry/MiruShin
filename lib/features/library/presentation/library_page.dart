import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/widgets/include_exclude_filter_chip.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/page_heading.dart';
import '../../../core/widgets/poster_image.dart';
import '../../../core/widgets/tv_focusable.dart';
import '../../../core/widgets/tv_text_field_focus.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/anime_airing.dart';
import '../../../shared/models/library_item.dart';
import '../../../shared/models/media_item.dart';
import '../../../shared/utils/media_status_formatter.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../catalog/application/catalog_status.dart';
import '../../catalog/presentation/catalog_offline_banner.dart';
import '../../downloads/application/downloads_provider.dart';
import '../../downloads/presentation/downloaded_tab.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../settings/application/settings_state.dart';
import '../../settings/data/workspace_preferences_store.dart';
import '../../tracking/application/anilist_library_provider.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../../tracking/application/tracker_sync_coordinator.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../../tracking/presentation/anilist_entry_editor.dart';
import '../application/canonical_library_repository.dart';
import '../application/google_drive_sync_controller.dart';
import '../application/library_refresh_controller.dart';
import '../application/local_library_provider.dart';
import 'local_library_editor.dart';

// Constants

const double _kTileHeight = 156.0;
const double _kCoverAspect = 1.45; // H:W ratio (same as AnimeShin)
const double _kCoverWidth = _kTileHeight / _kCoverAspect;
const Duration _kSlowFullListThreshold = Duration(seconds: 4);

const List<AniListListStatus> _kStatusOrder = <AniListListStatus>[
  AniListListStatus.current,
  AniListListStatus.planning,
  AniListListStatus.completed,
  AniListListStatus.paused,
  AniListListStatus.dropped,
  AniListListStatus.repeating,
];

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
  final List<AniListAnimeListFolder> ordered = _kStatusOrder
      .where(byStatus.containsKey)
      .map((AniListListStatus s) => byStatus[s]!)
      .where((AniListAnimeListFolder f) => f.entries.isNotEmpty)
      .toList(growable: false);
  final List<AniListAnimeListFolder> extras = src
      .where(
        (AniListAnimeListFolder folder) =>
            folder.entries.isNotEmpty &&
            (folder.status == null || !_kStatusOrder.contains(folder.status)),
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
_filterRenderableLibraryFolders(List<AniListAnimeListFolder> folders) {
  final Map<String, AniListAnimeListEntry> hidden =
      <String, AniListAnimeListEntry>{};
  final List<AniListAnimeListFolder> filtered = folders
      .map((AniListAnimeListFolder folder) {
        final List<AniListAnimeListEntry> entries = folder.entries
            .where((AniListAnimeListEntry entry) {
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

// Sort

enum _Sort {
  titleAZ('Title A–Z'),
  titleZA('Title Z–A'),
  scoreHigh('Score ↓'),
  scoreLow('Score ↑'),
  progressHigh('Progress ↓'),
  progressLow('Progress ↑'),
  updatedNewest('Updated Newest'),
  updatedOldest('Updated Oldest'),
  addedNewest('Added Newest'),
  addedOldest('Added Oldest'),
  repeatHigh('Rewatches ↓'),
  repeatLow('Rewatches ↑'),
  airingNearest('Airing Next'),
  avgScoreHigh('Avg Score ↓'),
  avgScoreLow('Avg Score ↑');

  const _Sort(this.label);
  final String label;
}

enum _LibraryFlag {
  airingSoon('Airing soon'),
  behind('Behind'),
  hasNotes('Has notes'),
  repeating('Repeating'),
  unscored('Unscored'),
  unstarted('Not started'),
  finishedProgress('Finished progress');

  const _LibraryFlag(this.label);
  final String label;
}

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

// Root page

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage>
    with SingleTickerProviderStateMixin {
  late final TabController _mainTab;
  Timer? _drivePoll;
  late final AppLifecycleListener _driveLifecycle;
  bool _foreground = true;
  final _manualRefreshes = <String, LibraryRefreshRequest>{};

  @override
  void initState() {
    super.initState();
    _mainTab = TabController(length: 2, vsync: this);
    _driveLifecycle = AppLifecycleListener(
      onResume: () {
        _foreground = true;
        _pullDriveChanges();
      },
      onPause: () => _foreground = false,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _pullDriveChanges());
    _drivePoll = Timer.periodic(
      const Duration(seconds: 12),
      (_) => _pullDriveChanges(),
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
          if (isCurrent() && issue != null) _showLibraryRefreshMessage(issue);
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

  void _showLibraryRefreshMessage(TrackerLibraryRefreshIssue issue) {
    if (issue == TrackerLibraryRefreshIssue.unavailable &&
        _mainTab.index == 0 &&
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
      TrackerLibraryRefreshIssue.waitingForDrive =>
        'Library refresh is paused until Google Drive is ready.',
    };
    final action = switch (issue) {
      TrackerLibraryRefreshIssue.accountApproval => (
        title: 'Import library',
        route: AppRoutes.libraryImport,
      ),
      TrackerLibraryRefreshIssue.authentication ||
      TrackerLibraryRefreshIssue.noSource => (
        title: 'Settings',
        route: AppRoutes.settings,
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

  void _pullDriveChanges() {
    if (!mounted || !_foreground || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    unawaited(
      ref
          .read(googleDriveSyncControllerProvider.notifier)
          .syncNow(background: true, remoteChangesOnly: true),
    );
  }

  @override
  void dispose() {
    _drivePoll?.cancel();
    _driveLifecycle.dispose();
    _mainTab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final CatalogMode mode = ref.watch(catalogModeProvider);
    final SettingsState settings = ref.watch(settingsProvider);
    final String workspaceId = ref.watch(
      libraryWorkspaceScopeProvider.select(
        (LibraryWorkspaceScope value) => value.workspaceId,
      ),
    );

    if (mode == CatalogMode.tmdb) {
      final localLibrary = ref
          .watch(localLibraryProvider)
          .where((LibraryItem item) => item.mediaItem.id.startsWith('tmdb:'))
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

    // The visible Library is always the reactive canonical SQLite view.
    // Connected trackers reconcile into it in the background; they never own
    // page loading or replace the currently rendered collection.
    const bool animeConnected = false;
    const bool mangaConnected = false;
    // Do not wrap the tab views in a NestedScrollView. Its shared inner
    // controller is attached to every kept-alive folder view; desktop's
    // interactive Scrollbar requires exactly one ScrollPosition per
    // controller and otherwise throws as soon as any folder is scrolled.
    // The library header is static, so independent folder scroll views are the
    // correct ownership model here and retain native desktop scrollbars.
    return Column(
      key: const ValueKey<String>('library-page-scroll-view'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _LibraryHeading(),
        CatalogOfflineBanner(
          horizontalInset: AppSpacing.lg,
          noticeProvider: libraryOfflineNoticeProvider,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.lg,
            AppSpacing.sm,
          ),
          child: TabBar(
            controller: _mainTab,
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
          child: TabBarView(
            controller: _mainTab,
            children: <Widget>[
              _refreshable(
                'anime',
                _AniListDataTab(
                  key: ValueKey<String>('anime-library:$workspaceId'),
                  connected: animeConnected,
                  mediaType: 'ANIME',
                  defaultPage: settings.anilistLibraryDefaultPage,
                  emptyMessage:
                      'Add anime to your MiruShin Library to see it here.',
                ),
              ),
              _refreshable(
                'manga',
                _AniListDataTab(
                  key: ValueKey<String>('manga-library:$workspaceId'),
                  connected: mangaConnected,
                  mediaType: 'MANGA',
                  defaultPage: settings.anilistLibraryDefaultPage,
                  emptyMessage:
                      'Add manga to your MiruShin Library to see it here.',
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _LibraryHeading extends StatelessWidget {
  const _LibraryHeading();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
      child: PageHeading(context.t('Library')),
    );
  }
}

class _AniListDataTab extends ConsumerStatefulWidget {
  const _AniListDataTab({
    super.key,
    required this.connected,
    required this.mediaType,
    required this.defaultPage,
    required this.emptyMessage,
  });

  final bool connected;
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
        loading: () => _AniListTabContent(
          state: const _AniListTabViewState(
            phase: _AniListTabPhase.loading,
            loadingTitle: 'Loading your MiruShin Library...',
            loadingMessage: 'Reading the local library database.',
          ),
          mediaType: widget.mediaType,
          defaultPage: widget.defaultPage,
          emptyMessage: widget.emptyMessage,
        ),
        error: (Object error, StackTrace stackTrace) => _AniListTabContent(
          state: _AniListTabViewState(
            phase: _AniListTabPhase.offline,
            offlineTitle: 'Local Library is unavailable',
            offlineMessage: '$error',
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
          final filtered = _filterRenderableLibraryFolders(effectiveFolders);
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
    final filteredDisplay = _filterRenderableLibraryFolders(rawDisplayFolders);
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
        message: _fullListBannerMessage,
        isLoading: true,
      );
    } else if (fullUnavailable) {
      final String? errorDetail = anilistOfflineNotice?.detail;
      banner = _AniListStatusBannerState(
        message: errorDetail != null
            ? '$_fullListUnavailableMessage\nError: $errorDetail'
            : _fullListUnavailableMessage,
        actionLabel: 'Retry',
        onAction: () => retryAniListFullListForMediaType(
          ProviderScope.containerOf(context, listen: false),
          mediaType: widget.mediaType,
        ),
      );
    } else if ((hasFullContent && fullRussianPending) ||
        (!hasFullContent && hasPreviewContent && previewRussianPending)) {
      banner = const _AniListStatusBannerState(
        message: 'Updating Russian titles in the background.',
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
        offlineTitle:
            anilistOfflineNotice?.title ?? 'AniList is temporarily unavailable',
        offlineMessage:
            anilistOfflineNotice?.message ??
            'MiruShin cannot load this page yet because the AniList full list request failed. Please try again later.',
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

class _AniListTabContent extends StatelessWidget {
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
  Widget build(BuildContext context) {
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
          physics: const AlwaysScrollableScrollPhysics(),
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
                    onPressed: () => context.go(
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
                'These entries are saved locally, but their titles are missing or only contain placeholder text. They stay in your library and continue syncing. This notice does not block Google Drive Sync.',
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
                  '${dialogContext.t(entry.status.label)} · '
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
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          if (message != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              message!,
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
  });

  final List<AniListAnimeListFolder> folders;
  final String mediaType;
  final AniListLibraryDefaultPage defaultPage;

  @override
  ConsumerState<_AniListView> createState() => _AniListViewState();
}

class _AniListViewState extends ConsumerState<_AniListView>
    with TickerProviderStateMixin {
  late TabController _tab;
  int _activeTabIndex = 0;

  // Downloads are videos, so the Downloaded tab is only meaningful for anime.
  bool get _showDownloads => widget.mediaType != 'MANGA';
  int get _extraTabCount => _showDownloads ? 1 : 0;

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
  void initState() {
    super.initState();
    final List<AniListAnimeListFolder> folders = _viewFolders;
    _activeTabIndex = _defaultFolderIndex(folders, widget.defaultPage);
    _tab = TabController(
      length: folders.length + _extraTabCount,
      vsync: this,
      initialIndex: _activeTabIndex,
    );
    _tab.addListener(_handleTabChanged);
  }

  @override
  void didUpdateWidget(_AniListView old) {
    super.didUpdateWidget(old);
    final List<AniListAnimeListFolder> folders = _viewFolders;
    final int nextLength = folders.length + _extraTabCount;
    if (_tab.length != nextLength) {
      final int prev = old.defaultPage != widget.defaultPage
          ? _defaultFolderIndex(folders, widget.defaultPage)
          : _tab.index.clamp(0, nextLength - 1);
      _tab.removeListener(_handleTabChanged);
      _tab.dispose();
      _tab = TabController(length: nextLength, vsync: this, initialIndex: prev);
      _activeTabIndex = prev;
      _tab.addListener(_handleTabChanged);
    } else if (old.defaultPage != widget.defaultPage) {
      _tab.animateTo(_defaultFolderIndex(folders, widget.defaultPage));
    } else if (_activeTabIndex >= nextLength) {
      _activeTabIndex = nextLength - 1;
    }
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

    int downloadCount = 0;
    if (_showDownloads) {
      ref.watch(downloadsProvider);
      downloadCount = ref
          .read(downloadsProvider.notifier)
          .titlesForCatalog(CatalogMode.anilist)
          .length;
    }

    final List<Widget> tabs = <Widget>[
      ...folders.map((f) {
        final String name = context.t(_folderLabel(f));
        return Tab(text: '$name  ${f.entries.length}');
      }),
      if (_showDownloads)
        Tab(text: '${context.t('Downloaded')}  $downloadCount'),
    ];

    final List<Widget> views = <Widget>[
      ...folders.asMap().entries.map((entry) {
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
      if (_showDownloads) const DownloadedTab(catalog: CatalogMode.anilist),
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
  _Sort _sort = _Sort.titleAZ;
  final Set<AniListListStatus> _statuses = {};
  final Set<AniListListStatus> _statusExcludes = {};
  final Set<String> _mediaStatuses = {};
  final Set<String> _mediaStatusExcludes = {};
  final Set<String> _genres = {};
  final Set<String> _genreExcludes = {};
  final Set<String> _formats = {};
  final Set<String> _formatExcludes = {};
  final Set<String> _sources = {};
  final Set<String> _sourceExcludes = {};
  final Set<String> _tags = {};
  final Set<String> _tagExcludes = {};
  final Set<_LibraryFlag> _flags = {};
  final Set<_LibraryFlag> _flagExcludes = {};
  bool? _adultFilter;
  bool? _licensedFilter;
  double _minScore = 0;
  bool _isGrid = false;
  int _preferenceLoadGeneration = 0;
  Future<void> _preferenceWriteTail = Future<void>.value();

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
    final _Sort savedSort = _Sort.values.firstWhere(
      (_Sort sort) => sort.name == sortName,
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
      _statuses
        ..clear()
        ..addAll(
          savedStatuses.map(_statusFromName).whereType<AniListListStatus>(),
        );
      _statusExcludes
        ..clear()
        ..addAll(
          savedStatusExcludes
              .map(_statusFromName)
              .whereType<AniListListStatus>(),
        );
      _mediaStatuses
        ..clear()
        ..addAll(savedMediaStatuses);
      _mediaStatusExcludes
        ..clear()
        ..addAll(savedMediaStatusExcludes);
      _genres
        ..clear()
        ..addAll(savedGenres);
      _genreExcludes
        ..clear()
        ..addAll(savedGenreExcludes);
      _formats
        ..clear()
        ..addAll(savedFormats);
      _formatExcludes
        ..clear()
        ..addAll(savedFormatExcludes);
      _sources
        ..clear()
        ..addAll(savedSources);
      _sourceExcludes
        ..clear()
        ..addAll(savedSourceExcludes);
      _tags
        ..clear()
        ..addAll(savedTags);
      _tagExcludes
        ..clear()
        ..addAll(savedTagExcludes);
      _flags
        ..clear()
        ..addAll(savedFlags.map(_flagFromName).whereType<_LibraryFlag>());
      _flagExcludes
        ..clear()
        ..addAll(
          savedFlagExcludes.map(_flagFromName).whereType<_LibraryFlag>(),
        );
      _adultFilter = savedAdultFilter;
      _licensedFilter = savedLicensedFilter;
      _minScore = savedMinScore.clamp(0, 10).toDouble();
    });
  }

  Future<void> _savePreferences() async {
    final String prefix = _preferencesPrefix;
    final DrivePreferencesRevision revision = ref.read(
      drivePreferencesRevisionProvider.notifier,
    );
    final Map<String, Object?> snapshot = <String, Object?>{
      '$prefix.sort': _sort.name,
      '$prefix.grid': _isGrid,
      '$prefix.statuses':
          _statuses.map((AniListListStatus value) => value.name).toList()
            ..sort(),
      '$prefix.statuses.excluded':
          _statusExcludes.map((AniListListStatus value) => value.name).toList()
            ..sort(),
      '$prefix.mediaStatuses': _mediaStatuses.toList()..sort(),
      '$prefix.mediaStatuses.excluded': _mediaStatusExcludes.toList()..sort(),
      '$prefix.genres': _genres.toList()..sort(),
      '$prefix.genres.excluded': _genreExcludes.toList()..sort(),
      '$prefix.formats': _formats.toList()..sort(),
      '$prefix.formats.excluded': _formatExcludes.toList()..sort(),
      '$prefix.sources': _sources.toList()..sort(),
      '$prefix.sources.excluded': _sourceExcludes.toList()..sort(),
      '$prefix.tags': _tags.toList()..sort(),
      '$prefix.tags.excluded': _tagExcludes.toList()..sort(),
      '$prefix.flags': _flags.map((_LibraryFlag value) => value.name).toList()
        ..sort(),
      '$prefix.flags.excluded':
          _flagExcludes.map((_LibraryFlag value) => value.name).toList()
            ..sort(),
      '$prefix.adultFilter': _adultFilter == null
          ? null
          : (_adultFilter! ? 'include' : 'exclude'),
      '$prefix.licensedFilter': _licensedFilter == null
          ? null
          : (_licensedFilter! ? 'include' : 'exclude'),
      '$prefix.minScore': _DoublePreferenceValue(_minScore),
    };
    _preferenceWriteTail = _preferenceWriteTail
        .then((_) async {
          final SharedPreferences prefs = await SharedPreferences.getInstance();
          await _writePreferenceSnapshot(prefs, snapshot);
          if (mounted) revision.changed();
        })
        .onError((Object error, StackTrace stackTrace) {
          debugPrint('Could not save Library page preferences: $error');
        });
    await _preferenceWriteTail;
  }

  List<AniListAnimeListEntry>? _cachedEntries;
  Map<int, String>? _cachedAliases;
  String? _cachedFilterKey;
  List<AniListAnimeListEntry>? _cachedFiltered;

  List<AniListAnimeListEntry> get _filtered {
    final String q = _search.text.toLowerCase().trim();
    final Map<int, String> russianAliasesByMalId = _russianAliasesByMalId;
    final filterKey = jsonEncode([
      q,
      _sort.name,
      _adultFilter,
      _licensedFilter,
      _minScore,
      if (_sort == _Sort.airingNearest)
        DateTime.now().millisecondsSinceEpoch ~/ 60000,
      (_statuses.map((value) => value.toString()).toList()..sort()),
      (_statusExcludes.map((value) => value.toString()).toList()..sort()),
      (_mediaStatuses.map((value) => value.toString()).toList()..sort()),
      (_mediaStatusExcludes.map((value) => value.toString()).toList()..sort()),
      (_genres.map((value) => value.toString()).toList()..sort()),
      (_genreExcludes.map((value) => value.toString()).toList()..sort()),
      (_formats.map((value) => value.toString()).toList()..sort()),
      (_formatExcludes.map((value) => value.toString()).toList()..sort()),
      (_sources.map((value) => value.toString()).toList()..sort()),
      (_sourceExcludes.map((value) => value.toString()).toList()..sort()),
      (_tags.map((value) => value.toString()).toList()..sort()),
      (_tagExcludes.map((value) => value.toString()).toList()..sort()),
      (_flags.map((value) => value.toString()).toList()..sort()),
      (_flagExcludes.map((value) => value.toString()).toList()..sort()),
    ]);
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
              _humanizeAniListSource(_anilistSourceValue(e.mediaItem)),
              ..._anilistTagNames(e.mediaItem),
              e.format ?? '',
              e.status.label,
              _humanizeMediaStatus(e.mediaItem.statusLabel),
            ];
            return searchable.any(
              (String value) => value.toLowerCase().contains(q),
            );
          })
          .toList(growable: false);
    }

    if (_statuses.isNotEmpty) {
      list = list
          .where((AniListAnimeListEntry e) => _statuses.contains(e.status))
          .toList(growable: false);
    }
    if (_statusExcludes.isNotEmpty) {
      list = list
          .where(
            (AniListAnimeListEntry e) => !_statusExcludes.contains(e.status),
          )
          .toList(growable: false);
    }

    if (_mediaStatuses.isNotEmpty) {
      list = list
          .where(
            (AniListAnimeListEntry e) => _mediaStatuses.contains(
              _humanizeMediaStatus(e.mediaItem.statusLabel),
            ),
          )
          .toList(growable: false);
    }
    if (_mediaStatusExcludes.isNotEmpty) {
      list = list
          .where(
            (AniListAnimeListEntry e) => !_mediaStatusExcludes.contains(
              _humanizeMediaStatus(e.mediaItem.statusLabel),
            ),
          )
          .toList(growable: false);
    }

    if (_genres.isNotEmpty) {
      list = list
          .where((e) => _genres.any(e.mediaItem.genres.contains))
          .toList(growable: false);
    }
    if (_genreExcludes.isNotEmpty) {
      list = list
          .where((e) => !_genreExcludes.any(e.mediaItem.genres.contains))
          .toList(growable: false);
    }

    if (_formats.isNotEmpty) {
      list = list
          .where((e) => e.format != null && _formats.contains(e.format))
          .toList(growable: false);
    }
    if (_formatExcludes.isNotEmpty) {
      list = list
          .where((e) => e.format == null || !_formatExcludes.contains(e.format))
          .toList(growable: false);
    }

    if (_sources.isNotEmpty) {
      list = list
          .where(
            (AniListAnimeListEntry e) =>
                _sources.contains(_anilistSourceValue(e.mediaItem)),
          )
          .toList(growable: false);
    }
    if (_sourceExcludes.isNotEmpty) {
      list = list
          .where(
            (AniListAnimeListEntry e) =>
                !_sourceExcludes.contains(_anilistSourceValue(e.mediaItem)),
          )
          .toList(growable: false);
    }

    if (_tags.isNotEmpty) {
      list = list
          .where(
            (AniListAnimeListEntry e) =>
                _tags.any(_anilistTagNames(e.mediaItem).contains),
          )
          .toList(growable: false);
    }
    if (_tagExcludes.isNotEmpty) {
      list = list
          .where(
            (AniListAnimeListEntry e) =>
                !_tagExcludes.any(_anilistTagNames(e.mediaItem).contains),
          )
          .toList(growable: false);
    }

    if (_adultFilter != null) {
      list = list
          .where((AniListAnimeListEntry e) {
            final bool isAdult =
                _anilistBoolMetadata(e.mediaItem, 'anilist_is_adult') == true;
            return _adultFilter == true ? isAdult : !isAdult;
          })
          .toList(growable: false);
    }

    if (_licensedFilter != null) {
      list = list
          .where((AniListAnimeListEntry e) {
            final bool isLicensed =
                _anilistBoolMetadata(e.mediaItem, 'anilist_is_licensed') ==
                true;
            return _licensedFilter == true ? isLicensed : !isLicensed;
          })
          .toList(growable: false);
    }

    if (_minScore > 0) {
      list = list
          .where((AniListAnimeListEntry e) => (e.score ?? 0) >= _minScore)
          .toList(growable: false);
    }

    if (_flags.isNotEmpty) {
      list = list
          .where(
            (AniListAnimeListEntry e) =>
                _flags.every((_LibraryFlag flag) => _matchesFlag(e, flag)),
          )
          .toList(growable: false);
    }
    if (_flagExcludes.isNotEmpty) {
      list = list
          .where(
            (AniListAnimeListEntry e) => !_flagExcludes.any(
              (_LibraryFlag flag) => _matchesFlag(e, flag),
            ),
          )
          .toList(growable: false);
    }

    list = List<AniListAnimeListEntry>.from(list);
    switch (_sort) {
      case _Sort.titleAZ:
        list.sort((a, b) => a.mediaItem.title.compareTo(b.mediaItem.title));
      case _Sort.titleZA:
        list.sort((a, b) => b.mediaItem.title.compareTo(a.mediaItem.title));
      case _Sort.scoreHigh:
        list.sort((a, b) => (b.score ?? 0).compareTo(a.score ?? 0));
      case _Sort.scoreLow:
        list.sort((a, b) => (a.score ?? 0).compareTo(b.score ?? 0));
      case _Sort.progressHigh:
        list.sort((a, b) => b.progress.compareTo(a.progress));
      case _Sort.progressLow:
        list.sort((a, b) => a.progress.compareTo(b.progress));
      case _Sort.updatedNewest:
        list.sort((a, b) => (b.updatedAt ?? 0).compareTo(a.updatedAt ?? 0));
      case _Sort.updatedOldest:
        list.sort((a, b) => (a.updatedAt ?? 0).compareTo(b.updatedAt ?? 0));
      case _Sort.addedNewest:
        list.sort((a, b) => (b.createdAt ?? 0).compareTo(a.createdAt ?? 0));
      case _Sort.addedOldest:
        list.sort((a, b) => (a.createdAt ?? 0).compareTo(b.createdAt ?? 0));
      case _Sort.repeatHigh:
        list.sort((a, b) => b.repeat.compareTo(a.repeat));
      case _Sort.repeatLow:
        list.sort((a, b) => a.repeat.compareTo(b.repeat));
      case _Sort.airingNearest:
        list.sort((a, b) {
          final now = DateTime.now();
          final aSchedule = _libraryAiringSchedule(a, now: now);
          final bSchedule = _libraryAiringSchedule(b, now: now);
          final aAt = aSchedule.isUpcoming(now) ? aSchedule.airingAt : null;
          final bAt = bSchedule.isUpcoming(now) ? bSchedule.airingAt : null;
          if (aAt == null && bAt == null) return 0;
          if (aAt == null) return 1;
          if (bAt == null) return -1;
          return aAt.compareTo(bAt);
        });
      case _Sort.avgScoreHigh:
        list.sort((a, b) => (b.avgScore ?? 0).compareTo(a.avgScore ?? 0));
      case _Sort.avgScoreLow:
        list.sort((a, b) => (a.avgScore ?? 0).compareTo(b.avgScore ?? 0));
    }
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

  int get _activeFilterCount {
    int count =
        _statuses.length +
        _statusExcludes.length +
        _mediaStatuses.length +
        _mediaStatusExcludes.length +
        _genres.length +
        _genreExcludes.length +
        _formats.length +
        _formatExcludes.length +
        _sources.length +
        _sourceExcludes.length +
        _tags.length +
        _tagExcludes.length +
        _flags.length +
        _flagExcludes.length;
    if (_minScore > 0) count += 1;
    if (_adultFilter != null) count += 1;
    if (_licensedFilter != null) count += 1;
    return count;
  }

  List<AniListAnimeListEntry> _upcomingEntries(
    List<AniListAnimeListEntry> entries,
  ) => libraryUpcomingEntries(entries);

  void _openSortSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.62),
      builder: (ctx) => AniListSheetSurface(
        child: SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.82,
            ),
            child: ListView(
              shrinkWrap: true,
              children: _Sort.values
                  .map(
                    (_Sort s) => ListTile(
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
      ),
    );
  }

  void _openFilterSheet() {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final List<AniListListStatus> allStatuses = _kStatusOrder
        .where(
          (AniListListStatus status) =>
              widget.folder.entries.any((entry) => entry.status == status),
        )
        .toList(growable: false);
    final List<String> allMediaStatuses = ({
      for (final AniListAnimeListEntry e in widget.folder.entries)
        if (_humanizeMediaStatus(e.mediaItem.statusLabel).isNotEmpty)
          _humanizeMediaStatus(e.mediaItem.statusLabel),
    }.toList()..sort());
    final List<String> allGenres = ({
      for (final e in widget.folder.entries) ...e.mediaItem.genres,
    }.toList()..sort());
    final List<String> allFormats = ({
      for (final e in widget.folder.entries)
        if (e.format != null) e.format!,
    }.toList()..sort());
    final List<String> allSources =
        ({
          for (final e in widget.folder.entries)
            if (_anilistSourceValue(e.mediaItem).isNotEmpty)
              _anilistSourceValue(e.mediaItem),
        }.toList()..sort(
          (String a, String b) => _humanizeAniListSource(
            a,
          ).toLowerCase().compareTo(_humanizeAniListSource(b).toLowerCase()),
        ));
    final Map<String, String> allTagCategories = <String, String>{};
    for (final AniListAnimeListEntry entry in widget.folder.entries) {
      for (final ({String category, String name}) tag in _anilistTagInfos(
        entry.mediaItem,
      )) {
        allTagCategories.putIfAbsent(tag.name, () => tag.category);
      }
    }
    final List<({String category, String name})> allTags =
        allTagCategories.entries
            .map(
              (MapEntry<String, String> entry) =>
                  (name: entry.key, category: entry.value),
            )
            .toList()
          ..sort(_compareAniListTags);
    final Set<AniListListStatus> tmpStatuses = Set<AniListListStatus>.from(
      _statuses,
    );
    final Set<AniListListStatus> tmpStatusExcludes =
        Set<AniListListStatus>.from(_statusExcludes);
    final Set<String> tmpMediaStatuses = Set<String>.from(_mediaStatuses);
    final Set<String> tmpMediaStatusExcludes = Set<String>.from(
      _mediaStatusExcludes,
    );
    final Set<String> tmpGenres = Set<String>.from(_genres);
    final Set<String> tmpGenreExcludes = Set<String>.from(_genreExcludes);
    final Set<String> tmpFormats = Set<String>.from(_formats);
    final Set<String> tmpFormatExcludes = Set<String>.from(_formatExcludes);
    final Set<String> tmpSources = Set<String>.from(_sources);
    final Set<String> tmpSourceExcludes = Set<String>.from(_sourceExcludes);
    final Set<String> tmpTags = Set<String>.from(_tags);
    final Set<String> tmpTagExcludes = Set<String>.from(_tagExcludes);
    final Set<_LibraryFlag> tmpFlags = Set<_LibraryFlag>.from(_flags);
    final Set<_LibraryFlag> tmpFlagExcludes = Set<_LibraryFlag>.from(
      _flagExcludes,
    );
    bool? tmpAdultFilter = _adultFilter;
    bool? tmpLicensedFilter = _licensedFilter;
    double tmpMinScore = _minScore;
    final TextEditingController tagSearch = TextEditingController();
    Map<String, List<({String category, String name})>> visibleTagGroups() {
      return _groupAniListTags(
        allTags.where((({String category, String name}) tag) {
          final String query = tagSearch.text.trim().toLowerCase();
          final String displayCategory = _displayAniListTagCategory(
            tag.category,
          ).toLowerCase();
          return query.isEmpty ||
              tag.name.toLowerCase().contains(query) ||
              tag.category.toLowerCase().contains(query) ||
              displayCategory.contains(query) ||
              tmpTags.contains(tag.name) ||
              tmpTagExcludes.contains(tag.name);
        }),
      );
    }

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.62),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AniListSheetSurface(
          child: DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.75,
            minChildSize: 0.3,
            maxChildSize: 0.95,
            builder: (ctx, ctrl) => Column(
              children: <Widget>[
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
                    AppSpacing.sm,
                    AppSpacing.xs,
                  ),
                  child: Row(
                    children: <Widget>[
                      Text(
                        context.t('Filters'),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () => setLocal(() {
                          tmpStatuses.clear();
                          tmpStatusExcludes.clear();
                          tmpMediaStatuses.clear();
                          tmpMediaStatusExcludes.clear();
                          tmpGenres.clear();
                          tmpGenreExcludes.clear();
                          tmpFormats.clear();
                          tmpFormatExcludes.clear();
                          tmpSources.clear();
                          tmpSourceExcludes.clear();
                          tmpTags.clear();
                          tmpTagExcludes.clear();
                          tmpFlags.clear();
                          tmpFlagExcludes.clear();
                          tmpAdultFilter = null;
                          tmpLicensedFilter = null;
                          tmpMinScore = 0;
                        }),
                        child: Text(context.t('Clear all')),
                      ),
                      FilledButton(
                        onPressed: () {
                          setState(() {
                            _statuses
                              ..clear()
                              ..addAll(tmpStatuses);
                            _statusExcludes
                              ..clear()
                              ..addAll(tmpStatusExcludes);
                            _mediaStatuses
                              ..clear()
                              ..addAll(tmpMediaStatuses);
                            _mediaStatusExcludes
                              ..clear()
                              ..addAll(tmpMediaStatusExcludes);
                            _genres
                              ..clear()
                              ..addAll(tmpGenres);
                            _genreExcludes
                              ..clear()
                              ..addAll(tmpGenreExcludes);
                            _formats
                              ..clear()
                              ..addAll(tmpFormats);
                            _formatExcludes
                              ..clear()
                              ..addAll(tmpFormatExcludes);
                            _sources
                              ..clear()
                              ..addAll(tmpSources);
                            _sourceExcludes
                              ..clear()
                              ..addAll(tmpSourceExcludes);
                            _tags
                              ..clear()
                              ..addAll(tmpTags);
                            _tagExcludes
                              ..clear()
                              ..addAll(tmpTagExcludes);
                            _flags
                              ..clear()
                              ..addAll(tmpFlags);
                            _flagExcludes
                              ..clear()
                              ..addAll(tmpFlagExcludes);
                            _adultFilter = tmpAdultFilter;
                            _licensedFilter = tmpLicensedFilter;
                            _minScore = tmpMinScore;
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
                      if (allStatuses.length > 1) ...<Widget>[
                        Text(
                          context.t('List status'),
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.sm,
                          children: <Widget>[
                            _FilterTriStateChips<AniListListStatus>(
                              options: allStatuses
                                  .map(
                                    (AniListListStatus status) =>
                                        (value: status, label: status.label),
                                  )
                                  .toList(),
                              included: tmpStatuses,
                              excluded: tmpStatusExcludes,
                              onChanged:
                                  (
                                    Set<AniListListStatus> included,
                                    Set<AniListListStatus> excluded,
                                  ) => setLocal(() {
                                    tmpStatuses
                                      ..clear()
                                      ..addAll(included);
                                    tmpStatusExcludes
                                      ..clear()
                                      ..addAll(excluded);
                                  }),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                      ],
                      if (allMediaStatuses.isNotEmpty) ...<Widget>[
                        Text(
                          context.t('Media status'),
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.sm,
                          children: <Widget>[
                            _FilterTriStateChips<String>(
                              options: allMediaStatuses
                                  .map(
                                    (String status) =>
                                        (value: status, label: status),
                                  )
                                  .toList(),
                              included: tmpMediaStatuses,
                              excluded: tmpMediaStatusExcludes,
                              onChanged:
                                  (
                                    Set<String> included,
                                    Set<String> excluded,
                                  ) => setLocal(() {
                                    tmpMediaStatuses
                                      ..clear()
                                      ..addAll(included);
                                    tmpMediaStatusExcludes
                                      ..clear()
                                      ..addAll(excluded);
                                  }),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                      ],
                      if (allFormats.isNotEmpty) ...<Widget>[
                        Text(
                          context.t('Format'),
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.sm,
                          children: <Widget>[
                            _FilterTriStateChips<String>(
                              options: allFormats
                                  .map(
                                    (String f) => (
                                      value: f,
                                      label: _humanizeAniListFormat(f),
                                    ),
                                  )
                                  .toList(),
                              included: tmpFormats,
                              excluded: tmpFormatExcludes,
                              onChanged:
                                  (
                                    Set<String> included,
                                    Set<String> excluded,
                                  ) => setLocal(() {
                                    tmpFormats
                                      ..clear()
                                      ..addAll(included);
                                    tmpFormatExcludes
                                      ..clear()
                                      ..addAll(excluded);
                                  }),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                      ],
                      if (allSources.isNotEmpty) ...<Widget>[
                        Text(
                          context.t('Source'),
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        _FilterTriStateChips<String>(
                          options: allSources
                              .map(
                                (String source) => (
                                  value: source,
                                  label: _humanizeAniListSource(source),
                                ),
                              )
                              .toList(),
                          included: tmpSources,
                          excluded: tmpSourceExcludes,
                          onChanged:
                              (Set<String> included, Set<String> excluded) =>
                                  setLocal(() {
                                    tmpSources
                                      ..clear()
                                      ..addAll(included);
                                    tmpSourceExcludes
                                      ..clear()
                                      ..addAll(excluded);
                                  }),
                        ),
                        const SizedBox(height: AppSpacing.md),
                      ],
                      Text(
                        context.t('Progress and metadata'),
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Wrap(
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.sm,
                        children: <Widget>[
                          _FilterTriStateChips<_LibraryFlag>(
                            options: _LibraryFlag.values
                                .map(
                                  (_LibraryFlag flag) => (
                                    value: flag,
                                    label: context.t(flag.label),
                                  ),
                                )
                                .toList(),
                            included: tmpFlags,
                            excluded: tmpFlagExcludes,
                            onChanged:
                                (
                                  Set<_LibraryFlag> included,
                                  Set<_LibraryFlag> excluded,
                                ) => setLocal(() {
                                  tmpFlags
                                    ..clear()
                                    ..addAll(included);
                                  tmpFlagExcludes
                                    ..clear()
                                    ..addAll(excluded);
                                }),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        context.t('Age and licensing'),
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Wrap(
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.sm,
                        children: <Widget>[
                          IncludeExcludeFilterChip(
                            label: context.t('Adult'),
                            state: _boolIncludeExcludeState(tmpAdultFilter),
                            onInclude: () =>
                                setLocal(() => tmpAdultFilter = true),
                            onExclude: () =>
                                setLocal(() => tmpAdultFilter = false),
                            onClear: () =>
                                setLocal(() => tmpAdultFilter = null),
                          ),
                          IncludeExcludeFilterChip(
                            label: context.t('Licensed'),
                            state: _boolIncludeExcludeState(tmpLicensedFilter),
                            onInclude: () =>
                                setLocal(() => tmpLicensedFilter = true),
                            onExclude: () =>
                                setLocal(() => tmpLicensedFilter = false),
                            onClear: () =>
                                setLocal(() => tmpLicensedFilter = null),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              context.t('Minimum score'),
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                          ),
                          Text(
                            tmpMinScore <= 0
                                ? context.t('Any')
                                : tmpMinScore.toStringAsFixed(1),
                            style: Theme.of(context).textTheme.labelLarge,
                          ),
                        ],
                      ),
                      Slider(
                        value: tmpMinScore,
                        min: 0,
                        max: 10,
                        divisions: 20,
                        label: tmpMinScore <= 0
                            ? context.t('Any')
                            : tmpMinScore.toStringAsFixed(1),
                        onChanged: (double value) {
                          setLocal(() => tmpMinScore = value);
                        },
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        context.t('Genre'),
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      if (allGenres.isEmpty)
                        Text(context.t('No genres available'))
                      else
                        _FilterTriStateChips<String>(
                          options: allGenres
                              .map((String g) => (value: g, label: g))
                              .toList(),
                          included: tmpGenres,
                          excluded: tmpGenreExcludes,
                          onChanged:
                              (Set<String> included, Set<String> excluded) =>
                                  setLocal(() {
                                    tmpGenres
                                      ..clear()
                                      ..addAll(included);
                                    tmpGenreExcludes
                                      ..clear()
                                      ..addAll(excluded);
                                  }),
                        ),
                      if (allTags.isNotEmpty) ...<Widget>[
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          context.t('Tags'),
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        TextField(
                          controller: tagSearch,
                          decoration: InputDecoration(
                            hintText: context.t('Search tags'),
                            prefixIcon: const Icon(Icons.search_rounded),
                            isDense: true,
                          ),
                          onChanged: (_) => setLocal(() {}),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        if (visibleTagGroups().isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: AppSpacing.sm,
                            ),
                            child: Text(context.t('No tags found')),
                          )
                        else
                          ...visibleTagGroups().entries.map((
                            MapEntry<
                              String,
                              List<({String category, String name})>
                            >
                            entry,
                          ) {
                            final bool hasSelected = entry.value.any(
                              (({String category, String name}) tag) =>
                                  tmpTags.contains(tag.name) ||
                                  tmpTagExcludes.contains(tag.name),
                            );
                            return ExpansionTile(
                              tilePadding: EdgeInsets.zero,
                              initiallyExpanded:
                                  hasSelected ||
                                  tagSearch.text.trim().isNotEmpty,
                              title: Text(
                                context.t(
                                  _displayAniListTagCategory(entry.key),
                                ),
                              ),
                              children: <Widget>[
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: _FilterTriStateChips<String>(
                                    options: entry.value.map((
                                      ({String category, String name}) tag,
                                    ) {
                                      return (
                                        value: tag.name,
                                        label: context.t(tag.name),
                                      );
                                    }).toList(),
                                    included: tmpTags,
                                    excluded: tmpTagExcludes,
                                    onChanged:
                                        (
                                          Set<String> included,
                                          Set<String> excluded,
                                        ) => setLocal(() {
                                          tmpTags
                                            ..clear()
                                            ..addAll(included);
                                          tmpTagExcludes
                                            ..clear()
                                            ..addAll(excluded);
                                        }),
                                  ),
                                ),
                              ],
                            );
                          }),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(tagSearch.dispose);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    ref.listen<int>(drivePreferencesRevisionProvider, (
      int? previous,
      int next,
    ) {
      if (previous == null || previous == next) return;
      unawaited(_loadSavedPreferences());
    });
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final List<AniListAnimeListEntry> entries = _filtered;
    final int activeFilterCount = _activeFilterCount;
    final bool filterActive = activeFilterCount > 0;
    final List<AniListAnimeListEntry> upcoming = _upcomingEntries(entries);

    return _LibraryRefreshScope.wrap(
      context,
      CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: _buildActionBar(
              context,
              palette: palette,
              activeFilterCount: activeFilterCount,
              filterActive: filterActive,
            ),
          ),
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
    required int activeFilterCount,
    required bool filterActive,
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
                  hintText: context.tf('Search {folder}…', <String, Object?>{
                    'folder': context.t(
                      widget.folder.status?.label ?? widget.folder.name,
                    ),
                  }),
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
          _BarIcon(
            icon: _isGrid ? Icons.view_list_rounded : Icons.grid_view_rounded,
            tooltip: _isGrid ? context.t('List view') : context.t('Grid view'),
            onTap: () {
              setState(() => _isGrid = !_isGrid);
              unawaited(_savePreferences());
            },
          ),
          const SizedBox(width: AppSpacing.xs),
          _BarIcon(
            icon: Icons.sort_rounded,
            tooltip: context.t('Sort'),
            onTap: _openSortSheet,
          ),
          const SizedBox(width: AppSpacing.xs),
          Badge(
            isLabelVisible: filterActive,
            label: Text(activeFilterCount.toString()),
            backgroundColor: Theme.of(context).colorScheme.primary,
            child: _BarIcon(
              icon: Icons.filter_list_rounded,
              tooltip: context.t('Filter'),
              active: filterActive,
              onTap: _openFilterSheet,
            ),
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
          (AniListAnimeListEntry entry) =>
              _matchesFlag(entry, _LibraryFlag.behind),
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
            '$label $value',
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

class _AiringSoonStrip extends StatelessWidget {
  const _AiringSoonStrip({required this.entries});

  final List<AniListAnimeListEntry> entries;

  @override
  Widget build(BuildContext context) {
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
          final media = entry.mediaItem;
          final String? label = libraryNextAiringLabel(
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
                    child: media.posterUrl.isNotEmpty
                        ? PosterImage(
                            imageUrl: media.posterUrl,
                            fit: BoxFit.cover,
                            errorWidget: (_, _, _) =>
                                _CoverFallback(media.title),
                          )
                        : _CoverFallback(media.title),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpacing.sm),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          Text(
                            media.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 5),
                          if (label != null)
                            _AiringBadge(label: label)
                          else
                            Text(
                              'Airing soon',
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

// Collection tile (156px, exact AnimeShin layout)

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
    final media = widget.entry.mediaItem;
    const bool canWatch = true;
    final String actionLabel = _isAniListMangaItem(media) ? 'Read' : 'Watch';
    final int? total = _total;
    final double? score = _score;

    double frac = 0;
    if (total != null && total > 0) {
      frac = (_progress / total).clamp(0.0, 1.0);
    } else if (_progress > 0) {
      frac = 1.0;
    }

    // TextRail items
    final Map<String, bool> railItems = <String, bool>{};
    final String? format = widget.entry.format;
    if (format != null) railItems[format] = false;
    final String statusLabel = media.statusLabel;
    if (statusLabel.isNotEmpty &&
        statusLabel != 'AniList' &&
        statusLabel != 'FINISHED') {
      railItems[_humanizeMediaStatus(statusLabel)] = false;
    }
    if (media.genres.isNotEmpty) railItems[media.genres.first] = false;
    if (_repeat > 0) {
      railItems['↩ $_repeat×'] = true;
    }
    final schedule = _libraryAiringSchedule(widget.entry);
    final int? nextEp = schedule.nextEpisode;
    final DateTime? airingAt = schedule.airingAt;
    final String? airingLabel = libraryNextAiringLabel(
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

    final ColorScheme cs = Theme.of(context).colorScheme;
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final TextTheme tt = Theme.of(context).textTheme;

    return Dismissible(
      key: ValueKey<String>(
        MediaIdentity.fromExternalIds(
          media.externalIds,
          mediaId: media.id,
        ).localId,
      ),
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
      child: SizedBox(
        height: _kTileHeight,
        child: Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          color: palette.surfaceSoftColor,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.all(AppRadius.md),
          ),
          child: InkWell(
            onTap: () => context.push(
              AppRoutes.mediaDetailsPath(media.id),
              extra: media,
            ),
            onLongPress: _openEditSheet,
            onSecondaryTap: _openEditSheet,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                // Cover
                SizedBox(
                  width: _kCoverWidth,
                  height: _kTileHeight,
                  child: media.posterUrl.isNotEmpty
                      ? PosterImage(
                          imageUrl: media.posterUrl,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) => _CoverFallback(media.title),
                        )
                      : _CoverFallback(media.title),
                ),
                // Content
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        // Title row + Watch button
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                media.title,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 2,
                                style: tt.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            // const SizedBox(width: AppSpacing.xs),
                            // IconButton(
                            //   tooltip: 'Edit AniList entry',
                            //   style: IconButton.styleFrom(
                            //     minimumSize: const Size(32, 32),
                            //     padding: EdgeInsets.zero,
                            //     tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            //   ),
                            //   icon: const Icon(Icons.tune_rounded, size: 17),
                            //   onPressed: _openEditSheet,
                            // ),
                            if (canWatch) ...<Widget>[
                              const SizedBox(width: AppSpacing.sm),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 4,
                                  ),
                                  minimumSize: const Size(72, 32),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  textStyle: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                onPressed: () => context.push(
                                  AppRoutes.watchPath(media.id),
                                  extra: media,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    const Icon(
                                      Icons.play_arrow_rounded,
                                      size: 16,
                                    ),
                                    const SizedBox(width: 2),
                                    Text(context.t(actionLabel)),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (airingLabel != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.xs),
                          _AiringBadge(label: airingLabel),
                        ],
                        // Text rail: status, genre, and runtime.
                        if (railItems.isNotEmpty)
                          Expanded(
                            child: Align(
                              alignment: Alignment.bottomLeft,
                              child: _TextRail(railItems),
                            ),
                          ),
                        // Progress bar (AnimeShin gradient style)
                        Container(
                          height: 5,
                          margin: const EdgeInsets.symmetric(vertical: 3),
                          decoration: BoxDecoration(
                            borderRadius: AppRadius.all(AppRadius.sm),
                            gradient: LinearGradient(
                              colors: <Color>[
                                cs.onSurfaceVariant,
                                cs.onSurfaceVariant,
                                cs.surface,
                                cs.surface,
                              ],
                              stops: <double>[0, frac, frac, 1.0],
                            ),
                          ),
                        ),
                        // Score / avgScore / notes + progress counter
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: <Widget>[
                            // Left: user score + community score + notes icon
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                if (score != null && score > 0) ...<Widget>[
                                  Builder(
                                    builder: (BuildContext ctx) {
                                      final String fmt = ref.watch(
                                        aniListEffectiveScoreFormatProvider,
                                      );
                                      return Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: <Widget>[
                                          if (fmt == 'SMILEY' ||
                                              fmt == 'POINT_3')
                                            Icon(
                                              aniListSmileyScoreIcon(score),
                                              size: 14,
                                            )
                                          else if (!isSmileyAniListFormat(fmt))
                                            const Icon(
                                              Icons.star_half_rounded,
                                              size: 14,
                                            ),
                                          if (!isSmileyAniListFormat(fmt) &&
                                              fmt != 'POINT_3')
                                            const SizedBox(width: 2),
                                          if (fmt != 'SMILEY' &&
                                              fmt != 'POINT_3')
                                            Text(
                                              formatAniListScore(score, fmt),
                                              style: tt.labelSmall,
                                            ),
                                        ],
                                      );
                                    },
                                  ),
                                ],
                                if (avgScore != null &&
                                    avgScore > 0) ...<Widget>[
                                  if (score != null && score > 0)
                                    const SizedBox(width: 6),
                                  Icon(
                                    Icons.people_alt_rounded,
                                    size: 13,
                                    color: palette.textMutedColor,
                                  ),
                                  const SizedBox(width: 2),
                                  Text(
                                    '$avgScore%',
                                    style: tt.labelSmall?.copyWith(
                                      color: palette.textMutedColor,
                                    ),
                                  ),
                                ],
                                if (notes.isNotEmpty) ...<Widget>[
                                  const SizedBox(width: 6),
                                  Tooltip(
                                    message: notes,
                                    child: Icon(
                                      Icons.sticky_note_2_rounded,
                                      size: 13,
                                      color: palette.textMutedColor,
                                    ),
                                  ),
                                ],
                                if (behindCount != null) ...<Widget>[
                                  const SizedBox(width: 6),
                                  Text(
                                    context.tf('{count} ep behind', {
                                      'count': behindCount,
                                    }),
                                    style: tt.labelSmall?.copyWith(
                                      color: AppColors.danger,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            // Right: sync + progress counter
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                if (_syncing) ...<Widget>[
                                  SizedBox(
                                    width: 10,
                                    height: 10,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.5,
                                      color: palette.textMutedColor,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                ],
                                Text(
                                  _progress == total
                                      ? '$_progress'
                                      : '$_progress / ${total ?? "?"}',
                                  style: tt.labelSmall?.copyWith(
                                    color: behindCount != null
                                        ? AppColors.danger
                                        : palette.textMutedColor,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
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

_LibraryFlag? _flagFromName(String name) {
  for (final _LibraryFlag flag in _LibraryFlag.values) {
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

IncludeExcludeState _boolIncludeExcludeState(bool? value) {
  return switch (value) {
    true => IncludeExcludeState.included,
    false => IncludeExcludeState.excluded,
    null => IncludeExcludeState.neutral,
  };
}

String _anilistSourceValue(MediaItem item) {
  return (item.externalIds['anilist_source'] ??
          item.externalIds['mal_source'] ??
          '')
      .trim();
}

String _humanizeAniListFormat(String raw) {
  final String normalized = raw.trim().toUpperCase();
  return switch (normalized) {
    'TV' => 'TV',
    'TV_SHORT' => 'TV Short',
    'MOVIE' => 'Movie',
    'OVA' => 'OVA',
    'ONA' => 'ONA',
    'SPECIAL' => 'Special',
    'MUSIC' => 'Music',
    'MANGA' => 'Manga',
    'ONE_SHOT' => 'One Shot',
    'NOVEL' => 'Novel',
    _ =>
      normalized
          .split('_')
          .where((String part) => part.isNotEmpty)
          .map((String part) => '${part[0]}${part.substring(1).toLowerCase()}')
          .join(' '),
  };
}

String _humanizeAniListSource(String raw) {
  final String normalized = raw.trim().toUpperCase();
  return switch (normalized) {
    'TV' => 'TV',
    'ONA' => 'ONA',
    'OVA' => 'OVA',
    'MANGA' => 'Manga',
    'LIGHT_NOVEL' => 'Light Novel',
    'WEB_NOVEL' => 'Web Novel',
    'VISUAL_NOVEL' => 'Visual Novel',
    'VIDEO_GAME' => 'Video Game',
    'LIVE_ACTION' => 'Live Action',
    'MULTIMEDIA_PROJECT' => 'Multimedia Project',
    'PICTURE_BOOK' => 'Picture Book',
    _ =>
      normalized
          .split('_')
          .where((String part) => part.isNotEmpty)
          .map((String part) => '${part[0]}${part.substring(1).toLowerCase()}')
          .join(' '),
  };
}

List<String> _anilistTagNames(MediaItem item) {
  return _anilistTagInfos(item).map((tag) => tag.name).toSet().toList()..sort();
}

List<({String category, String name})> _anilistTagInfos(MediaItem item) {
  final String? raw = item.externalIds['anilist_tags'];
  if (raw == null || raw.trim().isEmpty) {
    return const <({String category, String name})>[];
  }
  final Map<String, String> byName = <String, String>{};
  for (final String entry in raw.split('|')) {
    final ({String category, String name})? tag = _anilistTagInfoFromCache(
      entry,
    );
    if (tag == null || tag.name.isEmpty) continue;
    byName.putIfAbsent(tag.name, () => tag.category);
  }
  return byName.entries
      .map(
        (MapEntry<String, String> entry) =>
            (name: entry.key, category: entry.value),
      )
      .toList()
    ..sort(_compareAniListTags);
}

({String category, String name})? _anilistTagInfoFromCache(String entry) {
  final List<String> parts = entry.split(':');
  if (parts.length >= 5 &&
      int.tryParse(parts[parts.length - 4]) != null &&
      _isBit(parts[parts.length - 3]) &&
      _isBit(parts[parts.length - 2])) {
    final String name = parts.sublist(0, parts.length - 4).join(':').trim();
    final String category = parts.last.trim();
    return (name: name, category: category.isEmpty ? 'Other' : category);
  }
  if (parts.length >= 4 &&
      int.tryParse(parts[parts.length - 3]) != null &&
      _isBit(parts[parts.length - 2]) &&
      _isBit(parts[parts.length - 1])) {
    final String name = parts.sublist(0, parts.length - 3).join(':').trim();
    return (name: name, category: 'Other');
  }
  final String fallback = entry.trim();
  return fallback.isEmpty ? null : (name: fallback, category: 'Other');
}

bool _isBit(String value) => value == '0' || value == '1';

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
    group.sort(_compareAniListTags);
  }
  return Map<String, List<({String category, String name})>>.fromEntries(
    grouped.entries.toList()..sort(
      (
        MapEntry<String, List<({String category, String name})>> a,
        MapEntry<String, List<({String category, String name})>> b,
      ) => _compareAniListTagCategories(a.key, b.key),
    ),
  );
}

int _compareAniListTags(
  ({String category, String name}) a,
  ({String category, String name}) b,
) {
  final int category = _compareAniListTagCategories(a.category, b.category);
  if (category != 0) return category;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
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

int _compareAniListTagCategories(String a, String b) {
  final String displayA = _displayAniListTagCategory(a);
  final String displayB = _displayAniListTagCategory(b);
  final bool otherA = displayA.toLowerCase() == 'other';
  final bool otherB = displayB.toLowerCase() == 'other';
  if (otherA != otherB) return otherA ? 1 : -1;
  return displayA.toLowerCase().compareTo(displayB.toLowerCase());
}

String _displayAniListTagCategory(String raw) {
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

bool _isAniListMangaItem(MediaItem item) {
  return item.externalIds['anilist_type'] == 'MANGA' ||
      item.externalIds['anilist_media_type'] == 'MANGA';
}

bool? _anilistBoolMetadata(MediaItem item, String key) {
  final String? value = item.externalIds[key]?.trim().toLowerCase();
  if (value == 'true') return true;
  if (value == 'false') return false;
  if (key == 'anilist_is_adult') {
    return switch (item.externalIds['mal_nsfw']?.trim().toLowerCase()) {
      'gray' || 'black' => true,
      'white' => false,
      _ => null,
    };
  }
  return null;
}

bool _matchesFlag(AniListAnimeListEntry entry, _LibraryFlag flag) {
  return switch (flag) {
    _LibraryFlag.airingSoon => _libraryAiringSchedule(
      entry,
    ).isUpcoming(DateTime.now()),
    _LibraryFlag.behind => libraryEpisodesBehind(entry) != null,
    _LibraryFlag.hasNotes => entry.notes.trim().isNotEmpty,
    _LibraryFlag.repeating =>
      entry.repeat > 0 || entry.status == AniListListStatus.repeating,
    _LibraryFlag.unscored => (entry.score ?? 0) <= 0,
    _LibraryFlag.unstarted => entry.progress <= 0,
    _LibraryFlag.finishedProgress => () {
      final int? total = entry.mediaItem.episodeCount;
      return total != null && total > 0 && entry.progress >= total;
    }(),
  };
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
String? libraryNextAiringLabel({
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
      ? '${diff.inDays}d'
      : diff.inHours > 0
      ? '${diff.inHours}h'
      : diff.inMinutes > 0
      ? '${diff.inMinutes}m'
      : '';
  return when.isEmpty
      ? 'Ep $nextEpisode airing soon'
      : 'Ep $nextEpisode in $when';
}

class _AiringBadge extends StatelessWidget {
  const _AiringBadge({required this.label, this.overlay = false});

  final String label;
  final bool overlay;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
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
            Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: overlay ? Colors.white : cs.onPrimaryContainer,
                fontWeight: FontWeight.w800,
              ),
            ),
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
    final media = entry.mediaItem;
    final int? total = media.episodeCount;
    final int progress = entry.progress;
    final String fmt = ref.watch(aniListEffectiveScoreFormatProvider);
    final schedule = _libraryAiringSchedule(entry);
    final String? airingLabel = libraryNextAiringLabel(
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
            media.posterUrl.isNotEmpty
                ? PosterImage(
                    imageUrl: media.posterUrl,
                    fit: BoxFit.cover,
                    errorWidget: (_, _, _) => _CoverFallback(media.title),
                  )
                : _CoverFallback(media.title),
            // Bottom gradient + title + progress
            if (airingLabel != null)
              Positioned(
                left: AppSpacing.xs,
                top: AppSpacing.xs,
                child: _AiringBadge(label: airingLabel, overlay: true),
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
                    Text(
                      media.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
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
            if (entry.score != null && entry.score! > 0)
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
                  child: fmt == 'SMILEY' || fmt == 'POINT_3'
                      ? Icon(
                          aniListSmileyScoreIcon(entry.score!),
                          size: 14,
                          color: Colors.white,
                        )
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            const Icon(
                              Icons.star_rounded,
                              size: 11,
                              color: Colors.amber,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              entry.score! % 1 == 0
                                  ? entry.score!.toInt().toString()
                                  : entry.score!.toStringAsFixed(1),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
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

// TextRail (mirrors AnimeShin's TextRail widget)

class _TextRail extends StatelessWidget {
  const _TextRail(this.items);
  final Map<String, bool> items;

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    if (items.isEmpty) return const SizedBox.shrink();
    final TextStyle? base = Theme.of(
      context,
    ).textTheme.labelSmall?.copyWith(color: palette.textSecondaryColor);
    final TextStyle? highlight = base?.copyWith(
      color: Theme.of(context).colorScheme.primary,
    );
    const TextSpan dot = TextSpan(text: ' • ');
    final List<String> keys = items.keys.toList();
    return Text.rich(
      overflow: TextOverflow.fade,
      maxLines: 1,
      TextSpan(
        style: base,
        children: <TextSpan>[
          for (int i = 0; i < keys.length - 1; i++) ...<TextSpan>[
            TextSpan(text: keys[i], style: items[keys[i]]! ? highlight : null),
            dot,
          ],
          TextSpan(
            text: keys.last,
            style: items[keys.last]! ? highlight : null,
          ),
        ],
      ),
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
        title.isNotEmpty ? title[0].toUpperCase() : '?',
        style: Theme.of(
          context,
        ).textTheme.headlineMedium?.copyWith(color: palette.textMutedColor),
      ),
    );
  }
}

// Bar icon button

class _BarIcon extends StatelessWidget {
  const _BarIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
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

class _FilterTriStateChips<T> extends StatelessWidget {
  const _FilterTriStateChips({
    required this.options,
    required this.included,
    required this.excluded,
    required this.onChanged,
  });

  final List<({T value, String label})> options;
  final Set<T> included;
  final Set<T> excluded;
  final void Function(Set<T> included, Set<T> excluded) onChanged;

  void _update(T value, IncludeExcludeState state) {
    final Set<T> nextIncluded = Set<T>.from(included);
    final Set<T> nextExcluded = Set<T>.from(excluded);
    setIncludeExcludeSelection<T>(
      included: nextIncluded,
      excluded: nextExcluded,
      value: value,
      state: state,
    );
    onChanged(nextIncluded, nextExcluded);
  }

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: options
          .map(
            (({T value, String label}) option) => IncludeExcludeFilterChip(
              label: context.t(option.label),
              state: includeExcludeStateOf<T>(option.value, included, excluded),
              onInclude: () =>
                  _update(option.value, IncludeExcludeState.included),
              onExclude: () =>
                  _update(option.value, IncludeExcludeState.excluded),
              onClear: () => _update(option.value, IncludeExcludeState.neutral),
            ),
          )
          .toList(),
    );
  }
}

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
  _Sort _sort = _Sort.addedNewest;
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
  Future<void> _preferenceWriteTail = Future<void>.value();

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
    final _Sort savedSort = _Sort.values.firstWhere(
      (_Sort sort) => sort.name == sortName,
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
    final DrivePreferencesRevision revision = ref.read(
      drivePreferencesRevisionProvider.notifier,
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
    _preferenceWriteTail = _preferenceWriteTail
        .then((_) async {
          final SharedPreferences prefs = await SharedPreferences.getInstance();
          await _writePreferenceSnapshot(prefs, snapshot);
          if (mounted) revision.changed();
        })
        .onError((Object error, StackTrace stackTrace) {
          debugPrint('Could not save local Library preferences: $error');
        });
    await _preferenceWriteTail;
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
      case _Sort.titleAZ:
        list.sort((a, b) => a.mediaItem.title.compareTo(b.mediaItem.title));
      case _Sort.titleZA:
        list.sort((a, b) => b.mediaItem.title.compareTo(a.mediaItem.title));
      case _Sort.progressHigh:
        list.sort((a, b) => b.progress.compareTo(a.progress));
      case _Sort.progressLow:
        list.sort((a, b) => a.progress.compareTo(b.progress));
      case _Sort.addedNewest:
        list.sort((a, b) => b.addedAt.compareTo(a.addedAt));
      case _Sort.addedOldest:
        list.sort((a, b) => a.addedAt.compareTo(b.addedAt));
      case _Sort.updatedNewest:
        list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      case _Sort.updatedOldest:
        list.sort((a, b) => a.updatedAt.compareTo(b.updatedAt));
      case _Sort.avgScoreHigh:
        list.sort((a, b) => b.mediaItem.rating.compareTo(a.mediaItem.rating));
      case _Sort.avgScoreLow:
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
    const List<_Sort> opts = <_Sort>[
      _Sort.addedNewest,
      _Sort.addedOldest,
      _Sort.updatedNewest,
      _Sort.updatedOldest,
      _Sort.titleAZ,
      _Sort.titleZA,
      _Sort.progressHigh,
      _Sort.progressLow,
      _Sort.avgScoreHigh,
      _Sort.avgScoreLow,
    ];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.62),
      builder: (BuildContext ctx) => AniListSheetSurface(
        child: SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: opts
                .map(
                  (_Sort s) => ListTile(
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
                          Text(
                            context.t('Filters'),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const Spacer(),
                          TextButton(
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
                            _FilterTriStateChips<LibraryStatus>(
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
                            _FilterTriStateChips<String>(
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
                            _FilterTriStateChips<String>(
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
                                    : tmpMinRating.toStringAsFixed(1),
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
                                : tmpMinRating.toStringAsFixed(1),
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
                            _FilterTriStateChips<String>(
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
    ref.listen<int>(drivePreferencesRevisionProvider, (
      int? previous,
      int next,
    ) {
      if (previous == null || previous == next) return;
      unawaited(_loadSavedPreferences());
    });
    final AppThemeExtension palette = AppThemeExtension.of(context);

    ref.watch(downloadsProvider);
    final int downloadCount = ref
        .read(downloadsProvider.notifier)
        .titlesForCatalog(CatalogMode.tmdb)
        .length;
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
              onPressed: () => context.go(AppRoutes.discovery),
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
                _BarIcon(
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
                _BarIcon(
                  icon: Icons.sort_rounded,
                  tooltip: context.t('Sort'),
                  onTap: _openSort,
                ),
                const SizedBox(width: AppSpacing.xs),
                Badge(
                  isLabelVisible: activeFilterCount > 0,
                  label: Text(activeFilterCount.toString()),
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  child: _BarIcon(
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
    final MediaItem media = widget.item.mediaItem;
    final ColorScheme cs = Theme.of(context).colorScheme;
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final TextTheme tt = Theme.of(context).textTheme;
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
    if (media.rating > 0) rail['★ ${media.rating.toStringAsFixed(1)}'] = true;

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
          await controller.markWatched(media);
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
      child: SizedBox(
        height: _kTileHeight,
        child: Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          color: palette.surfaceSoftColor,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.all(AppRadius.md),
          ),
          child: InkWell(
            onTap: () => context.push(
              AppRoutes.mediaDetailsPath(media.id),
              extra: media,
            ),
            onLongPress: _openEditor,
            onSecondaryTap: _openEditor,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                // Cover
                SizedBox(
                  width: _kCoverWidth,
                  height: _kTileHeight,
                  child: media.posterUrl.isNotEmpty
                      ? PosterImage(
                          imageUrl: media.posterUrl,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) => _CoverFallback(media.title),
                        )
                      : _CoverFallback(media.title),
                ),
                // Content
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                media.title,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 2,
                                style: tt.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 4,
                                ),
                                minimumSize: const Size(72, 32),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                textStyle: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              onPressed: () => context.push(
                                AppRoutes.watchPath(media.id),
                                extra: media,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  const Icon(
                                    Icons.play_arrow_rounded,
                                    size: 16,
                                  ),
                                  const SizedBox(width: 2),
                                  Text(context.t('Watch')),
                                ],
                              ),
                            ),
                          ],
                        ),
                        Expanded(
                          child: Align(
                            alignment: Alignment.bottomLeft,
                            child: _TextRail(rail),
                          ),
                        ),
                        Container(
                          height: 5,
                          margin: const EdgeInsets.symmetric(vertical: 3),
                          decoration: BoxDecoration(
                            borderRadius: AppRadius.all(AppRadius.sm),
                            gradient: LinearGradient(
                              colors: <Color>[
                                cs.onSurfaceVariant,
                                cs.onSurfaceVariant,
                                cs.surface,
                                cs.surface,
                              ],
                              stops: <double>[0, frac, frac, 1.0],
                            ),
                          ),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: <Widget>[
                            Text(
                              context.t(widget.item.status.label),
                              style: tt.labelSmall?.copyWith(
                                color: palette.textMutedColor,
                              ),
                            ),
                            Text(
                              '${(frac * 100).round()}%',
                              style: tt.labelSmall?.copyWith(
                                color: palette.textMutedColor,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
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
    final MediaItem media = item.mediaItem;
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
          media,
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
            media.posterUrl.isNotEmpty
                ? PosterImage(
                    imageUrl: media.posterUrl,
                    fit: BoxFit.cover,
                    errorWidget: (_, _, _) => _CoverFallback(media.title),
                  )
                : _CoverFallback(media.title),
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
                    Text(
                      media.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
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
        : RefreshIndicator(onRefresh: scope.onRefresh, child: scrollView);
  }

  @override
  bool updateShouldNotify(_LibraryRefreshScope oldWidget) =>
      onRefresh != oldWidget.onRefresh;
}
