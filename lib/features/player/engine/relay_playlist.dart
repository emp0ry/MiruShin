import 'dart:convert';
import 'dart:typed_data';

enum RelayKind { playlist, segment, key, media, subtitles }

/// What a playlist says about the video, read before the TV gets it.
class RelayPlaylist {
  const RelayPlaylist._({
    required this.isMaster,
    required this.variants,
    required this.codecs,
    required this.fragmentedMp4,
    required this.firstSegment,
    required this.encrypted,
    required this.duration,
    required this.live,
  });

  factory RelayPlaylist.parse(String text, Uri base) {
    final List<Uri> variants = <Uri>[];
    final Set<String> codecs = <String>{};
    Uri? firstSegment;
    double seconds = 0;
    bool master = false;
    bool map = false;
    bool encrypted = false;
    bool ended = false;
    bool variantNext = false;
    for (final String raw in const LineSplitter().convert(text)) {
      final String line = raw.trim();
      if (line.isEmpty) continue;
      if (!line.startsWith('#')) {
        if (variantNext) {
          variants.add(base.resolve(line));
        } else {
          firstSegment ??= base.resolve(line);
        }
        variantNext = false;
        continue;
      }
      if (line.startsWith('#EXT-X-STREAM-INF')) {
        master = true;
        variantNext = true;
        final String? list = RegExp(
          'CODECS="([^"]+)"',
        ).firstMatch(line)?.group(1);
        if (list != null) codecs.addAll(list.split(',').map((c) => c.trim()));
      } else if (line.startsWith('#EXTINF:')) {
        seconds +=
            double.tryParse(line.substring(8).split(',').first.trim()) ?? 0;
      } else if (line.startsWith('#EXT-X-MAP')) {
        map = true;
      } else if (line.startsWith('#EXT-X-KEY')) {
        encrypted |= !line.contains('METHOD=NONE');
      } else if (line.startsWith('#EXT-X-ENDLIST') ||
          line.contains('PLAYLIST-TYPE:VOD')) {
        ended = true;
      }
    }
    return RelayPlaylist._(
      isMaster: master,
      variants: variants,
      codecs: codecs,
      fragmentedMp4: map,
      firstSegment: firstSegment,
      encrypted: encrypted,
      duration: Duration(milliseconds: (seconds * 1000).round()),
      live: !master && !ended,
    );
  }

  final bool isMaster;
  final List<Uri> variants;
  final Set<String> codecs;
  final bool fragmentedMp4;
  final Uri? firstSegment;
  final bool encrypted;
  final Duration duration;
  final bool live;
}

final RegExp _uriAttribute = RegExp('URI="([^"]+)"', caseSensitive: false);

/// Points every address in a playlist at the relay.
String rewriteRelayPlaylist(
  String text,
  Uri base,
  String Function(Uri target, RelayKind kind, String extension) relay,
) {
  final bool master = text.contains('#EXT-X-STREAM-INF');
  final bool map = text.contains('#EXT-X-MAP');
  final StringBuffer out = StringBuffer();

  String point(String raw, RelayKind kind, String extension) {
    final Uri target = base.resolve(raw);
    return target.isScheme('http') || target.isScheme('https')
        ? relay(target, kind, extension)
        : raw;
  }

  String segment(String raw) => point(
    raw,
    RelayKind.segment,
    map ? 'm4s' : _segmentExtension(base.resolve(raw)),
  );

  for (final String raw in const LineSplitter().convert(text)) {
    final String line = raw.trimRight();
    if (line.isEmpty) continue;
    if (!line.startsWith('#')) {
      out.writeln(
        master ? point(line.trim(), RelayKind.playlist, 'm3u8') : segment(line),
      );
      continue;
    }
    // Only a trick-play view of the same video. TVs do not need it.
    if (line.startsWith('#EXT-X-I-FRAME-STREAM-INF')) continue;
    out.writeln(
      line.replaceAllMapped(_uriAttribute, (Match match) {
        final String target = match.group(1)!;
        final String address = switch (line) {
          _ when line.contains('KEY:') => point(target, RelayKind.key, 'key'),
          _
              when line.startsWith('#EXT-X-MEDIA') ||
                  line.startsWith('#EXT-X-RENDITION-REPORT') =>
            point(target, RelayKind.playlist, 'm3u8'),
          _ when line.startsWith('#EXT-X-MAP') => point(
            target,
            RelayKind.segment,
            'mp4',
          ),
          _ => segment(target),
        };
        return 'URI="$address"';
      }),
    );
  }
  return out.toString();
}

/// The TV's player tells segment formats apart by this ending. Addresses from
/// the local proxy keep the original one in their query.
String _segmentExtension(Uri uri) {
  final String path = (uri.queryParameters['u'] ?? uri.path)
      .split('?')
      .first
      .toLowerCase();
  for (final String known in const <String>['aac', 'mp3', 'vtt', 'webvtt']) {
    if (path.endsWith('.$known')) return known == 'webvtt' ? 'vtt' : known;
  }
  return path.endsWith('.m4s') || path.endsWith('.mp4') ? 'm4s' : 'ts';
}

/// Adds the chosen subtitles to every variant of [master].
String addRelaySubtitles(
  String master, {
  required String url,
  required String name,
  required String language,
}) {
  String clean(String value) => value.replaceAll(RegExp('["\r\n]'), ' ').trim();
  final String label = clean(name).isEmpty ? 'Subtitles' : clean(name);
  final String tag = clean(language).toLowerCase();
  final StringBuffer out = StringBuffer();
  for (final String line in const LineSplitter().convert(master)) {
    if (line.startsWith('#EXT-X-MEDIA') && line.contains('TYPE=SUBTITLES')) {
      continue;
    }
    if (!line.startsWith('#EXT-X-STREAM-INF')) {
      out.writeln(line);
      if (line.startsWith('#EXTM3U')) {
        out.writeln(
          '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="mirushin",NAME="$label",'
          'DEFAULT=YES,AUTOSELECT=YES,FORCED=NO,'
          'LANGUAGE="${RegExp(r'^[a-z]{2,3}(-[a-z0-9]+)*$').hasMatch(tag) ? tag : 'und'}",'
          'URI="$url"',
        );
      }
      continue;
    }
    out.writeln(
      '${line.replaceAll(RegExp(',?SUBTITLES="[^"]*"'), '')}'
      ',SUBTITLES="mirushin"',
    );
  }
  return out.toString();
}

/// The type of a file or segment, read from its first bytes. Sites often name
/// video segments as pictures or give them no type at all.
String? sniffMediaType(List<int> bytes) {
  bool at(int offset, List<int> signature) {
    if (bytes.length < offset + signature.length) return false;
    for (int i = 0; i < signature.length; i++) {
      if (bytes[offset + i] != signature[i]) return false;
    }
    return true;
  }

  if (transportStreamStart(bytes) == 0) return 'video/mp2t';
  for (final List<int> box in const <List<int>>[
    <int>[0x66, 0x74, 0x79, 0x70], // ftyp
    <int>[0x73, 0x74, 0x79, 0x70], // styp
    <int>[0x6d, 0x6f, 0x6f, 0x66], // moof
    <int>[0x73, 0x69, 0x64, 0x78], // sidx
    <int>[0x6d, 0x6f, 0x6f, 0x76], // moov
  ]) {
    if (at(4, box)) return 'video/mp4';
  }
  if (at(0, const <int>[0x1a, 0x45, 0xdf, 0xa3])) {
    final String head = latin1.decode(bytes.take(64).toList());
    return head.contains('webm') ? 'video/webm' : 'video/x-matroska';
  }
  if (at(0, const <int>[0x46, 0x4c, 0x56])) return 'video/x-flv';
  if (at(0, const <int>[0x52, 0x49, 0x46, 0x46]) &&
      at(8, const <int>[0x41, 0x56, 0x49])) {
    return 'video/x-msvideo';
  }
  if (at(0, const <int>[0x57, 0x45, 0x42, 0x56, 0x54, 0x54])) return 'text/vtt';
  if (at(0, const <int>[0x49, 0x44, 0x33]) ||
      (bytes.length > 1 && bytes[0] == 0xff && bytes[1] & 0xf6 == 0xf0)) {
    return 'audio/aac';
  }
  return null;
}

/// Where the MPEG-TS packets begin, or -1. Some sites put a tiny picture in
/// front of each segment; a TV would take the whole segment for a picture.
int transportStreamStart(List<int> bytes) {
  const int packet = 188;
  final int last = bytes.length - 2 * packet;
  for (int i = 0; i < last && i < 64 * 1024; i++) {
    if (bytes[i] == 0x47 &&
        bytes[i + packet] == 0x47 &&
        bytes[i + 2 * packet] == 0x47) {
      return i;
    }
  }
  return -1;
}

bool startsLikePicture(List<int> bytes) =>
    bytes.length > 3 &&
    ((bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4e) ||
        (bytes[0] == 0xff && bytes[1] == 0xd8) ||
        (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) ||
        (bytes[0] == 0x42 && bytes[1] == 0x4d));

/// The smallest presentation timestamp near the start of an MPEG-TS segment.
int? firstTransportStreamPts(Uint8List bytes) {
  final int start = transportStreamStart(bytes);
  if (start < 0) return null;
  int? first;
  for (int at = start; at + 188 <= bytes.length; at += 188) {
    if (bytes[at] != 0x47) break;
    // Only packets in which a new frame begins carry its timestamp.
    if (bytes[at + 1] & 0x40 == 0) continue;
    final int adaptation = (bytes[at + 3] >> 4) & 3;
    if (adaptation & 1 == 0) continue;
    int pes = at + 4;
    if (adaptation == 3) pes += 1 + bytes[at + 4];
    if (pes + 14 > at + 188 ||
        bytes[pes] != 0 ||
        bytes[pes + 1] != 0 ||
        bytes[pes + 2] != 1) {
      continue;
    }
    final int stream = bytes[pes + 3];
    if (stream < 0xc0 || stream > 0xef || bytes[pes + 7] & 0x80 == 0) continue;
    final int pts =
        ((bytes[pes + 9] >> 1) & 7) * 0x40000000 +
        (bytes[pes + 10] << 22) +
        ((bytes[pes + 11] >> 1) << 15) +
        (bytes[pes + 12] << 7) +
        (bytes[pes + 13] >> 1);
    if (first == null || pts < first) first = pts;
  }
  return first;
}
