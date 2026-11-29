import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

Future<void> writeDownloadFileAtomically(File file, List<int> bytes) async {
  final File staged = File('${file.path}.tmp');
  await staged.writeAsBytes(bytes, flush: true);
  await staged.rename(file.path);
}

/// Check existing packages without opening a decoder or contacting the source.
Future<bool> isOfflineMediaIntact(String path) async {
  final File file = File(path);
  try {
    if (await file.length() == 0) return false;
    if (p.extension(path).toLowerCase() == '.m3u8') {
      return await _validPlaylist(file, <String>{}, const []);
    }
    return await _validDirectFile(file);
  } on Object {
    return false;
  }
}

Future<bool> _validPlaylist(
  File playlist,
  Set<String> checked,
  List<String> parents,
) async {
  final String current = p.normalize(p.absolute(playlist.path));
  if (parents.contains(current) || parents.length >= 8) return false;
  if (checked.contains(current)) return true;
  final lines = const LineSplitter().convert(await playlist.readAsString());
  if (lines.firstOrNull?.trim() != '#EXTM3U') return false;
  final dir = p.dirname(current);
  var mediaCount = 0;
  var hasEndList = false;
  var master = false;
  String? previousSegment;
  int? previousEnd;
  (int, int?)? range;

  Future<bool> validResource(String uri, {int? expectedBytes}) async {
    final parsed = Uri.tryParse(uri);
    if (parsed == null ||
        parsed.hasScheme ||
        parsed.hasAuthority ||
        parsed.hasQuery ||
        parsed.hasFragment) {
      return false;
    }
    final path = p.normalize(p.join(dir, parsed.toFilePath()));
    if (!p.isWithin(dir, path)) return false;
    final file = File(path);
    final size = await file.length();
    if (expectedBytes != null && size != expectedBytes) return false;
    if (size == 0) return false;
    return p.extension(path).toLowerCase() != '.m3u8' ||
        await _validPlaylist(file, checked, [...parents, current]);
  }

  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line == '#EXT-X-ENDLIST') hasEndList = true;
    if (line.startsWith('#EXT-X-STREAM-INF:')) master = true;
    if (line.startsWith('#EXT-X-BYTERANGE:')) {
      range = parseDownloadByteRange(line.split(':').last);
      if (range == null) return false;
    }
    if (line.startsWith('#')) {
      final uri = RegExp(r'(?:[:,])URI="([^"]+)"').firstMatch(line)?.group(1);
      if (uri != null &&
          !await validResource(
            uri,
            expectedBytes: line.startsWith('#EXT-X-KEY:') ? 16 : null,
          )) {
        return false;
      }
      continue;
    }
    if (!await validResource(line)) return false;
    final currentRange = range;
    if (currentRange != null) {
      final start =
          currentRange.$2 ?? (previousSegment == line ? previousEnd : null);
      if (start == null) return false;
      final end = start + currentRange.$1;
      if (await File(p.join(dir, Uri.parse(line).toFilePath())).length() <
          end) {
        return false;
      }
      previousEnd = end;
    } else {
      previousEnd = null;
    }
    previousSegment = line;
    range = null;
    mediaCount++;
  }
  final valid = mediaCount > 0 && range == null && (master || hasEndList);
  if (valid) checked.add(current);
  return valid;
}

(int, int?)? parseDownloadByteRange(String raw) {
  final match = RegExp(r'^(\d+)(?:@(\d+))?$').firstMatch(raw.trim());
  final length = int.tryParse(match?.group(1) ?? '');
  final offset = int.tryParse(match?.group(2) ?? '');
  if (length == null ||
      length <= 0 ||
      (match?.group(2) != null && offset == null)) {
    return null;
  }
  return (length, offset);
}

Future<bool> _validDirectFile(File file) async {
  final input = await file.open();
  try {
    final length = await input.length();
    if (length < 8) return false;
    final first = await input.read(8);
    // Legacy direct downloads can contain Matroska/WebM as well as ISO BMFF.
    if (first[0] == 0x1a &&
        first[1] == 0x45 &&
        first[2] == 0xdf &&
        first[3] == 0xa3) {
      return true;
    }
    var offset = 0;
    var hasMovie = false;
    var hasMedia = false;
    while (offset + 8 <= length) {
      await input.setPosition(offset);
      final header = await input.read(8);
      final type = ascii.decode(header.sublist(4), allowInvalid: true);
      var size = ByteData.sublistView(header).getUint32(0);
      var headerSize = 8;
      if (size == 1) {
        final extendedSize = await input.read(8);
        if (extendedSize.length != 8) return false;
        size = ByteData.sublistView(extendedSize).getUint64(0);
        headerSize = 16;
      } else if (size == 0) {
        size = length - offset;
      }
      if (size < headerSize || size > length - offset) return false;
      if (type == 'moov' && size > headerSize) hasMovie = true;
      if (type == 'mdat' && size > headerSize) hasMedia = true;
      offset += size;
    }
    return offset == length && hasMedia && hasMovie;
  } finally {
    await input.close();
  }
}
