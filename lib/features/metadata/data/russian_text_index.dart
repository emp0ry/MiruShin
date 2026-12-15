import 'dart:convert';
import 'dart:isolate';

import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

/// Rebuildable public data in its own file. Connections are short-lived so
/// clearing the metadata cache never depends on a live library workspace.
final class RussianTextIndex {
  RussianTextIndex({String? file}) : _file = file;
  String? _file;
  static const limit = 8192;
  static const byteLimit = 8 * 1024 * 1024;
  Future<String> _path() async => _file ??=
      '${(await getApplicationSupportDirectory()).path}/shikimori-ru-v3.sqlite';

  Future<Map<String, dynamic>> read(List<String> keys, int now) async {
    final path = await _path();
    return Isolate.run(() => _access(path, keys, const {}, now));
  }

  Future<void> write(Map<String, dynamic> rows, int now) async {
    final path = await _path();
    await Isolate.run(() => _access(path, const [], rows, now));
  }

  Future<void> clear() async {
    final path = await _path();
    await Isolate.run(() {
      final db = sqlite3.open(path);
      try {
        db.execute('DROP TABLE IF EXISTS titles');
        db.execute('VACUUM');
      } finally {
        db.close();
      }
    });
  }

  static Map<String, dynamic> _access(
    String path,
    List<String> keys,
    Map<String, dynamic> rows,
    int now,
  ) {
    final db = sqlite3.open(path);
    try {
      db.execute('PRAGMA busy_timeout=1000');
      db.execute(
        'CREATE TABLE IF NOT EXISTS titles (id TEXT PRIMARY KEY, body TEXT NOT NULL, used INTEGER NOT NULL, size INTEGER NOT NULL)',
      );
      db.execute('CREATE INDEX IF NOT EXISTS by_recency ON titles(used,id)');
      final result = <String, dynamic>{};
      db.execute('BEGIN IMMEDIATE');
      if (rows.isNotEmpty) {
        final put = db.prepare('INSERT OR REPLACE INTO titles VALUES(?,?,?,?)');
        try {
          for (final e in rows.entries) {
            final body = jsonEncode(e.value);
            put.execute([
              e.key,
              body,
              now,
              utf8.encode(body).length + e.key.length,
            ]);
          }
        } finally {
          put.close();
        }
        final totals = db
            .select('SELECT count(*) AS n, sum(size) AS bytes FROM titles')
            .single;
        var n = totals['n'] as int;
        var bytes = totals['bytes'] as int;
        if (n > limit || bytes > byteLimit) {
          for (final old in db.select(
            'SELECT id,size FROM titles ORDER BY used,id',
          )) {
            if (n <= limit && bytes <= byteLimit) break;
            db.execute('DELETE FROM titles WHERE id=?', [old['id']]);
            n--;
            bytes -= old['size'] as int;
          }
        }
      }
      for (int at = 0; at < keys.length; at += 400) {
        final chunk = keys.skip(at).take(400).toList();
        final marks = List.filled(chunk.length, '?').join(',');
        for (final row in db.select(
          'SELECT id,body FROM titles WHERE id IN ($marks)',
          chunk,
        )) {
          try {
            result[row['id'] as String] = jsonDecode(row['body'] as String);
          } on FormatException {
            db.execute('DELETE FROM titles WHERE id=?', [row['id']]);
          }
        }
        db.execute('UPDATE titles SET used=? WHERE id IN ($marks) AND used<?', [
          now,
          ...chunk,
          now - 60000,
        ]);
      }
      db.execute('COMMIT');
      return result;
    } finally {
      db.close();
    }
  }
}
