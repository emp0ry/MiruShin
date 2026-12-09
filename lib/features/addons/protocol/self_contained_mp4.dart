import 'dart:typed_data';

/// Checks the container structure and rules out QuickTime reference movies and
/// external track data references before a browser receives the Blob.
bool isSelfContainedMp4(Uint8List bytes) {
  if (bytes.length < 16) return false;
  final data = ByteData.sublistView(bytes);
  var boxBudget = 25000;
  var hasMedia = false;
  var hasMovie = false;
  var tracks = 0;
  var localReferences = 0;

  bool scan(int start, int end, String parent) {
    var offset = start;
    while (offset < end) {
      if (--boxBudget < 0 || end - offset < 8) return false;
      var length = data.getUint32(offset);
      final name = String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
      var header = 8;
      if (length == 1) {
        if (end - offset < 16 || data.getUint32(offset + 8) != 0) return false;
        length = data.getUint32(offset + 12);
        header = 16;
      } else if (length == 0) {
        length = end - offset;
      }
      if (length < header || length > end - offset) return false;
      final payload = offset + header;
      final next = offset + length;
      if (name == 'rmra') return false;
      if (parent == '' &&
          offset == 0 &&
          (name != 'ftyp' || next - payload < 8)) {
        return false;
      }
      if (parent == '' && name == 'mdat' && next > payload) hasMedia = true;
      const containers = {
        '': 'moov',
        'moov': 'trak',
        'trak': 'mdia',
        'mdia': 'minf',
        'minf': 'dinf',
      };
      if (containers[parent] == name) {
        if (name == 'moov') {
          if (hasMovie) return false;
          hasMovie = true;
        }
        if (name == 'trak') tracks++;
        final previous = localReferences;
        if (!scan(payload, next, name)) return false;
        if (name == 'trak' && localReferences != previous + 1) return false;
      }
      if (parent == 'dinf' && name == 'dref') {
        if (next - payload < 20 || data.getUint32(payload) != 0) return false;
        final count = data.getUint32(payload + 4);
        if (count < 1 || (next - payload - 8) != 12 * count) return false;
        for (var entry = payload + 8; entry < next; entry += 12) {
          if (--boxBudget < 0 ||
              data.getUint32(entry) != 12 ||
              data.getUint32(entry + 4) != 0x75726c20 || // 'url '
              data.getUint32(entry + 8) != 1) {
            return false;
          }
        }
        localReferences++;
      }
      offset = next;
    }
    return true;
  }

  return scan(0, bytes.length, '') && hasMovie && hasMedia && tracks > 0;
}
