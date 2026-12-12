import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../protocol/addon_download_target.dart';

typedef AddonReaderResume = ({
  String addon,
  String type,
  String id,
  String title,
  String? rating,
});

const _key = 'network_addon_reader.last.v1';

final lastAddonReadingProvider = FutureProvider<AddonReaderResume?>(
  (_) => _read(_key),
);

final libraryAddonReadingProvider = FutureProvider.autoDispose
    .family<AddonReaderResume?, String>(
      (_, libraryId) => _read(_libraryKey(libraryId)),
    );

String _libraryKey(String id) =>
    '$_key.library.${base64Url.encode(utf8.encode(id))}';

Future<AddonReaderResume?> _read(String key) async {
  final preferences = await SharedPreferences.getInstance();
  final saved = preferences.getStringList(key);
  if (saved == null ||
      (saved.length != 4 && saved.length != 5) ||
      !downloadableAddonId(saved[2]) ||
      !const {'manga', 'manhwa', 'manhua'}.contains(saved[1])) {
    return null;
  }
  return (
    addon: saved[0],
    type: saved[1],
    id: saved[2],
    title: saved[3],
    rating: saved.length == 5 ? saved[4] : null,
  );
}

Future<void> rememberAddonReading(
  AddonReaderResume reading, {
  String? libraryId,
}) async {
  if (!downloadableAddonId(reading.id)) return;
  final preferences = await SharedPreferences.getInstance();
  final data = [
    reading.addon,
    reading.type,
    reading.id,
    reading.title,
    if (reading.rating != null) reading.rating!,
  ];
  await preferences.setStringList(_key, data);
  if (libraryId != null) {
    await preferences.setStringList(_libraryKey(libraryId), data);
  }
}
