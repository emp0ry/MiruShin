import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/utils/serial_async_executor.dart';
import 'download_models.dart';

/// One replaceable list per installation. No paths, addon identifiers, URLs,
/// credentials or playable status. Never hydrate DownloadStore from Drive.
abstract final class DownloadInventory {
  static const _installation = 'downloads.inventory.localDevice';
  static const _prefix = 'downloads.inventory.v1.';
  static final _key = RegExp(r'^downloads\.inventory\.v1\.[0-9a-f]{24}$');
  static final _entry = RegExp(
    r'^(mal|anilist|shikimori|tmdb)\.(movie|series|anime|manga)\.[1-9][0-9]{0,9}\.[0-9]{1,4}\.[0-9]{1,7}(\.[0-9]{1,4})?$',
  );
  static final _writes = SerialAsyncExecutor();
  static const limit = 2048;
  static bool isKey(String key) => _key.hasMatch(key);
  static bool valid(Object? values) =>
      values is List &&
      values.length <= limit &&
      values.every((v) => v is String && v.length <= 64 && _entry.hasMatch(v));
  static List<String> encode(Iterable<DownloadedEpisode> items) {
    final refs = <String>{};
    for (final e in items) {
      if (!e.isComplete) continue;
      for (final provider in const ['mal', 'anilist', 'shikimori', 'tmdb']) {
        final id = e.media.externalIds[provider];
        if (id == null || !RegExp(r'^[1-9][0-9]{0,9}$').hasMatch(id)) continue;
        final number = e.episodeNumber.toString().replaceFirst(
          RegExp(r'\.0$'),
          '',
        );
        final row =
            '$provider.${e.media.type.name}.$id.${e.seasonNumber}.$number';
        if (_entry.hasMatch(row)) refs.add(row);
        break;
      }
      if (refs.length == limit) break;
    }
    return refs.toList()..sort();
  }

  static Future<void> record(List<DownloadedEpisode> items) =>
      _writes.run(() async {
        try {
          final p = await SharedPreferences.getInstance();
          final refs = encode(items);
          var id = p.getString(_installation);
          if (id == null) {
            if (refs.isEmpty) return;
            final rng = Random.secure();
            id = List.generate(
              12,
              (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
            ).join();
            if (!await p.setString(_installation, id)) return;
          }
          final key = '$_prefix$id';
          if (isKey(key) && !listEquals(p.getStringList(key), refs)) {
            await p.setStringList(key, refs);
          }
        } on Object catch (error) {
          debugPrint(
            'Could not update download inventory (${error.runtimeType}).',
          );
        }
      });
  static Future<List<String>> otherDevices() async {
    final prefs = await SharedPreferences.getInstance();
    final current = '$_prefix${prefs.getString(_installation)}';
    final refs = <String>{};
    for (final key in prefs.getKeys().where(isKey)) {
      if (key == current) continue;
      final values = prefs.get(key);
      if (valid(values)) refs.addAll((values as List).cast<String>());
      if (refs.length >= limit) break;
    }
    return refs.take(limit).toList()..sort();
  }
}
