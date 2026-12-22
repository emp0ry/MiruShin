import 'dart:io';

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
  test('the Drive queue is removed once and nothing else changes', () async {
    final folder = await Directory.systemTemp.createTemp('drive_queue');
    addTearDown(() => folder.delete(recursive: true));
    final file = File('${folder.path}/library.sqlite');
    final db = CanonicalLibraryDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final repository = CanonicalLibraryRepository(db);
    final state = _state(1);
    await repository.saveTrackingStates([state, _state(2)]);
    final at = DateTime.utc(2026, 12, 2);
    await repository.commitTrackingMutation(
      operationId: 'user-edit',
      states: [state.apply(UserMediaPatch(progress: 4), at)],
      journal: const [],
      favorites: const [],
      identity: state.identity,
      patch: UserMediaPatch(progress: 4),
      targets: const {TrackerSource.anilist},
      occurredAt: at,
    );
    await db.customStatement(
      'INSERT INTO outbox_delivery_records '
      '(delivery_id, operation_id, target, state) '
      "VALUES ('user-edit:drive', 'user-edit', 'drive', 'pending')",
    );
    // What earlier versions left behind: many full copies of one title.
    for (var i = 0; i < 1200; i += 1) {
      final id = 'copy-$i';
      await db.customStatement(
        'INSERT INTO library_operation_records '
        "SELECT ?, local_id, device_id, 'system', NULL, 'metadata', "
        "'[\"metadata\"]', '{}', ?, base_revisions_json, "
        'resulting_revisions_json, targets_json, undo_of, title, 0, '
        'occurred_at_ms FROM library_operation_records '
        "WHERE operation_id = 'user-edit'",
        [id, 'x' * 5000],
      );
      await db.customStatement(
        'INSERT INTO outbox_delivery_records '
        '(delivery_id, operation_id, target, state) VALUES (?, ?, ?, ?)',
        [
          '$id:drive',
          id,
          i.isEven ? 'drive' : 'drive.playback',
          i == 5 ? 'confirmed' : 'pending',
        ],
      );
    }
    for (final scope in ['drive.cursor', 'playback.synced.v1', 'mal:1:anime']) {
      await db.customStatement(
        'INSERT INTO sync_cursor_records (scope, cursor, updated_at_ms) '
        "VALUES (?, 'value', 1)",
        [scope],
      );
    }
    Future<List<Object?>> rows(String table, [String where = '1']) async => [
      for (final row
          in await db
              .customSelect('SELECT * FROM $table WHERE $where ORDER BY 1')
              .get())
        row.data,
    ];
    Future<List<Object?>> kept() async => [
      ...await rows('canonical_media_records'),
      ...await rows('canonical_library_records'),
      ...await rows('library_operation_records', "operation_id = 'user-edit'"),
      ...await rows('outbox_delivery_records', "target = 'anilist'"),
    ];
    final before = await kept();
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    final size = file.lengthSync();

    await repository.removeDriveQueue();
    expect(await kept(), before);
    expect(await rows('library_operation_records'), hasLength(1));
    expect(await rows('outbox_delivery_records'), hasLength(1));
    expect(
      await rows(
        'sync_cursor_records',
        "scope LIKE 'drive.%' OR scope LIKE 'playback.%'",
      ),
      isEmpty,
    );
    expect(
      await rows('sync_cursor_records', "scope = 'mal:1:anime'"),
      hasLength(1),
    );
    expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    expect(file.lengthSync(), lessThan(size ~/ 4));

    // The second start has nothing left to do.
    expect(await repository.hasMigration('drive.removed.v1'), isTrue);
    await repository.removeDriveQueue();
    expect(await kept(), before);
  });
}
