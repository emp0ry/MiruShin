import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/metadata/data/russian_text_index_web.dart';
import 'package:mirushin/features/metadata/data/shikimori_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'concurrent writers retain all same-bucket keys and clear in order',
    () async {
      final keys = [for (int i = 1; i <= 32; i++) 'a$i'];
      await Future.wait([
        for (final k in keys)
          RussianTextIndex().write({
            k: {'t': 1, 'n': 'Книга'},
          }, 1),
      ]);
      final index = RussianTextIndex();
      expect((await index.read(keys, 2)).keys, unorderedEquals(keys));
      await index.write({
        'a33': {'n': 'x' * 33000},
      }, 2);
      expect(
        (await index.read([...keys, 'a33'], 2)).keys,
        unorderedEquals(keys),
      );
      await Future.wait([
        index.write({'m1': {}}, 2),
        index.clear(),
        index.write({'m2': {}}, 3),
      ]);
      expect((await index.read([...keys, 'm1', 'm2'], 3)).keys, ['m2']);
    },
  );

  test(
    'Cyrillic search rejects ambiguous links and reuses titles by media kind',
    () async {
      final dio = Dio();
      var calls = 0;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, h) {
            calls++;
            final manga = req.data['query'].contains('mangas(');
            expect(req.method, 'POST');
            expect(req.data['variables']['search'], 'Поиск');
            h.resolve(
              Response(
                requestOptions: req,
                statusCode: 200,
                data: {
                  'data': {
                    manga ? 'mangas' : 'animes': [
                      {
                        'id': 100,
                        'malId': '10',
                        'russian': manga ? 'Манга' : 'Сериал',
                        'name': 'Original',
                      },
                      {'id': 101, 'malId': 11, 'russian': 'A'},
                      {'id': 102, 'malId': 11, 'russian': 'B'},
                      {'id': 103, 'russian': 'Unlinked'},
                      {'id': 104, 'malId': 12},
                      {'id': 104, 'malId': 13},
                    ],
                  },
                },
              ),
            );
          },
        ),
      );
      final client = ShikimoriClient(dio: dio);
      for (final manga in [false, true, false]) {
        final hits = await client.searchByQuery(
          'Поиск',
          isManga: manga,
          limit: 8,
        );
        expect(hits.single.malId, 10);
        expect(hits.single.russian, manga ? 'Манга' : 'Сериал');
      }
      expect(await client.batchRussianMangaTitles([10]), {10: 'Манга'});
      expect(await client.batchRussianTitles([10]), {10: 'Сериал'});
      expect(calls, 2);
    },
  );
}
