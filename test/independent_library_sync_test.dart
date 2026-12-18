import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/tracking/application/local_first_sync_engine.dart';
import 'package:mirushin/features/tracking/application/tracker_sync_coordinator.dart';
import 'package:mirushin/features/tracking/data/canonical_tracking_sync_store.dart';
import 'package:mirushin/features/tracking/domain/provider_field_projection.dart';
import 'package:mirushin/features/tracking/domain/tracker_models.dart';
import 'package:mirushin/features/tracking/domain/tracking_sync_models.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

final epoch = DateTime.utc(2026, 10, 1);

UserMediaState sample({
  TrackerSource source = TrackerSource.anilist,
  int progress = 3,
  int hour = 0,
  int id = 10,
  String kind = 'anime',
  List<String>? present,
}) {
  final at = epoch.add(Duration(hours: hour));
  return UserMediaState(
    identity: MediaIdentity(
      localId: '$kind:$id',
      kind: kind,
      anilistId: id,
      malId: id + 100,
      shikimoriId: id + 200,
    ),
    mediaItem: MediaItem(
      id: 'anilist:$id',
      title: 'Sync title $id',
      originalTitle: '',
      overview: '',
      type: MediaType.anime,
      year: 2026,
      posterUrl: '',
      backdropUrl: '',
      rating: 0,
      genres: const [],
      sourceProvider: 'AniList',
      externalIds: {'anilist': '$id', 'mal': '${id + 100}'},
      statusLabel: '',
    ),
    status: AniListListStatus.current,
    progress: progress,
    score: 8.7,
    createdAt: epoch,
    updatedAt: at,
    startedAt: epoch,
    source: source,
    providerStates: {
      source: ProviderUserMediaState(
        provider: source,
        updatedAt: at,
        data: {'presentFields': ?present},
      ),
    },
  );
}

CanonicalLibraryRepository memory() {
  final db = CanonicalLibraryDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return CanonicalLibraryRepository(db);
}

Future<ProviderReconciliationResult> ingest(
  CanonicalLibraryRepository repo,
  TrackerSource source,
  List<UserMediaState> remote, {
  Set<TrackerSource> targets = const {},
  bool complete = true,
  bool followCatalog = false,
}) => repo.reconcileProviderSnapshot(
  source: source,
  accountId: source.name,
  mediaKind: 'anime',
  remote: remote,
  journal: const [],
  propagationTargets: targets,
  completeSnapshot: complete,
  authoritativeSource: followCatalog ? source : null,
  catalogAuthoritative: followCatalog,
);

Future<void> approve(CanonicalLibraryRepository repo, TrackerSource source) =>
    repo.approveProviderAccount(provider: source.name, accountId: source.name);

Future<void> edit(
  CanonicalLibraryRepository repo,
  UserMediaPatch patch,
  int hour, {
  Set<TrackerSource> targets = const {},
}) async {
  final current = (await repo.loadTrackingStates()).single;
  final at = epoch.add(Duration(hours: hour));
  final engine = LocalFirstSyncEngine(
    store: CanonicalTrackingSyncStore(repository: repo),
    adapters: const {},
    now: () => at,
    targetAccountIds: {for (final target in targets) target: target.name},
  );
  await engine.recordMutation(
    identity: current.identity,
    patch: patch,
    targets: targets,
    backgroundDelivery: true,
  );
}

class Adapter
    implements TrackerProviderAdapter, AcknowledgingTrackerProviderAdapter {
  Adapter(this.source, {List<UserMediaState>? entries, String? accountId})
    : accountId = accountId ?? source.name,
      entries = entries ?? [sample(source: source)];
  @override
  final TrackerSource source;
  @override
  final String accountId;
  List<UserMediaState> entries;
  final applied = <SyncJournalEntry>[];
  final delivered = Completer<void>();
  final entered = Completer<void>();
  final mangaEntered = Completer<void>();
  Completer<void>? gate;
  int failures = 0;
  Object? failure;
  Object? mangaFailure;
  int mangaFetches = 0;
  int fetches = 0;
  bool acknowledges = true;
  @override
  Future<List<UserMediaState>> fetchAnimeList() async {
    fetches++;
    if (!entered.isCompleted) entered.complete();
    await gate?.future;
    if (failures > 0) {
      failures--;
      throw failure ?? StateError('simulated outage');
    }
    return entries;
  }

  @override
  Future<List<UserMediaState>> fetchMangaList() async {
    mangaFetches++;
    final error = mangaFailure;
    if (error != null) throw error;
    if (!mangaEntered.isCompleted) mangaEntered.complete();
    return entries
        .where((state) => state.identity.mediaKind == 'manga')
        .toList();
  }

  @override
  Future<void> applyMutation(SyncJournalEntry mutation) async {
    applied.add(mutation);
    final old = entries
        .where((state) => state.identity.matches(mutation.identity))
        .firstOrNull;
    entries.removeWhere((state) => state.identity.matches(mutation.identity));
    if (!mutation.patch.delete) {
      entries.add(
        (old ?? sample(source: source)).apply(
          mutation.patch,
          mutation.updatedAt,
          providerSource: source,
        ),
      );
    }
    if (!delivered.isCompleted) delivered.complete();
  }

  @override
  Future<bool> applyAndConfirm(SyncJournalEntry mutation) async {
    await applyMutation(mutation);
    return acknowledges;
  }
}

Future<TrackerSyncCoordinator> coordinator(
  CanonicalLibraryRepository repo,
  Map<TrackerSource, Adapter> adapters, {
  TrackerSource? authoritativeSource,
  Future<bool> Function()? beforeTrackerNetwork,
}) async {
  final container = ProviderContainer();
  final settings = SettingsState(
    anilistAccessToken: adapters.containsKey(TrackerSource.anilist)
        ? 'test'
        : '',
    anilistExpiresAt: DateTime.now().add(const Duration(days: 1)),
    anilistViewerId: 1,
    malAccessToken: adapters.containsKey(TrackerSource.mal) ? 'test' : '',
    malViewerId: 2,
    shikimoriAccessToken: adapters.containsKey(TrackerSource.shikimori)
        ? 'test'
        : '',
    shikimoriViewerId: 3,
    primaryTrackerSource: authoritativeSource ?? TrackerSource.anilist,
  );
  // The adapter's account IDs deliberately match the repository approvals.
  final provider = Provider(
    (ref) => TrackerSyncCoordinator(
      ref,
      repository: repo,
      store: CanonicalTrackingSyncStore(
        repository: repo,
        authoritativeSource: authoritativeSource,
      ),
      settings: settings,
      beforeTrackerNetwork: beforeTrackerNetwork ?? () async => true,
      adapterFactory: (source) async => adapters[source],
    ),
  );
  final result = container.read(provider);
  addTearDown(() async {
    await result.prepareForExit();
    container.dispose();
  });
  return result;
}

void main() {
  test('sign-in imports anime and manga into an empty workspace', () async {
    const source = TrackerSource.anilist;
    final repo = memory();
    final adapter = Adapter(
      source,
      accountId: '1',
      entries: [
        sample(id: 10),
        sample(id: 11, kind: 'manga'),
      ],
    );
    final sync = await coordinator(repo, {
      source: adapter,
    }, authoritativeSource: source);

    await sync.recheckAniListSession();

    expect(
      (await repo.loadTrackingStates()).map((s) => s.identity.mediaKind),
      unorderedEquals(['anime', 'manga']),
    );
    expect(await repo.pendingAccountPreviews(), isEmpty);
    expect(await repo.loadJournal(), isEmpty);
    expect(adapter.applied, isEmpty);
  });

  for (final undo in [false, true]) {
    test(
      'guest favorite allows read-only first import (undo: $undo)',
      () async {
        const source = TrackerSource.anilist;
        final repo = memory();
        final guest = LocalFirstSyncEngine(
          store: CanonicalTrackingSyncStore(repository: repo),
          adapters: const {},
        );
        final title = sample();
        for (final value in [true, if (undo) false]) {
          await guest.recordMutation(
            identity: title.identity,
            mediaItem: title.mediaItem,
            patch: UserMediaPatch(favorite: value),
            targets: const {},
            backgroundDelivery: true,
          );
        }
        expect(await repo.loadTrackingStates(), isEmpty);
        expect(
          (await repo.loadJournal()).every((job) => job.isSettled),
          isTrue,
        );

        // A review left by the previous Web build must clear on a full read.
        if (undo) {
          await repo.reconcileProviderSnapshot(
            source: source,
            accountId: '1',
            mediaKind: 'anime',
            remote: [title],
            journal: const [],
            propagationTargets: const {},
            completeSnapshot: true,
          );
          expect(
            (await repo.pendingAccountPreviews()).single.localEntryCount,
            0,
          );
        }
        final adapter = Adapter(
          source,
          accountId: '1',
          entries: [
            title,
            sample(id: 12, kind: 'manga'),
          ],
        );
        final sync = await coordinator(repo, {
          source: adapter,
        }, authoritativeSource: source);
        await sync.recheckAniListSession();
        expect(await repo.pendingAccountPreviews(), isEmpty);
        expect(
          (await repo.loadTrackingStates()).map((s) => s.identity.anilistId),
          unorderedEquals([10, 12]),
        );
        expect((await repo.loadFavorites()).single.favorite, !undo);
        expect(
          (await repo.loadJournal()).every((job) => job.isSettled),
          isTrue,
        );
        expect(adapter.applied, isEmpty);
      },
    );
  }

  test('first import preserves a guest playback position', () async {
    final repo = memory();
    final title = sample();
    await repo.saveEpisodeProgress(
      mediaId: title.mediaItem.id,
      mediaItem: title.mediaItem,
      season: 1,
      episode: 2,
      positionSeconds: 95,
      durationSeconds: 1440,
    );
    expect(await repo.loadTrackingStates(), isEmpty);
    final result = await ingest(repo, TrackerSource.anilist, [
      title,
    ], followCatalog: true);
    expect(result.requiresAccountApproval, isFalse);
    expect(result.states.single.identity.anilistId, title.identity.anilistId);
    expect(result.journal, isEmpty);
    final episodes = await repo.database
        .select(repo.database.episodeStateRecords)
        .get();
    expect(episodes.single.positionSeconds, 95);
  });

  test(
    'first import respects a removed title even after the library looks empty',
    () async {
      final repo = memory();
      final local = sample();
      await repo.upsertLocalState(local);
      await repo.removeLocalState(local.identity);
      final result = await ingest(repo, TrackerSource.anilist, [
        local,
      ], followCatalog: true);
      expect(result.requiresAccountApproval, isTrue);
      expect(await repo.loadTrackingStates(), isEmpty);
    },
  );

  test('a favorite awaiting tracker delivery still requires review', () async {
    final repo = memory();
    final title = sample();
    final engine = LocalFirstSyncEngine(
      store: CanonicalTrackingSyncStore(repository: repo),
      adapters: const {},
    );
    await engine.recordMutation(
      identity: title.identity,
      mediaItem: title.mediaItem,
      patch: UserMediaPatch(favorite: true),
      targets: const {TrackerSource.anilist},
      backgroundDelivery: true,
    );
    final result = await ingest(repo, TrackerSource.anilist, [
      title,
    ], followCatalog: true);
    expect(result.requiresAccountApproval, isTrue);
    expect(
      (await repo.loadJournal()).single.tracks(TrackerSource.anilist),
      isTrue,
    );
    expect(await repo.loadTrackingStates(), isEmpty);
  });

  test(
    'first import waits for review before syncing to a second tracker',
    () async {
      const source = TrackerSource.anilist;
      final repo = memory();
      final aniList = Adapter(source, accountId: '1');
      final mal = Adapter(TrackerSource.mal, accountId: '2');
      final sync = await coordinator(repo, {
        source: aniList,
        TrackerSource.mal: mal,
      }, authoritativeSource: source);

      await sync.recheckAniListSession();

      final preview = (await repo.pendingAccountPreviews()).single;
      expect(preview.provider, source.name);
      expect(preview.localEntryCount, 0);
      expect(preview.entryCount, 1);
      expect(await repo.loadTrackingStates(), isEmpty);
      expect(await repo.loadJournal(), isEmpty);
      expect(aniList.applied, isEmpty);
      expect(mal.applied, isEmpty);
    },
  );

  test(
    'old AniList rejection does not block a current session after a failed read',
    () async {
      const source = TrackerSource.anilist;
      final repo = memory();
      await repo.approveProviderAccount(provider: source.name, accountId: '1');
      final store = CanonicalTrackingSyncStore(repository: repo);
      await store.saveProviderHealth(
        const TrackerProviderHealth(provider: source, accountId: '1').failure(
          epoch,
          const TrackerAuthenticationException(source),
          authentication: true,
        ),
      );
      final adapter = Adapter(source, accountId: '1')
        ..mangaFailure = StateError('Manga request temporarily failed');
      final sync = await coordinator(repo, {source: adapter});

      final manga = await sync.refreshSelectedLibrary(mediaKind: 'manga');
      expect(manga.refreshIssue, TrackerLibraryRefreshIssue.unavailable);
      final anime = await sync.refreshSelectedLibrary(mediaKind: 'anime');
      expect(anime.fromCache, isFalse);
      expect(adapter.fetches, 1);
    },
  );

  test(
    'revalidated AniList session reads both lists and delivers its outbox',
    () async {
      const source = TrackerSource.anilist;
      final repo = memory();
      final adapter = Adapter(source, accountId: '1');
      await repo.approveProviderAccount(provider: source.name, accountId: '1');
      final sync = await coordinator(repo, {source: adapter});
      expect(
        (await sync.refreshSelectedLibrary(mediaKind: 'anime')).fromCache,
        isFalse,
      );
      adapter
        ..failures = 1
        ..failure = const TrackerAuthenticationException(source);
      expect(
        (await sync.refreshSelectedLibrary(mediaKind: 'anime')).refreshIssue,
        TrackerLibraryRefreshIssue.authentication,
      );
      await sync.pushEpisodeProgress(
        externalIds: {'anilist': '10'},
        episode: 4,
      );
      await sync.flushPending();
      expect(adapter.applied, isEmpty);
      expect((await repo.loadJournal()).single.patch.progress, 4);

      await sync.recheckAniListSession();

      expect(adapter.mangaFetches, 1);
      expect(adapter.applied.single.patch.progress, 4);
      expect(await repo.loadJournal(), isEmpty);
    },
  );

  test(
    'manual retry sends waiting progress after an AniList auth failure',
    () async {
      const source = TrackerSource.anilist;
      final repo = memory();
      await repo.approveProviderAccount(provider: source.name, accountId: '1');
      final adapter = Adapter(source, accountId: '1')
        ..failures = 1
        ..failure = const TrackerAuthenticationException(source);
      final sync = await coordinator(repo, {source: adapter});
      final failed = await sync.refreshSelectedLibrary(mediaKind: 'anime');
      expect(failed.refreshIssue, TrackerLibraryRefreshIssue.authentication);

      await sync.pushEpisodeProgress(
        externalIds: {'anilist': '10'},
        episode: 4,
      );
      await sync.flushPending();
      expect(adapter.fetches, 1);
      expect(adapter.applied, isEmpty);
      expect((await repo.loadJournal()).single.patch.progress, 4);

      // Library Log's Retry sync uses this forced refresh with the same session.
      await sync.refreshAllConnectedLibraries(force: true);
      expect(adapter.fetches, 2);
      expect(adapter.applied.single.patch.progress, 4);
      expect(await repo.loadJournal(), isEmpty);
      expect(
        (await CanonicalTrackingSyncStore(
          repository: repo,
        ).loadHealth())[source]?.availability,
        TrackerProviderAvailability.healthy,
      );
    },
  );

  MediaItem mangaTitle({int? total, String publication = 'FINISHED'}) =>
      MediaItem.fromJson({
        ...sample().mediaItem.toJson(),
        'id': 'anilist:manga:10',
        'type': 'manga',
        'externalIds': {'anilist_type': 'MANGA', 'anilist': '10'},
        'episodeCount': total,
        'statusLabel': publication,
      });

  test(
    'chapter one starts reading and the final chapter completes only manga',
    () async {
      const source = TrackerSource.anilist;
      final repo = memory();
      await repo.approveProviderAccount(provider: source.name, accountId: '1');
      final sync = await coordinator(repo, {
        source: Adapter(source, accountId: '1', entries: []),
      }, beforeTrackerNetwork: () async => false);
      final manga = mangaTitle(total: 2);
      expect(await sync.markAddonChapterRead(sample().mediaItem, 1), isFalse);
      expect(
        await sync.markAddonChapterRead(
          manga.copyWith(
            externalIds: {'anilist_type': 'ANIME', 'anilist': '10'},
          ),
          1,
        ),
        isFalse,
      );
      expect(await sync.markAddonChapterRead(manga, 107), isFalse);
      expect(await repo.loadTrackingStates(), isEmpty);
      expect(await sync.markAddonChapterRead(manga, 1), isTrue);
      final first = (await repo.loadTrackingStates()).single;
      expect(first.identity.mediaKind, 'manga');
      expect(first.mediaItem.type, MediaType.manga);
      expect(first.progress, 1);
      expect(first.status, AniListListStatus.current);
      expect(first.startedAt, isNotNull);
      expect(first.completedAt, isNull);
      final pending = (await repo.loadJournal()).single;
      expect(pending.identity.mediaKind, 'manga');
      expect(pending.patch.status, AniListListStatus.current);
      expect(pending.patch.progressVolumes, isNull);
      expect(await sync.markAddonChapterRead(manga, 2), isTrue);
      expect(await sync.markAddonChapterRead(manga, 1), isFalse);
      expect(await sync.markAddonChapterRead(manga, 3), isFalse);
      final last = (await repo.loadTrackingStates()).single;
      expect(last.progress, 2);
      expect(last.status, AniListListStatus.completed);
      expect(last.startedAt, first.startedAt);
      expect(last.completedAt, isNotNull);
    },
  );

  test('an unfinished series or unknown chapter count stays current', () async {
    for (final manga in [
      mangaTitle(),
      mangaTitle(total: 1, publication: 'RELEASING'),
    ]) {
      final repo = memory();
      final sync = await coordinator(repo, {});
      expect(await sync.markAddonChapterRead(manga, 1), isTrue);
      final state = (await repo.loadTrackingStates()).single;
      expect(state.status, AniListListStatus.current);
      expect(state.completedAt, isNull);
      expect(await sync.markAddonChapterRead(manga, 1), isFalse);
    }
  });

  test('automatic reading respects list status, volumes and score', () async {
    const source = TrackerSource.anilist;
    for (final status in AniListListStatus.values) {
      final repo = memory();
      final manga = mangaTitle(total: 20);
      final initial = sample(kind: 'manga')
          .withMediaItem(manga)
          .apply(UserMediaPatch(status: status, progressVolumes: 1), epoch);
      await repo.approveProviderAccount(provider: source.name, accountId: '1');
      await repo.reconcileProviderSnapshot(
        source: source,
        accountId: '1',
        mediaKind: 'manga',
        remote: [initial],
        journal: const [],
        propagationTargets: const {},
        completeSnapshot: true,
      );
      final sync = await coordinator(repo, {});
      final locked =
          status == AniListListStatus.completed ||
          status == AniListListStatus.dropped;
      expect(
        await sync.markAddonChapterRead(manga, 4),
        !locked,
        reason: status.name,
      );
      final updated = (await repo.loadTrackingStates()).single;
      expect(
        updated.status,
        locked || status == AniListListStatus.repeating
            ? status
            : AniListListStatus.current,
      );
      expect(updated.progress, locked ? 3 : 4);
      expect(updated.progressVolumes, 1);
      expect(updated.score, initial.score);
      expect(updated.startedAt, initial.startedAt);
    }
  });

  test(
    'verified addon manga progress retries on reconnect and rejects conflicting IDs',
    () async {
      final repo = memory();
      final fixture = sample(kind: 'manga');
      final manga = MediaItem.fromJson({
        ...fixture.mediaItem.toJson(),
        'type': 'manga',
        'externalIds': {
          ...fixture.mediaItem.externalIds,
          'anilist_type': 'MANGA',
        },
      });
      final state = UserMediaState.fromJson({
        ...fixture.toJson(),
        'mediaItem': manga.toJson(),
      });
      const viewerId = '1';
      await repo.approveProviderAccount(
        provider: TrackerSource.anilist.name,
        accountId: viewerId,
      );
      await repo.reconcileProviderSnapshot(
        source: TrackerSource.anilist,
        accountId: viewerId,
        mediaKind: 'manga',
        remote: [state],
        journal: const [],
        propagationTargets: const {},
        completeSnapshot: true,
      );
      final adapter = Adapter(
        TrackerSource.anilist,
        entries: [state],
        accountId: viewerId,
      );
      var online = false;
      final sync = await coordinator(repo, {
        TrackerSource.anilist: adapter,
      }, beforeTrackerNetwork: () async => online);

      expect(await sync.markAddonChapterRead(manga, 5), isFalse);
      expect(
        await sync.markAddonChapterRead(
          manga.copyWith(externalIds: {...manga.externalIds, 'mal': '999'}),
          4,
        ),
        isFalse,
      );
      final concurrent = await Future.wait([
        sync.markAddonChapterRead(manga, 4),
        sync.markAddonChapterRead(manga, 4),
      ]);
      expect(concurrent, [true, false]);
      expect((await repo.loadTrackingStates()).single.progress, 4);
      expect(
        (await repo.loadTrackingStates()).single.status,
        AniListListStatus.current,
      );
      await sync.flushPending();
      expect(adapter.applied, isEmpty);
      expect((await repo.loadJournal()).single.patch.progress, 4);

      online = true;
      await sync.flushPending();
      expect(adapter.applied.single.patch.progress, 4);
      expect(adapter.entries.single.progress, 4);
      expect(await repo.loadJournal(), isEmpty);
      await sync.flushPending();
      expect(adapter.applied, hasLength(1));
    },
  );

  Future<CanonicalLibraryRepository> sourceLibrary() async {
    final repo = memory();
    await ingest(repo, TrackerSource.anilist, [sample()], followCatalog: true);
    await approve(repo, TrackerSource.anilist);
    await ingest(repo, TrackerSource.anilist, [sample()], followCatalog: true);
    return repo;
  }

  test(
    'catalog mode accepts another device edit even with equal dates',
    () async {
      final repo = await sourceLibrary();
      await ingest(repo, TrackerSource.anilist, [
        sample(progress: 8),
      ], followCatalog: true);
      expect((await repo.loadTrackingStates()).single.progress, 8);
      expect(await repo.watchConflicts().first, isEmpty);
    },
  );

  test(
    'AniList can return to the value it had before a confirmed local edit',
    () async {
      final repo = await sourceLibrary();
      await ingest(repo, TrackerSource.anilist, [
        sample(progress: 12, hour: 1),
      ], followCatalog: true);
      await edit(
        repo,
        UserMediaPatch(progress: 11),
        2,
        targets: {TrackerSource.anilist},
      );
      await ingest(repo, TrackerSource.anilist, [
        sample(progress: 12, hour: 1),
      ], followCatalog: true);
      expect((await repo.loadTrackingStates()).single.progress, 11);

      final job = (await repo.loadJournal()).single;
      await repo.database.customStatement(
        "UPDATE outbox_delivery_records SET state = 'confirmed', confirmed_at_ms = ? "
        "WHERE operation_id = ? AND target = 'anilist'",
        [
          epoch.add(const Duration(hours: 3)).millisecondsSinceEpoch,
          job.operationId!,
        ],
      );
      await repo.saveJournal([]);
      await ingest(repo, TrackerSource.anilist, [
        sample(progress: 12, hour: 3),
      ], followCatalog: true);
      expect((await repo.loadTrackingStates()).single.progress, 11);

      await ingest(repo, TrackerSource.anilist, [
        sample(progress: 12, hour: 4),
      ], followCatalog: true);
      expect((await repo.loadTrackingStates()).single.progress, 12);
      expect(await repo.loadJournal(), isEmpty);
      expect(await repo.watchConflicts().first, isEmpty);
    },
  );

  test('catalog mode accepts an external edit without a timestamp', () async {
    final repo = await sourceLibrary();
    final zero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final incoming = sample(progress: 5)
        .apply(UserMediaPatch(progress: 5), zero)
        .withProviderSnapshot(
          ProviderUserMediaState(
            provider: TrackerSource.anilist,
            updatedAt: zero,
          ),
        );
    await ingest(repo, TrackerSource.anilist, [incoming], followCatalog: true);
    expect((await repo.loadTrackingStates()).single.progress, 5);
    expect(await repo.watchConflicts().first, isEmpty);
    final row =
        (await repo.database
                .select(repo.database.canonicalLibraryRecords)
                .get())
            .single;
    final revision =
        (jsonDecode(row.fieldRevisionsJson) as Map)['progress'] as Map;
    expect(revision['editTimeVerified'], isFalse);
  });

  test(
    'complete source deletion applies; partial snapshot cannot delete',
    () async {
      final repo = await sourceLibrary();
      await ingest(
        repo,
        TrackerSource.anilist,
        [],
        complete: false,
        followCatalog: true,
      );
      expect(await repo.loadTrackingStates(), hasLength(1));
      await ingest(repo, TrackerSource.anilist, [], followCatalog: true);
      expect(await repo.loadTrackingStates(), isEmpty);
      expect(await repo.watchConflicts().first, isEmpty);
      await ingest(repo, TrackerSource.anilist, [], followCatalog: true);
      expect(await repo.loadTrackingStates(), isEmpty);
    },
  );

  for (final remoteHour in [2, 3, 4]) {
    test(
      'source versus a pending edit uses edit dates ($remoteHour)',
      () async {
        final repo = await sourceLibrary();
        await edit(
          repo,
          UserMediaPatch(progress: 7),
          3,
          targets: {TrackerSource.anilist},
        );
        await ingest(repo, TrackerSource.anilist, [
          sample(progress: 4, hour: remoteHour),
        ], followCatalog: true);
        expect(
          (await repo.loadTrackingStates()).single.progress,
          remoteHour > 3 ? 4 : 7,
        );
        final conflicts = await repo.watchConflicts().first;
        expect(
          conflicts.map((conflict) => conflict.fieldName),
          remoteHour == 3 ? ['progress'] : isEmpty,
        );
        if (remoteHour <= 3) {
          expect(
            (await repo.loadJournal()).any(
              (job) =>
                  job.tracks(TrackerSource.anilist) && job.patch.progress == 7,
            ),
            isTrue,
          );
        }
      },
    );
  }

  test('source re-add supersedes an older pending local deletion', () async {
    final repo = await sourceLibrary();
    await edit(
      repo,
      UserMediaPatch(delete: true),
      3,
      targets: {TrackerSource.anilist},
    );
    await ingest(repo, TrackerSource.anilist, [
      sample(hour: 4),
    ], followCatalog: true);
    expect(await repo.loadTrackingStates(), hasLength(1));
    expect(
      (await repo.loadJournal()).any(
        (job) => job.patch.delete && job.tracks(TrackerSource.anilist),
      ),
      isFalse,
    );
  });

  test(
    'source mode settles old provider conflicts without removing history',
    () async {
      final repo = await sourceLibrary();
      await ingest(repo, TrackerSource.anilist, [sample(progress: 8)]);
      expect(await repo.watchConflicts().first, isNotEmpty);
      await ingest(repo, TrackerSource.anilist, [
        sample(progress: 8),
      ], followCatalog: true);
      expect((await repo.loadTrackingStates()).single.progress, 8);
      expect(await repo.watchConflicts().first, isEmpty);
    },
  );

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  final auditDatabase = Platform.environment['MIRUSHIN_SYNC_AUDIT_DATABASE'];
  test(
    'existing backlog migration preserves audit history and is idempotent',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'mirushin-backlog-migration-',
      );
      final file = await File(
        auditDatabase!,
      ).copy('${temporary.path}/library.sqlite');
      final db = CanonicalLibraryDatabase(NativeDatabase(file));
      try {
        final repo = CanonicalLibraryRepository(db);
        final before =
            (await db
                    .customSelect(
                      'SELECT count(*) AS n FROM library_operation_records',
                    )
                    .getSingle())
                .read<int>('n');
        final store = CanonicalTrackingSyncStore(repository: repo);
        await store.loadStates();
        expect(await repo.hasMigration('sync.independent.v3'), isTrue);
        expect(
          (await db
                  .customSelect(
                    'SELECT count(*) AS n FROM library_operation_records',
                  )
                  .getSingle())
              .read<int>('n'),
          before,
        );
        final journal = jsonEncode(
          (await repo.loadJournal()).map((job) => job.toJson()).toList(),
        );
        await repo.recoverIndependentSyncBacklog();
        expect(
          jsonEncode(
            (await repo.loadJournal()).map((job) => job.toJson()).toList(),
          ),
          journal,
        );
        expect(
          (await db.customSelect('PRAGMA integrity_check').getSingle())
              .data
              .values
              .single,
          'ok',
        );
      } finally {
        await db.close();
        await temporary.delete(recursive: true);
      }
    },
    skip: auditDatabase == null
        ? 'Set MIRUSHIN_SYNC_AUDIT_DATABASE to test a copied existing backlog.'
        : false,
  );

  for (final source in TrackerSource.values) {
    test(
      '$source is the only inbound source; destinations cannot demote Watching',
      () async {
        final repo = memory();
        await approve(repo, source);
        await ingest(repo, source, [sample(source: source, progress: 0)]);
        final store = CanonicalTrackingSyncStore(
          repository: repo,
          authoritativeSource: source,
        );
        await store.loadStates();
        final before = await repo.database
            .select(repo.database.canonicalLibraryRecords)
            .getSingle();
        final destinations = TrackerSource.values.where(
          (target) => target != source,
        );
        final adapters = <TrackerSource, Adapter>{};
        for (final target in destinations) {
          final remote = sample(source: target, hour: 10, progress: 0).apply(
            UserMediaPatch(
              status: AniListListStatus.planning,
              score: 0,
              notes: 'External destination note',
            ),
            epoch.add(const Duration(hours: 10)),
            providerSource: target,
          );
          final result = await store.reconcileProviderSnapshot(
            source: target,
            accountId: target.name,
            mediaKind: 'anime',
            remote: [
              remote,
              sample(source: target, id: 99),
            ],
            journal: const [],
            propagationTargets: {source},
            completeSnapshot: true,
          );
          expect(result.importedChanges, 0);
          expect(result.requiresAccountApproval, isFalse);
          expect(result.states, hasLength(1));
          expect(result.states.single.status, AniListListStatus.current);
          expect(result.states.single.score, 8.7);
          expect(result.states.single.notes, '');
          expect(await repo.watchConflicts().first, isEmpty);
          adapters[target] = Adapter(target, entries: [remote]);
        }
        await LocalFirstSyncEngine(store: store, adapters: adapters).flush();
        for (final adapter in adapters.values) {
          expect(
            adapter.applied.single.patch.status,
            AniListListStatus.current,
          );
          expect(adapter.entries.single.status, AniListListStatus.current);
        }
        final after = await repo.database
            .select(repo.database.canonicalLibraryRecords)
            .getSingle();
        expect(after.fieldRevisionsJson, before.fieldRevisionsJson);
        expect(after.canonicalStateJson, before.canonicalStateJson);
        expect((await repo.watchActivity().first), hasLength(1));
      },
    );

    test(
      '$source accepts real source edits and propagates to all destinations',
      () async {
        final repo = memory();
        await approve(repo, source);
        final store = CanonicalTrackingSyncStore(
          repository: repo,
          authoritativeSource: source,
        );
        final targets = TrackerSource.values.toSet()..remove(source);
        for (final hour in [0, 2]) {
          await store.reconcileProviderSnapshot(
            source: source,
            accountId: source.name,
            mediaKind: 'anime',
            remote: [sample(source: source, hour: hour, progress: hour + 1)],
            journal: const [],
            propagationTargets: targets,
            propagationAccountIds: {
              for (final target in targets) target: target.name,
            },
            completeSnapshot: true,
          );
        }
        expect((await repo.loadTrackingStates()).single.progress, 3);
        final adapters = {
          for (final target in targets) target: Adapter(target),
        };
        await LocalFirstSyncEngine(store: store, adapters: adapters).flush();
        for (final adapter in adapters.values) {
          expect(adapter.applied.last.patch.progress, 3);
        }
      },
    );

    test(
      '$source unavailable never promotes a destination into a source',
      () async {
        final repo = memory();
        await approve(repo, source);
        await ingest(repo, source, [sample(source: source)]);
        final adapters = {
          for (final target in TrackerSource.values)
            target: Adapter(
              target,
              entries: [
                sample(source: target, hour: 9, progress: 0).apply(
                  UserMediaPatch(status: AniListListStatus.planning),
                  epoch.add(const Duration(hours: 9)),
                  providerSource: target,
                ),
              ],
            ),
        };
        adapters[source]!.failures = 2;
        final sync = await coordinator(
          repo,
          adapters,
          authoritativeSource: source,
        );
        final result = await sync.refreshAllConnectedLibraries();
        expect(result.fromCache, isTrue);
        expect(result.remoteSource, isNull);
        expect(
          (await repo.loadTrackingStates()).single.status,
          AniListListStatus.current,
        );
        for (final target in TrackerSource.values.where(
          (target) => target != source,
        )) {
          expect(
            adapters[target]!.applied.single.patch.status,
            AniListListStatus.current,
          );
        }
        final fallback = await sync.refreshAnimeLibrary(preferred: source);
        expect(fallback.fromCache, isTrue);
        expect(fallback.remoteSource, isNull);
      },
    );

    test(
      '$source newer catalog edit supersedes older queued local fields',
      () async {
        final repo = memory();
        await approve(repo, source);
        await ingest(repo, source, [sample(source: source)]);
        await edit(
          repo,
          UserMediaPatch(progress: 8, notes: 'Local note'),
          1,
          targets: {source},
        );
        final remote = sample(
          source: source,
          progress: 2,
          hour: 2,
          present: ['status', 'progress', 'score'],
        );
        final result = await ingest(repo, source, [
          remote,
        ], targets: TrackerSource.values.toSet()..remove(source));
        expect(result.states.single.progress, 2);
        expect(result.states.single.notes, 'Local note');
        final sourceJob = (await repo.loadJournal())
            .where((job) => job.tracks(source))
            .single;
        expect(sourceJob.patch.fields, {UserMediaField.notes});
        expect(await repo.watchConflicts().first, isEmpty);
        expect(result.journal.last.updatedAt, remote.updatedAt);
      },
    );

    test(
      '$source timestamp-only write echo is not a new catalog edit',
      () async {
        final repo = memory();
        await approve(repo, source);
        await ingest(repo, source, [sample(source: source)]);
        await edit(repo, UserMediaPatch(progress: 6), 1, targets: {source});
        final adapter = Adapter(source);
        await LocalFirstSyncEngine(
          store: CanonicalTrackingSyncStore(repository: repo),
          adapters: {source: adapter},
        ).flush();
        final count = (await repo.watchActivity().first).length;
        await ingest(repo, source, [
          sample(source: source, progress: 6, hour: 5),
        ]);
        expect((await repo.watchActivity().first).length, count);
        final row = await repo.database
            .select(repo.database.canonicalLibraryRecords)
            .getSingle();
        final revision =
            (jsonDecode(row.fieldRevisionsJson) as Map)['progress'] as Map;
        expect(revision['origin'], 'user');
        expect(
          revision['occurredAtMs'],
          epoch.add(const Duration(hours: 1)).millisecondsSinceEpoch,
        );
      },
    );

    test(
      '$source older external edit queues canonical repair without changing edit time',
      () async {
        final repo = memory();
        await approve(repo, source);
        await ingest(repo, source, [sample(source: source)]);
        await edit(repo, UserMediaPatch(progress: 8), 3);
        final count = (await repo.watchActivity().first).length;
        await ingest(repo, source, [
          sample(source: source, progress: 5, hour: 2),
        ]);
        expect((await repo.loadTrackingStates()).single.progress, 8);
        expect((await repo.loadJournal()).single.patch.progress, 8);
        expect((await repo.watchActivity().first).length, count);
        final adapter = Adapter(source);
        await LocalFirstSyncEngine(
          store: CanonicalTrackingSyncStore(repository: repo),
          adapters: {source: adapter},
        ).flush();
        expect(adapter.applied.single.patch.progress, 8);
      },
    );

    test(
      '$source unrelated write echo cannot reopen Completed or clear a reviewed date',
      () async {
        final repo = memory();
        await approve(repo, source);
        final initial = sample(source: source).apply(
          UserMediaPatch(completedAt: epoch, notes: 'Original note'),
          epoch,
          providerSource: source,
        );
        await ingest(repo, source, [initial]);
        final finish = epoch.add(const Duration(days: 1));
        await edit(
          repo,
          UserMediaPatch(
            status: AniListListStatus.completed,
            progress: 6,
            completedAt: finish,
            notes: 'Local note',
          ),
          1,
        );
        final disputed = sample(source: source, hour: 1);
        await ingest(repo, source, [disputed]);
        expect(
          (await repo.watchConflicts().first).map((c) => c.fieldName),
          unorderedEquals([
            'notes',
            if (source != TrackerSource.shikimori) 'completedAt',
          ]),
        );
        await edit(repo, UserMediaPatch(score: 8), 2, targets: {source});
        final adapter = Adapter(source, entries: [disputed]);
        await LocalFirstSyncEngine(
          store: CanonicalTrackingSyncStore(repository: repo),
          adapters: {source: adapter},
        ).flush();
        final echo = sample(source: source, hour: 5).apply(
          UserMediaPatch(score: 8),
          epoch.add(const Duration(hours: 5)),
          providerSource: source,
        );
        await ingest(repo, source, [echo]);
        final saved = (await repo.loadTrackingStates()).single;
        expect(saved.status, AniListListStatus.completed);
        expect(saved.progress, 6);
        expect(saved.completedAt, finish);
        expect(saved.notes, 'Local note');
        final review = (await repo.watchConflicts().first).singleWhere(
          (c) => c.fieldName == 'notes',
        );
        expect(
          (review.incomingValue as Map)['editAt'],
          epoch.add(const Duration(hours: 1)).toIso8601String(),
        );
        // A 2.9.15 backlog already has entry-wide echo dates, but no per-field
        // timestamps. Its pending proposal is still valid evidence of the date.
        for (final row
            in await repo.database
                .select(repo.database.providerSnapshotRecords)
                .get()) {
          if (row.provider != source.name || row.accountId != source.name) {
            continue;
          }
          final json = jsonDecode(row.normalizedJson) as Map<String, dynamic>;
          ((json['providerStates'] as Map)[source.name]['data'] as Map).remove(
            'fieldEditTimesMs',
          );
          await (repo.database.update(
            repo.database.providerSnapshotRecords,
          )..where((table) => table.snapshotId.equals(row.snapshotId))).write(
            ProviderSnapshotRecordsCompanion(
              normalizedJson: Value(jsonEncode(json)),
            ),
          );
        }
        await ingest(repo, source, [
          echo.apply(
            UserMediaPatch(score: 8),
            epoch.add(const Duration(hours: 6)),
            providerSource: source,
          ),
        ]);
        expect(
          (await repo.loadTrackingStates()).single.status,
          AniListListStatus.completed,
        );
        expect((await repo.loadTrackingStates()).single.completedAt, finish);
        expect((await repo.loadTrackingStates()).single.notes, 'Local note');
        // A genuine later status change still wins; it is not blanket protection.
        await ingest(repo, source, [
          echo.apply(
            UserMediaPatch(status: AniListListStatus.planning),
            epoch.add(const Duration(hours: 7)),
            providerSource: source,
          ),
        ]);
        expect(
          (await repo.loadTrackingStates()).single.status,
          AniListListStatus.planning,
        );
        expect((await repo.loadTrackingStates()).single.completedAt, finish);
      },
    );

    test(
      '$source canonical repair reuses a confirmed account delivery',
      () async {
        final repo = memory();
        await approve(repo, source);
        await ingest(repo, source, [sample(source: source)]);
        await edit(repo, UserMediaPatch(progress: 8), 3, targets: {source});
        final adapter = Adapter(source);
        final engine = LocalFirstSyncEngine(
          store: CanonicalTrackingSyncStore(repository: repo),
          adapters: {source: adapter},
        );
        await engine.flush();
        final original =
            (await repo.database
                    .select(repo.database.outboxDeliveryRecords)
                    .get())
                .where((row) => row.target == source.name)
                .single;
        expect(original.state, 'confirmed');
        await ingest(repo, source, [
          sample(source: source, progress: 5, hour: 2),
        ]);
        await ingest(repo, source, [
          sample(source: source, progress: 5, hour: 2),
        ]);
        final deliveries =
            (await repo.database
                    .select(repo.database.outboxDeliveryRecords)
                    .get())
                .where((row) => row.target == source.name)
                .toList();
        expect(deliveries, hasLength(1));
        expect(deliveries.single.deliveryId, original.deliveryId);
        expect(deliveries.single.state, 'pending');
        await repo.applyRemoteDeliveryLedger({
          original.deliveryId: {
            'state': 'confirmed',
            'accountId': source.name,
            'confirmedAt': epoch.toIso8601String(),
          },
        });
        expect((await repo.loadJournal()).single.tracks(source), isTrue);
        await engine.flush();
        expect(adapter.applied, hasLength(2));
        expect((await repo.loadTrackingStates()).single.progress, 8);
      },
    );

    test(
      '$source account binding and Drive confirmation tolerate an old unbound alias',
      () async {
        final repo = memory();
        await approve(repo, source);
        await ingest(repo, source, [sample(source: source)]);
        await edit(repo, UserMediaPatch(progress: 8), 3, targets: {source});
        final original =
            (await repo.database
                    .select(repo.database.outboxDeliveryRecords)
                    .get())
                .singleWhere((row) => row.target == source.name);
        await repo.database
            .into(repo.database.outboxDeliveryRecords)
            .insert(
              OutboxDeliveryRecordsCompanion.insert(
                deliveryId: 'old-unbound-alias',
                operationId: original.operationId,
                target: source.name,
                state: 'pending',
              ),
            );
        await repo.database
            .into(repo.database.outboxDeliveryRecords)
            .insert(
              OutboxDeliveryRecordsCompanion.insert(
                deliveryId: 'other-account',
                operationId: original.operationId,
                target: source.name,
                accountId: const Value('other-account'),
                state: 'pending',
              ),
            );
        await repo.updateTrackerDelivery(
          operationId: original.operationId,
          identity: (await repo.loadTrackingStates()).single.identity,
          target: source,
          accountId: source.name,
          state: 'sending',
        );
        var rows = await repo.database
            .select(repo.database.outboxDeliveryRecords)
            .get();
        expect(
          rows
              .singleWhere((row) => row.deliveryId == original.deliveryId)
              .attempts,
          1,
        );
        expect(
          rows
              .singleWhere((row) => row.deliveryId == 'old-unbound-alias')
              .state,
          'superseded',
        );
        final ledger = {
          'old-unbound-alias': {'state': 'confirmed', 'accountId': source.name},
        };
        await repo.applyRemoteDeliveryLedger(ledger);
        await repo.applyRemoteDeliveryLedger(ledger);
        rows = await repo.database
            .select(repo.database.outboxDeliveryRecords)
            .get();
        expect(
          rows
              .singleWhere((row) => row.deliveryId == original.deliveryId)
              .state,
          'confirmed',
        );
        expect(
          rows
              .singleWhere((row) => row.deliveryId == 'old-unbound-alias')
              .accountId,
          isNull,
        );
        expect(
          rows.singleWhere((row) => row.deliveryId == 'other-account').state,
          'pending',
        );
        expect(await repo.loadJournal(), isEmpty);
      },
    );
  }

  test(
    'local SQLite failure does not mark a healthy catalog as unavailable',
    () async {
      final repo = memory();
      final adapter = Adapter(TrackerSource.mal)
        ..failures = 1
        ..failure = SqliteException(
          extendedResultCode: 2067,
          message: 'local constraint',
        );
      final store = CanonicalTrackingSyncStore(repository: repo);
      await LocalFirstSyncEngine(
        store: store,
        adapters: {TrackerSource.mal: adapter},
      ).refreshAllProviderSnapshots(providerOrder: [TrackerSource.mal]);
      expect((await store.loadHealth())[TrackerSource.mal]?.lastError, isNull);
      expect(
        (await store.loadHealth())[TrackerSource.mal]?.consecutiveFailures ?? 0,
        0,
      );
    },
  );

  test(
    'newer explicit date clear imports; absent field preserves local date',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.anilist);
      await ingest(repo, TrackerSource.anilist, [
        sample().apply(
          UserMediaPatch(completedAt: epoch),
          epoch,
          providerSource: TrackerSource.anilist,
        ),
      ]);
      final localDate = epoch.add(const Duration(days: 1));
      await edit(repo, UserMediaPatch(completedAt: localDate), 1);
      await ingest(repo, TrackerSource.anilist, [
        sample(hour: 2, present: ['progress']),
      ]);
      expect((await repo.loadTrackingStates()).single.completedAt, localDate);
      await ingest(repo, TrackerSource.anilist, [
        sample(hour: 3, present: ['progress', 'completedAt']),
      ]);
      expect((await repo.loadTrackingStates()).single.completedAt, isNull);
    },
  );

  test(
    'switching source corrects former catalog imports but preserves genuine local edits',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.anilist);
      await ingest(repo, TrackerSource.anilist, [sample()]);
      await approve(repo, TrackerSource.mal);
      await ingest(
        repo,
        TrackerSource.mal,
        [
          sample(source: TrackerSource.mal, hour: 5).apply(
            UserMediaPatch(status: AniListListStatus.planning),
            epoch.add(const Duration(hours: 5)),
            providerSource: TrackerSource.mal,
          ),
        ],
        targets: {TrackerSource.anilist},
      );
      expect(
        (await repo.loadTrackingStates()).single.status,
        AniListListStatus.planning,
      );
      await edit(repo, UserMediaPatch(notes: 'Keep my local edit'), 6);
      final store = CanonicalTrackingSyncStore(
        repository: repo,
        authoritativeSource: TrackerSource.anilist,
      );
      await store.loadStates();
      expect(
        (await store.loadJournal()).any(
          (job) => job.tracks(TrackerSource.anilist),
        ),
        isFalse,
      );
      await store.reconcileProviderSnapshot(
        source: TrackerSource.anilist,
        accountId: 'anilist',
        mediaKind: 'anime',
        remote: [sample()],
        journal: const [],
        propagationTargets: const {TrackerSource.mal},
        completeSnapshot: true,
      );
      final saved = (await repo.loadTrackingStates()).single;
      expect(saved.status, AniListListStatus.current);
      expect(saved.notes, 'Keep my local edit');
      final next = CanonicalTrackingSyncStore(
        repository: repo,
        authoritativeSource: TrackerSource.mal,
      );
      await next.reconcileProviderSnapshot(
        source: TrackerSource.mal,
        accountId: 'mal',
        mediaKind: 'anime',
        remote: [
          sample(source: TrackerSource.mal, hour: 5).apply(
            UserMediaPatch(status: AniListListStatus.planning),
            epoch.add(const Duration(hours: 5)),
            providerSource: TrackerSource.mal,
          ),
        ],
        journal: const [],
        propagationTargets: const {},
        completeSnapshot: true,
      );
      expect(
        (await repo.loadTrackingStates()).single.status,
        AniListListStatus.planning,
      );
      expect(
        (await repo.loadTrackingStates()).single.notes,
        'Keep my local edit',
      );
    },
  );

  test(
    'outgoing mirror repairs are idempotent and recover after a lost journal without editing clocks',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.anilist);
      await ingest(repo, TrackerSource.anilist, [sample()]);
      final store = CanonicalTrackingSyncStore(
        repository: repo,
        authoritativeSource: TrackerSource.anilist,
      );
      await store.loadStates();
      final before = await repo.database
          .select(repo.database.canonicalLibraryRecords)
          .getSingle();
      for (var pass = 0; pass < 2; pass++) {
        await store.reconcileProviderSnapshot(
          source: TrackerSource.mal,
          accountId: 'mal',
          mediaKind: 'anime',
          remote: const [],
          journal: const [],
          propagationTargets: const {},
          completeSnapshot: true,
        );
      }
      expect(await repo.loadJournal(), hasLength(1));
      final pending = (await repo.loadJournal()).single;
      await repo.saveJournal([]);
      await repo.database.customStatement(
        "DELETE FROM sync_cursor_records WHERE scope = 'migration:sync.independent.v3'",
      );
      await repo.recoverIndependentSyncBacklog();
      expect(
        (await repo.loadJournal()).single.operationId,
        pending.operationId,
      );
      final adapter = Adapter(TrackerSource.mal, entries: []);
      await LocalFirstSyncEngine(
        store: store,
        adapters: {TrackerSource.mal: adapter},
      ).flush();
      expect(adapter.entries.single.status, AniListListStatus.current);
      expect(await repo.loadJournal(), isEmpty);
      final after = await repo.database
          .select(repo.database.canonicalLibraryRecords)
          .getSingle();
      expect(after.fieldRevisionsJson, before.fieldRevisionsJson);
      expect(after.updatedAtMs, before.updatedAtMs);
      final drive = await repo.buildPendingDriveSegment();
      expect(
        drive!.operations.any(
          (operation) => operation['operationId'] == pending.operationId,
        ),
        isFalse,
      );
      expect(
        (await repo.buildDriveSnapshot()).operations.any(
          (operation) => operation['operationId'] == pending.operationId,
        ),
        isFalse,
      );
    },
  );

  test(
    'mirror transport timestamps cannot suppress a selected-source edit to legacy data',
    () async {
      final repo = memory();
      await repo.saveTrackingStates([sample()]);
      await approve(repo, TrackerSource.anilist);
      final store = CanonicalTrackingSyncStore(
        repository: repo,
        authoritativeSource: TrackerSource.anilist,
      );
      await store.reconcileProviderSnapshot(
        source: TrackerSource.mal,
        accountId: 'mal',
        mediaKind: 'anime',
        remote: [sample(source: TrackerSource.mal, progress: 0)],
        journal: const [],
        propagationTargets: const {},
        completeSnapshot: true,
      );
      expect((await repo.loadJournal()).single.patch.progress, 3);
      await store.reconcileProviderSnapshot(
        source: TrackerSource.anilist,
        accountId: 'anilist',
        mediaKind: 'anime',
        remote: [sample(hour: 3, progress: 8)],
        journal: const [],
        propagationTargets: const {TrackerSource.mal},
        propagationAccountIds: const {TrackerSource.mal: 'mal'},
        completeSnapshot: true,
      );
      expect((await repo.loadTrackingStates()).single.progress, 8);
      final adapter = Adapter(
        TrackerSource.mal,
        entries: [sample(source: TrackerSource.mal, progress: 0)],
      );
      await LocalFirstSyncEngine(
        store: store,
        adapters: {TrackerSource.mal: adapter},
      ).flush();
      expect(adapter.applied.single.patch.progress, 8);
    },
  );

  test(
    'source selection retires destination conflicts without changing their local values',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.mal);
      await ingest(repo, TrackerSource.mal, [
        sample(source: TrackerSource.mal),
      ]);
      await edit(repo, UserMediaPatch(progress: 8), 1);
      await ingest(repo, TrackerSource.mal, [
        sample(source: TrackerSource.mal, hour: 1, progress: 5),
      ]);
      expect(await repo.watchConflicts().first, hasLength(1));
      final store = CanonicalTrackingSyncStore(
        repository: repo,
        authoritativeSource: TrackerSource.anilist,
      );
      await store.loadStates();
      expect(await repo.watchConflicts().first, isEmpty);
      expect((await repo.loadTrackingStates()).single.progress, 8);
      await store.reconcileProviderSnapshot(
        source: TrackerSource.mal,
        accountId: 'mal',
        mediaKind: 'anime',
        remote: [sample(source: TrackerSource.mal, hour: 9, progress: 2)],
        journal: const [],
        propagationTargets: const {},
        completeSnapshot: true,
      );
      expect(await repo.watchConflicts().first, isEmpty);
      expect((await repo.loadTrackingStates()).single.progress, 8);
      expect(
        (await repo.loadJournal())
            .where((job) => job.tracks(TrackerSource.mal))
            .single
            .patch
            .progress,
        8,
      );
    },
  );

  test(
    'outgoing sync does not clear unknown catalog-specific fields',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.mal);
      await ingest(repo, TrackerSource.mal, [
        sample(source: TrackerSource.mal),
      ]);
      final store = CanonicalTrackingSyncStore(
        repository: repo,
        authoritativeSource: TrackerSource.mal,
      );
      final remote = sample(progress: 0).apply(
        UserMediaPatch(
          private: true,
          priority: 5,
          customLists: {'Personal': true},
          advancedScores: {'Story': 9},
        ),
        epoch,
        providerSource: TrackerSource.anilist,
      );
      await store.reconcileProviderSnapshot(
        source: TrackerSource.anilist,
        accountId: 'anilist',
        mediaKind: 'anime',
        remote: [remote],
        journal: const [],
        propagationTargets: const {},
        completeSnapshot: true,
      );
      final adapter = Adapter(TrackerSource.anilist, entries: [remote]);
      await LocalFirstSyncEngine(
        store: store,
        adapters: {TrackerSource.anilist: adapter},
      ).flush();
      expect(adapter.applied.single.patch.fields, {UserMediaField.progress});
      expect(
        adapter
            .entries
            .single
            .providerStates[TrackerSource.anilist]!
            .data['private'],
        isTrue,
      );
      expect(
        adapter
            .entries
            .single
            .providerStates[TrackerSource.anilist]!
            .data['customLists'],
        {'Personal': true},
      );
    },
  );

  test(
    'destination removals do not delete local manga and local deletion is mirrored exactly',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.anilist);
      final manga = sample(kind: 'manga');
      await repo.reconcileProviderSnapshot(
        source: TrackerSource.anilist,
        accountId: 'anilist',
        mediaKind: 'manga',
        remote: [manga],
        journal: const [],
        propagationTargets: const {},
        completeSnapshot: true,
      );
      final store = CanonicalTrackingSyncStore(
        repository: repo,
        authoritativeSource: TrackerSource.anilist,
      );
      await store.reconcileProviderSnapshot(
        source: TrackerSource.mal,
        accountId: 'mal',
        mediaKind: 'manga',
        remote: const [],
        journal: const [],
        propagationTargets: const {},
        completeSnapshot: true,
      );
      expect(
        (await repo.loadTrackingStates()).single.identity.mediaKind,
        'manga',
      );
      expect((await repo.loadJournal()).single.patch.progressVolumes, 0);
      await repo.saveJournal([]);
      await edit(repo, UserMediaPatch(delete: true), 5);
      await store.reconcileProviderSnapshot(
        source: TrackerSource.mal,
        accountId: 'mal',
        mediaKind: 'manga',
        remote: [sample(source: TrackerSource.mal, kind: 'manga', hour: 10)],
        journal: const [],
        propagationTargets: const {},
        completeSnapshot: true,
      );
      expect(await repo.loadTrackingStates(), isEmpty);
      expect(
        (await repo.loadJournal())
            .where((job) => job.tracks(TrackerSource.mal))
            .single
            .patch
            .delete,
        isTrue,
      );
    },
  );

  test(
    'partial list cannot delete entries or advance observed snapshots',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.anilist);
      await ingest(repo, TrackerSource.anilist, [sample()]);
      await ingest(repo, TrackerSource.anilist, [], complete: false);
      expect(await repo.loadTrackingStates(), hasLength(1));
      expect(await repo.watchConflicts().first, isEmpty);
    },
  );

  test('catalog fetch does not invent a finish date for Completed', () async {
    final repo = memory();
    await approve(repo, TrackerSource.anilist);
    await ingest(repo, TrackerSource.anilist, [
      sample().apply(
        UserMediaPatch(status: AniListListStatus.completed),
        epoch,
        providerSource: TrackerSource.anilist,
      ),
    ]);
    expect((await repo.loadTrackingStates()).single.completedAt, isNull);
  });

  test('stale provider membership cannot undo a newer deletion', () async {
    final repo = memory();
    await approve(repo, TrackerSource.anilist);
    await ingest(repo, TrackerSource.anilist, [sample()]);
    await edit(repo, UserMediaPatch(delete: true), 3);
    await ingest(repo, TrackerSource.anilist, [sample(hour: 2)]);
    expect(await repo.loadTrackingStates(), isEmpty);
  });

  test(
    'large dated changes import automatically without batch quarantine',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.anilist);
      await ingest(repo, TrackerSource.anilist, [
        for (int id = 1; id <= 40; id++) sample(id: id, progress: 10),
      ]);
      final result = await ingest(repo, TrackerSource.anilist, [
        for (int id = 1; id <= 40; id++) sample(id: id, progress: 2, hour: 2),
      ]);
      expect(result.importedChanges, 40);
      expect(result.quarantined, isFalse);
      expect(result.states.every((state) => state.progress == 2), isTrue);
      expect(await repo.watchConflicts().first, isEmpty);
    },
  );

  test(
    'explicit null clears reset defaults without clearing absent fields',
    () {
      final original = sample().apply(
        UserMediaPatch(
          notes: 'Keep until explicitly cleared',
          repeat: 2,
          progressVolumes: 4,
          priority: 8,
          private: true,
          hiddenFromStatusLists: true,
          customLists: {'A': true},
          advancedScores: {'Story': 8},
          malPriority: 2,
          malRewatchValue: 4,
          malTags: ['A'],
        ),
        epoch,
      );
      final clear = UserMediaPatch(
        fields: {
          UserMediaField.progress,
          UserMediaField.progressVolumes,
          UserMediaField.notes,
          UserMediaField.repeat,
          UserMediaField.priority,
          UserMediaField.private,
          UserMediaField.hiddenFromStatusLists,
          UserMediaField.customLists,
          UserMediaField.advancedScores,
          UserMediaField.malPriority,
          UserMediaField.malRewatchValue,
          UserMediaField.malTags,
        },
      );
      final cleared = original.apply(clear, epoch);
      expect(cleared.progress, 0);
      expect(cleared.progressVolumes, 0);
      expect(cleared.notes, '');
      expect(cleared.repeat, 0);
      expect(cleared.score, original.score);
      expect(cleared.startedAt, original.startedAt);
      for (final source in TrackerSource.values) {
        expect(providerConfirmsPatch(clear, cleared, source), isTrue);
      }
      expect(
        providerResponseConfirmsPatch(
          {
            'progress': 0,
            'notes': '',
            'repeat': 0,
            'priority': 0,
            'private': false,
            'hiddenFromStatusLists': false,
            'customLists': <String, bool>{},
            'advancedScores': <String, double>{},
          },
          clear,
          TrackerSource.anilist,
          'anime',
        ),
        isTrue,
      );
      expect(
        providerResponseConfirmsPatch(
          {
            'num_episodes_watched': 0,
            'comments': '',
            'num_times_rewatched': 0,
            'priority': 0,
            'rewatch_value': 0,
            'tags': <String>[],
          },
          clear,
          TrackerSource.mal,
          'anime',
        ),
        isTrue,
      );
    },
  );

  test(
    'first observed notes do not conflict with defaults or another field edit',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.mal);
      await ingest(repo, TrackerSource.mal, [
        sample(
          source: TrackerSource.mal,
          present: ['progress', 'score', 'startedAt'],
        ),
      ]);
      await edit(repo, UserMediaPatch(progress: 4), 1);
      await ingest(repo, TrackerSource.mal, [
        sample(source: TrackerSource.mal).apply(
          UserMediaPatch(notes: 'Previously absent catalog note'),
          epoch,
          providerSource: TrackerSource.mal,
        ),
      ]);
      final state = (await repo.loadTrackingStates()).single;
      expect(state.notes, 'Previously absent catalog note');
      expect(state.progress, 4);
      expect(state.updatedAt, epoch.add(const Duration(hours: 1)));
      expect(await repo.watchConflicts().first, isEmpty);
    },
  );

  test('queued notes cannot overwrite an unseen newer catalog note', () async {
    final repo = memory();
    await approve(repo, TrackerSource.mal);
    await ingest(repo, TrackerSource.mal, [
      sample(
        source: TrackerSource.mal,
        present: ['progress', 'score', 'startedAt'],
      ),
    ]);
    await edit(
      repo,
      UserMediaPatch(notes: 'Older local note'),
      1,
      targets: {TrackerSource.mal},
    );
    final adapter = Adapter(TrackerSource.mal);
    final engine = LocalFirstSyncEngine(
      store: CanonicalTrackingSyncStore(repository: repo),
      adapters: {TrackerSource.mal: adapter},
    );
    expect(
      await repo.unobservedDeliveryFields(
        (await repo.loadJournal()).single,
        TrackerSource.mal,
        TrackerSource.mal.name,
      ),
      contains(UserMediaField.notes),
      reason:
          (await repo.database
                  .select(repo.database.providerSnapshotRecords)
                  .get())
              .map(
                (row) =>
                    '${row.localId} ${row.accountId} ${row.normalizedJson}',
              )
              .join('\n'),
    );
    await engine.flush();
    expect(adapter.applied, isEmpty);
    expect((await repo.loadJournal()).single.patch.notes, 'Older local note');
    final remote = sample(source: TrackerSource.mal, hour: 3).apply(
      UserMediaPatch(notes: 'Newer catalog note'),
      epoch.add(const Duration(hours: 3)),
      providerSource: TrackerSource.mal,
    );
    await ingest(repo, TrackerSource.mal, [remote]);
    await engine.flush();
    expect(
      (await repo.loadTrackingStates()).single.notes,
      'Newer catalog note',
    );
    expect(adapter.applied, isEmpty);
    expect(
      await repo.loadJournal(),
      isEmpty,
      reason: jsonEncode(
        (await repo.loadJournal()).map((job) => job.toJson()).toList(),
      ),
    );
  });

  test(
    'partial snapshots keep past field observations without making them fresh',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.mal);
      UserMediaState remote(int hour) =>
          sample(source: TrackerSource.mal, hour: hour).apply(
            UserMediaPatch(notes: 'Observed catalog note'),
            epoch.add(Duration(hours: hour)),
            providerSource: TrackerSource.mal,
          );
      await ingest(repo, TrackerSource.mal, [remote(0)]);
      await edit(
        repo,
        UserMediaPatch(notes: 'Genuine local edit'),
        1,
        targets: {TrackerSource.mal},
      );
      await ingest(repo, TrackerSource.mal, [
        sample(source: TrackerSource.mal, hour: 2, present: ['progress']),
      ]);
      final adapter = Adapter(TrackerSource.mal);
      final engine = LocalFirstSyncEngine(
        store: CanonicalTrackingSyncStore(repository: repo),
        adapters: {TrackerSource.mal: adapter},
      );
      await engine.flush();
      expect(adapter.applied, isEmpty);
      await ingest(repo, TrackerSource.mal, [remote(2)]);
      expect(
        (await repo.loadTrackingStates()).single.notes,
        'Genuine local edit',
        reason:
            'Unchanged notes must not acquire another field’s newer timestamp.',
      );
      await engine.flush();
      expect(adapter.applied.single.patch.notes, 'Genuine local edit');
      expect(
        await repo.loadJournal(),
        isEmpty,
        reason: jsonEncode(
          (await repo.loadJournal()).map((job) => job.toJson()).toList(),
        ),
      );
    },
  );

  test('confirmation verifies every supported field and calendar dates', () {
    final patch = UserMediaPatch(
      progress: 4,
      repeat: 2,
      priority: 8,
      completedAt: DateTime.utc(2026, 10, 1),
      notes: 'abc',
      private: true,
      advancedScores: {'Story': 8},
      customLists: {'A': true},
    );
    final desired = sample().apply(
      patch,
      epoch,
      providerSource: TrackerSource.anilist,
    );
    expect(
      providerConfirmsPatch(patch, desired, TrackerSource.anilist),
      isTrue,
    );
    for (final bad in [
      UserMediaPatch(repeat: 1),
      UserMediaPatch(priority: 0),
      UserMediaPatch(completedAt: null, fields: {UserMediaField.completedAt}),
      UserMediaPatch(notes: ''),
      UserMediaPatch(private: false),
      UserMediaPatch(advancedScores: {'Story': 1}),
      UserMediaPatch(customLists: {}),
    ]) {
      expect(
        providerConfirmsPatch(
          patch,
          desired.apply(bad, epoch, providerSource: TrackerSource.anilist),
          TrackerSource.anilist,
        ),
        isFalse,
      );
    }
  });

  test(
    'rounded scores confirm without rewriting precision and unsupported volumes stay local',
    () {
      expect(
        providerConfirmsPatch(
          UserMediaPatch(score: 8.7),
          sample(
            source: TrackerSource.mal,
          ).apply(UserMediaPatch(score: 9), epoch),
          TrackerSource.mal,
        ),
        isTrue,
      );
      expect(
        providerEntryFields(TrackerSource.mal),
        isNot(contains(UserMediaField.progressVolumes)),
      );
      expect(
        providerEntryFields(TrackerSource.mal, mediaKind: 'manga'),
        contains(UserMediaField.progressVolumes),
      );
      expect(
        providerResponseConfirmsPatch(
          {'status': 'CURRENT', 'progress': 4},
          UserMediaPatch(progress: 4, notes: 'x'),
          TrackerSource.anilist,
          'anime',
        ),
        isFalse,
      );
    },
  );

  test('many ambiguous confirmations share one list readback', () async {
    final repo = memory();
    final store = CanonicalTrackingSyncStore(repository: repo);
    await store.loadStates();
    final entries = [for (int id = 1; id <= 30; id++) sample(id: id)];
    await repo.saveTrackingStates(entries);
    await repo.saveJournal([
      for (final entry in entries)
        SyncJournalEntry(
          operationId: 'legacy-${entry.identity.localId}',
          identity: entry.identity,
          patch: UserMediaPatch(progress: 3),
          pendingTargets: const {},
          awaitingRemoteTargets: {TrackerSource.anilist},
          createdAt: epoch,
          updatedAt: epoch,
        ),
    ]);
    final adapter = Adapter(TrackerSource.anilist, entries: entries);
    await LocalFirstSyncEngine(
      store: store,
      adapters: {TrackerSource.anilist: adapter},
    ).flush();
    expect(adapter.fetches, 1);
    expect(await repo.loadJournal(), isEmpty);
    expect(adapter.applied, isEmpty);
  });

  test(
    'successful normalized mutation acknowledgment needs no list readback',
    () async {
      final repo = memory();
      await repo.saveTrackingStates([sample()]);
      await edit(
        repo,
        UserMediaPatch(progress: 7),
        1,
        targets: {TrackerSource.anilist},
      );
      final adapter = Adapter(TrackerSource.anilist);
      await LocalFirstSyncEngine(
        store: CanonicalTrackingSyncStore(repository: repo),
        adapters: {TrackerSource.anilist: adapter},
      ).flush();
      expect(adapter.fetches, 0);
      expect(await repo.loadJournal(), isEmpty);
      expect(
        (await repo.watchActivity().first).first.deliveryStates['anilist'],
        'confirmed',
      );
    },
  );

  test(
    'stalled provider cannot block local saves or another provider delivery',
    () async {
      final repo = memory();
      for (final source in [TrackerSource.anilist, TrackerSource.mal]) {
        await approve(repo, source);
      }
      await repo.saveTrackingStates([sample()]);
      final slow = Adapter(TrackerSource.anilist)..gate = Completer<void>();
      final fast = Adapter(TrackerSource.mal);
      final sync = await coordinator(repo, {
        TrackerSource.anilist: slow,
        TrackerSource.mal: fast,
      });
      await edit(
        repo,
        UserMediaPatch(progress: 7),
        1,
        targets: {TrackerSource.anilist, TrackerSource.mal},
      );
      final running = sync.flushPending();
      try {
        await slow.entered.future.timeout(const Duration(seconds: 2));
        await fast.delivered.future.timeout(const Duration(seconds: 2));
        expect(slow.applied, isEmpty);
        await sync
            .pushEntryEdit(
              externalIds: const {'anilist': '10', 'mal': '110'},
              progress: 8,
              targets: {},
            )
            .timeout(const Duration(seconds: 2));
        expect((await repo.loadTrackingStates()).single.progress, 8);
      } finally {
        slow.gate!.complete();
        await running;
      }
    },
  );

  test(
    'stalled anime catalog cannot block another catalog manga refresh',
    () async {
      final repo = memory();
      for (final source in [TrackerSource.anilist, TrackerSource.mal]) {
        await approve(repo, source);
      }
      await repo.saveTrackingStates([sample()]);
      final slow = Adapter(TrackerSource.anilist)..gate = Completer<void>();
      final fast = Adapter(TrackerSource.mal);
      final sync = await coordinator(repo, {
        TrackerSource.anilist: slow,
        TrackerSource.mal: fast,
      });
      final running = Future.wait([
        sync.refreshAllConnectedLibraries(),
        sync.refreshAllConnectedLibraries(mediaKind: 'manga'),
      ]);
      try {
        await slow.entered.future.timeout(const Duration(seconds: 2));
        await fast.mangaEntered.future.timeout(const Duration(seconds: 2));
        expect(slow.mangaEntered.isCompleted, isFalse);
      } finally {
        slow.gate!.complete();
        await running;
      }
    },
  );

  test(
    'provider outage retries and catches up automatically without another edit',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.mal);
      await repo.saveTrackingStates([sample()]);
      await edit(
        repo,
        UserMediaPatch(progress: 7),
        1,
        targets: {TrackerSource.mal},
      );
      final adapter = Adapter(TrackerSource.mal)..failures = 1;
      final sync = await coordinator(repo, {TrackerSource.mal: adapter});
      await sync.flushPending();
      final health = (await CanonicalTrackingSyncStore(
        repository: repo,
      ).loadHealth())[TrackerSource.mal]!;
      expect(health.nextRetryAt, isNotNull);
      await adapter.delivered.future.timeout(const Duration(seconds: 8));
      // The acknowledgment can settle immediately after the adapter returns.
      await sync.flushPending();
      expect(await repo.loadJournal(), isEmpty);
      expect(adapter.applied.single.patch.progress, 7);
      expect(adapter.fetches, 2);
    },
  );

  test(
    'coalescing keeps audit history and delivers only latest desired state',
    () async {
      final repo = memory();
      await repo.saveTrackingStates([sample()]);
      await edit(
        repo,
        UserMediaPatch(progress: 4),
        1,
        targets: {TrackerSource.anilist},
      );
      await edit(
        repo,
        UserMediaPatch(notes: 'Latest note'),
        2,
        targets: {TrackerSource.anilist},
      );
      await edit(
        repo,
        UserMediaPatch(progress: 6),
        3,
        targets: {TrackerSource.anilist},
      );
      final adapter = Adapter(TrackerSource.anilist);
      await LocalFirstSyncEngine(
        store: CanonicalTrackingSyncStore(repository: repo),
        adapters: {TrackerSource.anilist: adapter},
      ).flush();
      expect(adapter.applied, hasLength(1));
      expect(adapter.applied.single.patch.progress, 6);
      expect(adapter.applied.single.patch.notes, 'Latest note');
      expect(await repo.watchActivity().first, hasLength(3));
    },
  );

  test(
    'orphan outbox migration restores only current fields and is idempotent',
    () async {
      final repo = memory();
      await repo.saveTrackingStates([sample()]);
      await edit(
        repo,
        UserMediaPatch(progress: 4),
        1,
        targets: {TrackerSource.anilist},
      );
      await edit(
        repo,
        UserMediaPatch(progress: 8, notes: 'keep'),
        2,
        targets: {TrackerSource.anilist},
      );
      await repo.saveJournal([]);
      await repo.database.customStatement(
        "DELETE FROM sync_cursor_records WHERE scope = 'migration:sync.independent.v3'",
      );
      await repo.recoverIndependentSyncBacklog();
      final jobs = await repo.loadJournal();
      expect(jobs, hasLength(1));
      expect(jobs.single.patch.progress, 8);
      expect(jobs.single.readbackBeforeWrite, isTrue);
      await repo.recoverIndependentSyncBacklog();
      expect(await repo.loadJournal(), hasLength(1));
      final history = await repo.watchActivity().first;
      expect(history.last.deliveryStates['anilist'], 'superseded');
    },
  );

  test(
    'no-op dates and zero advanced categories do not add jobs or change edit timestamps',
    () async {
      final repo = memory();
      await repo.saveTrackingStates([sample()]);
      await edit(
        repo,
        UserMediaPatch(advancedScores: {'Story': 0}),
        1,
        targets: {TrackerSource.anilist},
      );
      expect(await repo.loadJournal(), isEmpty);
      expect(await repo.watchActivity().first, isEmpty);
      expect((await repo.loadTrackingStates()).single.updatedAt, epoch);
    },
  );

  for (final remoteWins in [true, false]) {
    test(
      'independent Drive edits choose actual newest time (remote wins: $remoteWins)',
      () async {
        final a = memory(), b = memory();
        await a.saveTrackingStates([sample()]);
        await b.applyDriveSnapshot(await a.buildDriveSnapshot());
        await edit(a, UserMediaPatch(progress: 4), remoteWins ? 3 : 1);
        await edit(b, UserMediaPatch(progress: 7), 2);
        await b.applyDriveSegment(
          (await a.buildPendingDriveSegment())!,
          trackerTargets: const {},
        );
        expect(
          (await b.loadTrackingStates()).single.progress,
          remoteWins ? 4 : 7,
        );
        expect(await b.watchConflicts().first, isEmpty);
      },
    );
  }

  test(
    'undated proposal survives snapshot storage, deduplicates, and resolves on newer evidence',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.anilist);
      await ingest(repo, TrackerSource.anilist, [sample()]);
      await edit(repo, UserMediaPatch(progress: 8), 1);
      final unknown = UserMediaState.fromJson({
        ...sample(progress: 5).toJson(),
        'updatedAt': DateTime.fromMillisecondsSinceEpoch(
          0,
          isUtc: true,
        ).toIso8601String(),
        'providerStates': {
          'anilist': {
            'provider': 'anilist',
            'data': {
              'presentFields': ['progress'],
            },
          },
        },
      });
      await ingest(repo, TrackerSource.anilist, [unknown]);
      await ingest(repo, TrackerSource.anilist, [unknown]);
      final review = (await repo.watchConflicts().first).single;
      expect(review.title, 'Sync title 10');
      expect((review.incomingValue as Map)['reason'], contains('edit date'));
      expect((await repo.loadTrackingStates()).single.progress, 8);
      await ingest(repo, TrackerSource.anilist, [sample(progress: 5, hour: 3)]);
      expect((await repo.loadTrackingStates()).single.progress, 5);
      expect(await repo.watchConflicts().first, isEmpty);
    },
  );

  test(
    'authentication failure waits for credentials even without queued writes',
    () async {
      final repo = memory();
      await approve(repo, TrackerSource.mal);
      final adapter = Adapter(TrackerSource.mal)
        ..failures = 1
        ..failure = const TrackerAuthenticationException(TrackerSource.mal);
      final sync = await coordinator(repo, {TrackerSource.mal: adapter});
      await sync.refreshAllConnectedLibraries();
      expect(adapter.fetches, 1);
      await sync.refreshAllConnectedLibraries(force: true);
      expect(adapter.fetches, 1);
    },
  );

  test(
    'provider retry state survives account switching independently',
    () async {
      final repo = memory();
      final first = CanonicalTrackingSyncStore(
        repository: repo,
        healthAccountIds: {TrackerSource.mal: 'first'},
      );
      final second = CanonicalTrackingSyncStore(
        repository: repo,
        healthAccountIds: {TrackerSource.mal: 'second'},
      );
      final now = DateTime.now().toUtc();
      final failed = const TrackerProviderHealth(
        provider: TrackerSource.mal,
        accountId: 'first',
      ).failure(now, StateError('first account outage'));
      await first.saveProviderHealth(failed);
      expect((await second.loadHealth())[TrackerSource.mal], isNull);
      await second.saveProviderHealth(
        const TrackerProviderHealth(
          provider: TrackerSource.mal,
          accountId: 'second',
        ).success(now),
      );
      expect(
        (await first.loadHealth())[TrackerSource.mal]!.nextRetryAt,
        failed.nextRetryAt,
      );
      expect(
        (await second.loadHealth())[TrackerSource.mal]!.availability,
        TrackerProviderAvailability.healthy,
      );
    },
  );

  test(
    'persisted backoff prevents writes after worker restart and caps at five minutes',
    () async {
      final repo = memory();
      await repo.saveTrackingStates([sample()]);
      await edit(
        repo,
        UserMediaPatch(progress: 6),
        1,
        targets: {TrackerSource.anilist},
      );
      final store = CanonicalTrackingSyncStore(repository: repo);
      final now = DateTime.now().toUtc();
      var health = const TrackerProviderHealth(provider: TrackerSource.anilist);
      for (int i = 0; i < 15; i++) {
        health = health.failure(now, StateError('down'));
      }
      expect(health.nextRetryAt!.difference(now), const Duration(minutes: 5));
      await store.saveProviderHealth(health);
      final adapter = Adapter(TrackerSource.anilist);
      await LocalFirstSyncEngine(
        store: CanonicalTrackingSyncStore(repository: repo),
        adapters: {TrackerSource.anilist: adapter},
        now: () => now,
      ).flush();
      expect(adapter.applied, isEmpty);
      expect(
        (await store.loadHealth())[TrackerSource.anilist]!.nextRetryAt,
        health.nextRetryAt,
      );
      await store.saveProviderHealth(health.success(now));
      await LocalFirstSyncEngine(
        store: store,
        adapters: {TrackerSource.anilist: adapter},
      ).flush();
      expect(adapter.applied, hasLength(1));
    },
  );

  test(
    'account switching does not send an old account queue to a new account',
    () async {
      final repo = memory();
      await repo.saveTrackingStates([sample()]);
      await edit(
        repo,
        UserMediaPatch(progress: 6),
        1,
        targets: {TrackerSource.anilist},
      );
      final jobs = await repo.loadJournal();
      await repo.saveJournal([
        SyncJournalEntry.fromJson({
          ...jobs.single.toJson(),
          'targetAccountIds': {'anilist': 'different-account'},
        }),
      ]);
      final adapter = Adapter(TrackerSource.anilist);
      await LocalFirstSyncEngine(
        store: CanonicalTrackingSyncStore(repository: repo),
        adapters: {TrackerSource.anilist: adapter},
      ).flush();
      expect(adapter.applied, isEmpty);
      expect(await repo.loadJournal(), hasLength(1));
    },
  );

  test(
    'delivered-but-unconfirmed operation survives restart without another write',
    () async {
      final repo = memory();
      await repo.saveTrackingStates([sample()]);
      await edit(
        repo,
        UserMediaPatch(progress: 6),
        1,
        targets: {TrackerSource.anilist},
      );
      final adapter = Adapter(TrackerSource.anilist)..acknowledges = false;
      await LocalFirstSyncEngine(
        store: CanonicalTrackingSyncStore(repository: repo),
        adapters: {TrackerSource.anilist: adapter},
      ).flush();
      expect((await repo.loadJournal()).single.awaitingRemoteTargets, {
        TrackerSource.anilist,
      });
      final details = (await repo.watchActivity().first).first;
      expect(details.deliveryStates['anilist'], 'delivered');
      expect(details.deliveryDetails['anilist']!.attempts, 1);
      expect(details.deliveryDetails['anilist']!.lastAttemptAt, isNotNull);
      await LocalFirstSyncEngine(
        store: CanonicalTrackingSyncStore(repository: repo),
        adapters: {TrackerSource.anilist: adapter},
      ).flush();
      expect(adapter.applied, hasLength(1));
      expect(await repo.loadJournal(), isEmpty);
    },
  );

  test(
    'exact duplicate identity repair retains history, episodes, and old Drive alias',
    () async {
      final repo = memory();
      final root = sample().withIdentity(
        const MediaIdentity(localId: 'root', anilistId: 10, malId: 110),
      );
      final shell = sample(source: TrackerSource.shikimori, progress: 7)
          .withIdentity(const MediaIdentity(localId: 'shell', shikimoriId: 210))
          .withMediaItem(
            MediaItem.fromJson({
              ...sample().mediaItem.toJson(),
              'id': 'shikimori:210',
              'title': 'Anime #210',
              'externalIds': const {'shikimori': '210'},
            }),
          );
      await repo.saveTrackingStates([root, shell]);
      final initial = await repo.loadTrackingStates();
      final savedRoot = initial.singleWhere(
        (state) => state.identity.anilistId == 10,
      );
      final savedShell = initial.singleWhere(
        (state) => state.identity.shikimoriId == 210,
      );
      final at = epoch.add(const Duration(hours: 2));
      await repo.commitTrackingMutation(
        states: [savedRoot, savedShell.apply(UserMediaPatch(progress: 8), at)],
        journal: const [],
        favorites: const [],
        identity: savedShell.identity,
        patch: UserMediaPatch(progress: 8),
        targets: const {},
        occurredAt: at,
      );
      await repo.saveEpisodeProgress(
        mediaId: shell.mediaItem.id,
        mediaItem: shell.mediaItem,
        season: 1,
        episode: 1,
        positionSeconds: 120,
        durationSeconds: 1400,
      );
      final before = (await repo.watchActivity().first).length;
      await approve(repo, TrackerSource.shikimori);
      await ingest(repo, TrackerSource.shikimori, [
        sample(source: TrackerSource.shikimori, progress: 8, hour: 2),
      ]);
      final repaired = (await repo.loadTrackingStates()).single;
      expect(repaired.identity.localId, savedRoot.identity.localId);
      expect(repaired.progress, 8);
      expect(
        (await repo.watchActivity().first).length,
        greaterThanOrEqualTo(before),
      );
      final episodes = await repo.database
          .select(repo.database.episodeStateRecords)
          .get();
      expect(episodes.single.localId, savedRoot.identity.localId);
      expect(episodes.single.positionSeconds, 120);
      expect(
        await repo.resolveOrCreateMedia(
          identity: savedShell.identity,
          mediaItem: shell.mediaItem,
        ),
        savedRoot.identity.localId,
      );
      // Saving via the old alias must still write the canonical episode key.
      await repo.saveEpisodeProgress(
        mediaId: shell.mediaItem.id,
        mediaItem: shell.mediaItem,
        season: 1,
        episode: 1,
        positionSeconds: 150,
        durationSeconds: 1400,
      );
      expect(
        await repo.database.select(repo.database.episodeStateRecords).get(),
        hasLength(1),
      );
    },
  );
}
