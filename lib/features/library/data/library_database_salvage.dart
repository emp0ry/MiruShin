import 'package:sqlite3/common.dart';

/// Copies everything readable from [damaged] into the empty [fresh] database.
///
/// Returns whether every table was read completely. Damage limited to an index
/// loses nothing, because rows are read from the tables and indexes rebuilt.
/// Throws when not even the schema can be read.
bool salvageLibraryDatabase(CommonDatabase damaged, CommonDatabase fresh) {
  final schema = damaged.select(
    'SELECT type, name, sql FROM sqlite_master '
    "WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%'",
  );
  String quote(String name) => '"${name.replaceAll('"', '""')}"';
  final tables = [
    for (final row in schema)
      if (row['type'] == 'table') row,
  ];
  var complete = true;

  fresh.execute('PRAGMA foreign_keys = OFF');
  fresh.execute('BEGIN');
  for (final table in tables) {
    fresh.execute(table['sql'] as String);
    final name = quote(table['name'] as String);
    final columns = [
      for (final row in fresh.select('PRAGMA table_info($name)'))
        quote(row['name'] as String),
    ];
    final insert = fresh.prepare(
      'INSERT OR IGNORE INTO $name (${columns.join(',')}) '
      'VALUES (${List.filled(columns.length, '?').join(',')})',
    );
    bool copy(String order) {
      try {
        final statement = damaged.prepare(
          'SELECT ${columns.join(',')} FROM $name NOT INDEXED $order',
        );
        try {
          final rows = statement.selectCursor();
          while (rows.moveNext()) {
            insert.execute(rows.current.values);
          }
        } finally {
          statement.close();
        }
        return true;
      } on SqliteException {
        return false;
      }
    }

    if (!copy('')) {
      complete = false;
      // Rows after the unreadable page are still reachable from the other end.
      copy('ORDER BY rowid DESC');
    }
    insert.close();
  }
  if (!complete) _forgetIncompleteSync(fresh);
  for (final row in schema) {
    if (row['type'] != 'table') fresh.execute(row['sql'] as String);
  }
  final version = damaged.select('PRAGMA user_version').first.values.first;
  fresh.execute('PRAGMA user_version = $version');
  fresh.execute('COMMIT');
  return complete;
}

/// Lost rows must come back from Drive, so forget which changes this device has
/// already applied. Rows whose parent is gone cannot be used.
void _forgetIncompleteSync(CommonDatabase fresh) {
  fresh.execute(
    "DELETE FROM sync_cursor_records WHERE scope LIKE 'drive.%' "
    "OR scope LIKE 'playback.%'",
  );
  // Removing a row may orphan its own children.
  while (true) {
    final orphans = fresh.select('PRAGMA foreign_key_check');
    if (orphans.isEmpty) return;
    for (final row in orphans) {
      final table = (row['table'] as String).replaceAll('"', '""');
      fresh.execute('DELETE FROM "$table" WHERE rowid = ?', [row['rowid']]);
    }
  }
}
