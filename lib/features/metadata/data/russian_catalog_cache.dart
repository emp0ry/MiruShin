import 'dart:async';
import 'dart:convert';

import '../../../core/cache/metadata_cache_store.dart';
import '../../../core/content/catalog_text.dart';
import 'russian_text_index.dart'
    if (dart.library.js_interop) 'russian_text_index_web.dart';

typedef RussianDetails = ({
  String title,
  String description,
  String youtubeTrailerUrl,
});
typedef RussianBatch =
    Future<Map<int, String>> Function(List<int> ids, bool manga);

/// Public text only. Never store an account's media objects, access decisions,
/// playback links or provider response bodies. Reapply display policy on read.
class RussianCatalogCache {
  RussianCatalogCache({this.store, this.index, DateTime Function()? now})
    : _now = now ?? DateTime.now;
  static final shared = RussianCatalogCache(index: RussianTextIndex());
  final RussianTextIndex? index;
  final _cold = <String, Completer<void>>{};
  final _reads = <String>{};
  int _epoch = 0;
  Future<void> clear() async {
    _epoch++;
    _rows.clear();
    _trailers.clear();
    await _writing;
    await index?.clear();
  }

  // Coalesce simultaneous card lookups before crossing the isolate boundary.
  Future<void> _hydrate(Iterable<String> keys) async {
    if (index == null) return;
    final waiting = <Future<void>>[];
    for (final k in keys) {
      if (_rows.containsKey(k)) continue;
      waiting.add(
        _cold.putIfAbsent(k, () {
          if (_reads.isEmpty) scheduleMicrotask(_drain);
          _reads.add(k);
          return Completer<void>();
        }).future,
      );
    }
    await Future.wait(waiting);
  }

  Future<void> _drain() async {
    final keys = _reads.toList();
    _reads.clear();
    final epoch = _epoch;
    try {
      await _writing;
      final data = await index!.read(keys, _now().millisecondsSinceEpoch);
      if (epoch == _epoch) {
        _restoreRows(data);
        _excessBytes = true;
      }
    } on Object {
      // A cache miss, damaged file or denied browser quota can never block the catalog.
    } finally {
      for (final k in keys) {
        _cold.remove(k)?.complete();
      }
    }
  }

  final MetadataCacheStore? store;
  final DateTime Function() _now;
  static const key = 'shikimori.ru.mal.publicText.v2';
  static const _lifetime = Duration(days: 14);
  static const _negative = Duration(hours: 3);
  static const _stale = Duration(days: 45);
  final _rows = <String, Map<String, dynamic>>{};
  final _waiting = <String, Completer<String?>>{};
  final _details = <String, Future<RussianDetails?>>{};
  final _queued = <bool, Map<int, Completer<String?>>>{};
  Future<void>? _loading;
  Future<void> _writing = Future.value();
  Future<void> _network = Future.value();
  String _id(int id, bool manga) => '${manga ? "m" : "a"}$id';
  Future<void> load() => _loading ??= _restore();
  Future<void> _restore() async {
    final saved = await store?.read(key);
    if (saved == null) return;
    _restoreRows(Map.fromEntries(saved.entries.take(600)));
  }

  void _restoreRows(Map<String, dynamic> saved) {
    for (final item in saved.entries) {
      final v = item.value;
      if (!RegExp(r'^[am][1-9][0-9]{0,9}$').hasMatch(item.key) ||
          v is! Map<String, dynamic> ||
          v['t'] is! int ||
          v['n'] is! String ||
          (v['n'] as String).length > 500 ||
          ((v['d'] != null || v['dt'] != null) &&
              (v['d'] is! String ||
                  v['dt'] is! int ||
                  (v['d'] as String).length > 8200))) {
        continue;
      }
      if (_age(v['t'] as int) <= _stale) _rows.putIfAbsent(item.key, () => v);
    }
  }

  Duration _age(int t) {
    final diff = _now().millisecondsSinceEpoch - t;
    return diff < 0 ? const Duration(days: 365) : Duration(milliseconds: diff);
  }

  bool _excessBytes = false;
  void _trim() {
    _excessBytes = false;
    while (_rows.length > 600) {
      _rows.remove(_rows.keys.first);
    }
    var bytes = 0;
    for (final k in _rows.keys.toList().reversed) {
      bytes += utf8.encode(jsonEncode(_rows[k])).length + 24;
      if (bytes > 512 * 1024) _rows.remove(k);
    }
  }

  Future<void> _save(Iterable<String> keys) {
    final patch = {
      for (final k in keys)
        if (_rows.containsKey(k)) k: _rows[k]!,
    };
    _trim();
    _writing = _writing
        .then((_) async {
          if (patch.isNotEmpty) {
            await index?.write(patch, _now().millisecondsSinceEpoch);
          }
          await store?.write(key, Map.of(_rows));
        })
        .catchError((Object _) {});
    return _writing;
  }

  String? peek(int id, bool manga) {
    final k = _id(id, manga);
    final row = _rows.remove(k);
    if (row != null) _rows[k] = row;
    if (row == null || _age(row['t']) > _stale) return null;
    final n = row['n'] as String;
    return n.isEmpty ? null : n;
  }

  /// Reuse verified positive links from a search. Keep the independently
  /// timestamped description, and never replace it with an incomplete hit.
  Future<void> rememberTitles(Map<int, String> titles, bool manga) async {
    if (titles.isEmpty) return;
    final epoch = _epoch;
    await load();
    await _hydrate(titles.keys.map((id) => _id(id, manga)));
    if (epoch != _epoch) return;
    final now = _now().millisecondsSinceEpoch;
    final keys = <String>[];
    for (final entry in titles.entries) {
      if (entry.key < 1 || entry.key > 9999999999) continue;
      final name = sanitizeCatalogText(entry.value);
      if (name.isEmpty) continue;
      final key = _id(entry.key, manga);
      final old = _rows[key];
      if (old != null && old['n'] == name && _age(old['t']) < _lifetime) {
        continue;
      }
      _rows.remove(key);
      _rows[key] = {...?old, 'n': name, 't': now};
      keys.add(key);
    }
    if (keys.isNotEmpty) {
      await _save(keys);
    } else if (_excessBytes) {
      _trim();
    }
  }

  Future<Map<int, String>> titles(
    Iterable<int> ids,
    bool manga,
    RussianBatch fetch,
  ) async {
    await load();
    final out = <int, String>{};
    final pending = <Future<void>>[];
    final requested = ids.where((e) => e > 0 && e <= 9999999999).toSet();
    await _hydrate(requested.map((id) => _id(id, manga)));
    for (final id in requested) {
      final k = _id(id, manga);
      final old = peek(id, manga);
      if (old != null) out[id] = old;
      final row = _rows[k];
      if (row != null &&
          _age(row['t']) < (old == null ? _negative : _lifetime)) {
        continue;
      }
      final next = _waiting.putIfAbsent(k, () {
        final slot = Completer<String?>();
        final queue = _queued.putIfAbsent(manga, () => {});
        if (queue.isEmpty) {
          Timer(const Duration(milliseconds: 12), () {
            final batch = _queued.remove(manga)!;
            _network = _network.then((_) => _flush(batch, manga, fetch));
          });
        }
        queue[id] = slot;
        return slot;
      });
      if (old == null) {
        pending.add(
          next.future.then((n) {
            if (n != null) out[id] = n;
          }),
        );
      }
    }
    if (_rows.length > 600 || _excessBytes) _trim();
    await Future.wait(pending);
    return out;
  }

  Future<void> _flush(
    Map<int, Completer<String?>> slots,
    bool manga,
    RussianBatch fetch,
  ) async {
    final ids = slots.keys.toList();
    for (int i = 0; i < ids.length; i += 50) {
      final part = ids.skip(i).take(50).toList();
      final epoch = _epoch;
      try {
        final rows = await fetch(part, manga);
        if (epoch != _epoch) continue;
        final now = _now().millisecondsSinceEpoch;
        for (final id in part) {
          final k = _id(id, manga);
          final title = sanitizeCatalogText(rows[id] ?? '');
          final old = _rows[k];
          if (title.isEmpty && old != null && peek(id, manga) != null) continue;
          // A concurrent detail lookup has more complete data.
          if (old?['dt'] != null && _age(old!['dt']) < _lifetime) continue;
          _rows.remove(k);
          _rows[k] = {'n': title, 't': now};
        }
        await _save(part.map((id) => _id(id, manga)));
      } on Object {
        // Failure, cancellation and rate limiting never become a cached miss.
      } finally {
        for (final id in part) {
          final k = _id(id, manga);
          _waiting.remove(k);
          slots[id]!.complete(peek(id, manga));
        }
      }
    }
  }

  Future<RussianDetails?> details(
    int id,
    bool manga,
    Future<RussianDetails?> Function() fetch,
  ) async {
    await load();
    if (id < 1 || id > 9999999999) return null;
    final k = _id(id, manga);
    await _hydrate([k]);
    final row = _rows[k];
    if (row != null) {
      peek(id, manga);
      _trim();
    }
    RussianDetails? old;
    if (row != null && row['dt'] is int && _age(row['dt']) < _stale) {
      old = (
        title: row['n'] as String,
        description: row['d'] as String,
        youtubeTrailerUrl: _trailers[k] ?? '',
      );
      if (_age(row['dt']) < const Duration(days: 7)) return old;
    }
    final future = _details.putIfAbsent(k, () async {
      try {
        final epoch = _epoch;
        final data = await fetch();
        if (data == null || epoch != _epoch) return null;
        final now = _now().millisecondsSinceEpoch;
        final title = sanitizeCatalogText(
          data.title.isEmpty ? (peek(id, manga) ?? '') : data.title,
        );
        final description = sanitizeCatalogText(
          data.description,
          maxLength: 4000,
        );
        _rows.remove(k);
        _rows[k] = {'t': now, 'n': title, 'dt': now, 'd': description};
        if (_trailers.length >= 100) _trailers.remove(_trailers.keys.first);
        _trailers[k] = data.youtubeTrailerUrl;
        await _save([k]);
        return (
          title: title,
          description: description,
          youtubeTrailerUrl: data.youtubeTrailerUrl,
        );
      } on Object {
        return null;
      } finally {
        _details.remove(k);
      }
    });
    if (old != null) return old;
    return future;
  }

  final _trailers = <String, String>{};
}
