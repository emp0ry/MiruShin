import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

@JS('globalThis.createImageBitmap')
external JSFunction? get _bitmap;
@JS('globalThis.OffscreenCanvas')
external JSFunction? get _canvas;

class ReaderTileDecoder {
  final _workers = <web.Worker, Completer<Uint8List>>{};
  void dispose() {
    for (final MapEntry(key: worker, value: result) in _workers.entries) {
      worker.terminate();
      if (!result.isCompleted) {
        result.completeError(StateError('Reader closed'));
      }
    }
    _workers.clear();
  }

  bool canTile(Uint8List bytes, double pixels) =>
      _canvas != null && _bitmap != null;
  Future<Uint8List> tile(
    Uint8List bytes,
    int top,
    int height,
    int width,
  ) async {
    final worker = web.Worker('reader-tile.js'.toJS);
    final result = Completer<Uint8List>();
    _workers[worker] = result;
    try {
      worker.onmessage = ((web.MessageEvent e) {
        if (result.isCompleted) return;
        final data = e.data;
        if (data == null) {
          result.completeError(const FormatException());
          return;
        }
        result.complete((data as JSUint8Array).toDart);
      }).toJS;
      worker.onerror = ((web.Event event) {
        if (!result.isCompleted) result.completeError(const FormatException());
      }).toJS;
      worker.postMessage([bytes.toJS, top.toJS, height.toJS, width.toJS].toJS);
      return await result.future.timeout(const Duration(seconds: 15));
    } finally {
      _workers.remove(worker);
      worker.terminate();
    }
  }
}
