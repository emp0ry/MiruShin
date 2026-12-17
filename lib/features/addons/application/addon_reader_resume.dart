import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../shared/models/media_item.dart';
import '../../reader/reader_repository.dart';
import '../protocol/addon_download_target.dart';

typedef AddonReaderResume = ({
  String addon,
  String type,
  String id,
  String title,
  String? rating,
  MediaItem? library,
});

const _key = 'network_addon_reader.last.v1';

final lastAddonReadingProvider = FutureProvider<AddonReaderResume?>(
  (ref) => _read(_key, ref.watch(readerOwnerProvider)),
);

final libraryAddonReadingProvider = FutureProvider.autoDispose
    .family<AddonReaderResume?, String>(
      (ref, libraryId) =>
          _read(_libraryKey(libraryId), ref.watch(readerOwnerProvider)),
    );

String _libraryKey(String id) =>
    '$_key.library.${base64Url.encode(utf8.encode(id))}';

Future<AddonReaderResume?> _read(String key, String owner) async {
  final preferences = await SharedPreferences.getInstance();
  final saved = preferences.getStringList(
    readerCheckpointKey(preferences, key, owner),
  );
  if (saved == null ||
      (saved.length < 4 || saved.length > 6) ||
      (saved[1] == 'sora-reader'
          ? !RegExp(r'^[a-f0-9]{64}$').hasMatch(saved[2])
          : !downloadableAddonId(saved[2]) ||
                !const {'manga', 'manhwa', 'manhua'}.contains(saved[1]))) {
    return null;
  }
  MediaItem? library;
  if (saved.length == 6) {
    try {
      final data = jsonDecode(saved[5]);
      if (data is Map<String, dynamic> && data['type'] == 'manga') {
        library = MediaItem.fromJson(data);
      }
    } on FormatException {
      // An invalid optional binding must not prevent local reading.
    }
  }
  return (
    addon: saved[0],
    type: saved[1],
    id: saved[2],
    title: saved[3],
    rating: saved.length >= 5 ? saved[4] : null,
    library: library,
  );
}

Future<void> rememberAddonReading(
  AddonReaderResume reading, {
  ReaderRepository? repository,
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
  final library = reading.library;
  Future<void> save(String key) async {
    if (repository == null) {
      await preferences.setStringList(key, data);
    } else {
      // The library association belongs only to this workspace and edition.
      // Keep the short checkpoint for older clients and per-title resume.
      await repository.saveCheckpoint(
        preferences,
        key,
        data,
        scopedValue: key == _key && library != null && reading.rating != null
            ? [...data, jsonEncode(library.toJson())]
            : null,
      );
    }
  }

  await save(_key);
  if (library != null) {
    await save(_libraryKey(library.id));
  }
}
