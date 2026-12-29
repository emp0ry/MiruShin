import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/utils/serial_async_executor.dart';
import '../library/application/canonical_library_repository.dart';
import '../library/data/canonical_library_database.dart';
import '../mirushin_id/application/mirushin_id_controller.dart';
import 'reader_document.dart';

typedef ReaderMap = Map<String, dynamic>;

// Home and title cards can look up their legacy keys without opening Drift.
final readerOwnerProvider = Provider<String>((ref) {
  final workspace = ref.watch(
    libraryWorkspaceScopeProvider.select((s) => s.workspaceId),
  );
  final identity = ref.watch(mirushinIdProvider);
  final owner = identity?.user?.id;
  void changed() {
    if (identity?.user?.id != owner) ref.invalidateSelf();
  }

  identity?.addListener(changed);
  ref.onDispose(() => identity?.removeListener(changed));
  return readerId([workspace, owner]);
});

final readerRepositoryProvider = Provider<ReaderRepository?>((ref) {
  final repo = ReaderRepository(
    ref.watch(canonicalLibraryDatabaseProvider),
    ref.watch(readerOwnerProvider),
    identity: ref.watch(mirushinIdProvider),
  );
  ref.onDispose(repo.dispose);
  return repo;
});

// One workspace may claim an old unscoped checkpoint. Other profiles must
// never import the value written for rollback by an already migrated client.
String readerCheckpointKey(
  SharedPreferences prefs,
  String legacy,
  String owner,
) {
  final key = '$legacy.$owner';
  if (prefs.containsKey(key)) return key;
  if (prefs.containsKey(legacy) &&
      (prefs.getString('$legacy.owner') ?? owner) == owner) {
    if (!prefs.containsKey('$legacy.owner')) {
      prefs.setString('$legacy.owner', owner).ignore();
    }
    return legacy;
  }
  return key;
}

class ReaderRepository {
  ReaderRepository(this.db, this.owner, {this.identity})
    : account = identity?.user?.id;
  final CanonicalLibraryDatabase db;
  final String owner;
  final MirushinIdController? identity;
  final String? account;
  final _writes = SerialAsyncExecutor();
  final _network = SerialAsyncExecutor();
  final _timers = <String, Timer>{};
  final _pending = <String>{};
  final _conflicts = <String, ReaderMap>{};
  DateTime? _lastPush;
  final _preparing = <String, Future<void>>{};
  String? _lastPrepared;
  DateTime? _preparedAt;
  void _cancel() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _pending.clear();
    _conflicts.clear();
    _lastPrepared = null;
    _preparing.clear();
  }

  String scoped(String legacy) => '$legacy.$owner';
  String checkpointKey(SharedPreferences prefs, String legacy) =>
      readerCheckpointKey(prefs, legacy, owner);

  Future<void> saveCheckpoint(
    SharedPreferences prefs,
    String legacy,
    List<String> value, {
    List<String>? scopedValue,
  }) async {
    if (_closed) return;
    await prefs.setStringList(scoped(legacy), scopedValue ?? value);
    await prefs.setString('$legacy.owner', owner);
    await prefs.setStringList(legacy, value);
  }

  /// A delayed or failed remote pull must not bypass local checkpoints.
  Future<void> prepareForReading(String book) async {
    if (!supported) return;
    try {
      await prepare(book).timeout(const Duration(seconds: 2));
    } on Object {
      // Local reads remain available. An explicit sync can report errors.
    }
  }

  // A picker and the chapter it opens share the same short-lived pull.
  Future<void> prepare(String book) {
    if (!supported ||
        (_lastPrepared == book &&
            _preparedAt != null &&
            DateTime.now().difference(_preparedAt!) <
                const Duration(seconds: 15))) {
      return Future.value();
    }
    return _preparing.putIfAbsent(
      book,
      () => _pull(book).whenComplete(() {
        _preparing.remove(book);
      }),
    );
  }

  Future<void> _pull(String book) async {
    if (!supported || !await consent) return;
    for (final key in {'', book}) {
      final conflict = await sync(key, pullOnly: true);
      if (conflict != null) _conflicts[key] = conflict;
    }
    _lastPrepared = book;
    _preparedAt = DateTime.now();
  }

  bool conflict(String book) =>
      _conflicts.containsKey(book) || _conflicts.containsKey('');
  Future<void> ready() => _writes.run(() async {});

  bool _closed = false;
  bool get connected =>
      !_closed &&
      account != null &&
      identity?.user?.id == account &&
      identity?.syncEnabled == true;
  bool get supported =>
      connected && identity?.account?['reader_sync_version'] == 1;
  void dispose() {
    _closed = true;
    unawaited(_consentUpdates.close());
    _cancel();
  }

  Future<List<ReaderMap>> list(
    String book,
    String kind, {
    String? slot,
    int limit = 5000,
    bool includeChanged = false,
  }) async {
    final rows = await db
        .customSelect(
          'SELECT slot,payload,changed FROM reader_state WHERE owner=? AND book=? AND kind=? '
          '${slot == null ? '' : 'AND slot=? '}ORDER BY changed DESC LIMIT ?',
          variables: [
            Variable(owner),
            Variable(book),
            Variable(kind),
            if (slot != null) Variable(slot),
            Variable(limit),
          ],
        )
        .get();
    final out = <ReaderMap>[];
    for (final row in rows) {
      try {
        final value = jsonDecode(row.read<String>('payload'));
        if (value is ReaderMap) {
          out.add({
            ...value,
            'slot': row.read<String>('slot'),
            if (includeChanged) 'changed': row.read<int>('changed'),
          });
        }
      } on FormatException {
        continue;
      }
    }
    return out;
  }

  /// Older downloads used a book per library item and a slot per local file.
  /// Only move rows whose original chapter can be identified. Preserve their
  /// timestamps so opening a download cannot overwrite a more recent reread.
  Future<void> adoptDownloadedChapters({
    required String oldBook,
    required String book,
    required Map<String, String> Function() chapterSlots,
  }) => _writes.run(() async {
    if (_closed || oldBook == book) return;
    await db.transaction(() async {
      final rows = await db
          .customSelect(
            "SELECT kind,slot,payload,changed FROM reader_state WHERE owner=? AND book=? "
            "AND kind IN ('position','history','done','bookmark','options')",
            variables: [Variable(owner), Variable(oldBook)],
          )
          .get();
      if (rows.isEmpty || _closed) return;
      final slots = chapterSlots();
      if (slots.isEmpty) return;
      // A library item may contain several editions under the old key. Only
      // transfer book-wide settings if the existing chapters all match.
      final positions = rows.where((r) => r.read<String>('kind') == 'position');
      final transferOptions =
          positions.isNotEmpty &&
          positions.every((r) => slots.containsKey(r.read<String>('slot')));
      for (final row in rows) {
        final kind = row.read<String>('kind');
        final oldSlot = row.read<String>('slot');
        var slot = slots[oldSlot];
        var data = row.read<String>('payload');
        try {
          final payload = jsonDecode(data);
          if (payload is! ReaderMap) continue;
          if ((kind == 'position' || kind == 'history') &&
              ReaderPosition.parse(payload) == null) {
            continue;
          }
          if (kind == 'bookmark') {
            final chapter = slots[payload['chapter']];
            if (chapter == null) continue;
            data = jsonEncode({...payload, 'chapter': chapter});
            slot = oldSlot;
          } else if (kind == 'options' && transferOptions) {
            slot = oldSlot;
          }
        } on FormatException {
          continue;
        }
        if (slot == null) continue;
        await db.customStatement(
          'INSERT INTO reader_state(owner,book,kind,slot,payload,changed) VALUES(?,?,?,?,?,?) '
          'ON CONFLICT(owner,book,kind,slot) DO UPDATE SET '
          'payload=excluded.payload,changed=excluded.changed '
          'WHERE excluded.changed > reader_state.changed',
          [owner, book, kind, slot, data, row.read<int>('changed')],
        );
        await db.customStatement(
          'DELETE FROM reader_state WHERE owner=? AND book=? AND kind=? AND slot=?',
          [owner, oldBook, kind, oldSlot],
        );
      }
    });
  });

  Future<Set<String>> completedChapters(String book) async => {
    for (final row in await list(book, 'done')) row['slot'] as String,
  };

  Future<ReaderMap?> read(String book, String kind, [String? slot]) async =>
      (await list(book, kind, slot: slot, limit: 1)).firstOrNull;

  Future<void> put(
    String book,
    String kind,
    String slot,
    Map data,
  ) => _writes.run(
    () => db.customStatement(
      'INSERT OR REPLACE INTO reader_state(owner,book,kind,slot,payload,changed) VALUES(?,?,?,?,?,?)',
      [
        owner,
        book,
        kind,
        slot,
        jsonEncode(data),
        DateTime.now().microsecondsSinceEpoch,
      ],
    ),
  );
  Future<void> remove(String book, String kind, [String? slot]) => _writes.run(
    () => db.customStatement(
      'DELETE FROM reader_state WHERE owner=? AND book=? AND kind=? ${slot == null ? '' : 'AND slot=?'}',
      [owner, book, kind, ?slot],
    ),
  );
  Future<void> save(
    ReaderSourceAdapter source,
    ReaderPosition position, {
    bool recordVisit = true,
  }) async {
    await put(source.book, 'position', source.chapter.id, position.json());
    if (recordVisit) {
      await put(source.book, 'history', source.chapter.id, position.json());
    }
    if (!source.offline) schedule(source.book);
  }

  Future<bool> get consent async =>
      (await read('', 'consent'))?['enabled'] == true;

  // Both settings screens observe the same saved choice. Read it on each
  // opening and after a successful write, never from another profile's UI.
  final _consentUpdates = StreamController<bool>.broadcast();
  late final Stream<bool> consentChanges = Stream<bool>.multi((events) {
    if (_closed) {
      events.close();
      return;
    }
    final subscription = _consentUpdates.stream.listen(
      events.add,
      onDone: () {
        events.onCancel = null;
        events.close();
      },
    );
    events.onCancel = subscription.cancel;
    unawaited(
      _writes
          .run(() => consent)
          .then(
            (value) {
              if (!_closed && !events.isClosed) events.add(value);
            },
            onError: (Object error, StackTrace trace) {
              if (!_closed && !events.isClosed) events.addError(error, trace);
            },
          ),
    );
  });

  Future<void> setConsent(bool value) async {
    if (_closed) return;
    _cancel();
    await put('', 'consent', '', {'enabled': value});
    if (!_closed) _consentUpdates.add(value);
  }

  Future<void> erase() async {
    await setConsent(false);
    await _network.run(() async {
      if (!supported) throw StateError('Unavailable');
      await identity!.client.reader(account!, erase: true);
      await db.customStatement(
        "DELETE FROM reader_state WHERE owner=? AND kind='revision'",
        [owner],
      );
    });
  }

  void schedule(String book, {bool now = false}) {
    if (!supported || _conflicts.containsKey(book)) return;
    _pending.add(book);
    if (_timers.containsKey(book) && !now) return;
    _timers.remove(book)?.cancel();
    final delay = now ? Duration.zero : const Duration(seconds: 45);
    _timers[book] = Timer(delay, () async {
      _timers.remove(book);
      if (!_pending.remove(book) || !supported) return;
      try {
        if (!await consent) return;
        final result = await sync(book, automatic: true);
        if (result != null) _conflicts[book] = result;
      } on Object {
        // The local row remains dirty. A later read or foreground edit retries.
      }
    });
  }

  // A title snapshot is projected from a strict allowlist. No history,
  // labels, bookmarks, original chapter identifiers or text leave this DB.
  Future<ReaderMap> snapshot(String book) async {
    final row = await read(book, 'position');
    final point = ReaderPosition.parse(row);
    final options = await read(book, 'options');
    return {
      if (point != null && row != null)
        'point': {'chapter': row['slot'], ...point.json()},
      if (options != null)
        'options': (ReaderPreferences()..apply(options)).json(portable: true),
    };
  }

  Future<ReaderMap?> sync(
    String book, {
    bool? keepLocal,
    bool pullOnly = false,
    bool automatic = false,
  }) => _network.run(() async {
    if (!supported || !await consent || !supported) return null;
    await ready();
    final client = identity!.client;
    final local = await snapshot(book);
    final base = await read(book, 'revision');
    if (!supported || !await consent) return null;
    if (automatic && _lastPush != null) {
      final wait = _lastPush!
          .add(const Duration(minutes: 4))
          .difference(DateTime.now());
      if (!wait.isNegative) {
        _timers.remove(book)?.cancel();
        _timers[book] = Timer(wait, () => schedule(book, now: true));
        return null;
      }
    }
    final remote = await client.reader(account!, book: book);
    if (!supported || !await consent) return null;
    final version = remote['revision'] as int;
    final raw = remote['data'] as ReaderMap;
    if (raw.containsKey('point')) {
      final p = raw['point'];
      if (book.isEmpty ||
          ReaderPosition.parse(p) == null ||
          p['chapter'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(p['chapter'] as String)) {
        throw const FormatException('Invalid cloud checkpoint');
      }
    }
    final data = <String, dynamic>{
      if (raw['point'] is Map && ReaderPosition.parse(raw['point']) != null)
        'point': {
          'chapter': raw['point']['chapter'],
          ...ReaderPosition.parse(raw['point'])!.json(),
        },
      if (raw['options'] is Map)
        'options': (ReaderPreferences()..apply(raw['options'], portable: true))
            .json(portable: true),
    };
    if (!supported || !await consent) return null;
    final last = base?['hash'];
    final hash = readerId(local);
    final dirty = last == null ? local.isNotEmpty : hash != last;
    final updated = version != (base?['number'] ?? 0);
    if (keepLocal != null &&
        _conflicts[book] != null &&
        _conflicts[book]!['revision'] != version) {
      _conflicts[book] = remote;
      return remote;
    }
    if (keepLocal == null &&
        dirty &&
        updated &&
        data.isNotEmpty &&
        readerId(data) != hash) {
      _conflicts[book] = remote;
      return remote;
    }
    _conflicts.remove(book);
    if (automatic && updated && !dirty) return null;
    if (keepLocal == false || (keepLocal == null && updated && !dirty)) {
      if (readerId(await snapshot(book)) != hash ||
          !supported ||
          !await consent) {
        return remote;
      }
      final row = data['point'];
      final point = ReaderPosition.parse(row);
      if (point != null && row is Map && row['chapter'] is String) {
        await put(book, 'position', row['chapter'] as String, point.json());
      }
      final options = data['options'];
      if (options == null && book.isNotEmpty) await remove(book, 'options');
      if (options is Map) {
        final prefs = ReaderPreferences()..apply(options, portable: true);
        final existing = await read(book, 'options');
        for (final key in ReaderOption.values.where((k) => !k.portable)) {
          if (existing?[key.name] is int) {
            prefs[key] = existing![key.name] as int;
          }
        }
        await put(book, 'options', '', prefs.json());
      }
      await put(book, 'revision', '', {
        'number': version,
        'hash': readerId(await snapshot(book)),
      });
    } else if (dirty || keepLocal == true) {
      if (pullOnly || !supported || !await consent) return null;
      final response = await client.reader(
        account!,
        book: book,
        expected: version,
        data: local,
      );
      if (response['conflict'] == true) {
        _conflicts[book] = response;
        return response;
      }
      _lastPush = DateTime.now();
      if (!supported || !await consent) return null;
      await put(book, 'revision', '', {
        'number': response['revision'],
        'hash': hash,
      });
    }
    return null;
  });
}
