import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/metadata_cache_store.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/media_item.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../catalog/application/catalog_status.dart';
import '../../metadata/application/metadata_cache_provider.dart';
import '../../metadata/data/shikimori_client.dart';
import '../../notifications/airing_notification_scheduler.dart';
import '../../notifications/airing_notification_scope.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../profile/domain/anilist_profile_models.dart';
import '../../settings/application/settings_state.dart';
import '../data/anilist_api_client.dart';
import '../domain/tracker_models.dart';
import '../domain/tracking_sync_models.dart';
import 'tracker_library_provider.dart';
import 'tracker_sync_coordinator.dart';

enum AniListLibraryLoadPhase { idle, loading, success, failed }

class AniListLibraryLoadStatus {
  const AniListLibraryLoadStatus({
    this.phase = AniListLibraryLoadPhase.idle,
    this.usingCache = false,
  });

  final AniListLibraryLoadPhase phase;
  final bool usingCache;

  bool get isFailed => phase == AniListLibraryLoadPhase.failed;
}

final _aniListLibraryLoadStatusProvider =
    NotifierProvider<
      _AniListLibraryLoadStatusController,
      Map<String, AniListLibraryLoadStatus>
    >(_AniListLibraryLoadStatusController.new);

class _AniListLibraryLoadStatusController
    extends Notifier<Map<String, AniListLibraryLoadStatus>> {
  @override
  Map<String, AniListLibraryLoadStatus> build() =>
      <String, AniListLibraryLoadStatus>{};

  void setStatus(String key, AniListLibraryLoadStatus status) {
    state = <String, AniListLibraryLoadStatus>{...state, key: status};
  }
}

AniListLibraryLoadStatus watchAniListLibraryLoadStatus(
  WidgetRef ref, {
  required String mediaType,
  List<AniListListStatus>? statuses,
}) {
  final String key = _aniListLibraryLoadStatusKey(
    mediaType: mediaType,
    statuses: statuses,
  );
  return ref.watch(
    _aniListLibraryLoadStatusProvider.select(
      (Map<String, AniListLibraryLoadStatus> state) =>
          state[key] ?? const AniListLibraryLoadStatus(),
    ),
  );
}

String _aniListLibraryLoadStatusKey({
  required String mediaType,
  List<AniListListStatus>? statuses,
}) {
  return '$mediaType:${_collectionScope(statuses)}';
}

void _setAniListLibraryLoadStatus(
  Ref ref, {
  required String mediaType,
  List<AniListListStatus>? statuses,
  required AniListLibraryLoadPhase phase,
  bool usingCache = false,
}) {
  ref
      .read(_aniListLibraryLoadStatusProvider.notifier)
      .setStatus(
        _aniListLibraryLoadStatusKey(mediaType: mediaType, statuses: statuses),
        AniListLibraryLoadStatus(phase: phase, usingCache: usingCache),
      );
}

final anilistAnimeListProvider =
    AsyncNotifierProvider<AniListLibraryNotifier, List<AniListAnimeListFolder>>(
      AniListLibraryNotifier.new,
    );

const List<AniListListStatus> _previewStatuses = <AniListListStatus>[
  AniListListStatus.current,
  AniListListStatus.repeating,
];

final anilistAnimePreviewListProvider =
    FutureProvider<List<AniListAnimeListFolder>>((Ref ref) async {
      return _fetchCollection(
        ref,
        mediaType: 'ANIME',
        statuses: _previewStatuses,
        flushQueue: false,
      );
    });

final anilistAnimeRussianListProvider =
    FutureProvider<List<AniListAnimeListFolder>>((Ref ref) async {
      final List<AniListAnimeListFolder> folders = await ref.watch(
        anilistAnimeListProvider.future,
      );
      return _maybeEnrichAnimeFoldersWithRussian(ref, folders: folders);
    });

final anilistAnimePreviewRussianListProvider =
    FutureProvider<List<AniListAnimeListFolder>>((Ref ref) async {
      final List<AniListAnimeListFolder> folders = await ref.watch(
        anilistAnimePreviewListProvider.future,
      );
      return _maybeEnrichAnimeFoldersWithRussian(
        ref,
        folders: folders,
        statuses: _previewStatuses,
      );
    });

final anilistMangaRussianListProvider =
    FutureProvider<List<AniListAnimeListFolder>>((Ref ref) async {
      final List<AniListAnimeListFolder> folders = await ref.watch(
        anilistMangaListProvider.future,
      );
      return _maybeEnrichAnimeFoldersWithRussian(
        ref,
        folders: folders,
        mediaType: 'MANGA',
      );
    });

final anilistMangaPreviewRussianListProvider =
    FutureProvider<List<AniListAnimeListFolder>>((Ref ref) async {
      final List<AniListAnimeListFolder> folders = await ref.watch(
        anilistMangaPreviewListProvider.future,
      );
      return _maybeEnrichAnimeFoldersWithRussian(
        ref,
        folders: folders,
        statuses: _previewStatuses,
        mediaType: 'MANGA',
      );
    });

final anilistRussianAliasProvider =
    AsyncNotifierProvider.family<
      AniListRussianAliasController,
      Map<int, String>,
      AniListRussianAliasRequest
    >(AniListRussianAliasController.new);

final anilistMangaPreviewListProvider =
    FutureProvider<List<AniListAnimeListFolder>>((Ref ref) async {
      return _fetchCollection(
        ref,
        mediaType: 'MANGA',
        statuses: _previewStatuses,
        flushQueue: false,
      );
    });

const Duration _russianAliasCacheTtl = Duration(days: 30);
const List<String> _russianAliasStatusKeys = <String>[
  'current',
  'planning',
  'completed',
  'dropped',
  'paused',
  'repeating',
];

class AniListRussianAliasRequest {
  AniListRussianAliasRequest({
    required this.viewerId,
    required this.mediaType,
    required this.statusKey,
    required Iterable<int> malIds,
    this.loadNetwork = false,
  }) : malIds = _sortedUniqueIds(malIds);

  final int? viewerId;
  final String mediaType;
  final String statusKey;
  final List<int> malIds;
  final bool loadNetwork;

  @override
  bool operator ==(Object other) {
    if (other is! AniListRussianAliasRequest) return false;
    if (other.viewerId != viewerId ||
        other.mediaType != mediaType ||
        other.statusKey != statusKey ||
        other.loadNetwork != loadNetwork ||
        other.malIds.length != malIds.length) {
      return false;
    }
    for (int index = 0; index < malIds.length; index += 1) {
      if (other.malIds[index] != malIds[index]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    viewerId,
    mediaType,
    statusKey,
    loadNetwork,
    Object.hashAll(malIds),
  );

  static List<int> _sortedUniqueIds(Iterable<int> ids) {
    final List<int> result = ids.where((int id) => id > 0).toSet().toList();
    result.sort();
    return result;
  }
}

class AniListRussianAliasController extends AsyncNotifier<Map<int, String>> {
  AniListRussianAliasController(this.request);

  final AniListRussianAliasRequest request;

  @override
  Future<Map<int, String>> build() async {
    if (request.mediaType != 'ANIME' || request.malIds.isEmpty) {
      return const <int, String>{};
    }

    bool disposed = false;
    ref.onDispose(() => disposed = true);

    final MetadataCacheStore cache = ref.watch(metadataCacheStoreProvider);
    final _RussianAliasCacheEntry cached = await _readRussianAliasCache(
      cache,
      request,
    );

    if (request.loadNetwork) {
      unawaited(
        _refreshRussianAliasCache(cache, cached, isDisposed: () => disposed),
      );
    }

    return cached.titlesByMalId;
  }

  Future<void> _refreshRussianAliasCache(
    MetadataCacheStore cache,
    _RussianAliasCacheEntry cached, {
    required bool Function() isDisposed,
  }) async {
    final DateTime now = DateTime.now();
    final List<int> pendingIds = <int>[];
    for (final int malId in request.malIds) {
      final DateTime? fetchedAt = cached.fetchedAtByMalId[malId];
      if (fetchedAt == null ||
          now.difference(fetchedAt) >= _russianAliasCacheTtl) {
        pendingIds.add(malId);
      }
    }
    if (pendingIds.isEmpty) return;

    final Map<int, String> fetched = await ShikimoriClient().batchRussianTitles(
      pendingIds,
    );
    final Map<int, String> nextTitles = <int, String>{...cached.titlesByMalId};
    final Map<int, DateTime> nextFetchedAt = <int, DateTime>{
      ...cached.fetchedAtByMalId,
    };
    for (final int malId in pendingIds) {
      final String? title = fetched[malId]?.trim();
      if (title != null && title.isNotEmpty) {
        nextFetchedAt[malId] = now;
        nextTitles[malId] = title;
      }
    }

    final _RussianAliasCacheEntry updated = _RussianAliasCacheEntry(
      titlesByMalId: nextTitles,
      fetchedAtByMalId: nextFetchedAt,
    );
    await cache.write(
      _russianAliasCacheKey(request),
      _encodeRussianAliases(updated),
    );
    if (!isDisposed()) {
      state = AsyncData<Map<int, String>>(updated.titlesByMalId);
    }
  }
}

class _RussianAliasCacheEntry {
  const _RussianAliasCacheEntry({
    required this.titlesByMalId,
    required this.fetchedAtByMalId,
  });

  final Map<int, String> titlesByMalId;
  final Map<int, DateTime> fetchedAtByMalId;
}

Future<_RussianAliasCacheEntry> _readRussianAliasCache(
  MetadataCacheStore cache,
  AniListRussianAliasRequest request,
) async {
  if (request.statusKey == 'all') {
    _RussianAliasCacheEntry result = const _RussianAliasCacheEntry(
      titlesByMalId: <int, String>{},
      fetchedAtByMalId: <int, DateTime>{},
    );
    for (final String statusKey in <String>[
      'all',
      ..._russianAliasStatusKeys,
    ]) {
      final Map<String, dynamic>? json = await cache.read(
        _russianAliasCacheKey(request, statusKeyOverride: statusKey),
      );
      if (json == null) continue;
      result = _mergeRussianAliasCaches(result, _decodeRussianAliases(json));
    }
    return result;
  }

  final Map<String, dynamic>? json = await cache.read(
    _russianAliasCacheKey(request),
  );
  if (json == null) {
    return const _RussianAliasCacheEntry(
      titlesByMalId: <int, String>{},
      fetchedAtByMalId: <int, DateTime>{},
    );
  }
  return _decodeRussianAliases(json);
}

_RussianAliasCacheEntry _mergeRussianAliasCaches(
  _RussianAliasCacheEntry left,
  _RussianAliasCacheEntry right,
) {
  final Map<int, String> titles = <int, String>{...left.titlesByMalId};
  for (final MapEntry<int, String> entry in right.titlesByMalId.entries) {
    if (entry.value.trim().isNotEmpty) {
      titles[entry.key] = entry.value;
    }
  }

  final Map<int, DateTime> fetchedAt = <int, DateTime>{
    ...left.fetchedAtByMalId,
  };
  for (final MapEntry<int, DateTime> entry in right.fetchedAtByMalId.entries) {
    final DateTime? previous = fetchedAt[entry.key];
    if (previous == null || entry.value.isAfter(previous)) {
      fetchedAt[entry.key] = entry.value;
    }
  }
  return _RussianAliasCacheEntry(
    titlesByMalId: titles,
    fetchedAtByMalId: fetchedAt,
  );
}

String _russianAliasCacheKey(
  AniListRussianAliasRequest request, {
  String? statusKeyOverride,
}) {
  return 'anilist.russianAliases.'
      '${request.viewerId ?? 'viewer'}.'
      '${request.mediaType}.'
      '${statusKeyOverride ?? request.statusKey}';
}

Map<String, dynamic> _encodeRussianAliases(_RussianAliasCacheEntry entry) {
  return <String, dynamic>{
    'titlesByMalId': entry.titlesByMalId.map(
      (int key, String value) => MapEntry<String, String>('$key', value),
    ),
    'fetchedAtByMalId': entry.fetchedAtByMalId.map(
      (int key, DateTime value) =>
          MapEntry<String, String>('$key', value.toIso8601String()),
    ),
  };
}

_RussianAliasCacheEntry _decodeRussianAliases(Map<String, dynamic> json) {
  final Object? titlesRaw = json['titlesByMalId'];
  final Object? fetchedRaw = json['fetchedAtByMalId'];
  final Map<int, String> titles = <int, String>{};
  if (titlesRaw is Map) {
    for (final MapEntry<dynamic, dynamic> entry in titlesRaw.entries) {
      final int? key = int.tryParse(entry.key.toString());
      final String value = entry.value.toString().trim();
      if (key != null && key > 0 && value.isNotEmpty) {
        titles[key] = value;
      }
    }
  }

  final Map<int, DateTime> fetchedAt = <int, DateTime>{};
  if (fetchedRaw is Map) {
    for (final MapEntry<dynamic, dynamic> entry in fetchedRaw.entries) {
      final int? key = int.tryParse(entry.key.toString());
      final DateTime? value = DateTime.tryParse(entry.value.toString());
      if (key != null && key > 0 && value != null) {
        fetchedAt[key] = value;
      }
    }
  }
  return _RussianAliasCacheEntry(
    titlesByMalId: titles,
    fetchedAtByMalId: fetchedAt,
  );
}

void invalidateAniListAnimeLibraryProviders(dynamic invalidate) {
  invalidate(anilistAnimeListProvider);
  invalidate(anilistAnimePreviewListProvider);
  invalidate(anilistAnimeRussianListProvider);
  invalidate(anilistAnimePreviewRussianListProvider);
}

void invalidateAniListAnimePreviewLibraryProvider(dynamic invalidate) {
  invalidate(anilistAnimePreviewListProvider);
  invalidate(anilistAnimePreviewRussianListProvider);
}

void invalidateAniListMangaLibraryProviders(dynamic invalidate) {
  invalidate(anilistMangaListProvider);
  invalidate(anilistMangaPreviewListProvider);
  invalidate(anilistMangaRussianListProvider);
  invalidate(anilistMangaPreviewRussianListProvider);
}

void invalidateAniListLibraryProviders(dynamic invalidate) {
  invalidateAniListAnimeLibraryProviders(invalidate);
  invalidateAniListMangaLibraryProviders(invalidate);
}

void invalidateAniListLibraryProvidersForMediaType(
  dynamic invalidate,
  String mediaType,
) {
  if (mediaType == 'MANGA') {
    invalidateAniListMangaLibraryProviders(invalidate);
    return;
  }
  invalidateAniListAnimeLibraryProviders(invalidate);
}

Future<void> refreshAniListLibraryForMediaType(
  ProviderContainer container, {
  required String mediaType,
}) async {
  final SettingsState settings = container.read(settingsProvider);
  if (!settings.hasAniListSession) {
    final trackerProvider = mediaType == 'MANGA'
        ? trackerMangaListProvider
        : trackerAnimeListProvider;
    final localProvider = mediaType == 'MANGA'
        ? trackerLocalMangaLibraryProvider
        : trackerLocalAnimeLibraryProvider;
    container.invalidate(trackerProvider);
    await container.read(trackerProvider.future);
    container.invalidate(localProvider);
    await container.read(localProvider.future);
    return;
  }
  invalidateAniListLibraryProvidersForMediaType(
    container.invalidate,
    mediaType,
  );
  await _awaitAniListLibraryLoadsForMediaType(container, mediaType: mediaType);
  final localProvider = mediaType == 'MANGA'
      ? trackerLocalMangaLibraryProvider
      : trackerLocalAnimeLibraryProvider;
  container.invalidate(localProvider);
  await container.read(localProvider.future);
}

Future<void> retryAniListFullListForMediaType(
  ProviderContainer container, {
  required String mediaType,
}) async {
  if (mediaType == 'MANGA') {
    container.invalidate(anilistMangaListProvider);
    final bool wantsRussian =
        container.read(aniListEffectiveTitleLanguageProvider) == 'RUSSIAN';
    container.invalidate(anilistMangaRussianListProvider);
    container.invalidate(anilistMangaPreviewRussianListProvider);
    await container.read(anilistMangaListProvider.future);
    if (wantsRussian) {
      await container.read(anilistMangaRussianListProvider.future);
    }
    return;
  }

  container.invalidate(anilistAnimeListProvider);
  final bool wantsRussian =
      container.read(aniListEffectiveTitleLanguageProvider) == 'RUSSIAN';
  if (wantsRussian) {
    container.invalidate(anilistAnimeRussianListProvider);
  } else {
    container.invalidate(anilistAnimeRussianListProvider);
    container.invalidate(anilistAnimePreviewRussianListProvider);
  }

  await container.read(anilistAnimeListProvider.future);
  if (wantsRussian) {
    await container.read(anilistAnimeRussianListProvider.future);
  }
}

Future<void> _awaitAniListLibraryLoadsForMediaType(
  ProviderContainer container, {
  required String mediaType,
}) async {
  if (mediaType == 'MANGA') {
    final bool wantsRussianManga =
        container.read(aniListEffectiveTitleLanguageProvider) == 'RUSSIAN';
    await container.read(anilistMangaPreviewListProvider.future);
    if (wantsRussianManga) {
      await Future.wait<List<AniListAnimeListFolder>>(
        <Future<List<AniListAnimeListFolder>>>[
          container.read(anilistMangaPreviewRussianListProvider.future),
          container.read(anilistMangaListProvider.future),
        ],
      );
      await container.read(anilistMangaRussianListProvider.future);
    } else {
      container.invalidate(anilistMangaPreviewRussianListProvider);
      container.invalidate(anilistMangaRussianListProvider);
      await container.read(anilistMangaListProvider.future);
    }
    return;
  }

  final bool wantsRussian =
      container.read(aniListEffectiveTitleLanguageProvider) == 'RUSSIAN';
  await container.read(anilistAnimePreviewListProvider.future);
  if (wantsRussian) {
    await Future.wait<List<AniListAnimeListFolder>>(
      <Future<List<AniListAnimeListFolder>>>[
        container.read(anilistAnimePreviewRussianListProvider.future),
        container.read(anilistAnimeListProvider.future),
      ],
    );
    await container.read(anilistAnimeRussianListProvider.future);
  } else {
    container.invalidate(anilistAnimePreviewRussianListProvider);
    container.invalidate(anilistAnimeRussianListProvider);
    await container.read(anilistAnimeListProvider.future);
  }
}

class AniListLibraryNotifier
    extends AsyncNotifier<List<AniListAnimeListFolder>> {
  final Map<int, AniListAnimeListEntry> _optimisticEntries =
      <int, AniListAnimeListEntry>{};
  final Set<int> _optimisticRemovals = <int>{};

  @override
  Future<List<AniListAnimeListFolder>> build() async {
    final List<AniListAnimeListFolder> fetched = await loadLibrary();
    return _applyOptimisticChanges(fetched);
  }

  Future<List<AniListAnimeListFolder>> loadLibrary() =>
      _fetchCollection(ref, mediaType: 'ANIME', flushQueue: false);

  void updateEntryProgress(
    int mediaId,
    int newProgress, {
    AniListListStatus? status,
    MediaItem? mediaItem,
    bool publishToTrackerLibrary = true,
  }) {
    final AniListAnimeListEntry? current = _entryForMediaId(mediaId);
    final MediaItem? resolvedMedia = current?.mediaItem ?? mediaItem;
    if (resolvedMedia == null) return;
    final int safeProgress = canonicalEpisodeProgress(
      newProgress,
      resolvedMedia.episodeCount,
    );
    final int? total = resolvedMedia.episodeCount;
    final AniListListStatus nextStatus =
        status ??
        (current?.status == AniListListStatus.current &&
                total != null &&
                total > 0 &&
                newProgress >= total
            ? AniListListStatus.completed
            : current?.status ?? AniListListStatus.current);
    replaceEntry(
      mediaId: mediaId,
      publishToTrackerLibrary: publishToTrackerLibrary,
      entry:
          current?.copyWith(progress: safeProgress, status: nextStatus) ??
          AniListAnimeListEntry(
            id: 0,
            status: nextStatus,
            progress: safeProgress,
            mediaItem: resolvedMedia,
          ),
    );
  }

  void updateEntry({
    required int mediaId,
    required int progress,
    AniListListStatus? status,
    double? score,
    required String notes,
    required int repeat,
  }) {
    final AniListAnimeListEntry? current = _entryForMediaId(mediaId);
    if (current == null) return;

    final int safeProgress = canonicalEpisodeProgress(
      progress,
      current.mediaItem.episodeCount,
    );
    replaceEntry(
      mediaId: mediaId,
      entry: AniListAnimeListEntry(
        id: current.id,
        status: status ?? current.status,
        progress: safeProgress,
        score: score,
        mediaItem: current.mediaItem,
        notes: notes,
        repeat: repeat,
        createdAt: current.createdAt,
        updatedAt: current.updatedAt,
        startedAt: current.startedAt,
        completedAt: current.completedAt,
        nextEpisode: current.nextEpisode,
        airingAt: current.airingAt,
        avgScore: current.avgScore,
        format: current.format,
      ),
    );
  }

  void replaceEntry({
    required int mediaId,
    required AniListAnimeListEntry entry,
    bool publishToTrackerLibrary = true,
  }) {
    final AniListAnimeListEntry? current = _entryForMediaId(mediaId);
    final AniListAnimeListEntry safeEntry = entry.copyWith(
      progress: canonicalEpisodeProgress(
        entry.progress,
        entry.mediaItem.episodeCount,
      ),
    );
    final AniListAnimeListEntry merged = current == null
        ? safeEntry
        : AniListAnimeListEntry(
            id: safeEntry.id,
            status: safeEntry.status,
            progress: safeEntry.progress,
            score: safeEntry.score,
            mediaItem: current.mediaItem,
            notes: safeEntry.notes,
            repeat: safeEntry.repeat,
            createdAt: safeEntry.createdAt ?? current.createdAt,
            updatedAt: safeEntry.updatedAt ?? current.updatedAt,
            startedAt: safeEntry.startedAt ?? current.startedAt,
            completedAt: safeEntry.completedAt ?? current.completedAt,
            nextEpisode: safeEntry.nextEpisode ?? current.nextEpisode,
            airingAt: safeEntry.airingAt ?? current.airingAt,
            avgScore: safeEntry.avgScore ?? current.avgScore,
            format: safeEntry.format ?? current.format,
          );
    _optimisticRemovals.remove(mediaId);
    _optimisticEntries[mediaId] = merged;
    if (publishToTrackerLibrary) {
      ref
          .read(trackerLibraryOptimisticMutationsProvider.notifier)
          .upsert(merged);
    }
    _upsertEntry(mediaId, merged);
  }

  void removeEntry(
    int mediaId, {
    MediaItem? mediaItem,
    bool publishToTrackerLibrary = true,
  }) {
    _optimisticEntries.remove(mediaId);
    _optimisticRemovals.add(mediaId);
    if (publishToTrackerLibrary) {
      ref
          .read(trackerLibraryOptimisticMutationsProvider.notifier)
          .removeByAniListId(mediaId, mediaItem: mediaItem);
    }
    final List<AniListAnimeListFolder>? folders = state.asData?.value;
    if (folders == null) return;
    state = AsyncValue.data(_removeEntryFromFolders(folders, mediaId));
  }

  AniListAnimeListEntry? _entryForMediaId(int mediaId) {
    final List<AniListAnimeListFolder>? folders = state.asData?.value;
    if (folders == null) return null;
    for (final AniListAnimeListFolder folder in folders) {
      for (final AniListAnimeListEntry entry in folder.entries) {
        if (_entryMatchesId(entry, mediaId)) return entry;
      }
    }
    return null;
  }

  void _upsertEntry(int mediaId, AniListAnimeListEntry entry) {
    final List<AniListAnimeListFolder> folders =
        state.asData?.value ??
        ref.read(anilistAnimePreviewListProvider).asData?.value ??
        const <AniListAnimeListFolder>[];
    state = AsyncValue.data(_upsertEntryInFolders(folders, mediaId, entry));
  }

  List<AniListAnimeListFolder> _upsertEntryInFolders(
    List<AniListAnimeListFolder> folders,
    int mediaId,
    AniListAnimeListEntry entry,
  ) {
    bool foundTargetFolder = false;
    final List<AniListAnimeListFolder> next = <AniListAnimeListFolder>[];
    for (final AniListAnimeListFolder folder in folders) {
      final List<AniListAnimeListEntry> entries = <AniListAnimeListEntry>[
        for (final AniListAnimeListEntry current in folder.entries)
          if (!_entryMatchesId(current, mediaId)) current,
      ];
      if (folder.status == entry.status) {
        foundTargetFolder = true;
        entries.add(entry);
      }
      if (entries.isNotEmpty) {
        next.add(
          AniListAnimeListFolder(
            name: folder.name,
            status: folder.status,
            entries: entries,
          ),
        );
      }
    }

    if (!foundTargetFolder) {
      next.add(
        AniListAnimeListFolder(
          name: entry.status.label,
          status: entry.status,
          entries: <AniListAnimeListEntry>[entry],
        ),
      );
    }

    return next;
  }

  List<AniListAnimeListFolder> _removeEntryFromFolders(
    List<AniListAnimeListFolder> folders,
    int mediaId,
  ) {
    return <AniListAnimeListFolder>[
      for (final AniListAnimeListFolder folder in folders)
        if (folder.entries.any(
          (AniListAnimeListEntry entry) => !_entryMatchesId(entry, mediaId),
        ))
          AniListAnimeListFolder(
            name: folder.name,
            status: folder.status,
            entries: <AniListAnimeListEntry>[
              for (final AniListAnimeListEntry entry in folder.entries)
                if (!_entryMatchesId(entry, mediaId)) entry,
            ],
          ),
    ];
  }

  List<AniListAnimeListFolder> _applyOptimisticChanges(
    List<AniListAnimeListFolder> folders,
  ) {
    List<AniListAnimeListFolder> next = folders;
    for (final int mediaId in _optimisticRemovals.toList(growable: false)) {
      if (_entryForMediaIdInFolders(next, mediaId) == null) {
        _optimisticRemovals.remove(mediaId);
      } else {
        next = _removeEntryFromFolders(next, mediaId);
      }
    }
    for (final MapEntry<int, AniListAnimeListEntry> optimistic
        in _optimisticEntries.entries.toList(growable: false)) {
      final AniListAnimeListEntry? fetched = _entryForMediaIdInFolders(
        next,
        optimistic.key,
      );
      if (fetched != null && _sameEditableState(fetched, optimistic.value)) {
        _optimisticEntries.remove(optimistic.key);
      } else {
        next = _upsertEntryInFolders(next, optimistic.key, optimistic.value);
      }
    }
    return next;
  }

  AniListAnimeListEntry? _entryForMediaIdInFolders(
    List<AniListAnimeListFolder> folders,
    int mediaId,
  ) {
    for (final AniListAnimeListFolder folder in folders) {
      for (final AniListAnimeListEntry entry in folder.entries) {
        if (_entryMatchesId(entry, mediaId)) return entry;
      }
    }
    return null;
  }

  bool _sameEditableState(
    AniListAnimeListEntry left,
    AniListAnimeListEntry right,
  ) {
    return left.status == right.status &&
        left.progress == right.progress &&
        left.score == right.score &&
        left.notes == right.notes &&
        left.repeat == right.repeat;
  }
}

Future<List<AniListAnimeListFolder>> _enrichFoldersWithRussian(
  List<AniListAnimeListFolder> folders,
  AniListApiClient client,
) async {
  final List<MediaItem> mediaItems = <MediaItem>[];
  for (final AniListAnimeListFolder folder in folders) {
    for (final AniListAnimeListEntry entry in folder.entries) {
      mediaItems.add(entry.mediaItem);
    }
  }
  if (mediaItems.isEmpty) return folders;
  final List<MediaItem> enrichedItems = await client.enrichWithRussian(
    mediaItems,
  );
  return _replaceMediaItems(folders, <String, MediaItem>{
    for (final MediaItem item in enrichedItems) item.id: item,
  });
}

Map<String, MediaItem> _mediaItemsById(List<AniListAnimeListFolder> folders) {
  final Map<String, MediaItem> items = <String, MediaItem>{};
  for (final AniListAnimeListFolder folder in folders) {
    for (final AniListAnimeListEntry entry in folder.entries) {
      items[entry.mediaItem.id] = entry.mediaItem;
    }
  }
  return items;
}

List<AniListAnimeListFolder> _replaceMediaItems(
  List<AniListAnimeListFolder> folders,
  Map<String, MediaItem> enrichedById,
) {
  return folders
      .map((AniListAnimeListFolder folder) {
        return AniListAnimeListFolder(
          name: folder.name,
          status: folder.status,
          entries: folder.entries
              .map((AniListAnimeListEntry entry) {
                final MediaItem? enriched = enrichedById[entry.mediaItem.id];
                if (enriched == null ||
                    enriched.title == entry.mediaItem.title) {
                  return entry;
                }
                return AniListAnimeListEntry(
                  id: entry.id,
                  status: entry.status,
                  progress: entry.progress,
                  score: entry.score,
                  mediaItem: enriched,
                  notes: entry.notes,
                  repeat: entry.repeat,
                  createdAt: entry.createdAt,
                  updatedAt: entry.updatedAt,
                  startedAt: entry.startedAt,
                  completedAt: entry.completedAt,
                  nextEpisode: entry.nextEpisode,
                  airingAt: entry.airingAt,
                  avgScore: entry.avgScore,
                  format: entry.format,
                );
              })
              .toList(growable: false),
        );
      })
      .toList(growable: false);
}

String _collectionScope(List<AniListListStatus>? statuses) {
  return statuses == null || statuses.isEmpty
      ? 'all'
      : statuses
            .map((AniListListStatus status) => status.graphQlValue)
            .join('_');
}

String _resolvedAniListTitleLanguage(String mediaType, String titleLanguage) {
  // AniList has no "Russian" option, so fetch the base list in English and let
  // Shikimori supplies the Russian titles afterward for both manga and anime.
  if ((mediaType == 'ANIME' || mediaType == 'MANGA') &&
      titleLanguage == 'RUSSIAN') {
    return 'ENGLISH';
  }
  return titleLanguage;
}

bool _entryMatchesId(AniListAnimeListEntry entry, int mediaId) {
  final int? external = int.tryParse(
    entry.mediaItem.externalIds['anilist'] ?? '',
  );
  if (external == mediaId) return true;
  final List<String> parts = entry.mediaItem.id.split(':');
  return parts.length >= 2 &&
      parts.first == 'anilist' &&
      int.tryParse(parts.last) == mediaId;
}

final anilistMangaListProvider = FutureProvider<List<AniListAnimeListFolder>>((
  Ref ref,
) async {
  return _fetchCollection(ref, mediaType: 'MANGA', flushQueue: false);
});

Future<List<AniListAnimeListFolder>> _maybeEnrichAnimeFoldersWithRussian(
  Ref ref, {
  required List<AniListAnimeListFolder> folders,
  List<AniListListStatus>? statuses,
  String mediaType = 'ANIME',
}) async {
  if (folders.isEmpty) return folders;

  final String titleLanguage = ref.watch(aniListEffectiveTitleLanguageProvider);
  if (titleLanguage != 'RUSSIAN') {
    return folders;
  }

  final SettingsState settings = ref.watch(settingsProvider);
  final String token = settings.anilistAccessToken.trim();
  final int? viewerId = settings.anilistViewerId;
  final MetadataCacheStore cache = ref.watch(metadataCacheStoreProvider);
  final String cacheKey =
      'anilist.library.$mediaType.${_collectionScope(statuses)}.RUSSIAN.${viewerId ?? 'viewer'}';

  Future<List<AniListAnimeListFolder>> cachedOrBase() async {
    final Map<String, dynamic>? cached = await cache.read(cacheKey);
    if (cached == null) {
      return folders;
    }
    return _replaceMediaItems(folders, _mediaItemsById(_decode(cached)));
  }

  if (token.isEmpty || viewerId == null) {
    return cachedOrBase();
  }

  final AniListApiClient client = AniListApiClient(
    accessToken: token,
    titleLanguage: titleLanguage,
    shikimori: ShikimoriClient(),
  );
  try {
    final List<AniListAnimeListFolder> enriched =
        await _enrichFoldersWithRussian(folders, client);
    await cache.write(cacheKey, _encode(enriched));
    if (!AiringNotificationScheduler.isIOS &&
        statuses == null &&
        mediaType == 'ANIME') {
      final AniListUserSettings? userSettings = ref
          .read(aniListUserSettingsProvider)
          .maybeWhen(data: (AniListUserSettings s) => s, orElse: () => null);
      unawaited(
        AiringNotificationScheduler.syncAnimeList(
          enriched,
          enabled: userSettings?.airingNotifications ?? true,
          scope:
              userSettings?.airingNotificationScope ??
              AiringNotificationScope.all,
          locale: ref.read(settingsProvider).appLocale,
        ),
      );
    }
    return enriched;
  } catch (_) {
    return cachedOrBase();
  }
}

/// The session is still empty while saved settings load at startup. Only an
/// actual sign-out may remove the reminders scheduled by an earlier launch.
Future<void> _clearRemindersWhenSignedOut(Ref ref) async {
  final ProviderContainer container = ref.container;
  await ref.read(settingsProvider.notifier).ready;
  final SettingsState settings;
  try {
    settings = container.read(settingsProvider);
  } on StateError {
    return; // The app closed while settings were loading.
  }
  if (settings.anilistAccessToken.trim().isEmpty ||
      settings.anilistViewerId == null) {
    await AiringNotificationScheduler.cancelAll(includeDelivered: true);
  }
}

Future<List<AniListAnimeListFolder>> _fetchCollection(
  Ref ref, {
  required String mediaType,
  List<AniListListStatus>? statuses,
  bool flushQueue = true,
}) async {
  ref.watch(
    settingsProvider.select(
      (settings) => (settings.anilistViewerId, settings.anilistAccessToken),
    ),
  );
  final SettingsState settings = ref.read(settingsProvider);
  final String token = settings.anilistAccessToken.trim();
  final int? viewerId = settings.anilistViewerId;
  final MetadataCacheStore cache = ref.watch(metadataCacheStoreProvider);
  final String requestedTitleLanguage = ref.watch(
    aniListEffectiveTitleLanguageProvider,
  );
  final String titleLanguage = _resolvedAniListTitleLanguage(
    mediaType,
    requestedTitleLanguage,
  );
  final AniListUserSettings? userSettings = ref
      .read(aniListUserSettingsProvider)
      .value;
  final bool airingNotificationsEnabled =
      userSettings?.airingNotifications ?? true;
  final AiringNotificationScope airingNotificationScope =
      userSettings?.airingNotificationScope ?? AiringNotificationScope.all;
  if (!AiringNotificationScheduler.isIOS &&
      mediaType == 'ANIME' &&
      statuses == null &&
      !airingNotificationsEnabled) {
    unawaited(AiringNotificationScheduler.cancelAll());
  }
  final String scope = _collectionScope(statuses);
  final String cacheKey =
      'anilist.library.$mediaType.$scope.$titleLanguage.${viewerId ?? 'viewer'}';
  if (token.isEmpty || viewerId == null) {
    if (mediaType == 'ANIME' && statuses == null) {
      unawaited(_clearRemindersWhenSignedOut(ref));
    }
    final Map<String, dynamic>? cached = await cache.read(cacheKey);
    _setAniListLibraryLoadStatus(
      ref,
      mediaType: mediaType,
      statuses: statuses,
      phase: AniListLibraryLoadPhase.success,
      usingCache: cached != null,
    );
    return cached == null ? <AniListAnimeListFolder>[] : _decode(cached);
  }

  final AniListApiClient client = AniListApiClient(
    accessToken: token,
    titleLanguage: titleLanguage,
  );

  List<AniListAnimeListFolder>? fetchedFolders;
  Object? fetchError;
  bool receivedRemoteLibrary = false;
  final TrackerSyncCoordinator sync = ref.read(trackerSyncCoordinatorProvider);
  try {
    if (flushQueue || statuses == null) {
      await sync.flushPending();
    }
    fetchedFolders = await client.fetchMediaListCollection(
      userId: viewerId,
      type: mediaType,
      statusIn: statuses
          ?.map((AniListListStatus status) => status.graphQlValue)
          .toList(growable: false),
    );
    receivedRemoteLibrary = true;
    final List<AniListAnimeListFolder> merged = await sync.ingestAnimeLibrary(
      source: TrackerSource.anilist,
      folders: fetchedFolders,
      liveSnapshot: true,
      completeSnapshot: statuses == null,
      mediaKind: mediaType == 'MANGA' ? 'manga' : 'anime',
    );
    fetchedFolders = _filterFoldersByStatus(merged, statuses);
    if (statuses == null) {
      final String mediaKind = mediaType == 'MANGA' ? 'manga' : 'anime';
      final TrackerLibrarySnapshot allProviders = await sync
          .refreshAllConnectedLibraries(
            mediaKind: mediaKind,
            excluded: const <TrackerSource>{TrackerSource.anilist},
          );
      fetchedFolders = allProviders.folders;
      ref.invalidate(
        mediaKind == 'manga'
            ? trackerLocalMangaLibraryProvider
            : trackerLocalAnimeLibraryProvider,
      );
    }
    await cache.write(cacheKey, _encode(fetchedFolders));
  } catch (error) {
    fetchError = error;
  }

  if (fetchError != null) {
    if (!receivedRemoteLibrary) {
      await sync.recordProviderFailure(TrackerSource.anilist, fetchError);
    }
    final Map<String, dynamic>? cached = await cache.read(cacheKey);
    List<AniListAnimeListFolder> fallback = cached == null
        ? <AniListAnimeListFolder>[]
        : _decode(cached);
    TrackerSource? fallbackSource;
    if (fallback.isNotEmpty) {
      fallback = _filterFoldersByStatus(
        await sync.ingestAnimeLibrary(
          source: TrackerSource.anilist,
          folders: fallback,
          liveSnapshot: false,
          completeSnapshot: false,
          mediaKind: mediaType == 'MANGA' ? 'manga' : 'anime',
        ),
        statuses,
      );
    }
    if (mediaType == 'ANIME') {
      final TrackerLibrarySnapshot secondary = await sync.refreshAnimeLibrary(
        preferred: TrackerSource.anilist,
        excluded: const <TrackerSource>{TrackerSource.anilist},
      );
      if (secondary.folders.isNotEmpty) {
        fallback = _filterFoldersByStatus(secondary.folders, statuses);
        fallbackSource = secondary.remoteSource;
      }
    }
    if (statuses == null) {
      markCatalogOffline(
        ref,
        mode: CatalogMode.anilist,
        sourceName: 'AniList',
        operation: 'library',
        usingCache: fallback.isNotEmpty && fallbackSource == null,
        error: fetchError,
        fallbackSourceName: fallbackSource?.label,
        localProcessingFailure: receivedRemoteLibrary,
      );
    }
    _setAniListLibraryLoadStatus(
      ref,
      mediaType: mediaType,
      statuses: statuses,
      phase: AniListLibraryLoadPhase.failed,
      usingCache: fallback.isNotEmpty,
    );
    return fallback;
  }

  _setAniListLibraryLoadStatus(
    ref,
    mediaType: mediaType,
    statuses: statuses,
    phase: AniListLibraryLoadPhase.success,
  );
  if (statuses == null) {
    markCatalogOnline(ref, CatalogMode.anilist);
  }
  if (mediaType == 'ANIME' && statuses == null) {
    ref
        .read(trackerLibraryOptimisticMutationsProvider.notifier)
        .reconcile(fetchedFolders!);
    // iOS observes the canonical library and the current account settings
    // together. A late collection response must not restore disabled alerts.
    if (!AiringNotificationScheduler.isIOS) {
      unawaited(
        AiringNotificationScheduler.syncAnimeList(
          fetchedFolders,
          enabled: airingNotificationsEnabled,
          scope: airingNotificationScope,
          locale: ref.read(settingsProvider).appLocale,
        ),
      );
    }
  }
  return fetchedFolders!;
}

List<AniListAnimeListFolder> _filterFoldersByStatus(
  List<AniListAnimeListFolder> folders,
  List<AniListListStatus>? statuses,
) {
  if (statuses == null || statuses.isEmpty) return folders;
  final Set<AniListListStatus> allowed = statuses.toSet();
  return folders
      .where(
        (AniListAnimeListFolder folder) =>
            folder.status != null && allowed.contains(folder.status),
      )
      .toList(growable: false);
}

Map<String, dynamic> _encode(List<AniListAnimeListFolder> folders) {
  return <String, dynamic>{
    'folders': folders
        .map((AniListAnimeListFolder folder) => folder.toJson())
        .toList(growable: false),
  };
}

List<AniListAnimeListFolder> _decode(Map<String, dynamic> json) {
  final Object? folders = json['folders'];
  if (folders is! List<dynamic>) return const <AniListAnimeListFolder>[];
  return folders
      .whereType<Map<String, dynamic>>()
      .map(AniListAnimeListFolder.fromJson)
      .toList(growable: false);
}
