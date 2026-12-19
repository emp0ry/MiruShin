import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/media_details/data/anime_themes_client.dart';
import 'package:mirushin/shared/models/media_item.dart';

Map<String, dynamic> _entry(int version, String episodes, String tags) => {
  'version': version,
  'episodes': episodes,
  'spoiler': version > 1,
  'videos': {
    'nodes': [
      {
        'tags': tags,
        'link': 'https://v.animethemes.moe/Test-OP1v$version.webm',
      },
    ],
  },
};

final _anime = {
  'title': {'romaji': 'Test Anime', 'native': 'テスト'},
  'slug': 'test-anime',
  'year': 2026,
  'imagesV2': [
    {'facet': 'SMALL_COVER', 'link': 'https://cdn.example/small.jpg'},
    {'facet': 'LARGE_COVER', 'link': 'https://cdn.example/large.jpg'},
  ],
  'themes': [
    {
      'type': 'ED',
      'sequence': 1,
      'slug': 'ED1',
      'song': {
        'title': {'native': 'エンディング'},
      },
      'entries': [_entry(2, '1-12', '')],
    },
    {
      'type': 'OP',
      'sequence': 1,
      'slug': 'OP1',
      'song': {
        'title': {'romaji': 'Opening Song'},
      },
      'entries': [_entry(1, '1-6', 'NCBD1080'), _entry(2, '7-12', '')],
    },
  ],
};

MediaItem _item({
  Map<String, String> ids = const {},
  String title = 'Test Anime',
}) => MediaItem.fromJson({
  'id': 'test',
  'type': 'anime',
  'title': title,
  'externalIds': ids,
});

void main() {
  test(
    'reads GraphQL artwork, song titles, versions and matching video links',
    () {
      final anime = AnimeThemesAnime.fromJson(_anime);
      expect(anime.name, 'Test Anime');
      expect(anime.year, 2026);
      expect(anime.imageUrl, 'https://cdn.example/large.jpg');
      expect(anime.pageUrl, 'https://animethemes.moe/anime/test-anime');
      expect(anime.themes.map((theme) => theme.label), ['OP1', 'ED1']);

      final op = anime.themes.first;
      expect(op.songTitle, 'Opening Song');
      expect(op.imageUrl, anime.imageUrl);
      expect(op.openUrl, '${anime.pageUrl}/OP1-NCBD1080');
      expect(op.videoUrl, 'https://v.animethemes.moe/Test-OP1v1.webm');
      expect(op.episodes, '1-6, 7-12');
      expect(op.versionCount, 2);
      expect(op.nsfw, isFalse);
      expect(op.spoiler, isTrue);
      final ed = anime.themes.last;
      expect(ed.openUrl, '${anime.pageUrl}/ED1v2');
      expect(ed.songTitle, 'エンディング');
    },
  );

  test('uses fallback labels and artwork with missing optional fields', () {
    final anime = AnimeThemesAnime.fromJson({
      'themes': [
        {'type': 'OP', 'sequence': 2, 'entries': []},
      ],
    }, fallbackImageUrl: 'https://cdn.example/poster.jpg');
    expect(anime.imageUrl, 'https://cdn.example/poster.jpg');
    expect(anime.pageUrl, 'https://animethemes.moe');
    expect(anime.themes.single.label, 'OP2');
    expect(anime.themes.single.songTitle, 'OP2');
    expect(anime.themes.single.openUrl, 'https://animethemes.moe');
    expect(anime.themes.single.videoUrl, isEmpty);
  });

  group('AnimeThemesClient', () {
    late AnimeThemesClient client;
    final requests = <RequestOptions>[];
    final responses = <Map<String, dynamic>>[];
    setUp(() {
      requests.clear();
      responses.clear();
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests.add(request);
            handler.resolve(
              Response<dynamic>(
                requestOptions: request,
                data: responses.isEmpty ? {} : responses.removeAt(0),
              ),
            );
          },
        ),
      );
      client = AnimeThemesClient(dio: dio);
    });

    Map<String, dynamic> mapped(List<dynamic> rows) => {
      'data': {'filterAnimeByExternalSite': rows},
    };
    Map<String, dynamic> search(List<dynamic> rows) => {
      'data': {
        'search': {
          'anime': {'data': rows},
        },
      },
    };

    test(
      'uses IDs in order, coalesces pending calls and caches successes',
      () async {
        responses.addAll([
          mapped([]),
          mapped([]),
          mapped([_anime]),
        ]);
        final item = _item(ids: {'anilist': '11', 'mal': '22', 'kitsu': '33'});
        final pending = client.findForMediaItem(item);
        expect(client.findForMediaItem(item), same(pending));
        final anime = await pending;
        expect(anime?.slug, 'test-anime');
        expect(await client.findForMediaItem(item), same(anime));
        expect(requests.map((r) => r.data['variables']), [
          {'site': 'ANILIST', 'id': 11},
          {'site': 'MAL', 'id': 22},
          {'site': 'KITSU', 'id': 33},
        ]);
        expect(requests.first.method, 'POST');
        expect(
          requests.first.uri.toString(),
          'https://rs.animethemes.moe/graphql',
        );
        expect(
          requests.first.data['query'],
          contains('filterAnimeByExternalSite'),
        );
      },
    );

    test(
      'does not substitute another season when the mapped title has no themes',
      () async {
        responses.add(
          mapped([
            {..._anime, 'themes': []},
          ]),
        );
        final anime = await client.findForMediaItem(
          _item(ids: {'anilist': '1'}),
        );
        expect(anime?.themes, isEmpty);
        expect(requests, hasLength(1));
      },
    );

    test(
      'searches by native title after a miss and rejects conflicting IDs',
      () async {
        responses.addAll([
          mapped([]),
          search([
            {
              ..._anime,
              'slug': 'wrong-season',
              'resourcesV2': [
                {'site': 'ANILIST', 'externalId': 2},
              ],
            },
            _anime,
          ]),
        ]);
        final anime = await client.findForMediaItem(
          _item(ids: {'anilist': '1'}, title: 'テスト'),
        );
        expect(anime?.slug, 'test-anime');
        expect(requests.last.data['variables'], {'title': 'テスト'});
        expect(requests.last.data['query'], isNot(contains('テスト')));
      },
    );

    test(
      'ignores unrelated titles and rechecks when catalog IDs arrive',
      () async {
        responses.addAll([
          search([_anime]),
          mapped([_anime]),
        ]);
        final item = _item(title: 'Another title');
        expect(await client.findForMediaItem(item), isNull);
        expect(await client.findForMediaItem(item), isNull);
        final details = item.copyWith(externalIds: {'mal': '20'});
        expect((await client.findForMediaItem(details))?.slug, 'test-anime');
        expect(requests, hasLength(2));
      },
    );

    test('does not cache a GraphQL error or a malformed response', () async {
      final item = _item(ids: {'anilist': '1'});
      responses.addAll([
        {
          ...mapped([]),
          'errors': [
            {'message': 'unavailable'},
          ],
        },
        {'data': {}},
        mapped([_anime]),
      ]);
      for (var i = 0; i < 2; i++) {
        await expectLater(client.findForMediaItem(item), throwsFormatException);
      }
      expect((await client.findForMediaItem(item))?.slug, 'test-anime');
    });

    test('skips non-anime and items without identifiers or titles', () async {
      expect(
        await client.findForMediaItem(
          MediaItem.fromJson({'type': 'movie', 'title': 'Movie'}),
        ),
        isNull,
      );
      expect(await client.findForMediaItem(_item(title: '')), isNull);
      expect(requests, isEmpty);
    });
  });
}
