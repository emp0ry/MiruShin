import 'dart:js_interop';

import '../domain/player_models.dart';
import 'seek_thumbnail.dart';

@JS('miruPlayer.createPreview')
external _Decoder _createPreview();

extension type _Decoder(JSObject _) implements JSObject {
  external JSPromise<_Frame?> frame(String url, bool hls, double seconds);
  external void cancel();
  external void dispose();
}

extension type _Frame(JSObject _) implements JSObject {
  external JSUint8Array get bytes;
  external int get width;
  external int get height;
}

bool get seekThumbnailExtractionSupported => true;

PlayerBackend seekThumbnailExtractionBackend(PlayerBackend _) =>
    PlayerBackend.auto;

SeekThumbnailExtractor createSeekThumbnailExtractor(PlayerBackend _) =>
    _WebSeekThumbnailExtractor();

class _WebSeekThumbnailExtractor implements SeekThumbnailExtractor {
  _Decoder? _decoder;

  @override
  void cancelPending() => _decoder?.cancel();

  @override
  Future<void> warm(SeekThumbnailSource source) async {}

  @override
  Future<SeekThumbnailExtractionResult> extract({
    required SeekThumbnailSource source,
    required Duration position,
    required Duration duration,
  }) async {
    final media = source.source;
    final uri = Uri.tryParse(media.url);
    if (uri != null &&
        (uri.scheme == 'https' ||
            uri.scheme == 'blob' ||
            uri.scheme == 'http') &&
        uri.userInfo.isEmpty &&
        media.headers.isEmpty) {
      final decoder = _decoder ??= _createPreview();
      final frame = await decoder
          .frame(
            media.url,
            source.kind == SeekThumbnailSourceKind.networkHls,
            position.inMilliseconds / 1000,
          )
          .toDart;
      if (frame != null) {
        return SeekThumbnailExtractionResult.success(
          SeekThumbnail(
            bytes: frame.bytes.toDart,
            position: position,
            width: frame.width,
            height: frame.height,
          ),
        );
      }
    }
    return const SeekThumbnailExtractionResult.failure(
      SeekThumbnailFailure(
        scope: SeekThumbnailFailureScope.transient,
        reason: SeekThumbnailFailureReason.decodeFailure,
      ),
    );
  }

  @override
  Future<void> dispose() async {
    _decoder?.dispose();
    _decoder = null;
  }
}
