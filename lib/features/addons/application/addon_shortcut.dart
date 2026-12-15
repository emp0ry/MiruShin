import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../protocol/addon_urls.dart';

/// A local navigation choice, never evidence for a tracker write.
/// Pin to the exact installation, including changes to its configuration.
class AddonShortcut {
  AddonShortcut(String media, String addon, Uri manifest)
    : key =
          'localAddonChoice.v1.${sha256.convert(utf8.encode(jsonEncode([media, addon, manifest.toString()])))}';
  final String key;
  static bool valid(String id) =>
      safeAddonRouteValue(id) &&
      RegExp(r'^[a-zA-Z0-9_.:-]{1,128}$').hasMatch(id);
  Future<void> save(String type, String id, bool extended) async {
    if (!valid(id) || !valid(type)) return;
    await (await SharedPreferences.getInstance()).setStringList(key, [
      type,
      id,
      if (extended) 'x' else 's',
    ]);
  }

  Future<List<String>?> read() async {
    final v = (await SharedPreferences.getInstance()).getStringList(key);
    return v != null &&
            v.length == 3 &&
            valid(v[0]) &&
            valid(v[1]) &&
            const {'s', 'x'}.contains(v[2])
        ? v
        : null;
  }

  Future<void> remove() async {
    await (await SharedPreferences.getInstance()).remove(key);
  }
}
