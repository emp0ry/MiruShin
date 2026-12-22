import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/tracking/application/anilist_favorite_provider.dart';
import 'package:mirushin/features/tracking/application/local_first_sync_engine.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/tracking/application/tracker_sync_coordinator.dart';
import 'package:mirushin/features/tracking/data/canonical_tracking_sync_store.dart';
import 'package:mirushin/features/tracking/domain/tracker_models.dart';
import 'package:mirushin/features/tracking/domain/tracking_sync_models.dart';
import 'package:mirushin/features/tracking/presentation/anilist_entry_editor.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

UserMediaState example({
  bool completed = false,
  double? score = 8.5,
  TrackerSource source = TrackerSource.anilist,
  DateTime? at,
}) {
  final time = at ?? DateTime.utc(2026, 10, 5, 12);
  return UserMediaState(
    identity: const MediaIdentity(
      localId: 'anime:10',
      anilistId: 10,
      malId: 20,
    ),
    mediaItem: MediaItem(
      id: 'anilist:10',
      title: 'Sync audit example',
      originalTitle: '',
      overview: '',
      type: MediaType.anime,
      year: 2026,
      posterUrl: '',
      backdropUrl: '',
      rating: 8,
      genres: const [],
      sourceProvider: 'AniList',
      episodeCount: 12,
      statusLabel: 'FINISHED',
      externalIds: const {'anilist': '10', 'mal': '20'},
    ),
    status: completed ? AniListListStatus.completed : AniListListStatus.current,
    progress: completed ? 12 : 3,
    score: score,
    createdAt: DateTime.utc(2026, 10, 1),
    updatedAt: time,
    source: source,
  );
}

CanonicalLibraryRepository memory() {
  final db = CanonicalLibraryDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return CanonicalLibraryRepository(db);
}

Future<void> mutate(
  CanonicalLibraryRepository repo,
  UserMediaState next,
  UserMediaPatch patch, {
  List<LocalMediaFavoriteState> favorites = const [],
}) {
  return repo.commitTrackingMutation(
    states: [next],
    journal: const [],
    favorites: favorites,
    identity: next.identity,
    patch: patch,
    targets: const {},
    occurredAt: next.updatedAt,
  );
}

Future<void> initialImport(
  CanonicalLibraryRepository repo,
  UserMediaState state,
) async {
  await repo.reconcileProviderSnapshot(
    source: state.source,
    accountId: 'same-viewer',
    mediaKind: 'anime',
    remote: [state],
    journal: const [],
    propagationTargets: const {},
    completeSnapshot: true,
  );
  await repo.approveProviderAccount(
    provider: state.source.name,
    accountId: 'same-viewer',
  );
  await repo.reconcileProviderSnapshot(
    source: state.source,
    accountId: 'same-viewer',
    mediaKind: 'anime',
    remote: [state],
    journal: const [],
    propagationTargets: const {},
    completeSnapshot: true,
  );
}

Future<int> conflicts(CanonicalLibraryRepository repo) async {
  return (await repo.database
          .customSelect(
            "SELECT COUNT(*) AS n FROM library_conflict_records WHERE state = 'open'",
          )
          .getSingle())
      .read<int>('n');
}

void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await AppLocalizations.load(const Locale('en'));
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'A stale live preview should preserve the canonical Completed state',
    () async {
      final repo = memory();
      final store = CanonicalTrackingSyncStore(repository: repo);
      await store.loadStates();
      await repo.saveTrackingStates([example(completed: true)]);
      final engine = LocalFirstSyncEngine(
        store: store,
        adapters: const {},
        primary: TrackerSource.anilist,
      );
      await engine.ingestRemoteStates(
        [example(at: DateTime.utc(2026, 10, 1))],
        snapshotSource: TrackerSource.anilist,
        confirmRemoteMutations: false,
        incomingProviderIsAuthoritative: true,
      );
      expect(
        (await repo.loadTrackingStates()).single.status,
        AniListListStatus.completed,
        reason:
            'A status-filtered preview must not overwrite canonical tracking fields.',
      );
    },
  );

  test(
    'An unrelated local note edit should preserve a newer Completed state',
    () async {
      final b = memory();
      final initial = example(score: null);
      await b.saveTrackingStates([initial]);
      final staleRead = (await b.loadTrackingStates()).single;
      final done = example(
        completed: true,
        score: 8.5,
        at: DateTime.utc(2026, 10, 5, 13),
      );
      await mutate(
        b,
        done,
        UserMediaPatch(
          status: AniListListStatus.completed,
          progress: 12,
          score: 8.5,
        ),
      );
      final completedRow = await b.database
          .customSelect(
            'SELECT field_revisions_json FROM canonical_library_records',
          )
          .getSingle();
      final beforeRevision =
          jsonDecode(completedRow.read<String>('field_revisions_json')) as Map;
      await mutate(
        b,
        staleRead.apply(
          UserMediaPatch(notes: 'A note'),
          DateTime.utc(2026, 10, 5, 14),
        ),
        UserMediaPatch(notes: 'A note'),
      );
      final now = (await b.loadTrackingStates()).single;
      final afterRow = await b.database
          .customSelect(
            'SELECT field_revisions_json FROM canonical_library_records',
          )
          .getSingle();
      final afterRevision =
          jsonDecode(afterRow.read<String>('field_revisions_json')) as Map;
      expect(afterRevision['status'], beforeRevision['status']);
      expect(
        now.status,
        AniListListStatus.completed,
        reason:
            'The status revision remains latest but the stale whole-list save overwrites its value.',
      );
      expect(now.score, 8.5);
    },
  );

  test(
    'A confirmed MAL rounded score should not replace the precise canonical score',
    () async {
      final repo = memory();
      await initialImport(repo, example(score: 0, source: TrackerSource.mal));
      final local = (await repo.loadTrackingStates()).single;
      final patch = UserMediaPatch(score: 8.5);
      final at = DateTime.utc(2026, 10, 5, 15);
      await repo.commitTrackingMutation(
        operationId: 'confirmed-score-edit',
        states: [local.apply(patch, at)],
        journal: const [],
        favorites: const [],
        identity: local.identity,
        patch: patch,
        targets: const {TrackerSource.mal},
        occurredAt: at,
      );
      await repo.updateTrackerDelivery(
        operationId: 'confirmed-score-edit',
        accountId: 'same-viewer',
        identity: local.identity,
        target: TrackerSource.mal,
        state: 'confirmed',
      );
      await repo.reconcileProviderSnapshot(
        source: TrackerSource.mal,
        accountId: 'same-viewer',
        mediaKind: 'anime',
        remote: [example(score: 9, source: TrackerSource.mal, at: at)],
        journal: const [],
        propagationTargets: const {},
        completeSnapshot: true,
      );
      expect(
        (await repo.loadTrackingStates()).single.score,
        8.5,
        reason:
            'MAL score 9 only acknowledges the 8.5 edit that was rounded for that provider.',
      );
    },
  );

  testWidgets('Smiley editor should select the displayed score for raw 87', (
    tester,
  ) async {
    final theme = ThemeData();
    double? chosen;
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        localizationsDelegates: const [AppLocalizations.delegate],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: AniListSmileyPicker(
            score: 8.7,
            onChanged: (value) => chosen = value,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithIcon(IconButton, Icons.sentiment_very_satisfied),
    );
    expect(
      chosen,
      0,
      reason:
          'Library displays a happy face for 8.7, so Edit must select that same face.',
    );
  });

  test(
    'The canonical Library does not overlay an older pending Watching action',
    () {
      final current = foldersFromUserMediaStates([example(completed: true)]);
      final result = effectiveTrackerAnimeLibrary(
        providerFolders: foldersFromUserMediaStates([example()]),
        local: TrackerLocalAnimeLibrary(
          canonical: true,
          folders: current,
          pendingMutations: [
            TrackerLibraryOptimisticMutation(
              identity: example().identity,
              patch: UserMediaPatch(status: AniListListStatus.current),
              updatedAt: DateTime.utc(2026, 10, 1),
            ),
          ],
        ),
        optimistic: [
          TrackerLibraryOptimisticMutation(
            identity: example().identity,
            patch: UserMediaPatch(score: 0),
            updatedAt: DateTime.utc(2026, 10, 1),
          ),
        ],
      );
      expect(result.single.entries.single.status, AniListListStatus.completed);
      expect(result.single.entries.single.score, 8.5);
      expect(
        effectiveTrackerAnimeLibrary(
          providerFolders: current,
          local: const TrackerLocalAnimeLibrary(
            canonical: true,
            folders: [],
            pendingMutations: [],
          ),
        ),
        isEmpty,
      );
    },
  );

  test(
    'Library and Favorite providers react to a library change without invalidation',
    () async {
      final b = memory();
      final store = CanonicalTrackingSyncStore(repository: b);
      await store.loadStates();
      await b.saveTrackingStates([example()]);
      final container = ProviderContainer(
        overrides: [
          canonicalLibraryRepositoryProvider.overrideWithValue(b),
          trackingSyncStoreProvider.overrideWithValue(store),
        ],
      );
      final librarySubscription = container.listen(
        trackerLocalAnimeLibraryProvider,
        (_, _) {},
      );
      final favoriteSubscription = container.listen(
        anilistFavoriteProvider,
        (_, _) {},
      );
      addTearDown(() {
        librarySubscription.close();
        favoriteSubscription.close();
        container.dispose();
      });
      expect(
        (await container.read(
          trackerLocalAnimeLibraryProvider.future,
        )).folders.single.entries.single.status,
        AniListListStatus.current,
      );
      await mutate(
        b,
        example(completed: true),
        UserMediaPatch(
          status: AniListListStatus.completed,
          progress: 12,
          favorite: true,
        ),
      );
      for (int attempt = 0; attempt < 50; attempt++) {
        final status = container
            .read(trackerLocalAnimeLibraryProvider)
            .asData
            ?.value
            .folders
            .single
            .entries
            .single
            .status;
        final favorite = localFavoriteFor(
          container.read(anilistFavoriteProvider),
          example().identity,
        );
        if (status == AniListListStatus.completed && favorite == true) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        container
            .read(trackerLocalAnimeLibraryProvider)
            .requireValue
            .folders
            .single
            .entries
            .single
            .status,
        AniListListStatus.completed,
      );
      expect(
        localFavoriteFor(
          container.read(anilistFavoriteProvider),
          example().identity,
        ),
        true,
      );
    },
  );

  test(
    'Editor scoreRaw follows canonical score, not the old provider snapshot',
    () {
      final initial = example(score: 3.5).withProviderSnapshot(
        ProviderUserMediaState(
          provider: TrackerSource.anilist,
          data: const {'scoreRaw': 35},
        ),
      );
      final edited = initial.apply(
        UserMediaPatch(score: 8.7),
        DateTime.utc(2026, 10, 5),
      );
      final entry = foldersFromUserMediaStates([edited]).single.entries.single;
      expect(entry.score, 8.7);
      expect(entry.scoreRaw, 87);
    },
  );

  test('Favorite outside the list does not add membership', () async {
    final a = memory();
    await a.commitTrackingMutation(
      states: const [],
      journal: const [],
      favorites: const [],
      identity: example().identity,
      patch: UserMediaPatch(favorite: true),
      targets: const {},
      occurredAt: DateTime.utc(2026, 10, 5),
    );
    expect(await a.loadTrackingStates(), isEmpty);
    expect((await a.loadFavorites()).single.favorite, true);
  });

  test(
    'Favorite off and unrelated edits preserve the correct persisted value',
    () async {
      final a = memory();
      await a.saveTrackingStates([example()]);
      await mutate(a, example(), UserMediaPatch(favorite: true));
      await mutate(a, example(), UserMediaPatch(favorite: false));
      await mutate(
        a,
        example().apply(
          UserMediaPatch(notes: 'Keep the heart off'),
          DateTime.utc(2026, 10, 5),
        ),
        UserMediaPatch(notes: 'Keep the heart off'),
      );
      expect((await a.loadFavorites()).single.favorite, false);
      expect((await a.loadTrackingStates()).single.notes, 'Keep the heart off');
    },
  );

  test(
    'A real MAL score change away from the confirmed projection is imported',
    () async {
      final repo = memory();
      await initialImport(repo, example(score: 0, source: TrackerSource.mal));
      final before = (await repo.loadTrackingStates()).single;
      await repo.commitTrackingMutation(
        operationId: 'score',
        states: [
          before.apply(UserMediaPatch(score: 8.5), DateTime.utc(2026, 10, 5)),
        ],
        journal: const [],
        favorites: const [],
        identity: before.identity,
        patch: UserMediaPatch(score: 8.5),
        targets: const {TrackerSource.mal},
        occurredAt: DateTime.utc(2026, 10, 5),
      );
      await repo.updateTrackerDelivery(
        operationId: 'score',
        accountId: 'same-viewer',
        identity: before.identity,
        target: TrackerSource.mal,
        state: 'confirmed',
      );
      await repo.reconcileProviderSnapshot(
        source: TrackerSource.mal,
        accountId: 'same-viewer',
        mediaKind: 'anime',
        remote: [example(score: 7, source: TrackerSource.mal)],
        journal: const [],
        propagationTargets: const {},
        completeSnapshot: true,
      );
      expect((await repo.loadTrackingStates()).single.score, 7);
    },
  );

  test(
    'A delivery pass cannot remove a concurrently appended local operation',
    () async {
      final repo = memory();
      await repo.saveTrackingStates([example()]);
      final store = CanonicalTrackingSyncStore(repository: repo);
      await store.loadStates();
      final old = SyncJournalEntry(
        operationId: 'old',
        identity: example().identity,
        patch: UserMediaPatch(progress: 4),
        pendingTargets: const {TrackerSource.anilist},
        createdAt: DateTime.utc(2026, 10, 5),
        updatedAt: DateTime.utc(2026, 10, 5),
      );
      await repo.saveJournal([old]);
      final baseline = await repo.loadJournal();
      final added = SyncJournalEntry(
        operationId: 'new',
        identity: example().identity,
        patch: UserMediaPatch(notes: 'Next'),
        pendingTargets: const {TrackerSource.anilist},
        createdAt: DateTime.utc(2026, 10, 6),
        updatedAt: DateTime.utc(2026, 10, 6),
      );
      await repo.commitTrackingMutation(
        operationId: 'new',
        states: [example()],
        journal: [old, added],
        favorites: const [],
        identity: example().identity,
        patch: added.patch,
        targets: added.pendingTargets,
        occurredAt: added.createdAt,
      );
      await store.saveJournalChanges(baseline, const []);
      expect((await repo.loadJournal()).map((e) => e.operationId), ['new']);
      expect((await repo.loadTrackingStates()).single.notes, 'Next');
    },
  );

  test(
    'Consistency repair restores a revisioned value and remains idempotent',
    () async {
      final repo = memory();
      await repo.saveTrackingStates([example()]);
      await mutate(
        repo,
        example(completed: true),
        UserMediaPatch(status: AniListListStatus.completed, progress: 12),
      );
      await repo.saveTrackingStates([
        example(),
      ]); // Reproduce the old stale whole-row write.
      await repo.repairSyncConsistency();
      expect(
        (await repo.loadTrackingStates()).single.status,
        AniListListStatus.completed,
      );
      expect((await repo.loadTrackingStates()).single.progress, 12);
      final before = (await repo.watchActivity().first).length;
      await repo.repairSyncConsistency();
      expect((await repo.watchActivity().first).length, before);
    },
  );

  test(
    'bounded consistency repair keeps independent title histories isolated',
    () async {
      final repo = memory();
      final initial = List.generate(24, (i) {
        final id = i + 100;
        final value = example();
        return value
            .withIdentity(
              MediaIdentity(
                localId: 'anime:$id',
                anilistId: id,
                malId: id + 1000,
              ),
            )
            .withMediaItem(
              MediaItem.fromJson({
                ...value.mediaItem.toJson(),
                'id': 'anilist:$id',
                'title': 'Title $id',
                'overview': 'Rich cached metadata ${'x' * 8192}',
                'externalIds': {'anilist': '$id', 'mal': '${id + 1000}'},
              }),
            );
      });
      await repo.saveTrackingStates(initial);
      final patch = UserMediaPatch(
        status: AniListListStatus.completed,
        progress: 12,
      );
      for (final state in initial.take(8)) {
        await mutate(repo, state.apply(patch, state.updatedAt), patch);
      }
      await repo.saveTrackingStates(initial); // Simulate stale pre-fix rows.
      await repo.repairSyncConsistency();
      final repaired = await repo.loadTrackingStates();
      expect(repaired, hasLength(24));
      for (final state in repaired) {
        final completed = state.identity.anilistId! < 108;
        expect(
          state.status,
          completed ? AniListListStatus.completed : AniListListStatus.current,
        );
        expect(state.progress, completed ? 12 : 3);
        expect(state.mediaItem.overview, startsWith('Rich cached metadata'));
      }
      Future<List<Object?>> rows() async => [
        for (final row
            in await repo.database
                .customSelect('SELECT * FROM canonical_library_records')
                .get())
          row.data,
      ];
      final before = await rows();
      await repo.repairSyncConsistency();
      expect(await rows(), before);
    },
  );

  test(
    'A stale local Favorite request cannot re-add a concurrently deleted title',
    () async {
      final repo = memory();
      final old = example();
      await repo.saveTrackingStates([old]);
      await mutate(repo, old, UserMediaPatch(delete: true));
      await mutate(repo, old, UserMediaPatch(favorite: true));
      expect(await repo.loadTrackingStates(), isEmpty);
      expect((await repo.loadFavorites()).single.favorite, true);
    },
  );

  test(
    'Provider removal checks the live journal, not a stale request copy',
    () async {
      final repo = memory();
      await initialImport(repo, example());
      final before = (await repo.loadTrackingStates()).single;
      final at = DateTime.utc(2026, 10, 5, 15);
      final patch = UserMediaPatch(progress: 4);
      await repo.commitTrackingMutation(
        operationId: 'pending-progress',
        states: [before.apply(patch, at)],
        journal: [
          SyncJournalEntry(
            operationId: 'pending-progress',
            identity: before.identity,
            patch: patch,
            pendingTargets: const {TrackerSource.anilist},
            createdAt: at,
            updatedAt: at,
          ),
        ],
        favorites: const [],
        identity: before.identity,
        patch: patch,
        targets: const {TrackerSource.anilist},
        occurredAt: at,
      );
      for (var pass = 0; pass < 2; pass++) {
        await repo.reconcileProviderSnapshot(
          source: TrackerSource.anilist,
          accountId: 'same-viewer',
          mediaKind: 'anime',
          remote: const [],
          journal: const [],
          propagationTargets: const {},
          completeSnapshot: true,
        );
      }
      expect((await repo.loadTrackingStates()).single.progress, 4);
      expect((await repo.loadJournal()).single.operationId, 'pending-progress');
    },
  );

  test(
    'Repair restores membership lost by an old whole-list save, not a real deletion',
    () async {
      final restored = memory(), removed = memory();
      for (final repo in [restored, removed]) {
        await mutate(
          repo,
          example(),
          UserMediaPatch(status: AniListListStatus.current, progress: 3),
        );
      }
      await restored.saveTrackingStates(const []);
      await mutate(removed, example(), UserMediaPatch(delete: true));
      await restored.repairSyncConsistency();
      await removed.repairSyncConsistency();
      expect(await restored.loadTrackingStates(), hasLength(1));
      expect(await removed.loadTrackingStates(), isEmpty);
    },
  );
}
