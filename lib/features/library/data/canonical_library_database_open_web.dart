import 'dart:async';
import 'dart:js_interop';

import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:flutter/foundation.dart';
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
String _damagedKey(String base) => 'mirushin.library.damaged.$base';

/// The unfinished copy of a repair, and how often a repair was started.
String _copyKey(String base) => 'mirushin.library.copy.$base';
String _attemptsKey(String base) => 'mirushin.library.attempts.$base';

Future<DatabaseConnection> _open(String base) async {
  final local = web.window.localStorage;
  final current = local.getItem(_currentKey(base)) ?? base;
  final repairing = local.getItem(_damagedKey(base)) != null;
  // Keep the damaged file as a backup and continue in a new one. Another tab
  // may still be using the old file, so it is never changed or deleted here.
  final name = repairing
      ? '${base}_${DateTime.now().millisecondsSinceEpoch}'
      : current;
  var attempt = 0;
  if (repairing) {
    libraryStorageIssue.value = LibraryStorageIssue.repairing;
    attempt = int.tryParse(local.getItem(_attemptsKey(base)) ?? '') ?? 0;
    local
      ..setItem(_attemptsKey(base), '${attempt + 1}')
      ..setItem(_copyKey(base), name);
  }

  final result = await _openFile(name);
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
      repair: !repairing
          ? null
          : (fresh) async {
              // Two interrupted repairs mean that this device cannot finish
              // one. Start empty then, instead of never opening the library.
              final complete = attempt < 2 && await _salvage(current, fresh);
              if (local.getItem(_copyKey(base)) != name) {
                // Another tab started the same repair later and will finish it.
                libraryStorageIssue.value = LibraryStorageIssue.unsaved;
                return;
              }
              local
                ..setItem(_currentKey(base), name)
                ..removeItem(_copyKey(base))
                ..removeItem(_attemptsKey(base))
                ..removeItem(_damagedKey(base));
              // Tabs still using the old file must reload to see the new one.
              _storage.postMessage(current.toJS);
              libraryStorageIssue.value = complete
                  ? null
                  : LibraryStorageIssue.partlyRepaired;
              _deleteCopies(base, except: {name, current}).ignore();
            },
    ),
  );
}

Future<WasmDatabaseResult> _openFile(String name, {bool migrate = true}) =>
    WasmDatabase.open(
      databaseName: name,
      sqlite3Uri: _sqlite,
      driftWorkerUri: _worker,
      enableMigrations: migrate,
    );

/// Removes unfinished repairs and older backups of the same library.
Future<void> _deleteCopies(String base, {required Set<String> except}) async {
  final copy = RegExp('^${RegExp.escape(base)}(_\\d{13})?\$');
  final found = await web.window.indexedDB.databases().toDart;
  for (final name in found.toDart.map((database) => database.name)) {
    if (copy.hasMatch(name) && !except.contains(name)) {
      web.window.indexedDB.deleteDatabase(name);
    }
  }
}

Future<bool> _salvage(String name, QueryExecutor fresh) async {
  QueryExecutor? damaged;
  try {
    damaged = (await _openFile(name, migrate: false)).resolvedExecutor;
    return await salvageLibraryDatabase(damaged, fresh);
  } on Object catch (error) {
    debugPrint('Could not read the damaged library: $error');
    return false;
  } finally {
    // Frees its memory in the worker. Nothing depends on when that happens.
    damaged?.close().ignore();
  }
}

class _DamageDetector extends QueryInterceptor {
  _DamageDetector({required this.onDamaged, required this.repair});

  final void Function() onDamaged;
  final Future<void> Function(QueryExecutor fresh)? repair;
  QueryExecutor? _database;
  Future<bool>? _opened;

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
    // Transactions are opened here as well. Only the database itself is
    // checked, and everything else waits until a repair has finished.
    if (!identical(_database ??= executor, executor)) {
      return super.ensureOpen(executor, user);
    }
    return _opened ??=
        _watch(() async {
          final opened = await super.ensureOpen(executor, user);
          await repair?.call(executor);
          // A large file takes a while, so the library does not wait for this.
          _watch(() async {
            final check = await executor.runSelect('PRAGMA quick_check(1)', []);
            if (check.first.values.first != 'ok') onDamaged();
          }).ignore();
          return opened;
        }).onError<Object>((error, stack) {
          _opened = null; // The next statement tries again.
          Error.throwWithStackTrace(error, stack);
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
