import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import '../../../core/platform/legacy_js_names.dart';
import '../../../core/platform/retired_drive_sync.dart';

/// These are independent of settings sync. No preferences, ID session, bundled
/// keys, provider cookies or addon scripts are part of this projection.
enum ConnectionGroup {
  trackers,
  legacyWeb,
  fanart,
  tmdb,
  tvdb,
  watchParty,
  webPush,
  discord;

  /// The name inside encrypted copies and saved sync choices.
  String get storedName =>
      this == legacyWeb ? LegacyJsNames.connectionGroup : name;

  static ConnectionGroup fromStoredName(String value) =>
      values.firstWhere((group) => group.storedName == value);
}

typedef ConnectionData = Map<String, dynamic>;
typedef ConnectionSet = Map<ConnectionGroup, ConnectionData>;

abstract final class SealedConnections {
  static final _cipher = AesGcm.with256bits();
  static const maxLength = 65536;
  static String _encode(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
  static String generateKey() {
    final rng = Random.secure();
    return 'MS1-${_encode(List.generate(32, (_) => rng.nextInt(256)))}';
  }

  static void validateKey(String key) {
    _key(key);
  }

  static SecretKey _key(String key) {
    if (!RegExp(r'^MS1-[a-zA-Z0-9_-]{43}$').hasMatch(key)) {
      throw const FormatException('Invalid sync key');
    }
    final bytes = base64Url.decode(base64Url.normalize(key.substring(4)));
    if ('MS1-${_encode(bytes)}' != key) {
      throw const FormatException('Invalid sync key');
    }
    return SecretKey(bytes);
  }

  static List<int> _aad(String owner, int revision) =>
      utf8.encode('mirushin/connections/v1/$owner/$revision');

  static Future<String> seal(
    String key,
    String owner,
    int revision,
    ConnectionSet data,
  ) async {
    if (owner.isEmpty ||
        revision <= 0 ||
        data.isEmpty ||
        data.values.any((v) => v.isEmpty)) {
      throw const FormatException('Invalid connections');
    }
    final plain = utf8.encode(
      jsonEncode({for (final e in data.entries) e.key.storedName: e.value}),
    );
    if (plain.length > maxLength) throw const FormatException('Too large');
    final box = await _cipher.encrypt(
      plain,
      secretKey: _key(key),
      aad: _aad(owner, revision),
    );
    final result = 'v1.${_encode(box.concatenation())}';
    if (result.length > maxLength) throw const FormatException('Too large');
    return result;
  }

  static Future<ConnectionSet> open(
    String key,
    String owner,
    int revision,
    String sealed,
  ) async {
    if (owner.isEmpty ||
        revision <= 0 ||
        sealed.length > maxLength ||
        !sealed.startsWith('v1.')) {
      throw const FormatException('Invalid snapshot');
    }
    final bytes = base64Url.decode(base64Url.normalize(sealed.substring(3)));
    if ('v1.${_encode(bytes)}' != sealed) {
      throw const FormatException('Invalid encoding');
    }
    final box = SecretBox.fromConcatenation(
      bytes,
      nonceLength: 12,
      macLength: 16,
    );
    final plain = await _cipher.decrypt(
      box,
      secretKey: _key(key),
      aad: _aad(owner, revision),
    );
    final data = jsonDecode(utf8.decode(plain)) as ConnectionData;
    return {
      for (final e in data.entries)
        if (e.key != RetiredDriveSync.connectionGroup)
          ConnectionGroup.fromStoredName(e.key): e.value as ConnectionData,
    };
  }
}
