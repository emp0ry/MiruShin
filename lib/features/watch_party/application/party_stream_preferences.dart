import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/watch_party_models.dart';

/// Local to this device. Never write a guest override into library sync.
class PartyStreamPreferences {
  String scope(SourceDescriptor source) {
    final id = source.externalIds['anilist'] ?? source.mediaId;
    final fields = [
      source.mediaType.name,
      id,
      source.legacyJsAddonFingerprint ?? source.legacyJsAddonId,
    ];
    return 'party.stream.v1.${sha256.convert(utf8.encode(jsonEncode(fields)))}';
  }

  Future<PartyStreamChoice?> read(String scope) async {
    final prefs = await SharedPreferences.getInstance();
    final entry = prefs.getStringList(scope);
    if (entry == null || entry.length != 2) return null;
    return PartyStreamChoice(
      entry.first,
      '',
      voiceoverId: entry.last.isEmpty ? null : entry.last,
    );
  }

  Future<void> save(String scope, PartyStreamChoice? choice) async {
    final prefs = await SharedPreferences.getInstance();
    if (choice == null) {
      await prefs.remove(scope);
    } else {
      await prefs.setStringList(scope, [choice.key, choice.voiceoverId ?? '']);
    }
  }
}
