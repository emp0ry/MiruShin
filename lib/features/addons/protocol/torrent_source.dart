import '../../../core/content/distribution_profile.dart';
import 'addon_urls.dart';

class TorrentSource {
  const TorrentSource._(this.infoHash, this.fileIndex);

  final String infoHash;
  final int? fileIndex;

  static TorrentSource? parse({String? hash, String? url, int? fileIndex}) {
    if (fileIndex != null && (fileIndex < 0 || fileIndex > 65535)) return null;
    final Uri? magnet = url == null || url.length > 8192
        ? null
        : Uri.tryParse(url);
    final Set<String> hashes = {};
    final String? declared = hash == null ? null : _normalize(hash);
    if (hash != null && declared == null) return null;
    if (declared != null) hashes.add(declared);
    if (magnet?.scheme == 'magnet') {
      try {
        for (final String target
            in magnet!.queryParametersAll['xt'] ?? const <String>[]) {
          if (!target.toLowerCase().startsWith('urn:btih:')) continue;
          final String? id = _normalize(target.substring(9));
          if (id == null) return null;
          hashes.add(id);
        }
      } on FormatException {
        return null;
      }
    }
    return hashes.length == 1
        ? TorrentSource._(hashes.single, fileIndex)
        : null;
  }

  static String? _normalize(String input) {
    if (RegExp(r'^[a-fA-F0-9]{40}$').hasMatch(input)) {
      return input.toLowerCase();
    }
    if (!RegExp(r'^[a-zA-Z2-7]{32}$').hasMatch(input)) return null;
    const String base32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
    int pending = 0;
    int bits = 0;
    final StringBuffer hex = StringBuffer();
    for (final int code in input.toUpperCase().codeUnits) {
      pending = (pending << 5) | base32.indexOf(String.fromCharCode(code));
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        hex.write((pending >> bits).toRadixString(16).padLeft(2, '0'));
        pending &= (1 << bits) - 1;
      }
    }
    return hex.toString();
  }
}

final bool torrentBuildIncluded =
    const bool.fromEnvironment(
      'MIRUSHIN_TORRENT_COMPANION',
      defaultValue: true,
    ) &&
    DistributionProfile.current.allowsTorrents;

class TorrentCompanion {
  TorrentCompanion(String configured, {this.managed = false})
    : base = addonHttpUri(configured.trim()) {
    if (base.host != '127.0.0.1' ||
        base.hasQuery ||
        base.scheme != 'http' ||
        !RegExp(r'^/[A-Za-z0-9_-]{24,96}/$').hasMatch(base.path)) {
      throw const AddonException(
        'Use an HTTP 127.0.0.1 companion URL with its access path and trailing slash.',
      );
    }
  }

  final Uri base;
  final bool managed;

  Uri mediaUrl(TorrentSource source) => base.resolve(
    '${source.infoHash}/${source.fileIndex ?? 'largest'}.${managed ? 'media' : 'mp4'}',
  );
}
