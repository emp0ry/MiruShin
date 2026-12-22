import 'dart:async';
import 'dart:js_interop';
import 'package:web/web.dart' as web;

import '../protocol/addon_urls.dart';
import 'addon_transport.dart';

extension type _Image(JSObject _) implements JSObject {
  external JSUint8Array get bytes;
  external JSString get mime;
}

@JS('miruLegacyJs.readerImage')
external JSPromise<_Image> _load(JSString url, web.AbortSignal signal);

Future<AddonPayload> fetch(
  Uri uri, {
  required bool allowLocal,
  required AddonCancellation cancellation,
  required int maxBytes,
  required String accept,
  required bool reader,
}) async {
  final controller = web.AbortController();
  final timeout = Timer(const Duration(seconds: 20), () => controller.abort());
  final finished = Completer<void>();
  unawaited(
    Future.any([cancellation.cancelled, finished.future]).then((_) {
      if (cancellation.isCancelled) controller.abort();
    }),
  );
  try {
    final result = await _load(uri.toString().toJS, controller.signal).toDart;
    return AddonPayload(result.bytes.toDart, contentType: result.mime.toDart);
  } on Object {
    throw const AddonException(
      'Check the reader settings on your Legacy Web Worker.',
    );
  } finally {
    timeout.cancel();
    finished.complete();
  }
}
