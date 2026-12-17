import 'dart:io';

import 'package:flutter/services.dart';

import 'reader_tile_desktop.dart';

const _channel = MethodChannel('mirushin/reader');

class ReaderTileDecoder {
  DesktopReaderTiles? _worker;
  bool get desktop => Platform.isWindows || Platform.isLinux;
  void dispose() {
    _worker?.dispose();
    _worker = null;
  }

  bool canTile(Uint8List bytes, double pixels) =>
      (!desktop || pixels <= DesktopReaderTiles.maxPixels) &&
      bytes.length >= 12 &&
      ((bytes[0] == 0xff && bytes[1] == 0xd8) ||
          bytes[0] == 0x89 ||
          bytes[0] == 0x52);

  Future<Uint8List> tile(
    Uint8List bytes,
    int top,
    int height,
    int width,
  ) async {
    if (desktop) {
      return (_worker ??= DesktopReaderTiles()).crop(bytes, top, height, width);
    }
    final result = await _channel.invokeMethod<Uint8List>(
      'crop',
      <String, Object>{
        'bytes': bytes,
        'top': top,
        'height': height,
        'width': width,
      },
    );
    if (result == null) throw const FormatException();
    return result;
  }
}
