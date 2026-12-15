import 'dart:convert';
import 'package:crypto/crypto.dart';

/// Only a user can attest that a reference is public. Free-form path segments,
/// tenant subdomains and configuration data never enter the consent dialog.
class PublicAddon {
  const PublicAddon._(this.key, this.url, this.rank, this.enabled);
  static const limit = 24;
  static final _key = RegExp(r'^p\.[sx]\.[0-9a-f]{32}$');
  static final _root = RegExp(
    r'^[a-z]([a-z0-9-]{0,29}[a-z0-9])?\.(com|org|net|app|dev|io|tv|me|xyz|ru|jp)$',
  );
  // Keep these lexical classes in sync with the server validator. No
  // unreviewed slug, user id, auth code or arbitrary tenant name is portable.
  static final _reference = RegExp(
    r'^https://(?:(?:addon|addons|api|catalog|cinemeta|media|public|stremio|stream|tv|video|anime|manga|subtitles|extended|www|v[1-9]|v3-cinemeta|opensubtitles-v3)\.){0,2}'
    r'[a-z](?:[a-z0-9-]{0,29}[a-z0-9])?\.(?:com|org|net|app|dev|io|tv|me|xyz|ru|jp|de|fr|it|eu|us|cc|to|co|co\.uk|org\.uk|com\.au|co\.jp)'
    r'(?:/(?:addon|addons|catalog|public|stream|stremio|media|video|manga|anime|extended|api|subtitles|v[1-9])){0,3}/manifest\.json$',
  );
  final String key;
  final String url;
  final int rank;
  final bool enabled;
  String get host => Uri.parse(url).host;
  bool get legacy =>
      _root.hasMatch(host) && url == 'https://$host/manifest.json';
  String get value => '${legacy ? host : url}/${rank * 2 + (enabled ? 1 : 0)}';
  String get protocol =>
      key.startsWith('p.x.') ? 'MiruShin Extended' : 'Stremio';

  // A hint for ordering already authorized, installed sources only.
  String get sourceHint => sha256
      .convert(utf8.encode('mirushin/resume/v1/$key/$url'))
      .toString()
      .substring(0, 16);

  /// Legacy addon lists also allow modules.json and index.json at the root.
  /// .example is a reserved, non-routable namespace used by offline fixtures.
  static bool safeRoot(String url) {
    final match = RegExp(
      r'^https://([a-z0-9.-]+)/(?:manifest|modules|index)\.json$',
    ).firstMatch(url);
    if (match == null) return false;
    final host = match.group(1)!;
    return _valid('https://$host/manifest.json') ||
        RegExp(r'^[a-z]{1,24}\.example$').hasMatch(host);
  }

  static bool _valid(String url) =>
      url.length <= 160 &&
      !url.contains('--') &&
      _reference.hasMatch(url) &&
      !url.contains(
        RegExp(
          r'(^|[./-])(localhost|local|internal|private|secret|token|auth|apikey|config|password|nip|sslip|localtest|lvh)([./-]|$)',
        ),
      ) &&
      !url.contains(RegExp(r'[0-9]{7}'));

  static PublicAddon? candidate({
    required String url,
    required String installationKey,
    required bool extended,
    required bool local,
    required bool configurable,
    required int rank,
    required bool enabled,
    bool paths = false,
  }) {
    if (local ||
        configurable ||
        rank < 0 ||
        rank >= 50 ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(installationKey) ||
        !_valid(url)) {
      return null;
    }
    final item = PublicAddon._(
      'p.${extended ? "x" : "s"}.${installationKey.substring(0, 32)}',
      url,
      rank,
      enabled,
    );
    return paths || item.legacy ? item : null;
  }

  static PublicAddon? decode(String key, Object? value) {
    if (!_key.hasMatch(key) || value is! String || value.length > 163) {
      return null;
    }
    final split = value.lastIndexOf('/');
    if (split < 1 ||
        !RegExp(r'^(0|[1-9][0-9]?)$').hasMatch(value.substring(split + 1))) {
      return null;
    }
    final ref = value.substring(0, split);
    final url = _root.hasMatch(ref) ? 'https://$ref/manifest.json' : ref;
    if (!_valid(url)) return null;
    final flags = int.parse(value.substring(split + 1));
    final item = PublicAddon._(key, url, flags ~/ 2, flags.isOdd);
    return item.value == value ? item : null;
  }
}

/// A device can suggest a match without receiving the installation URL.
/// The digest is a lookup key, never proof of publisher identity or trust.
typedef AddonHint = ({String key, int rank, bool enabled});

String? addonHintKey(Object? id, {required bool extended}) {
  if (id is! String || !RegExp(r'^[a-zA-Z0-9._-]{1,128}$').hasMatch(id)) {
    return null;
  }
  final digest = sha256
      .convert(utf8.encode('mirushin/v1/$id'))
      .toString()
      .substring(0, 32);
  return 'a.${extended ? "x" : "s"}.$digest';
}

AddonHint? decodeAddonHint(String key, Object? value) {
  if (!RegExp(r'^a\.[sx]\.[0-9a-f]{32}$').hasMatch(key) ||
      value is! int ||
      value < 0 ||
      value >= 24) {
    return null;
  }
  return (key: key, rank: value ~/ 2, enabled: value.isOdd);
}
