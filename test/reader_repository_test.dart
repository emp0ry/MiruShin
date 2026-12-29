@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/library/data/canonical_library_database_open_io.dart';
import 'package:mirushin/features/mirushin_id/application/mirushin_id_controller.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';
import 'package:mirushin/features/reader/reader_document.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

class _Server extends Fake implements MirushinIdClient {
  int requests = 0;
  bool offline = false;
  final records = <String, ReaderMap>{};
  @override
  Future<ReaderMap> reader(
    String owner, {
    String? book,
    int? expected,
    ReaderMap? data,
    bool erase = false,
  }) async {
    requests++;
    if (offline) throw StateError('offline');
    expect(owner, 'owner');
    if (erase) {
      records.clear();
      return {'erased': true};
    }
    final old = records[book] ?? {'revision': 0, 'data': <String, dynamic>{}};
    if (data == null) return old;
    if (expected != old['revision']) return {...old, 'conflict': true};
    return records[book!] = {'revision': expected! + 1, 'data': data};
  }
}

class _Account extends Fake implements MirushinIdController {
  @override
  final _Server client = _Server();
  @override
  ReaderMap get account => {'reader_sync_version': 1};
  @override
  bool get syncEnabled => true;
  @override
  User? user = const User(
    id: 'owner',
    appMetadata: {},
    userMetadata: {},
    aud: '',
    createdAt: '',
  );
}

void main() {
  test(
    'reader consent survives a full database restart for the same profile',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'mirushin-reader-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/library.sqlite');
      final identity = _Account();
      Future<void> launch(bool expected, {bool? save}) async {
        final db = CanonicalLibraryDatabase(
          canonicalLibraryNativeConnection(file),
        );
        final owner = readerId(['anilist:1', identity.user!.id]);
        final repo = ReaderRepository(db, owner, identity: identity);
        try {
          expect(await repo.consentChanges.first, expected);
          await repo.prepareForReading(readerId('next book'));
          expect(identity.client.requests > 0, expected);
          identity.client.requests = 0;
          for (final other in [
            readerId(['anilist:2', identity.user!.id]),
            readerId(['anilist:1', 'different account']),
          ]) {
            final separate = ReaderRepository(db, other);
            expect(await separate.consent, isFalse);
            separate.dispose();
          }
          if (save != null) await repo.setConsent(save);
        } finally {
          repo.dispose();
          await db.close();
        }
      }

      await launch(false, save: true);
      await launch(true);
      await launch(true, save: false);
      await launch(false);
    },
  );

  test(
    'reader and account switches observe saves, reopens and deletion',
    () async {
      final db = CanonicalLibraryDatabase(NativeDatabase.memory());
      final identity = _Account();
      final repo = ReaderRepository(db, 'profile', identity: identity);
      addTearDown(db.close);
      addTearDown(repo.dispose);
      final reader = StreamIterator(repo.consentChanges);
      final account = StreamIterator(repo.consentChanges);
      addTearDown(reader.cancel);
      addTearDown(account.cancel);
      Future<void> both(bool enabled) async {
        for (final screen in [reader, account]) {
          expect(await screen.moveNext(), isTrue);
          expect(screen.current, enabled);
        }
      }

      await both(false);
      await repo.setConsent(true);
      await both(true);
      identity.client.offline = true;
      await repo.prepareForReading('another chapter');
      expect(await repo.consentChanges.first, isTrue);
      identity.client.offline = false;
      await repo.erase();
      await both(false);
      expect(await repo.consentChanges.first, isFalse);
    },
  );

  test('a failed pull leaves local progress and read markers usable', () async {
    final db = CanonicalLibraryDatabase(NativeDatabase.memory());
    final identity = _Account();
    final repo = ReaderRepository(db, 'offline', identity: identity);
    addTearDown(db.close);
    addTearDown(repo.dispose);
    final book = readerId('book'), chapter = readerId('chapter');
    await repo.put(book, 'position', chapter, ReaderPosition(3).json());
    await repo.put(book, 'done', readerId('previous'), {'done': true});
    await repo.setConsent(true);
    identity.client.offline = true;
    await repo.prepareForReading(book);
    expect(identity.client.requests, greaterThan(0));
    expect(ReaderPosition.parse(await repo.read(book, 'position'))!.page, 3);
    expect(await repo.completedChapters(book), {readerId('previous')});
  });

  test(
    'legacy checkpoints migrate once and are isolated after account switches',
    () async {
      SharedPreferences.setMockInitialValues({
        'resume': ['one', '2'],
      });
      final prefs = await SharedPreferences.getInstance();
      expect(readerCheckpointKey(prefs, 'resume', 'a'), 'resume');
      expect(readerCheckpointKey(prefs, 'resume', 'b'), 'resume.b');
      await prefs.setStringList('resume.a', ['two', '4']);
      expect(readerCheckpointKey(prefs, 'resume', 'a'), 'resume.a');
      expect(
        prefs.getStringList(readerCheckpointKey(prefs, 'resume', 'b')),
        isNull,
      );
    },
  );
  test(
    'consent, revision races, local bookmarks, device settings, erase and logout',
    () async {
      final db = CanonicalLibraryDatabase(NativeDatabase.memory());
      final identity = _Account();
      final server = identity.client;
      final a = ReaderRepository(db, 'deviceA', identity: identity);
      final b = ReaderRepository(db, 'deviceB', identity: identity);
      addTearDown(db.close);
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      final book = readerId('book'), chapter = readerId('chapter');
      Future<void> write(ReaderRepository device, int page) => device.put(
        book,
        'position',
        chapter,
        ReaderPosition(page, y: .42, zoom: 2).json(),
      );
      await write(a, 1);
      await a.put(book, 'options', '', {'size': 23, 'awake': 1});
      await a.put(book, 'bookmark', 'slot', {'label': 'private'});
      await a.put(book, 'history', 'slot', {'title': 'private'});
      await a.prepare(book);
      await a.sync(book);
      expect(server.requests, 0);
      await a.setConsent(true);
      await a.sync(book);
      expect(server.records[book]!['data']['options'], {'size': 23});
      expect(jsonEncode(server.records), isNot(contains('private')));
      await b.prepare(book);
      expect(await b.read(book, 'position'), isNull);
      await b.setConsent(true);
      final before = server.requests;
      await Future.wait([b.prepare(book), b.prepare(book)]);
      await b.prepare(book);
      expect(server.requests - before, 2);
      expect(ReaderPosition.parse(await b.read(book, 'position'))!.y, .42);
      expect(await b.list(book, 'history'), isEmpty);
      expect(await b.list(book, 'bookmark'), isEmpty);
      await b.put(book, 'options', '', {'size': 23, 'pinned': 1});
      await write(a, 3);
      await write(b, 4);
      await a.sync(book);
      expect((await b.sync(book))!['revision'], 2);
      expect(b.conflict(book), true);
      await write(a, 5);
      await a.sync(book);
      expect((await b.sync(book, keepLocal: true))!['revision'], 3);
      expect((await b.read(book, 'position'))!['p'], 4);
      expect(await b.sync(book, keepLocal: false), isNull);
      expect((await b.read(book, 'position'))!['p'], 5);
      expect((await b.read(book, 'options'))!['pinned'], 1);
      expect(b.conflict(book), false);
      await a.erase();
      expect(server.records, isEmpty);
      expect(await a.consent, false);
      expect((await a.list(book, 'bookmark')).single['label'], 'private');
      final after = server.requests;
      identity.user = null;
      await b.sync(book);
      expect(server.requests, after);
    },
  );

  test(
    'chapter re-entry and device-only data stay scoped and out of cloud snapshots',
    () async {
      final db = CanonicalLibraryDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final a = ReaderRepository(db, 'first'),
          b = ReaderRepository(db, 'second');
      final chapters = [
        ReaderChapter('ch/1', 'First'),
        ReaderChapter('ch/2', 'Second'),
      ];
      ReaderSourceAdapter source(int i) => ReaderSourceAdapter(
        identity: ['demo', 'secret edition'],
        title: 'Secret title',
        chapters: chapters,
        index: i,
        select: (_) {},
      );
      final book = source(0).book;
      expect(await a.consent, isFalse);
      await a.save(
        source(0),
        const ReaderPosition(2, x: .3, y: .781, zoom: 2.1),
      );
      await a.save(source(1), const ReaderPosition(5, character: 456));
      await a.put(book, 'bookmark', 'one', {'label': 'secret bookmark'});
      await a.put(book, 'options', '', {
        'size': 24,
        'awake': 1,
        'unknown': 'private',
      });
      expect(await b.list(book, 'position'), isEmpty);
      expect(await b.list(book, 'bookmark'), isEmpty);
      expect((await a.list(book, 'history')).length, 2);
      expect(
        ReaderPosition.parse(
          await a.read(book, 'position', chapters.first.id),
        )!.y,
        .781,
      );
      final snapshot = await a.snapshot(book);
      expect(snapshot['options'], {'size': 24});
      expect(snapshot['point']['chapter'], chapters.last.id);
      expect(snapshot['point']['c'], 456);
      expect(jsonEncode(snapshot), isNot(contains('secret')));
      expect(jsonEncode(snapshot), isNot(contains(chapters.first.id)));
      await a.remove(book, 'history');
      expect(await a.snapshot(book), snapshot);
      await a.setConsent(true);
      expect(await b.consent, false);
      await a.setConsent(false);
      expect(await a.consent, false);
      expect(await a.sync(book), isNull);
    },
  );
  test(
    'v3 migration creates the reader storage and preserves library data',
    () async {
      final db = CanonicalLibraryDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute('PRAGMA user_version=3');
            raw.execute(
              "CREATE TABLE marker(value TEXT); INSERT INTO marker VALUES ('existing')",
            );
          },
        ),
      );
      addTearDown(db.close);
      final store = ReaderRepository(db, 'local');
      await store.put('', 'options', '', {'size': 22});
      expect((await store.read('', 'options'))!['size'], 22);
      expect(
        (await db.customSelect('SELECT * FROM marker').getSingle())
            .data['value'],
        'existing',
      );
      expect(
        (await db.customSelect('PRAGMA user_version').getSingle())
            .data['user_version'],
        4,
      );
    },
  );
}
