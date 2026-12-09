import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../protocol/addon_download_target.dart';

typedef AddonReaderResume = ({
  String addon,
  String type,
  String id,
  String title,
});

const _key = 'network_addon_reader.last.v1';

final lastAddonReadingProvider = FutureProvider<AddonReaderResume?>((
  ref,
) async {
  final preferences = await SharedPreferences.getInstance();
  final saved = preferences.getStringList(_key);
  if (saved == null ||
      saved.length != 4 ||
      !downloadableAddonId(saved[2]) ||
      !const {'manga', 'manhwa', 'manhua'}.contains(saved[1])) {
    return null;
  }
  return (addon: saved[0], type: saved[1], id: saved[2], title: saved[3]);
});

Future<void> rememberAddonReading(AddonReaderResume reading) async {
  if (!downloadableAddonId(reading.id)) return;
  final preferences = await SharedPreferences.getInstance();
  await preferences.setStringList(_key, [
    reading.addon,
    reading.type,
    reading.id,
    reading.title,
  ]);
}
