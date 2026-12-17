import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Windows and Linux have no region codec in the runner. Keep at most one
/// bounded source raster off the UI isolate and send only requested strips
/// back to the texture cache. Larger images use the engine's scaled fallback.
class DesktopReaderTiles {
  static const maxPixels = 16 * 1024 * 1024;
  final _replies = ReceivePort();
  final _ready = Completer<SendPort>();
  final _pending = <int, Completer<Uint8List>>{};
  Isolate? _worker;
  Uint8List? _last;
  int _serial = 0;
  bool _closed = false;

  DesktopReaderTiles() {
    _replies.listen((message) {
      if (message is SendPort) {
        _ready.complete(message);
      } else if (message is (int, TransferableTypedData?)) {
        final (id, output) = message;
        final job = _pending.remove(id);
        if (output == null) {
          job?.completeError(const FormatException('Invalid image region'));
        } else {
          job?.complete(output.materialize().asUint8List());
        }
      } else {
        dispose();
      }
    });
    _start();
  }

  Future<void> _start() async {
    try {
      final worker = await Isolate.spawn(
        _serve,
        _replies.sendPort,
        onError: _replies.sendPort,
        onExit: _replies.sendPort,
        debugName: 'Reader pages',
      );
      if (_closed) {
        worker.kill(priority: Isolate.immediate);
      } else {
        _worker = worker;
      }
    } on Object {
      dispose();
    }
  }

  Future<Uint8List> crop(
    Uint8List bytes,
    int top,
    int height,
    int width,
  ) async {
    final port = await _ready.future;
    if (_closed) throw StateError('Reader closed');
    final id = ++_serial;
    final job = _pending[id] = Completer<Uint8List>();
    final source = identical(bytes, _last)
        ? null
        : TransferableTypedData.fromList([bytes]);
    _last = bytes;
    port.send((id, source, top, height, width));
    return job.future;
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    _last = null;
    _worker?.kill(priority: Isolate.immediate);
    if (!_ready.isCompleted) _ready.complete(_replies.sendPort);
    _replies.close();
    for (final job in _pending.values) {
      job.completeError(StateError('Reader closed'));
    }
    _pending.clear();
  }

  static void _serve(SendPort reply) {
    final requests = ReceivePort();
    reply.send(requests.sendPort);
    img.Image? page;
    requests.listen((message) {
      final (id, source, top, height, width) =
          message as (int, TransferableTypedData?, int, int, int);
      TransferableTypedData? result;
      try {
        if (source != null) {
          page = null;
          final data = source.materialize().asUint8List();
          final img.Decoder decoder = switch (data.first) {
            0xff => img.JpegDecoder(),
            0x89 => img.PngDecoder(),
            0x52 => img.WebPDecoder(),
            _ => throw const FormatException(),
          };
          final info = decoder.startDecode(data);
          if (info != null &&
              info.width == width &&
              info.height > 0 &&
              info.width * info.height <= maxPixels &&
              info.numFrames <= 1) {
            page = decoder.decodeFrame(0);
          }
        }
        final image = page;
        if (image != null &&
            image.width == width &&
            image.width * image.height <= maxPixels &&
            width > 0 &&
            width <= 4096 &&
            height > 0 &&
            height <= 2048 &&
            top >= 0 &&
            top + height <= image.height) {
          final strip = img.copyCrop(
            image,
            x: 0,
            y: top,
            width: width,
            height: height,
          );
          result = TransferableTypedData.fromList([
            img.encodePng(strip, level: 1, singleFrame: true),
          ]);
        }
      } on Object {
        page = null;
      }
      reply.send((id, result));
    });
  }
}
