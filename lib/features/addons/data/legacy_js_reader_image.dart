import 'dart:typed_data';
import 'addon_transport.dart';
import 'addon_transport_stub.dart'
    if (dart.library.io) 'addon_transport_io.dart'
    if (dart.library.js_interop) 'legacy_js_reader_image_web.dart'
    as platform;

// Reuse the transport's MIME, byte and cancellation checks. Native fetch also
// checks DNS and pins redirects. The browser uses only the paired Worker.
Future<Uint8List> legacyJsReaderImage(
  Uri uri,
  AddonCancellation cancellation,
) async {
  final transport = AddonTransport(
    fetch:
        (
          url, {
          required allowLocal,
          required cancellation,
          required maxBytes,
          required accept,
        }) => platform.fetch(
          url,
          allowLocal: false,
          cancellation: cancellation,
          maxBytes: maxBytes,
          accept: accept,
          reader: true,
        ),
  );
  try {
    return await transport.image(
      uri,
      allowLocal: false,
      cancellation: cancellation,
    );
  } finally {
    transport.close();
  }
}
