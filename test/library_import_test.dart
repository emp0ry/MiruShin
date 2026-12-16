import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/application/library_import_catalog.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/library/domain/library_import.dart';
import 'package:mirushin/features/metadata/data/shikimori_client.dart';
import 'package:mirushin/features/profile/application/anilist_profile_export.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/features/tracking/domain/tracking_sync_models.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';

const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<myanimelist>
 <myinfo><user_name>another account</user_name></myinfo>
 <anime>
  <series_animedb_id>21</series_animedb_id>
  <series_title><![CDATA[One & Two]]></series_title><series_type>TV</series_type>
  <my_watched_episodes>26</my_watched_episodes><my_status>Watching</my_status>
  <my_comments>A &amp; B</my_comments><my_score>8</my_score>
  <my_start_date>2024-06-07</my_start_date><my_finish_date>0000-00-00</my_finish_date>
 </anime>
 <manga>
  <manga_mangadb_id>21</manga_mangadb_id><manga_title>マンガ</manga_title>
  <manga_volumes>5</manga_volumes><manga_chapters>55</manga_chapters>
  <my_read_volumes>3</my_read_volumes><my_read_chapters>29</my_read_chapters>
  <my_status>Reading</my_status><my_times_read>2</my_times_read>
  <my_rereadingg>1</my_rereadingg>
 </manga>
</myanimelist>''';
const json = '''[
 {"target_id":9,"target_type":"Anime","target_title":"First","episodes":12,"status":"completed","text":"note","score":9},
 {"target_id":"9","target_type":"Manga","target_title_ru":"Манга","chapters":3,"volumes":1,"status":"watching"},
 {"target_id":9,"target_type":"Anime","target_title":"Repeat","episodes":0,"status":"planned"},
 {"target_id":0,"target_type":"Anime","target_title":"No ID","status":"watching"},
 {"target_id":1,"target_type":"Anime","target_title":"Bad","status":"other"},
 {"target_id":2,"target_type":"Anime","target_title":"Bad","status":"watching","episodes":-1}
]''';
LibraryImportFile parse(String text) =>
    LibraryImportFile.parse(utf8.encode(text));

void main() {
  test('MAL accepts gzip with BOM, CDATA, XML entities and manga_* names', () {
    final packed = GZipEncoder().encodeBytes(utf8.encode('\ufeff$xml'));
    final list = LibraryImportFile.parse(packed);
    final a = list.entries.first;
    expect(a.identity.malId, 21);
    expect(a.mediaItem.title, 'One & Two');
    expect(a.progress, 26);
    expect(a.score, 8);
    expect(a.notes, 'A & B');
    expect(a.startedAt, DateTime(2024, 6, 7));
    expect(a.completedAt, isNull);
    final m = list.entries.last;
    expect(m.mediaItem.id, 'mal:manga:21');
    expect(m.mediaItem.episodeCount, 55);
    expect(m.progress, 29);
    expect(m.progressVolumes, 3);
    expect(m.status, AniListListStatus.repeating);
    expect(m.repeat, 2);
    packed[packed.length - 8] ^= 1;
    expect(() => LibraryImportFile.parse(packed), throwsFormatException);
  });

  test(
    'Shikimori keeps anime and manga separate, skips bad rows and repeats',
    () {
      final list = parse(json);
      expect(list.invalid, 3);
      expect(list.duplicates, 1);
      expect(list.entries.length, 2);
      final first = list.entries.first;
      expect(first.identity.shikimoriId, 9);
      expect(first.identity.malId, isNull);
      expect(first.status, AniListListStatus.completed);
      expect(first.score, 9);
      expect(first.notes, 'note');
      final manga = list.entries.last;
      expect(manga.mediaItem.type, MediaType.manga);
      expect(manga.mediaItem.title, 'Манга');
      expect(manga.progress, 3);
      expect(manga.progressVolumes, 1);
      expect(manga.status, AniListListStatus.current);
    },
  );

  test('third-party exports can omit kind only for unambiguous progress', () {
    final list = parse('''[
      {"target_id":5,"target_title":"Road","status":"on_hold","episodes":0},
      {"target_id":5,"target_title":"Road","status":"planned","chapters":0},
      {"target_id":5,"target_title":"Road","status":"dropped","episodes":0,"chapters":0}
    ]''');
    expect(list.invalid, 1);
    expect(list.entries.first.mediaItem.type, MediaType.anime);
    expect(list.entries.first.status, AniListListStatus.paused);
    expect(list.entries.last.mediaItem.type, MediaType.manga);
    expect(list.entries.last.status, AniListListStatus.planning);
  });

  test('rejects invalid files before writing any rows', () {
    for (final wrong in [
      '[]',
      '{"backup":1}',
      '<foo/>',
      '<!DOCTYPE myanimelist>$xml',
      '$xml<extra/>',
      xml.replaceAll('</manga>', ''),
    ]) {
      expect(() => parse(wrong), throwsA(anything));
    }
    expect(
      () => LibraryImportFile.parse(Uint8List(maxLibraryImportBytes + 1)),
      throwsA(isA<LibraryImportTooLarge>()),
    );
  });

  group('Local library', () {
    late CanonicalLibraryDatabase db;
    late CanonicalLibraryRepository repo;
    setUp(() {
      db = CanonicalLibraryDatabase(NativeDatabase.memory());
      repo = CanonicalLibraryRepository(db);
    });
    tearDown(() => db.close());
    test(
      'public catalog lookup uses linked IDs only and preserves file progress',
      () async {
        final requests = <Map<String, dynamic>>[];
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              final data = options.data as Map<String, dynamic>;
              final vars = data['variables'] as Map<String, dynamic>;
              expect(options.headers.containsKey('Authorization'), isFalse);
              requests.add(vars);
              final anime = vars['type'] == 'ANIME';
              final query = data['query'].toString();
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'data': query.contains('Localized(')
                        ? {
                            query.contains('animes(') ? 'animes' : 'mangas': [
                              {'id': '9', 'malId': '21'},
                              {'id': '777', 'malId': '9'},
                            ],
                          }
                        : {
                            'Page': {
                              'media': [
                                {
                                  'id': anime ? 71 : 72,
                                  'idMal': 21,
                                  'type': vars['type'],
                                  'title': {'english': 'Catalog title'},
                                  'isAdult': false,
                                },
                                {
                                  'id': 300,
                                  'idMal': 999,
                                  'type': vars['type'],
                                  'title': {'english': 'Other'},
                                  'isAdult': false,
                                },
                              ],
                            },
                          },
                  },
                ),
              );
            },
          ),
        );
        final shiki = ShikimoriClient(dio: dio);
        final anilist = AniListApiClient(dio: dio);
        Future<List<UserMediaState>> resolve(String value) =>
            resolveLibraryImport(
              parse(value).entries,
              anilist: anilist,
              shikimori: shiki,
              isCurrent: () => true,
              onProgress: (_) {},
            );
        final verified = await resolve(json);
        expect(requests.map((r) => r['ids']), [
          '9',
          [21],
          '9',
          [21],
        ]);
        expect(verified.first.identity.anilistId, 71);
        expect(verified.first.identity.shikimoriId, 9);
        expect(verified.first.identity.malId, 21);
        expect(verified.first.notes, 'note');
        expect(verified.first.progress, 12);
        expect(verified.last.progressVolumes, 1);
        expect(
          verified.every((s) => anilist.policy.allowsMedia(s.mediaItem)),
          isTrue,
        );
        final confirmed = await repo.previewLibraryImport(verified);
        expect(await repo.addLibraryImport(confirmed), 2);
        expect(
          (await repo.previewLibraryImport(await resolve(xml))).existing,
          2,
        );
        expect(
          (await repo.loadTrackingStates()).every(
            (s) => anilist.policy.allowsMedia(s.mediaItem),
          ),
          isTrue,
        );
      },
    );

    test(
      'preview is read only, commit rechecks concurrent local changes',
      () async {
        final list = parse(xml);
        final plan = await repo.previewLibraryImport(list.entries);
        expect(plan.entries, hasLength(2));
        expect(await repo.loadTrackingStates(), isEmpty);
        final newer = parse(
          xml.replaceAll('26</my_watched', '40</my_watched'),
        ).entries.first;
        await repo.upsertLocalState(newer);
        expect(await repo.addLibraryImport(plan), 1);
        expect(await repo.addLibraryImport(plan), 0);
        final fresh = await repo.previewLibraryImport(list.entries);
        expect(fresh.existing, 2);
        final states = await repo.loadTrackingStates();
        expect(
          states.singleWhere((s) => s.identity.mediaKind == 'anime').progress,
          40,
        );
        expect(
          states.singleWhere((s) => s.identity.mediaKind == 'manga').progress,
          29,
        );
        expect(
          foldersFromUserMediaStates(states).expand((f) => f.entries),
          hasLength(2),
        );
        expect(await repo.loadJournal(), isEmpty);
        expect(await repo.pendingDriveDeliveryCount(), 2);
      },
    );
    test(
      'wrong workspace and interrupted imports never write partial lists',
      () async {
        final plan = await repo.previewLibraryImport(parse(xml).entries);
        final other = CanonicalLibraryRepository(db, workspaceId: 'other');
        await expectLater(other.addLibraryImport(plan), throwsStateError);
        await db.customStatement(
          "CREATE TRIGGER stop_second BEFORE INSERT ON canonical_media_records WHEN NEW.media_kind = 'manga' BEGIN SELECT RAISE(ABORT, 'interruption'); END;",
        );
        await expectLater(repo.addLibraryImport(plan), throwsA(anything));
        expect(await repo.loadTrackingStates(), isEmpty);
        expect(await repo.pendingDriveDeliveryCount(), 0);
      },
    );

    test('both MiruShin exports round trip without tracker login', () async {
      for (final list in [parse(xml), parse(json)]) {
        final plan = await repo.previewLibraryImport(list.entries);
        expect(await repo.addLibraryImport(plan), 2);
      }
      final snapshot = await repo.buildExportSnapshot();
      expect(snapshot.entries, hasLength(4));
      for (final target in LibraryExportTarget.values) {
        for (final anime in [true, false]) {
          final payload = buildLibraryExportPayload(
            snapshot: snapshot,
            username: 'local',
            anime: anime,
            target: target,
          )!;
          final list = LibraryImportFile.parse(payload.bytes);
          final state = list.entries.single;
          expect(
            state.mediaItem.type,
            anime ? MediaType.anime : MediaType.manga,
          );
          expect((await repo.previewLibraryImport(list.entries)).existing, 1);
          expect(
            state.progress,
            target == LibraryExportTarget.myAnimeList
                ? (anime ? 26 : 29)
                : (anime ? 12 : 3),
          );
        }
      }
    });
  });
}
