import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/library/data/library_database_salvage.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory directory;
  late File file;
  late int pageSize;
  late Map<String, int> roots;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('mirushin-salvage-');
    file = File('${directory.path}/library.sqlite');
    final database = CanonicalLibraryDatabase(NativeDatabase(file));
    await database.batch((batch) {
      for (var i = 0; i < 400; i++) {
        batch
          ..insert(
            database.canonicalMediaRecords,
            CanonicalMediaRecordsCompanion.insert(
              localId: 'title-$i',
              mediaKind: i.isEven ? 'anime' : 'manga',
              mediaJson: '{"title":"${'x' * 300}"}',
              createdAtMs: i,
              updatedAtMs: i,
            ),
          )
          ..insert(
            database.canonicalLibraryRecords,
            CanonicalLibraryRecordsCompanion.insert(
              localId: 'title-$i',
              status: 'current',
              progress: Value(i),
              canonicalStateJson: '{}',
              createdAtMs: i,
              updatedAtMs: i,
            ),
          );
      }
      for (final (id, field) in [('copy', 'metadata'), ('edit', 'status')]) {
        batch
          ..insert(
            database.libraryOperationRecords,
            LibraryOperationRecordsCompanion.insert(
              operationId: id,
              localId: 'title-1',
              deviceId: 'device',
              originKind: 'system',
              intent: 'edit',
              fieldsJson: '["$field"]',
              beforeJson: '{}',
              afterJson: '{}',
              baseRevisionsJson: '{}',
              resultingRevisionsJson: '{}',
              targetsJson: '["drive"]',
              visibleInLog: const Value(false),
              occurredAtMs: 1,
            ),
          )
          ..insert(
            database.outboxDeliveryRecords,
            OutboxDeliveryRecordsCompanion.insert(
              deliveryId: 'delivery-$id',
              operationId: id,
              target: 'drive',
              state: 'pending',
            ),
          );
      }
      for (final scope in ['drive.changes.pageToken', 'migration:done']) {
        batch.insert(
          database.syncCursorRecords,
          SyncCursorRecordsCompanion.insert(
            scope: scope,
            cursor: 'complete',
            updatedAtMs: 1,
          ),
        );
      }
    });
    await database.customStatement(
      "INSERT INTO reader_state VALUES('me','book','position','1','{}',1)",
    );
    await database.customStatement('PRAGMA journal_mode = DELETE');
    await database.close();
    final raw = sqlite3.open(file.path);
    pageSize = raw.select('PRAGMA page_size').first.values.first! as int;
    roots = {
      for (final row in raw.select('SELECT name, rootpage FROM sqlite_master'))
        row['name'] as String: row['rootpage'] as int,
    };
    raw.close();
  });
  tearDown(() => directory.delete(recursive: true));

  Future<void> erase(int page) async {
    final bytes = await file.readAsBytes();
    bytes.setRange((page - 1) * pageSize, page * pageSize, Uint8List(pageSize));
    await file.writeAsBytes(bytes);
  }

  Future<(bool, Database)> salvage() async {
    final damaged = NativeDatabase(file, enableMigrations: false);
    final path = '${directory.path}/fresh.sqlite';
    final executor = NativeDatabase(File(path));
    final app = CanonicalLibraryDatabase(executor);
    await app.customSelect('SELECT 1').get();
    final complete = await salvageLibraryDatabase(damaged, executor);
    await damaged.close();
    await app.close();
    final result = sqlite3.open(path);
    addTearDown(result.close);
    expect(result.select('PRAGMA integrity_check').first.values, ['ok']);
    expect(result.select('PRAGMA foreign_key_check'), isEmpty);
    expect(result.select('PRAGMA user_version').first.values, [4]);
    expect({
      for (final row in result.select('SELECT name FROM sqlite_master'))
        row['name'],
    }, roots.keys.toSet());
    return (complete, result);
  }

  int count(Database database, String table) =>
      database.select('SELECT count(*) FROM $table').first.values.first! as int;

  test('damage in an index loses nothing', () async {
    await erase(roots['sqlite_autoindex_canonical_media_records_1']!);
    final damaged = sqlite3.open(file.path);
    expect(
      () => damaged.select(
        "SELECT * FROM canonical_media_records WHERE local_id = 'title-7'",
      ),
      throwsA(isA<SqliteException>().having((e) => e.resultCode, 'code', 11)),
    );
    damaged.close();
    final (complete, result) = await salvage();
    expect(complete, isTrue);
    expect(count(result, 'canonical_media_records'), 400);
    expect(count(result, 'canonical_library_records'), 400);
    expect(count(result, 'sync_cursor_records'), 2);
    // Queued metadata copies stay behind, real changes do not.
    expect(
      result
          .select(
            'SELECT operation_id FROM library_operation_records '
            'UNION ALL SELECT delivery_id FROM outbox_delivery_records',
          )
          .rows,
      [
        ['edit'],
        ['delivery-edit'],
      ],
    );
    expect(count(result, 'reader_state'), 1);
  });

  test(
    'a lost page keeps the rows around it and restarts Drive sync',
    () async {
      // A leaf in the middle of the media table.
      final raw = sqlite3.open(file.path);
      final leaves = raw.select(
        "SELECT pageno FROM dbstat WHERE name = 'canonical_media_records' "
        "AND pagetype = 'leaf' ORDER BY path",
      );
      raw.close();
      await erase(leaves[leaves.length ~/ 2].values.first! as int);
      final (complete, result) = await salvage();
      expect(complete, isFalse);
      final media = count(result, 'canonical_media_records');
      expect(media, inInclusiveRange(350, 399));
      expect(count(result, 'canonical_library_records'), media);
      expect(result.select('SELECT scope FROM sync_cursor_records').rows, [
        ['migration:done'],
      ]);
      expect(count(result, 'reader_state'), 1);
    },
  );

  test('an unreadable file is reported instead of copied', () async {
    await erase(1);
    final damaged = NativeDatabase(file, enableMigrations: false);
    final fresh = NativeDatabase(
      File('${directory.path}/empty.sqlite'),
      enableMigrations: false,
    );
    await fresh.ensureOpen(const SalvageUser());
    await expectLater(
      salvageLibraryDatabase(damaged, fresh),
      throwsA(isA<SqliteException>()),
    );
    await damaged.close();
    await fresh.close();
  });
}
