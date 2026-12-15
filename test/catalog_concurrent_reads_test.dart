import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/metadata/data/shikimori_client.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/shared/models/media_item.dart';

void main() {
  test(
    'overlapping manga reads use one request per provider and retain canonical titles',
    () async {
      var ani = 0;
      var ru = 0;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (r, h) async {
              ani++;
              await Future<void>.delayed(const Duration(milliseconds: 3));
              h.resolve(
                Response(
                  requestOptions: r,
                  data: {
                    'data': {
                      'Page': {
                        'media': [
                          {
                            'id': 7,
                            'idMal': 50,
                            'type': 'MANGA',
                            'isAdult': false,
                            'title': {'romaji': 'Original', 'native': '原作'},
                            'format': 'MANGA',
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
      final other = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (r, h) {
              ru++;
              expect(r.data['query'], contains('mangas('));
              h.resolve(
                Response(
                  requestOptions: r,
                  data: {
                    'data': {
                      'mangas': [
                        {'id': '50', 'malId': '50', 'russian': 'Манга'},
                      ],
                    },
                  },
                ),
              );
            },
          ),
        );
      final client = AniListApiClient(
        dio: dio,
        shikimori: ShikimoriClient(dio: other),
        titleLanguage: 'RUSSIAN',
      );
      final pages = await Future.wait(
        List.generate(10, (_) => client.getPopularCatalog(kind: 'manga')),
      );
      for (final p in pages) {
        expect(p.single.type, MediaType.manga);
        expect(p.single.title, 'Манга');
        expect(p.single.aliases, contains('Original'));
        expect(p.single.id, 'anilist:manga:7');
      }
      expect(ani, 1);
      expect(ru, 1);
      await client.getPopularCatalog(kind: 'manga');
      expect(ani, 2);
      expect(ru, 1);
    },
  );
}
