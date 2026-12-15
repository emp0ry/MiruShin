import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/cache/metadata_cache_store.dart';
import 'package:mirushin/features/metadata/data/russian_catalog_cache.dart';

class _Store extends MetadataCacheStore {
  String snapshot = '{}';
  @override
  Future<Map<String, dynamic>?> read(String key) async => jsonDecode(snapshot);
  @override
  Future<void> write(String key, Map<String, dynamic> value) async {
    snapshot = jsonEncode(value);
  }
}

void main() {
  test(
    'parallel card observers share batches, repeated opens and restart use stored rows',
    () async {
      final disk = _Store();
      final cache = RussianCatalogCache(store: disk);
      int calls = 0;
      Future<Map<int, String>> fetch(List<int> ids, bool manga) async {
        calls++;
        expect(ids.length, lessThanOrEqualTo(50));
        return {for (final id in ids) id: '${manga ? "Манга" : "Аниме"} $id'};
      }

      final res = await Future.wait(
        List.generate(124, (i) => cache.titles([i % 62 + 1], false, fetch)),
      );
      expect(res[0][1], 'Аниме 1');
      expect(calls, 2);
      expect(
        (await RussianCatalogCache(store: disk).titles([1], false, fetch))[1],
        'Аниме 1',
      );
      expect(calls, 2);
      expect((await cache.titles([1], true, fetch))[1], 'Манга 1');
      expect(calls, 3);
    },
  );
  test(
    'negative entries expire and transport failures retry, stale results survive offline',
    () async {
      var now = DateTime.utc(2026);
      final cache = RussianCatalogCache(now: () => now);
      int calls = 0;
      Future<Map<int, String>> fetch(List<int> ids, bool manga) async {
        calls++;
        if (calls == 1 || calls >= 4) throw StateError('offline');
        if (calls == 2) return {};
        return {1: 'Наруто'};
      }

      for (int i = 0; i < 3; i++) {
        expect(await cache.titles([1], false, fetch), isEmpty);
      }
      expect(calls, 2);
      now = now.add(const Duration(hours: 4));
      expect(await cache.titles([1], false, fetch), {1: 'Наруто'});
      now = now.add(const Duration(days: 15));
      expect(await cache.titles([1], false, fetch), {1: 'Наруто'});
      await Future<void>.delayed(const Duration(milliseconds: 35));
      expect(calls, 4);
      now = now.add(const Duration(days: 31));
      expect(await cache.titles([1], false, fetch), isEmpty);
    },
  );
  test(
    'sanitized detail text survives restart and trailer links stay memory only',
    () async {
      final disk = _Store();
      int calls = 0;
      Future<RussianDetails?> fetch() async {
        calls++;
        return (
          title: 'Книга',
          description: '<b>Текст</b>',
          youtubeTrailerUrl: 'https://example.invalid',
        );
      }

      final cache = RussianCatalogCache(store: disk);
      await Future.wait([
        cache.details(1, true, fetch),
        cache.details(1, true, fetch),
      ]);
      expect(disk.snapshot, isNot(contains('https:')));
      expect(
        (await RussianCatalogCache(
          store: disk,
        ).details(1, true, fetch))?.description,
        'Текст',
      );
      expect(calls, 1);
    },
  );
  test('count bound applies to memory and persistence', () async {
    final disk = _Store();
    final cache = RussianCatalogCache(store: disk);
    await cache.titles(
      List.generate(640, (i) => i + 1),
      false,
      (ids, m) async => {for (final id in ids) id: 'Title'},
    );
    expect(cache.peek(1, false), isNull);
    expect(jsonDecode(disk.snapshot), hasLength(600));
  });
}
