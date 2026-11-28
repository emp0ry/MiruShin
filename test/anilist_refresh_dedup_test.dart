import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/catalog/application/catalog_status.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/application/library_refresh_controller.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/tracking/application/local_first_sync_engine.dart';
import 'package:mirushin/features/tracking/application/tracker_reconciliation_lifecycle.dart';
import 'package:mirushin/features/tracking/application/tracker_sync_coordinator.dart';
import 'package:mirushin/features/tracking/data/canonical_tracking_sync_store.dart';
import 'package:mirushin/features/tracking/domain/tracker_models.dart';
import 'package:mirushin/features/tracking/domain/tracking_sync_models.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CountingAdapter implements TrackerProviderAdapter {
  @override
  TrackerSource get source => TrackerSource.anilist;
  @override
  String get accountId => '7';
  final reads = <String>[];
  @override
  Future<List<UserMediaState>> fetchAnimeList() async {
    reads.add('anime');
    return [];
  }

  @override
  Future<List<UserMediaState>> fetchMangaList() async {
    reads.add('manga');
    return [];
  }

  @override
  Future<void> applyMutation(SyncJournalEntry entry) async {}
}

class _StagedAdapter extends CountingAdapter
    implements ActiveTrackerListAdapter {
  final fullStarted = Completer<void>();
  final fullResult = Completer<List<UserMediaState>>();

  @override
  Future<List<UserMediaState>> fetchActiveList(String mediaKind) async {
    reads.add('active $mediaKind');
    return mediaKind == 'anime'
        ? [
            _entry(1, AniListListStatus.current, 4),
            _entry(2, AniListListStatus.repeating, 2),
          ]
        : [];
  }

  @override
  Future<List<UserMediaState>> fetchAnimeList() {
    reads.add('anime');
    if (!fullStarted.isCompleted) fullStarted.complete();
    return fullResult.future;
  }
}

class _AniListSettings extends SettingsController {
  @override
  Future<void> get ready => Future.value();

  @override
  SettingsState build() => SettingsState(
    anilistViewerId: 7,
    anilistAccessToken: 'audit',
    anilistExpiresAt: DateTime.utc(2100),
  );
}

UserMediaState _entry(
  int id,
  AniListListStatus status,
  int progress, {
  DateTime? editedAt,
  int? episodeCount,
}) => userMediaStatesFromFolders([
  AniListAnimeListFolder(
    name: status.label,
    status: status,
    entries: [
      AniListAnimeListEntry(
        id: id,
        status: status,
        progress: progress,
        updatedAt:
            (editedAt ?? DateTime.utc(2026, 1, 1, progress))
                .millisecondsSinceEpoch ~/
            1000,
        mediaItem: MediaItem(
          id: 'anilist:$id',
          title: 'Anime $id',
          originalTitle: '',
          overview: '',
          type: MediaType.anime,
          year: 2026,
          posterUrl: '',
          backdropUrl: '',
          rating: 0,
          genres: const [],
          sourceProvider: 'AniList',
          externalIds: {'anilist': '$id'},
          statusLabel: '',
          episodeCount: episodeCount,
        ),
      ),
    ],
  ),
], source: TrackerSource.anilist).single;

class _ProgressAdapter extends CountingAdapter
    implements AcknowledgingTrackerProviderAdapter {
  _ProgressAdapter(this.entry);

  UserMediaState entry;
  final sent = <int>[];

  @override
  Future<List<UserMediaState>> fetchAnimeList() async {
    reads.add('anime');
    return [entry];
  }

  @override
  Future<List<UserMediaState>> fetchMangaList() async {
    reads.add('manga');
    throw StateError('Manga unavailable');
  }

  @override
  Future<bool> applyAndConfirm(SyncJournalEntry mutation) async {
    final progress = mutation.patch.progress!;
    sent.add(progress);
    entry = _entry(
      7,
      entry.status,
      progress,
      episodeCount: 12,
      editedAt: DateTime.now().toUtc(),
    );
    return true;
  }
}

class _IntermittentAdapter extends CountingAdapter {
  bool down = true;

  @override
  Future<List<UserMediaState>> fetchAnimeList() async {
    if (down) {
      final request = RequestOptions(path: 'https://graphql.anilist.co');
      throw DioException.badResponse(
        statusCode: 500,
        requestOptions: request,
        response: Response(requestOptions: request, statusCode: 500),
      );
    }
    return [
      _entry(
        7,
        AniListListStatus.current,
        11,
        episodeCount: 25,
        editedAt: DateTime.utc(2026, 1, 2),
      ),
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Library reports an AniList 500 and clears the banner after recovery',
    () async {
      SharedPreferences.setMockInitialValues({});
      final db = CanonicalLibraryDatabase(NativeDatabase.memory());
      final repo = CanonicalLibraryRepository(
        db,
        replicaNamespace: 'anilist-7',
      );
      final store = CanonicalTrackingSyncStore(
        repository: repo,
        authoritativeSource: TrackerSource.anilist,
        catalogAuthoritative: true,
      );
      await repo.approveProviderAccount(provider: 'anilist', accountId: '7');
      await store.reconcileProviderSnapshot(
        source: TrackerSource.anilist,
        accountId: '7',
        mediaKind: 'anime',
        remote: [_entry(7, AniListListStatus.current, 12, episodeCount: 25)],
        journal: [],
        propagationTargets: {},
        completeSnapshot: true,
      );
      final adapter = _IntermittentAdapter();
      final container = ProviderContainer(
        overrides: [
          settingsProvider.overrideWith(_AniListSettings.new),
          trackerSyncCoordinatorProvider.overrideWith(
            (ref) => TrackerSyncCoordinator(
              ref,
              repository: repo,
              store: store,
              settings: ref.read(settingsProvider),
              adapterFactory: (_) async => adapter,
            ),
          ),
        ],
      );
      addTearDown(() async {
        await container.read(trackerSyncCoordinatorProvider).prepareForExit();
        container.dispose();
        await db.close();
      });
      final refresh = container.read(libraryRefreshControllerProvider);
      expect(
        await refresh.refresh('anime').result,
        TrackerLibraryRefreshIssue.unavailable,
      );
      final notice = container.read(libraryOfflineNoticeProvider);
      expect(notice?.title, 'AniList is temporarily unavailable');
      expect(notice?.usingCache, isTrue);
      expect((await store.loadStates()).single.progress, 12);

      adapter.down = false;
      expect(await refresh.refresh('anime').result, isNull);
      expect(container.read(libraryOfflineNoticeProvider), isNull);
      expect((await store.loadStates()).single.progress, 11);
    },
  );
  test('a retained library queues progress for its AniList account', () async {
    SharedPreferences.setMockInitialValues({});
    final db = CanonicalLibraryDatabase(NativeDatabase.memory());
    final repo = CanonicalLibraryRepository(db, replicaNamespace: 'anilist-7');
    final store = CanonicalTrackingSyncStore(
      repository: repo,
      authoritativeSource: TrackerSource.anilist,
      catalogAuthoritative: true,
    );
    await repo.approveProviderAccount(provider: 'anilist', accountId: '7');
    final original = _entry(7, AniListListStatus.current, 12, episodeCount: 12);
    final adapter = _ProgressAdapter(original);
    await store.reconcileProviderSnapshot(
      source: TrackerSource.anilist,
      accountId: '7',
      mediaKind: 'anime',
      remote: [original],
      journal: [],
      propagationTargets: {},
      completeSnapshot: true,
    );
    final container = ProviderContainer();
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    TrackerSyncCoordinator coordinator(SettingsState settings) =>
        container.read(
          Provider(
            (ref) => TrackerSyncCoordinator(
              ref,
              repository: repo,
              store: store,
              settings: settings,
              adapterFactory: (_) async => adapter,
            ),
          ),
        );
    final offline = coordinator(
      const SettingsState(selectedLibraryAniListId: 7),
    );
    try {
      final change = await offline.pushEntryEdit(
        externalIds: original.mediaItem.externalIds,
        mediaId: original.mediaItem.id,
        mediaItem: original.mediaItem,
        progress: 13,
      );
      expect(change.isPending(TrackerSource.anilist), isTrue);
      expect((await store.loadJournal()).single.targetAccountIds, {
        TrackerSource.anilist: '7',
      });
      final job = (await store.loadJournal()).single;
      final state = (await store.loadStates()).single;
      await db
          .into(db.libraryConflictRecords)
          .insert(
            LibraryConflictRecordsCompanion.insert(
              conflictId: 'playback-conflict',
              localId: state.identity.localId,
              fieldName: 'episodeProgress',
              localValueJson: jsonEncode({
                'episode': {'positionSeconds': 1063},
              }),
              incomingValueJson: jsonEncode({
                'episode': {'positionSeconds': 22},
              }),
              localOperationId: Value(job.operationId),
              createdAtMs: 1,
            ),
          );
      expect(await repo.unresolvedConflictLocalOperationIds(), isEmpty);
      expect((await store.loadStates()).single.progress, 13);
      expect(
        (await repo.watchAniListProgressSync(original.mediaItem.id).first)
            .pending,
        isTrue,
      );
      await offline.flushPending();
      expect(adapter.sent, isEmpty);
    } finally {
      await offline.prepareForExit();
    }

    final online = coordinator(
      SettingsState(
        anilistViewerId: 7,
        anilistAccessToken: 'audit',
        anilistExpiresAt: DateTime.utc(2100),
      ),
    );
    addTearDown(online.prepareForExit);
    await online.refreshAllConnectedLibraries(mediaKind: 'manga');
    await online.flushPending();
    expect(adapter.sent, [13]);
    expect((await store.loadStates()).single.progress, 13);
    expect((await store.loadJournal()), isEmpty);
    expect(
      (await repo.watchAniListProgressSync(original.mediaItem.id).first)
          .pending,
      isFalse,
    );
    await online.refreshSelectedLibrary(mediaKind: 'anime', force: true);
    adapter.entry = _entry(
      7,
      original.status,
      12,
      episodeCount: 12,
      editedAt: DateTime.now().toUtc().add(const Duration(minutes: 1)),
    );
    await online.refreshSelectedLibrary(mediaKind: 'anime', force: true);
    expect((await store.loadStates()).single.progress, 12);
    expect(adapter.sent, [13]);
    adapter.entry = original;
    await online.refreshSelectedLibrary(mediaKind: 'anime', force: true);
    expect((await store.loadStates()).single.progress, 12);
  });

  test('startup commits the active list before the full response', () async {
    SharedPreferences.setMockInitialValues({});
    final db = CanonicalLibraryDatabase(NativeDatabase.memory());
    final repo = CanonicalLibraryRepository(db);
    final store = CanonicalTrackingSyncStore(
      repository: repo,
      authoritativeSource: TrackerSource.anilist,
      catalogAuthoritative: true,
    );
    await repo.approveProviderAccount(provider: 'anilist', accountId: '7');
    await store.reconcileProviderSnapshot(
      source: TrackerSource.anilist,
      accountId: '7',
      mediaKind: 'anime',
      remote: [
        _entry(1, AniListListStatus.current, 1),
        _entry(3, AniListListStatus.planning, 0),
      ],
      journal: [],
      propagationTargets: {},
      completeSnapshot: true,
    );
    final adapter = _StagedAdapter();
    final container = ProviderContainer(
      overrides: [
        settingsProvider.overrideWith(_AniListSettings.new),
        trackerSyncCoordinatorProvider.overrideWith(
          (ref) => TrackerSyncCoordinator(
            ref,
            repository: repo,
            store: store,
            settings: ref.read(settingsProvider),
            beforeTrackerNetwork: () async => true,
            adapterFactory: (_) async => adapter,
          ),
        ),
      ],
    );
    final sync = container.read(trackerSyncCoordinatorProvider);
    final stop = container.read(trackerReconciliationLifecycleProvider);
    try {
      await adapter.fullStarted.future.timeout(const Duration(seconds: 5));
      expect(adapter.reads, ['active anime', 'anime']);
      final partial = await store.loadStates();
      expect(
        {
          for (final entry in partial)
            entry.identity.anilistId: (entry.status, entry.progress),
        },
        {
          1: (AniListListStatus.current, 4),
          2: (AniListListStatus.repeating, 2),
          3: (AniListListStatus.planning, 0),
        },
      );

      adapter.fullResult.complete([
        _entry(1, AniListListStatus.current, 4),
        _entry(2, AniListListStatus.repeating, 2),
        _entry(4, AniListListStatus.planning, 0),
      ]);
      await stop();
      expect(adapter.reads, ['active anime', 'anime', 'active manga', 'manga']);
      expect(
        (await store.loadStates()).map((state) => state.identity.anilistId),
        unorderedEquals([1, 2, 4]),
      );
    } finally {
      if (!adapter.fullResult.isCompleted) adapter.fullResult.complete([]);
      await stop();
      await sync.prepareForExit();
      container.dispose();
      await db.close();
    }
  });

  test('startup reconciliation fetches each media kind once', () async {
    SharedPreferences.setMockInitialValues({});
    final db = CanonicalLibraryDatabase(NativeDatabase.memory());
    final repo = CanonicalLibraryRepository(db);
    await repo.approveProviderAccount(provider: 'anilist', accountId: '7');
    final adapter = CountingAdapter();
    final container = ProviderContainer();
    final settings = SettingsState(
      anilistViewerId: 7,
      anilistAccessToken: 'audit',
      anilistExpiresAt: DateTime.utc(2100),
    );
    final provider = Provider(
      (ref) => TrackerSyncCoordinator(
        ref,
        repository: repo,
        store: CanonicalTrackingSyncStore(
          repository: repo,
          authoritativeSource: TrackerSource.anilist,
        ),
        settings: settings,
        beforeTrackerNetwork: () async => true,
        adapterFactory: (_) async => adapter,
      ),
    );
    final sync = container.read(provider);
    try {
      await Future.wait([
        sync.refreshAllConnectedLibraries(force: true),
        sync.refreshAllConnectedLibraries(mediaKind: 'manga', force: true),
      ]);
      expect(adapter.reads, ['anime', 'manga']);
      adapter.reads.clear();
      adapter.reads.clear();
      await Future.wait([
        sync.refreshAllConnectedLibraries(),
        sync.refreshAllConnectedLibraries(mediaKind: 'manga'),
      ]);
      expect(adapter.reads, ['anime', 'manga']);
      adapter.reads.clear();
      final before = DateTime.now().toUtc();
      final options = RequestOptions(path: 'https://graphql.anilist.co');
      await sync.recordProviderFailure(
        TrackerSource.anilist,
        DioException(
          requestOptions: options,
          response: Response(
            requestOptions: options,
            statusCode: 429,
            headers: Headers.fromMap({
              'retry-after': ['120'],
            }),
          ),
        ),
      );
      final health = (await repo.loadHealth())[TrackerSource.anilist]!;
      expect(
        health.nextRetryAt!.isBefore(before.add(const Duration(seconds: 120))),
        isFalse,
      );
      await sync.refreshAllConnectedLibraries(force: true);
      expect(adapter.reads, isEmpty);
    } finally {
      await sync.prepareForExit();
      container.dispose();
      await db.close();
    }
  });
}
