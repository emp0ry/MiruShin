import 'dart:convert';
import 'russian_bucket_stub.dart'
    if (dart.library.js_interop) 'russian_bucket_web.dart';

/// Stay within a modest portion of the browser's shared origin quota.
final class RussianTextIndex {
  static const _prefix = 'shikimori.ru.web.v3.';
  static const _store = RussianBucketStore();
  int _bucket(String key) => int.parse(key.substring(1)) ~/ 64 % 32;
  Future<Map<String, dynamic>> read(List<String> keys, int now) async {
    final result = <String, dynamic>{};
    final wanted = keys.toSet();
    for (final b in keys.map(_bucket).toSet()) {
      final items = await _store.read('$_prefix$b');
      if (items != null) {
        result.addEntries(items.entries.where((e) => wanted.contains(e.key)));
      }
    }
    return result;
  }

  // All instances in a tab share the same preference buckets. Awaiting
  // between a read and its write otherwise loses concurrent page results.
  static Future<void> _tail = Future.value();
  static Future<void> _mutate(Future<void> Function() change) {
    final result = _tail.then((_) => change());
    _tail = result.catchError((Object _) {});
    return result;
  }

  Future<void> write(Map<String, dynamic> rows, int now) =>
      _mutate(() => _write(rows));

  Future<void> _write(Map<String, dynamic> rows) async {
    for (final b in rows.keys.map(_bucket).toSet()) {
      final key = '$_prefix$b';
      await _store.update(key, (items) {
        for (final e in rows.entries.where((e) => _bucket(e.key) == b)) {
          items.remove(e.key);
          items[e.key] = e.value;
        }
        int bytes = 0;
        int count = 0;
        for (final k in items.keys.toList().reversed) {
          final size = utf8.encode(jsonEncode(items[k])).length + 24;
          if (count >= 64 || bytes + size > 32768) {
            items.remove(k);
          } else {
            bytes += size;
            count++;
          }
        }
      });
    }
  }

  Future<void> clear() => _mutate(() => _store.removeByPrefix(_prefix));
}
