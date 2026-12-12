import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../../core/content/reviewed_catalog_fields.dart';

/// Reads a versioned CDN asset without handing potentially changed bytes to
/// an image decoder. Bound the stream even if the server omits Content-Length.
Future<Uint8List?> fetchReviewedArtwork(
  ReviewedCatalogArtwork artwork, {
  required Dio client,
  CancelToken? cancelToken,
}) async {
  const maximumBytes = 256 * 1024;
  try {
    final response = await client.get<ResponseBody>(
      artwork.url,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: false,
      ),
    );
    final stream = response.data?.stream;
    if (stream == null) return null;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      if (bytes.length + chunk.length > maximumBytes) return null;
      bytes.add(chunk);
    }
    final data = bytes.takeBytes();
    return sha256.convert(data).toString() == artwork.sha256 ? data : null;
  } on DioException {
    return null;
  }
}
