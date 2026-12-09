import 'addon_urls.dart';

enum HlsResource { playlist, media }

typedef HlsCipher = ({Uri key, BigInt iv});
typedef HlsResourceUrl =
    String Function(Uri target, HlsResource kind, {HlsCipher? cipher});

const Set<String> _plainTags = {
  '#EXTINF',
  '#EXT-X-VERSION',
  '#EXT-X-TARGETDURATION',
  '#EXT-X-MEDIA-SEQUENCE',
  '#EXT-X-DISCONTINUITY-SEQUENCE',
  '#EXT-X-PLAYLIST-TYPE',
  '#EXT-X-DISCONTINUITY',
  '#EXT-X-ENDLIST',
  '#EXT-X-INDEPENDENT-SEGMENTS',
  '#EXT-X-BYTERANGE',
  '#EXT-X-GAP',
  '#EXT-X-PROGRAM-DATE-TIME',
  '#EXT-X-START',
};

String rewriteGuardedHls(
  String manifest,
  Uri base,
  HlsResourceUrl resourceUrl,
) {
  final List<String> lines = manifest.split(RegExp(r'\r?\n'));
  if (lines.isEmpty ||
      lines.first.trim() != '#EXTM3U' ||
      lines.length > 12000) {
    throw const AddonException('Invalid addon HLS playlist.');
  }
  final List<String> output = ['#EXTM3U'];
  var nextIsVariant = false;
  var byteRange = false;
  BigInt sequence = BigInt.zero;
  ({Uri uri, BigInt? iv})? key;
  for (final String raw in lines.skip(1)) {
    final String line = raw.trim();
    if (line.isEmpty) continue;
    if (line.length > 8192 || line.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw const AddonException('Invalid HLS playlist line.');
    }
    if (!line.startsWith('#')) {
      if (key != null && byteRange) {
        throw const AddonException(
          'Encrypted HLS byte ranges are unavailable.',
        );
      }
      output.add(
        resourceUrl(
          _resolveMedia(base, line),
          nextIsVariant ? HlsResource.playlist : HlsResource.media,
          cipher: nextIsVariant || key == null
              ? null
              : (key: key.uri, iv: key.iv ?? sequence),
        ),
      );
      if (!nextIsVariant) sequence += BigInt.one;
      nextIsVariant = false;
      byteRange = false;
      continue;
    }
    final int colon = line.indexOf(':');
    final String name = colon < 0 ? line : line.substring(0, colon);
    final String value = colon < 0 ? '' : line.substring(colon + 1);
    if (_plainTags.contains(name)) {
      if (name == '#EXT-X-MEDIA-SEQUENCE') {
        final BigInt? parsed = BigInt.tryParse(value);
        if (parsed == null || parsed.isNegative || parsed.bitLength > 63) {
          throw const AddonException('Invalid HLS media sequence.');
        }
        sequence = parsed;
      }
      if (name == '#EXT-X-BYTERANGE') byteRange = true;
      output.add(name == '#EXTINF' ? '${line.split(',').first},' : line);
    } else if (name == '#EXT-X-KEY' || name == '#EXT-X-SESSION-KEY') {
      final parsed = _readKey(base, _attributes(value));
      if (name == '#EXT-X-KEY') key = parsed;
    } else if (const {
      '#EXT-X-STREAM-INF',
      '#EXT-X-MEDIA',
      '#EXT-X-I-FRAME-STREAM-INF',
      '#EXT-X-MAP',
    }.contains(name)) {
      final Map<String, String> values = _attributes(value);
      final String? target = values.remove('URI');
      final bool map = name == '#EXT-X-MAP';
      if (map &&
          key != null &&
          (key.iv == null || values.containsKey('BYTERANGE'))) {
        throw const AddonException(
          'Encrypted HLS initialization requires an explicit IV and whole resource.',
        );
      }
      if (name == '#EXT-X-STREAM-INF') {
        if (target != null) {
          throw const AddonException('Invalid HLS variant attributes.');
        }
        nextIsVariant = true;
      } else if (target != null) {
        final Uri url = _attributeUri(base, target);
        final HlsCipher? cipher = map && key != null
            ? (key: key.uri, iv: key.iv!)
            : null;
        values['URI'] =
            '"${resourceUrl(url, map ? HlsResource.media : HlsResource.playlist, cipher: cipher)}"';
      } else if (name != '#EXT-X-MEDIA') {
        throw const AddonException('An HLS resource URL is missing.');
      }
      output.add(
        '$name:${values.entries.map((entry) => '${entry.key}=${entry.value}').join(',')}',
      );
    } else if (const {
      '#EXT-X-DEFINE',
      '#EXT-X-CONTENT-STEERING',
      '#EXT-X-PART',
      '#EXT-X-PRELOAD-HINT',
      '#EXT-X-PART-INF',
      '#EXT-X-SERVER-CONTROL',
      '#EXT-X-SKIP',
    }.contains(name)) {
      throw const AddonException(
        'This dynamic HLS feature is unavailable in protected playback.',
      );
    }
  }
  if (nextIsVariant) throw const AddonException('HLS variant URL is missing.');
  return '${output.join('\n')}\n';
}

final RegExp _attribute = RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,"\s]+)(,|$)');

Map<String, String> _attributes(String list) {
  final Map<String, String> values = {};
  var offset = 0;
  while (offset < list.length) {
    final Match? match = _attribute.matchAsPrefix(list, offset);
    final String? name = match?.group(1);
    if (match == null || name == null || values.containsKey(name)) {
      throw const AddonException('Invalid HLS attributes.');
    }
    values[name] = match.group(2)!;
    offset = match.end;
  }
  return values;
}

({Uri uri, BigInt? iv})? _readKey(Uri base, Map<String, String> values) {
  final String? method = values['METHOD'];
  if (method == 'NONE' && values.length == 1) return null;
  final String? target = values['URI'];
  if (target == null ||
      method != 'AES-128' ||
      (values['KEYFORMAT'] ?? '"identity"') != '"identity"' ||
      (values['KEYFORMATVERSIONS'] ?? '"1"') != '"1"') {
    throw const AddonException('This HLS encryption method is unsupported.');
  }
  final String? iv = values['IV'];
  if (iv != null && !RegExp(r'^0[xX][a-fA-F0-9]{1,32}$').hasMatch(iv)) {
    throw const AddonException('Invalid HLS encryption IV.');
  }
  return (
    uri: _attributeUri(base, target),
    iv: iv == null ? null : BigInt.parse(iv.substring(2), radix: 16),
  );
}

Uri _attributeUri(Uri base, String value) {
  if (!value.startsWith('"') || value.length < 3) {
    throw const AddonException('Invalid HLS resource URL.');
  }
  return _resolveMedia(base, value.substring(1, value.length - 1));
}

Uri _resolveMedia(Uri base, String reference) {
  if (reference.contains(r'{$') ||
      reference.contains(RegExp(r'[\u0000-\u0020\u007f\\]'))) {
    throw const AddonException('Invalid HLS resource URL.');
  }
  return addonHttpUri(base.resolve(reference).toString());
}
