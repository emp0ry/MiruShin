import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'normalized_models.dart';

String _canonical(String? label) =>
    (label ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Legacy JS server numbers are positions in a device-specific result list.
/// Titles have already had their quality suffix removed by the parser.
String streamIdentity(String title, String? voiceover) {
  final name = _canonical(title);
  final voice = _canonical(voiceover);
  final fields = [RegExp(r'^server \d+$').hasMatch(name) ? '' : name, voice];
  return 'v1-${sha256.convert(utf8.encode(jsonEncode(fields)))}';
}

String serverIdentity(NormalizedServer server) =>
    streamIdentity(server.title, server.voiceoverId);

NormalizedServer? exactStream(NormalizedStreamBundle bundle, String key) =>
    bundle.availableServers.where((s) => serverIdentity(s) == key).singleOrNull;

/// Keep URLs, long identifiers and arbitrary provider errors out of diagnostics.
String safeStreamLabel(String title, String? voice) {
  final value = [
    title,
    if (voice != null && voice.isNotEmpty) voice,
  ].join(' · ');
  return RegExp(
            r'^[\p{L}\p{N} ._()·+\-]{1,80}$',
            unicode: true,
          ).hasMatch(value) &&
          !RegExp(r'[\w-]{24,}').hasMatch(value)
      ? value
      : streamIdentity(title, voice).substring(0, 11);
}
