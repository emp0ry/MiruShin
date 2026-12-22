import 'package:drift/backends.dart';
import 'package:drift/drift.dart' show OpeningDetails;

/// Metadata copies queued for Drive. Titles already hold the latest version,
/// while thousands of these can make up most of a large library.
const _skipped = {
  'library_operation_records':
      "NOT (visible_in_log = 0 AND fields_json = '[\"metadata\"]')",
};

/// Copies everything readable from [damaged] into [fresh], a new database that
/// already has the current tables. Works in small steps, because a browser on a
/// phone cannot hold several copies of a large library.
///
/// Returns whether every table was read completely. Damage limited to an index
/// loses nothing, because rows are read from the tables and indexes rebuilt.
/// Throws when not even the list of tables can be read.
Future<bool> salvageLibraryDatabase(
  QueryExecutor damaged,
  QueryExecutor fresh,
) async {
  const user = SalvageUser();
  await damaged.ensureOpen(user);
  const list = "SELECT name, sql FROM sqlite_master WHERE type = 'table'";
  final readable = {
    for (final row in await damaged.runSelect(list, const []))
      row['name'] as String,
  };
  Future<Set<String>> columnsOf(QueryExecutor database, String table) async => {
    for (final row in await database.runSelect(
      'PRAGMA table_info("$table")',
      const [],
    ))
      row['name'] as String,
  };

  var complete = true;
  await fresh.runCustom('PRAGMA foreign_keys = OFF', const []);
  for (final row in await fresh.runSelect(list, const [])) {
    final table = row['name'] as String;
    if (table.startsWith('sqlite_') || !readable.contains(table)) continue;
    final shared = (await columnsOf(
      damaged,
      table,
    )).intersection(await columnsOf(fresh, table));
    final columns = shared.map((name) => '"$name"').join(',');
    final insert =
        'INSERT OR IGNORE INTO "$table" ($columns) '
        "VALUES (${List.filled(shared.length, '?').join(',')})";
    final hasRowId = !(row['sql'] as String).contains('WITHOUT ROWID');
    final filter = _skipped[table] ?? '1';

    Future<bool> copy({required bool forward}) async {
      Object? last;
      var offset = 0;
      var limit = 100;
      while (true) {
        final List<Map<String, Object?>> rows;
        try {
          rows = hasRowId
              ? await damaged.runSelect(
                  'SELECT rowid AS salvage_id, $columns FROM "$table" '
                  'NOT INDEXED WHERE $filter '
                  "${last == null ? '' : 'AND rowid ${forward ? '>' : '<'} ?'} "
                  "ORDER BY rowid ${forward ? 'ASC' : 'DESC'} LIMIT $limit",
                  [?last],
                )
              : await damaged.runSelect(
                  'SELECT $columns FROM "$table" LIMIT $limit OFFSET $offset',
                  const [],
                );
        } on Object {
          if (limit == 1) return false;
          limit = limit ~/ 10;
          continue;
        }
        if (rows.isEmpty) return true;
        final step = fresh.beginTransaction();
        await step.ensureOpen(user);
        await step.runBatched(
          BatchedStatements(
            [insert],
            [
              for (final row in rows)
                ArgumentsForBatchedStatement(0, [
                  for (final name in shared) row[name],
                ]),
            ],
          ),
        );
        await step.send();
        last = rows.last['salvage_id'];
        offset += rows.length;
      }
    }

    if (!await copy(forward: true)) {
      complete = false;
      // Rows after the unreadable page are still reachable from the other end.
      if (hasRowId) await copy(forward: false);
    }
  }

  if (!complete) {
    // Lost rows must come back from Drive, so forget which changes this device
    // has already applied.
    await fresh.runCustom(
      "DELETE FROM sync_cursor_records WHERE scope LIKE 'drive.%' "
      "OR scope LIKE 'playback.%'",
      const [],
    );
  }
  await _removeOrphans(fresh);
  await fresh.runCustom('PRAGMA foreign_keys = ON', const []);
  return complete;
}

/// Rows whose parent was lost or skipped cannot be used. Removing one may
/// orphan its own children, so repeat until nothing is left.
Future<void> _removeOrphans(QueryExecutor fresh) async {
  while (true) {
    final orphans = <String, Set<Object?>>{};
    for (final row in await fresh.runSelect(
      'PRAGMA foreign_key_check',
      const [],
    )) {
      if (row['rowid'] case final Object id) {
        (orphans[row['table'] as String] ??= {}).add(id);
      }
    }
    if (orphans.isEmpty) return;
    for (final MapEntry(key: table, value: ids) in orphans.entries) {
      await fresh.runBatched(
        BatchedStatements(
          ['DELETE FROM "$table" WHERE rowid = ?'],
          [
            for (final id in ids) ArgumentsForBatchedStatement(0, [id]),
          ],
        ),
      );
    }
  }
}

/// Opens a database as it is, without migrations.
class SalvageUser implements QueryExecutorUser {
  const SalvageUser();

  @override
  int get schemaVersion => 1;

  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {}
}
