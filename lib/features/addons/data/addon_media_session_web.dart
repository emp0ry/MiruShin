import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../protocol/addon_urls.dart';
import '../protocol/self_contained_mp4.dart';
import 'addon_media_session.dart';
import 'addon_transport.dart';
import 'addon_transport_web.dart' as transport;

bool get available => transport.available;

bool canPlay(AddonMediaAccess access) =>
    available &&
    access.url.path.toLowerCase().endsWith('.mp4') &&
    access.headers.isEmpty;

Future<AddonMediaSession> open(
  AddonMediaAccess access, {
  AddonCancellation? cancellation,
  required bool offline,
  void Function(TorrentProgress)? onProgress,
}) async {
  if (offline || !canPlay(access)) {
    throw const AddonException(
      'Browser playback requires a direct MP4 without addon headers.',
    );
  }
  access.checkDestination(access.url);
  final payload = await transport.fetch(
    access.url,
    allowLocal: access.permitsLocal(access.url),
    cancellation: cancellation ?? AddonCancellation(),
    maxBytes: 64 * 1024 * 1024,
    accept: 'video/mp4',
    deadline: const Duration(seconds: 45),
  );
  final bytes = payload.bytes;
  if (!isSelfContainedMp4(bytes)) {
    throw const AddonException(
      'The browser requires a self-contained MP4 file.',
    );
  }
  final blob = web.Blob(
    <JSAny>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: 'video/mp4'),
  );
  return _BrowserMediaSession(web.URL.createObjectURL(blob));
}

class _BrowserMediaSession implements AddonMediaSession {
  _BrowserMediaSession(this.url);

  final String url;

  @override
  Uri get uri => Uri.parse(url);

  @override
  Future<void> close() async => web.URL.revokeObjectURL(url);
}
