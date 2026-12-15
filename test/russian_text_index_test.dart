import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/metadata/data/russian_catalog_cache.dart';
import 'package:mirushin/features/metadata/data/russian_text_index.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late File file;
  late RussianTextIndex index;
  final now = DateTime.utc(2026, 12, 14);
  final stamp = now.millisecondsSinceEpoch;
  setUp(() async {
    final directory = await Directory.systemTemp.createTemp(
      'mirushin-text-index-',
    );
    addTearDown(() => directory.delete(recursive: true));
    file = File('${directory.path}/public-text.sqlite');
    index = RussianTextIndex(file: file.path);
  });
  test(
    'thousands of titles survive restart without preloading and without cross-kind leakage',
    () async {
      var requests = 0;
      Future<Map<int, String>> fetch(List<int> ids, bool manga) async {
        requests++;
        return {for (final id in ids) id: '${manga ? "Манга" : "Аниме"} $id'};
      }

      final cache = RussianCatalogCache(index: index, now: () => now);
      final ids = List.generate(5000, (i) => i + 1);
      final timer = Stopwatch()..start();
      final loaded = await cache.titles(ids, false, fetch);
      expect(loaded, hasLength(ids.length));
      expect(cache.peek(1, false), isNull);
      expect(requests, 100);
      final cold = timer.elapsedMilliseconds;
      final next = RussianCatalogCache(
        index: RussianTextIndex(file: file.path),
        now: () => now,
      );
      await next.load();
      expect(next.peek(5000, false), isNull);
      timer.reset();
      final cards = await Future.wait(
        List.generate(50, (i) => next.titles([i + 1], false, fetch)),
      );
      final restart = timer.elapsedMilliseconds;
      expect(cards.last[50], 'Аниме 50');
      expect(requests, 100);
      expect(next.peek(5000, false), isNull);
      timer.reset();
      await next.titles(ids.take(50), false, fetch);
      final warm = timer.elapsedMicroseconds;
      expect(requests, 100);
      expect((await next.titles([50], true, fetch))[50], 'Манга 50');
      expect(requests, 101);
      // ignore: avoid_print
      print(
        'Fixture 5000 rows coldMs=$cold calls=100 restart50Ms=$restart warm50Us=$warm extraAnimeCalls=0 fileBytes=${file.lengthSync()}',
      );
      await next.clear();
      expect(next.peek(50, false), isNull);
      expect(await index.read(['a50', 'm50'], stamp), isEmpty);
    },
  );
  test(
    'least recently used eviction, byte budget, damaged row and clear',
    () async {
      await index.write({
        for (int i = 1; i <= 8192; i++) 'a$i': {'t': stamp, 'n': 'Novel $i'},
      }, stamp);
      await index.read(['a1'], stamp + 90000);
      await index.write({
        'm1': {'t': stamp, 'n': 'Manga'},
      }, stamp + 90001);
      final touched = await index.read(['a1', 'a10', 'm1'], stamp + 90002);
      expect(touched.keys, unorderedEquals(['a1', 'm1']));
      await index.write({
        for (int i = 1; i <= 1200; i++)
          'm$i': {'t': stamp, 'n': 'New', 'dt': stamp, 'd': 'я' * 3900},
      }, stamp + 120000);
      final db = sqlite3.open(file.path);
      try {
        final totals = db
            .select('SELECT count(*) AS n, sum(size) AS bytes FROM titles')
            .single;
        expect(totals['n'], lessThan(1200));
        expect(totals['bytes'], lessThanOrEqualTo(RussianTextIndex.byteLimit));
        db.execute("UPDATE titles SET body='broken' WHERE id='m999'");
      } finally {
        db.close();
      }
      expect(await index.read(['m999'], stamp), isEmpty);
    },
  );
}
