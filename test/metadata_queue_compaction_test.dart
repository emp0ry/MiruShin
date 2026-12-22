import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/tracking/domain/tracker_models.dart';
import 'package:mirushin/features/tracking/domain/tracking_sync_models.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';

UserMediaState _state(int id) {
  final at = DateTime.utc(2026, 12, 1);
  return UserMediaState(
    identity: MediaIdentity(localId: 'title-$id', anilistId: id),
    mediaItem: MediaItem(
      id: 'anilist:$id',
      title: 'Title $id',
      originalTitle: '',
      overview: '',
      year: 2026,
      posterUrl: '',
      backdropUrl: '',
      rating: 8,
      genres: const ['Drama'],
      sourceProvider: 'AniList',
      statusLabel: 'Airing',
      type: MediaType.anime,
      externalIds: {'anilist': '$id'},
    ),
    status: AniListListStatus.current,
    progress: 3,
    createdAt: at,
    updatedAt: at,
    source: TrackerSource.anilist,
  );
}

void main() {
  Future<List<QueryRow>> queue(CanonicalLibraryDatabase db) => db
      .customSelect(
        'SELECT operation_id, local_id, after_json '
        'FROM library_operation_records '
        "WHERE fields_json = '[\"metadata\"]' ORDER BY operation_id",
      )
      .get();

  Future<void> edit(
    CanonicalLibraryRepository repository,
    int id,
    String overview,
  ) async {
    // Edits a moment apart, as real refreshes are.
    await Future<void>.delayed(const Duration(milliseconds: 2));
    await repository.enrichPresentationMetadata(
      identity: _state(id).identity,
      mediaItem: _state(id).mediaItem.copyWith(overview: overview),
    );
  }

  Future<String?> overview(CanonicalLibraryRepository repository) async =>
      (await repository.loadTrackingStates()).single.mediaItem.overview;

  test(
    'only the newest unsent metadata edit of a title stays queued',
    () async {
      final db = CanonicalLibraryDatabase(NativeDatabase.memory());
      final peerDb = CanonicalLibraryDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(peerDb.close);
      final repository = CanonicalLibraryRepository(db);
      final peer = CanonicalLibraryRepository(peerDb);
      await repository.saveTrackingStates([_state(1)]);
      await peer.applyDriveSnapshot(await repository.buildDriveSnapshot());

      await edit(repository, 1, 'first');
      // This upload finishes only after the title was edited twice more.
      final early = (await repository.buildPendingDriveSegment())!;
      await edit(repository, 1, 'second');
      await edit(repository, 1, 'third');
      expect(await queue(db), hasLength(1));
      await repository.markDriveSegmentDelivered(early, remoteFileId: 'early');

      final latest = (await repository.buildPendingDriveSegment())!;
      expect(latest.operations, hasLength(1));
      await peer.applyDriveSegment(latest, trackerTargets: const {});
      expect(await overview(peer), 'third');
      // The older segment arrives late and must not bring old text back.
      await peer.applyDriveSegment(early, trackerTargets: const {});
      expect(await overview(peer), 'third');

      // A sent edit is history. The next one is queued next to it.
      await repository.markDriveSegmentDelivered(
        latest,
        remoteFileId: 'latest',
      );
      await edit(repository, 1, 'fourth');
      expect(await queue(db), hasLength(2));
      expect(await repository.pendingDriveDeliveryCount(), 1);
    },
  );

  test('an old library is compacted once without losing anything', () async {
    final folder = await Directory.systemTemp.createTemp('metadata_queue');
    addTearDown(() => folder.delete(recursive: true));
    final file = File('${folder.path}/library.sqlite');
    final db = CanonicalLibraryDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final repository = CanonicalLibraryRepository(db);
    await repository.saveTrackingStates([_state(1), _state(2)]);
    await edit(repository, 1, 'x' * 20000);
    await edit(repository, 2, 'untouched');

    // What earlier versions left behind: many full copies of one title.
    for (var i = 0; i < 300; i += 1) {
      final id = '00000000-${'$i'.padLeft(4, '0')}';
      await db.customStatement(
        'INSERT INTO library_operation_records '
        'SELECT ?, local_id, device_id, origin_kind, origin_id, intent, '
        'fields_json, before_json, after_json, base_revisions_json, '
        'resulting_revisions_json, targets_json, undo_of, title, '
        'visible_in_log, occurred_at_ms - 1000 FROM library_operation_records '
        "WHERE fields_json = '[\"metadata\"]' AND title = 'Title 1' LIMIT 1",
        [id],
      );
      await db.customStatement(
        'INSERT INTO outbox_delivery_records '
        '(delivery_id, operation_id, target, state) '
        "VALUES (?, ?, 'drive', ?)",
        // One was already sent and has to stay.
        ['$id:drive', id, i == 5 ? 'confirmed' : 'pending'],
      );
    }
    Future<List<Object?>> others() async => [
      for (final table in [
        'canonical_media_records',
        'canonical_library_records',
        'episode_state_records',
      ])
        for (final row in await db.customSelect('SELECT * FROM $table').get())
          row.data,
      for (final row
          in await db
              .customSelect(
                'SELECT * FROM library_operation_records '
                "WHERE fields_json <> '[\"metadata\"]' ORDER BY operation_id",
              )
              .get())
        row.data,
    ];
    final before = await others();
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    final size = file.lengthSync();

    await repository.compactMetadataQueue();
    expect(await queue(db), hasLength(3));
    expect(await others(), before);
    expect(
      (await db.customSelect('PRAGMA integrity_check').getSingle()).data.values,
      ['ok'],
    );
    expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    expect(file.lengthSync(), lessThan(size ~/ 4));

    // The second start has nothing left to do.
    expect(await repository.hasMigration('drive.metadata-queue.v1'), isTrue);
    await repository.compactMetadataQueue();
    expect(await queue(db), hasLength(3));
  });
}
