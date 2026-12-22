import 'dart:async';
import 'dart:js_interop';

import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:flutter/foundation.dart';
import 'package:sqlite3/wasm.dart';
import 'package:web/web.dart' as web;

import 'library_database_salvage.dart';
import 'library_storage_issue.dart';

final _sqlite = Uri.parse('sqlite3.wasm');
final _worker = Uri.parse('drift_worker.js');

/// The storage guard in drift_worker.js announces databases it stopped saving.
final _storage = web.BroadcastChannel('mirushin-library-storage');
final _openNames = <String>{};

void reloadLibraryStorage() {
  // Every tab shares one database worker, so all of them must start again.
  _storage.postMessage('reload'.toJS);
  web.window.location.reload();
}

QueryExecutor openCanonicalLibraryDatabase({
  required String databaseName,
  String? legacyDatabaseName,
}) => DatabaseConnection.delayed(Future(() => _open(databaseName)));

String _currentKey(String base) => 'mirushin.library.current.$base';
String _previousKey(String base) => 'mirushin.library.previous.$base';
String _damagedKey(String base) => 'mirushin.library.damaged.$base';

Future<DatabaseConnection> _open(String base) async {
  final local = web.window.localStorage;
  final current = local.getItem(_currentKey(base)) ?? base;
  var name = current;
  ({Uint8List bytes, bool complete})? salvaged;
  final repairing = local.getItem(_damagedKey(base)) != null;
  if (repairing) {
    // Keep the damaged file as a backup and continue in a new one. Another tab
    // may still be using the old file, so it is never changed or deleted here.
    name = '${base}_${DateTime.now().millisecondsSinceEpoch}';
    try {
      salvaged = await _salvage(current);
    } on Object catch (error) {
      debugPrint('Could not read the damaged library: ${error.runtimeType}');
    }
  }

  final result = await WasmDatabase.open(
    databaseName: name,
    sqlite3Uri: _sqlite,
    driftWorkerUri: _worker,
    initializeDatabase: repairing ? () => salvaged?.bytes : null,
  );
  _openNames.add(name);
  _storage.onmessage = ((web.MessageEvent event) {
    final message = (event.data as JSString?)?.toDart;
    if (message == 'reload') {
      web.window.location.reload();
    } else if (_openNames.contains(message) &&
        libraryStorageIssue.value != LibraryStorageIssue.damaged) {
      libraryStorageIssue.value = LibraryStorageIssue.unsaved;
    }
  }).toJS;

  return result.resolvedExecutor.interceptWith(
    _DamageDetector(
      onDamaged: () {
        local.setItem(_damagedKey(base), '1');
        libraryStorageIssue.value = LibraryStorageIssue.damaged;
      },
      onReady: () async {
        if (!repairing) return;
        if (local.getItem(_damagedKey(base)) == null) {
          // Another tab finished the same repair first.
          libraryStorageIssue.value = LibraryStorageIssue.unsaved;
          return;
        }
        // Switch only after the new file was opened, checked and saved.
        final obsolete = local.getItem(_previousKey(base));
        local
          ..setItem(_currentKey(base), name)
          ..setItem(_previousKey(base), current)
          ..removeItem(_damagedKey(base));
        // Tabs still using the old file must reload to see the new one.
        _storage.postMessage(current.toJS);
        if (salvaged?.complete != true) {
          libraryStorageIssue.value = LibraryStorageIssue.partlyRepaired;
        }
        if (obsolete != null && obsolete != current) {
          web.window.indexedDB.deleteDatabase(obsolete);
        }
      },
    ),
  );
}

Future<({Uint8List bytes, bool complete})?> _salvage(String name) async {
  final probe = await WasmDatabase.probe(
    sqlite3Uri: _sqlite,
    driftWorkerUri: _worker,
    databaseName: name,
  );
  final existing = probe.existingDatabases
      .where((database) => database.$2 == name)
      .firstOrNull;
  final source = existing == null ? null : await probe.exportDatabase(existing);
  if (source == null) return null;

  final sqlite = await WasmSqlite3.loadFromUrl(_sqlite);
  final files = InMemoryFileSystem();
  sqlite.registerVirtualFileSystem(files, makeDefault: true);
  files.xOpen(Sqlite3Filename('/damaged'), SqlFlag.SQLITE_OPEN_CREATE).file
    ..xWrite(source, 0)
    ..xClose();
  final damaged = sqlite.open('/damaged');
  final fresh = sqlite.open('/fresh');
  final bool complete;
  try {
    complete = salvageLibraryDatabase(damaged, fresh);
  } finally {
    damaged.close();
    fresh.close();
  }
  final file = files.xOpen(Sqlite3Filename('/fresh'), 0).file;
  final bytes = Uint8List(file.xFileSize());
  file.xRead(bytes, 0);
  return (bytes: bytes, complete: complete);
}

class _DamageDetector extends QueryInterceptor {
  _DamageDetector({required this.onDamaged, required this.onReady});

  final void Function() onDamaged;
  final Future<void> Function() onReady;
  bool _checked = false;

  Future<T> _watch<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on Object catch (error) {
      if (isDamagedDatabaseError(error)) onDamaged();
      rethrow;
    }
  }

  @override
  Future<bool> ensureOpen(QueryExecutor executor, QueryExecutorUser user) {
    // Also called before every statement and to begin each transaction.
    if (_checked || executor is TransactionExecutor) {
      return super.ensureOpen(executor, user);
    }
    _checked = true;
    return _watch(() async {
      final opened = await super.ensureOpen(executor, user);
      final check = await executor.runSelect('PRAGMA quick_check(1)', []);
      if (check.first.values.first == 'ok') {
        await onReady();
      } else {
        onDamaged();
      }
      return opened;
    });
  }

  @override
  Future<void> commitTransaction(TransactionExecutor inner) =>
      _watch(() => super.commitTransaction(inner));

  @override
  Future<void> runBatched(QueryExecutor executor, BatchedStatements batch) =>
      _watch(() => super.runBatched(executor, batch));

  @override
  Future<void> runCustom(QueryExecutor executor, String sql, List args) =>
      _watch(() => super.runCustom(executor, sql, args));

  @override
  Future<int> runInsert(QueryExecutor executor, String sql, List args) =>
      _watch(() => super.runInsert(executor, sql, args));

  @override
  Future<int> runDelete(QueryExecutor executor, String sql, List args) =>
      _watch(() => super.runDelete(executor, sql, args));

  @override
  Future<int> runUpdate(QueryExecutor executor, String sql, List args) =>
      _watch(() => super.runUpdate(executor, sql, args));

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String sql,
    List args,
  ) => _watch(() => super.runSelect(executor, sql, args));
}
