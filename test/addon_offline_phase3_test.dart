import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/application/library_addon_identity.dart';
import 'package:mirushin/features/addons/data/addon_media_session.dart';
import 'package:mirushin/features/addons/protocol/self_contained_mp4.dart';
import 'package:mirushin/features/downloads/data/download_engine.dart';
import 'package:mirushin/features/downloads/data/download_integrity.dart';
import 'package:mirushin/features/downloads/data/downloaded_chapter.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/metadata/data/anime_episode_metadata_client.dart';
import 'package:mirushin/shared/models/media_item.dart';

List<int> _box(String type, List<int> payload) => [
  ...Uint8List.sublistView(ByteData(4)..setUint32(0, 8 + payload.length)),
  ...ascii.encode(type),
  ...payload,
];

Uint8List _mp4({bool external = false}) {
  final reference = _box('url ', [0, 0, 0, external ? 0 : 1]);
  final dref = _box('dref', [0, 0, 0, 0, 0, 0, 0, 1, ...reference]);
  final track = _box('trak', _box('mdia', _box('minf', _box('dinf', dref))));
  return Uint8List.fromList([
    ..._box('ftyp', ascii.encode('isom0000')),
    ..._box('moov', track),
    ..._box('mdat', List<int>.filled(800, 9)),
  ]);
}

void main() {
  test(
    'AniZip snake-case mapping yields the verified Kitsu video ID',
    () async {
      final mappings = <String, Object?>{
        'anilist_id': 21,
        'mal_id': 21,
        'kitsu_id': 12,
        'imdb_id': 'tt0388629',
      };
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              expect(options.queryParameters, {'anilist_id': 21});
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {'mappings': mappings},
                ),
              );
            },
          ),
        );
      final client = AnimeEpisodeMetadataClient(dio: dio);
      final result = await client.fetchAniZipMappings('anilist', 21);
      expect(result, {'anilistId': 21, 'malId': 21, 'kitsuId': 12});
      final item = MediaItem.fromJson({'id': 'anilist:21', 'type': 'anime'});
      final identity = LibraryAddonIdentity(item, {
        'anilist': '21',
        'kitsu': '${result!['kitsuId']}',
      });
      expect(identity.videoIds(1, 9).first, 'kitsu:12:9');
      expect(identity.videoIds(2, 9), isEmpty);

      mappings['anilistId'] = 999;
      expect(await client.fetchAniZipMappings('anilist', 21), isNull);
    },
  );

  test('ongoing anime uses entry-local airing or explicit episode metadata', () {
    final today = DateTime.utc(2026, 12, 10);
    final anime = MediaItem.fromJson({
      'id': 'anilist:21',
      'type': 'anime',
      'title': 'Fixture',
      'statusLabel': 'RELEASING',
      'externalIds': {
        'anilist': '21',
        'anilist_next_airing_episode': '1201',
        'anilist_next_airing_at':
            '${today.add(const Duration(days: 1)).millisecondsSinceEpoch ~/ 1000}',
      },
    });
    expect(anime.episodeCount, isNull);
    final aired = libraryAddonEpisodeNumbers(anime, now: today)[1]!;
    expect(aired.length, 1200);
    expect(aired.last, 1200);
    final identity = LibraryAddonIdentity(anime, {
      'kitsu': '12',
      'imdb': 'tt0388629',
    });
    expect(identity.videoIds(1, aired.last), ['kitsu:12:1200']);
    expect(identity.videoIds(2, 10), isEmpty);

    final undated = anime.copyWith(externalIds: {'anilist': '21'});
    expect(
      libraryAddonEpisodeNumbers(undated, animeMetadataNumbers: [12, 0, 3, 3]),
      {
        1: [3, 12],
      },
    );
  });

  test(
    'browser MP4 validation rejects external references and truncated boxes',
    () {
      expect(isSelfContainedMp4(_mp4()), isTrue);
      expect(isSelfContainedMp4(_mp4(external: true)), isFalse);
      expect(
        isSelfContainedMp4(Uint8List.sublistView(_mp4(), 0, 128)),
        isFalse,
      );
      expect(
        isSelfContainedMp4(
          Uint8List.fromList(_box('ftyp', ascii.encode('isom0000'))),
        ),
        isFalse,
      );
    },
  );

  test(
    'conflicting tracker ID is omitted and anime season zero is never guessed',
    () {
      final anime = MediaItem.fromJson({
        'id': 'anilist:10',
        'title': 'fixture',
        'type': 'anime',
        'externalIds': {'anilist': '42', 'mal': '91'},
      });
      expect(establishedAddonIds(anime), {'mal': '91'});
      final identity = LibraryAddonIdentity(anime, {
        'mal': '91',
        'imdb': 'tt12',
      });
      expect(identity.videoIds(1, 3), isEmpty);
      expect(identity.videoIds(0, 3), isEmpty);
      expect(identity.videoIds(2, 3), isEmpty);
    },
  );

  test('anime relations keep separate IDs and entry episode numbers', () {
    Map<String, Object> relation(
      String name,
      int id,
      int count, {
      String format = 'TV',
      String? mal,
    }) => {
      'name': name,
      'seasonNumber': 1,
      'episodeCount': count,
      'format': format,
      'externalIds': {'anilist': '$id', 'mal': ?mal},
    };
    final anime = MediaItem.fromJson({
      'type': 'anime',
      'id': 'anilist:100',
      'title': 'Fixture',
      'episodeCount': 12,
      'externalIds': {'anilist': '100', 'mal': '700'},
      'seasons': [
        relation('Localized sequel, second cour', 101, 12, mal: '701'),
        relation('Standalone OVA', 120, 2, format: 'OVA'),
        relation('Movie', 130, 1, format: 'MOVIE'),
        relation('Conflicting remake', 140, 12, mal: '741'),
        relation('Another remake', 141, 12, mal: '741'),
        relation('Parent duplicate', 100, 12),
      ],
    });
    final entries = relatedAnimeAddonEntries(anime);
    expect(entries.map((item) => item.id), [
      'anilist:101',
      'anilist:120',
      'anilist:130',
    ]);
    final sequel = LibraryAddonIdentity(
      entries.first,
      establishedAddonIds(entries.first),
    );
    expect(sequel.videoIds(1, 2), ['anilist:101:2', 'mal:701:2']);
    expect(sequel.videoIds(2, 2), isEmpty);
    final ova = LibraryAddonIdentity(
      entries[1],
      establishedAddonIds(entries[1]),
    );
    expect(ova.videoIds(1, 1), ['anilist:120:1']);
    final movie = LibraryAddonIdentity(
      entries.last,
      establishedAddonIds(entries.last),
    );
    expect(movie.videoType, 'movie');
    expect(movie.videoIds(1, 1), ['anilist:130']);
  });

  test('identity keeps explicit specials and rejects namespace conflicts', () {
    final series = MediaItem.fromJson({
      'type': 'series',
      'id': 'tmdb:tv:128',
      'title': 'Fixture series',
      'externalIds': {'imdb': 'tt0012'},
    });
    final identity = LibraryAddonIdentity(series, establishedAddonIds(series));
    expect(identity.videoIds(0, 3), ['tt0012:0:3', 'tmdb:128:0:3']);
    expect(identity.videoIds(2, 2), ['tt0012:2:2', 'tmdb:128:2:2']);
    expect(
      establishedAddonIds(
        series.copyWith(
          externalIds: {'tmdb': '128', 'tmdb_media_type': 'movie'},
        ),
      ),
      isEmpty,
    );
    final movie = MediaItem.fromJson({
      'type': 'movie',
      'id': 'imdb:tt0013',
      'title': 'Fixture movie',
    });
    expect(establishedAddonIds(movie), {'imdb': 'tt0013'});
    expect(
      establishedAddonIds(movie.copyWith(externalIds: {'imdb': 'tt0014'})),
      isEmpty,
    );
    final anime = MediaItem.fromJson({
      'type': 'anime',
      'id': 'anilist:11',
      'title': 'Alternate title',
      'externalIds': {
        'mal': '41',
        'myanimelist': '42',
        'shikimori': '19',
        'kitsu': '81',
      },
    });
    expect(establishedAddonIds(anime), {
      'anilist': '11',
      'shikimori': '19',
      'kitsu': '81',
    });
  });

  test(
    'native guarded downloader resumes verified media and rejects live HLS',
    () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      final root = await Directory.systemTemp.createTemp(
        'mirushin-phase3-video-',
      );
      addTearDown(() => root.delete(recursive: true));
      final bytes = _mp4();
      final ranges = <String>[];
      upstream.listen((request) async {
        final response = request.response;
        if (request.uri.path == '/video.mp4') {
          final range = request.headers.value(HttpHeaders.rangeHeader);
          final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range ?? '');
          response.headers.set(HttpHeaders.etagHeader, '"version-one"');
          if (match == null) {
            response.contentLength = bytes.length;
            response.add(bytes);
          } else {
            ranges.add(range!);
            final start = int.parse(match.group(1)!);
            final bound = int.tryParse(match.group(2)!);
            final end = (bound ?? bytes.length - 1).clamp(0, bytes.length - 1);
            response.statusCode = 206;
            response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/${bytes.length}',
            );
            response.contentLength = end - start + 1;
            response.add(Uint8List.sublistView(bytes, start, end + 1));
          }
        } else if (request.uri.path.endsWith('.m3u8')) {
          response.write(
            '#EXTM3U\n#EXT-X-TARGETDURATION:3\n#EXTINF:2,\nsegment.ts\n',
          );
          if (request.uri.path == '/vod.m3u8') {
            response.write('#EXT-X-ENDLIST\n');
          }
        } else {
          response.add(List<int>.generate(564, (i) => i % 188 == 0 ? 0x47 : 0));
        }
        await response.close();
      });
      final origin = 'http://127.0.0.1:${upstream.port}';
      Future<AddonMediaSession> open(String path) async {
        final session = await AddonMediaAccess(
          url: Uri.parse('$origin/$path'),
          addonOrigin: origin,
          allowLocal: true,
        ).open(offline: true);
        addTearDown(session.close);
        return session;
      }

      final session = await open('video.mp4');
      final reader = HttpClient();
      addTearDown(reader.close);
      final response = await (await reader.getUrl(session.uri)).close();
      final validator = response.headers.value(HttpHeaders.etagHeader)!;
      expect(validator, isNot('"version-one"'));
      await response.drain<void>();
      await File(
        '${root.path}/video.mp4.part',
      ).writeAsBytes(bytes.sublist(0, 200));
      await File(
        '${root.path}/video.mp4.part.validator',
      ).writeAsString(validator);
      final download = DownloadEngine.guardedAddon(session.uri);
      addTearDown(download.close);
      expect(
        await download.inspectGuardedMedia(session.uri, CancelToken()),
        DownloadKind.mp4,
      );
      await download.downloadFile(
        url: '${session.uri}',
        headers: const {},
        dirPath: root.path,
        fileName: 'video.mp4',
        cancelToken: CancelToken(),
        requireStrongValidator: true,
      );
      expect(ranges, contains('bytes=200-'));
      expect(await File('${root.path}/video.mp4').readAsBytes(), bytes);

      final vod = await open('vod.m3u8');
      final hls = DownloadEngine.guardedAddon(vod.uri);
      addTearDown(hls.close);
      expect(
        await hls.inspectGuardedMedia(vod.uri, CancelToken()),
        DownloadKind.hls,
      );
      await hls.downloadHls(
        playlistUrl: '${vod.uri}',
        headers: const {},
        dirPath: root.path,
        cancelToken: CancelToken(),
      );
      expect(await isOfflineMediaIntact('${root.path}/index.m3u8'), isTrue);
      expect(
        await File('${root.path}/index.m3u8').readAsString(),
        isNot(contains('127.0.0.1')),
      );
      final live = await open('live.m3u8');
      final failed = await (await reader.getUrl(live.uri)).close();
      expect(failed.statusCode, HttpStatus.badGateway);
      await failed.drain<void>();
    },
  );

  test(
    'partial chapters stay unpublished and can be retried without mixing pages',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'mirushin-phase3-chapter-',
      );
      addTearDown(() => directory.delete(recursive: true));
      var cancelled = false;
      await expectLater(
        DownloadedChapter.save(
          directory: directory.path,
          pageCount: 2,
          rtl: true,
          loadPage: (index) async => Uint8List.fromList([9, index]),
          checkCancelled: () {
            if (cancelled) throw const DownloadCancelledException();
          },
          onProgress: (_, _) => cancelled = true,
        ),
        throwsA(isA<DownloadCancelledException>()),
      );
      final path = '${directory.path}/$downloadedChapterFileName';
      expect(await File(path).exists(), isFalse);
      await DownloadedChapter.save(
        directory: directory.path,
        pageCount: 2,
        rtl: true,
        loadPage: (index) async => Uint8List.fromList([7, index]),
        checkCancelled: () {},
        onProgress: (_, _) {},
      );
      final chapter = await DownloadedChapter.open(path);
      expect(chapter.rtl, isTrue);
      expect(await chapter.readPage(0), [7, 0]);
      expect(await chapter.readPage(1), [7, 1]);
      await File('${directory.path}/page-1.img').writeAsBytes(const []);
      await expectLater(
        DownloadedChapter.open(path),
        throwsA(isA<FormatException>()),
      );
    },
  );
}
