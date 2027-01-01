@TestOn('vm')
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/application/addon_chapter.dart';
import 'package:mirushin/features/downloads/application/downloaded_reading.dart';
import 'package:mirushin/features/downloads/domain/download_identity.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/reader/reader_document.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
import 'package:mirushin/features/watch/application/resume_choice.dart';
import 'package:shared_preferences/shared_preferences.dart';

const ReaderEdition _edition = (addon: 'books', type: 'manga', title: 'moon');
const _mediaId = 'anilist:manga:27';

DownloadedEpisode _copy(
  int number, {
  String title = 'moon',
  String? id,
  String? team,
  int? volume,
  int? localNumber,
  String status = 'completed',
}) {
  final chapter = id ?? 'c$number';
  final hash = downloadTitleHash('books', 'manga', title);
  return DownloadedEpisode.fromJson({
    'id': downloadChapterId(hash, chapter),
    'mediaId': _mediaId,
    'media': {'id': _mediaId, 'type': 'manga', 'title': 'Moon'},
    'episodeTitle': 'Chapter $number',
    'episodeNumber': number,
    'addonId': 'network:books',
    'kind': 'manga',
    'status': status,
    'episodeData': {
      'networkTitle': title,
      'networkType': 'manga',
      'networkChapter': chapter,
      'networkNumber': localNumber ?? number,
      'networkVolume': ?volume,
      'networkTranslation': ?team,
    },
  });
}

ReaderSourceAdapter _reader(
  DownloadedEpisode row, {
  bool online = false,
  bool legacy = false,
}) => ReaderSourceAdapter(
  identity: online
      ? ['extended', 'books', 'manga', 'moon']
      : legacy
      ? row.oldIdentity
      : row.edition!.identity,
  title: 'Moon',
  chapters: [
    ReaderChapter(legacy ? row.id : row.sourceChapter, row.episodeTitle),
  ],
  index: 0,
  select: (_) {},
  offline: !online,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CanonicalLibraryDatabase db;
  late ReaderRepository repo;
  final first = _copy(1), second = _copy(2), third = _copy(3);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = CanonicalLibraryDatabase(NativeDatabase.memory());
    repo = ReaderRepository(db, 'reader-a');
    addTearDown(db.close);
    addTearDown(repo.dispose);
  });

  test(
    'an ambiguous translation stays pinned to its entry when a tracker is ahead',
    () {
      const rows = [
        {'id': 'en', 'number': 2},
        {'id': 'ru', 'number': 2},
      ];
      expect(portableChapterNumber(rows.first, rows), isNull);
      final choice = _copy(
        2,
        id: 'en',
      ).readingChoice(page: 7, pages: 20, progress: .4, next: '')!;
      final resumed = resumeChapter(
        choice,
        trackerProgress: 3,
        label: (n) => 'Chapter $n',
      );
      expect(resumed!.entry, resumeEntryKey('en'));
      expect(resumed.page, 7);
    },
  );

  test(
    'online to downloads and back preserves the most recent page, zoom and offset',
    () async {
      final online = _reader(second, online: true);
      final offline = _reader(second);
      await repo.save(online, const ReaderPosition(11, zoom: 2, x: .24));
      final state = await OfflineReading.load([first, second], repo);
      expect(state.resume, second.id);
      expect(state.pages[second.id], 11);
      final restored = ReaderPosition.parse(
        await repo.read(offline.book, 'position', offline.chapter.id),
      )!;
      expect(restored.zoom, 2);
      expect(restored.x, .24);
      await repo.save(offline, const ReaderPosition(4, y: .75));
      final point = await repo.read(online.book, 'position');
      expect(point!['slot'], online.chapter.id);
      expect(ReaderPosition.parse(point)!.page, 4);
      expect(ReaderPosition.parse(point)!.y, .75);
      expect(await repo.list(online.book, 'history'), hasLength(1));
      await repo.save(_reader(first), const ReaderPosition(1));
      expect(
        (await OfflineReading.load([first, second], repo)).resume,
        first.id,
      );
      expect(
        (await repo.read(online.book, 'position'))!['slot'],
        readerId('c1'),
      );
    },
  );

  test(
    'direct catalog entry finds old progress from the linked download registry',
    () async {
      await repo.save(_reader(second, legacy: true), const ReaderPosition(11));
      await _edition.adoptDownloads(
        repo,
        null,
        ['c1', 'c2'],
        registered: [second],
      );
      final point = await repo.read(_edition.book, 'position', readerId('c2'));
      expect(ReaderPosition.parse(point)!.page, 11);
    },
  );

  test(
    'preference-only copies recover a single chapter without crossing owners',
    () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(second.pageKey, 11);
      const ids = ['c1', 'c2'];
      expect(_edition.legacyPage(prefs, repo, ids), ['c2', '11']);
      final other = ReaderRepository(db, 'reader-b');
      addTearDown(other.dispose);
      expect(_edition.legacyPage(prefs, other, ids), isNull);
      await prefs.setInt(first.pageKey, 2);
      expect(_edition.legacyPage(prefs, repo, ids), isNull);
    },
  );

  test('invalid v1 data cannot replace a valid online checkpoint', () async {
    final old = _reader(second, legacy: true);
    await repo.save(_reader(second, online: true), const ReaderPosition(11));
    await repo.put(old.book, 'position', old.chapter.id, {'p': -1});
    await _edition.adoptDownloads(repo, _mediaId, ['c2']);
    expect((await repo.read(_edition.book, 'position'))!['p'], 11);
  });

  for (final onlineFirst in [true, false]) {
    test(
      'migrate v1 by source IDs once, newer reread wins, online first=$onlineFirst',
      () async {
        final old = _reader(second, legacy: true);
        final other = _copy(2, title: 'different');
        final oldOther = _reader(other, legacy: true);
        final online = _reader(second, online: true);
        await repo.save(_reader(first, online: true), const ReaderPosition(16));
        await repo.save(_reader(first, legacy: true), const ReaderPosition(7));
        await repo.save(old, const ReaderPosition(11));
        await repo.put(old.book, 'bookmark', 'b', {
          'chapter': old.chapter.id,
          'label': 'Page note',
          ...const ReaderPosition(3).json(),
        });
        await repo.put(old.book, 'done', old.chapter.id, {});
        await repo.save(oldOther, const ReaderPosition(15));
        await repo.save(online, const ReaderPosition(2));
        Future<void> migrate() async {
          if (onlineFirst) {
            await _edition.adoptDownloads(repo, _mediaId, ['c1', 'c2']);
          } else {
            await OfflineReading.load([first, second], repo);
          }
        }

        await migrate();
        expect(
          (await repo.read(online.book, 'position', readerId('c1')))!['p'],
          7,
        );
        expect((await repo.read(online.book, 'position'))!['p'], 2);
        expect(
          (await repo.read(old.book, 'position', oldOther.chapter.id))!['p'],
          15,
        );
        expect(await repo.completedChapters(online.book), {online.chapter.id});
        final mark = await repo.read(online.book, 'bookmark', 'b');
        expect(mark!['chapter'], online.chapter.id);
        expect(mark['label'], 'Page note');
        await repo.remove(online.book, 'bookmark', 'b');
        await repo.remove(online.book, 'history');
        await migrate();
        expect(await repo.list(online.book, 'bookmark'), isEmpty);
        expect(await repo.list(online.book, 'history'), isEmpty);
      },
    );
  }

  test('volume-local numbering allows a turn at an unambiguous reset', () {
    final rows = [_copy(1, volume: 1), _copy(2, volume: 1)];
    bool previous(DownloadedEpisode row) =>
        OfflineChapters([...rows, row], row).adjacent(2, -1);
    expect(previous(_copy(3, volume: 2, localNumber: 1)), isTrue);
    expect(previous(_copy(3, volume: 3, localNumber: 1)), isFalse);
    expect(
      previous(_copy(3, volume: 2, localNumber: 1, team: 'other')),
      isFalse,
    );
    expect(previous(_copy(3, volume: 2, localNumber: 5)), isFalse);
    expect(previous(_copy(4, volume: 2, localNumber: 1)), isFalse);
    expect(previous(_copy(3, localNumber: 1)), isFalse);
  });

  test(
    'resume skips completed chapters only up to a safe downloaded neighbour',
    () async {
      await repo.save(_reader(first), const ReaderPosition(12));
      await repo.put(_edition.book, 'done', readerId('c1'), {});
      Future<String?> next(List<DownloadedEpisode> rows) async =>
          (await OfflineReading.load(rows, repo)).resume;
      expect(await next([second, first, third]), second.id);
      expect(await next([first, third]), isNull);
      expect(await next([first, _copy(2, status: 'failed'), third]), isNull);
      expect(await next([first, _copy(2, title: 'different')]), isNull);
      expect(await next([first, _copy(2, team: 'other')]), isNull);
      expect(await next([first, second, _copy(2, id: 'c2-alt')]), isNull);
      await repo.put(_edition.book, 'done', readerId('c2'), {});
      expect(await next([first, second, third]), third.id);
      expect(await next([first, second]), isNull);
    },
  );

  test(
    'isolates profiles, chapters, translations and editions with the same numbering',
    () async {
      final other = ReaderRepository(db, 'reader-b');
      addTearDown(other.dispose);
      final prefs = await SharedPreferences.getInstance();
      await repo.save(_reader(second), const ReaderPosition(11));
      await second.savePage(prefs, repo, 11);
      expect((await OfflineReading.load([second], other)).resume, isNull);
      expect(
        (await OfflineReading.load([
          _copy(2, id: 'other'),
          _copy(2, title: 'other'),
        ], repo)).resume,
        isNull,
      );
      expect((await OfflineReading.load([_copy(3)], repo)).resume, isNull);
      expect(await other.read(_edition.book, 'position'), isNull);
      expect(
        (await OfflineReading.load([first, second], repo)).resume,
        second.id,
      );
      expect(prefs.getStringList(repo.scoped(_edition.checkpointKey)), [
        'c2',
        '11',
      ]);
      final choice = second.readingChoice(
        page: 11,
        pages: 20,
        progress: .6,
        next: 'Chapter 3',
      )!;
      expect(choice.entry, resumeEntryKey('c2'));
      expect(choice.title!.id, 'moon');
      expect(choice.page, 11);
    },
  );

  test(
    'legacy download without source IDs still uses its own checkpoint',
    () async {
      final legacy = second.copyWith(episodeData: {});
      await repo.save(_reader(legacy, legacy: true), const ReaderPosition(11));
      final state = await OfflineReading.load([first, legacy], repo);
      expect(state.pages[legacy.id], 11);
      expect(state.resume, legacy.id);
      expect(await repo.read(_edition.book, 'position'), isNull);
    },
  );
}
