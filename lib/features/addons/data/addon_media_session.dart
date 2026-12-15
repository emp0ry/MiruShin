import '../protocol/addon_urls.dart';
import 'addon_media_session_stub.dart'
    if (dart.library.io) 'addon_media_session_io.dart'
    if (dart.library.js_interop) 'addon_media_session_web.dart'
    as platform;
import 'addon_transport.dart';

enum TorrentFailure implements Exception {
  unavailable(
    'The torrent service is unavailable. Retry or choose another source.',
  ),
  busy(
    'The torrent engine is busy. Close another stream or try again shortly.',
  ),
  trackers(
    'Could not reach the torrent trackers. Check your connection and try again.',
  ),
  invalidMetadata('Could not read the torrent metadata. Try another source.'),
  metadataLimit(
    'This torrent has too many files or pieces, or its pieces are too large. Try another source.',
  ),
  noPeers('No torrent peers connected. Retry or choose another source.'),
  metadata(
    'Torrent metadata timed out. Check your connection or try another source.',
  ),
  file('The selected file is missing or unsupported. Try another source.'),
  stalled('Video data did not arrive in time. Retry or choose another source.');

  const TorrentFailure(this.message);
  final String message;
}

class TorrentProgress {
  const TorrentProgress({
    required this.peers,
    required this.bytesPerSecond,
    required this.metadata,
    required this.ready,
    required this.seconds,
    this.rangeBytes,
    this.rangeSize,
  });
  final int peers;
  final int bytesPerSecond;
  final bool metadata;
  final bool ready;
  final int seconds;
  final int? rangeBytes;
  final int? rangeSize;
  int? get piecePercent =>
      rangeSize == null || rangeBytes == null || rangeSize! <= 0
      ? null
      : (100 * rangeBytes! ~/ rangeSize!).clamp(0, 100);
  String get stage => ready
      ? 'Waiting for media pieces…'
      : metadata
      ? 'Metadata acquired…'
      : peers > 0
      ? 'Waiting for metadata…'
      : 'Discovering peers…';
}

class AddonMediaAccess {
  const AddonMediaAccess({
    required this.url,
    required this.addonOrigin,
    required this.allowLocal,
    this.headers = const {},
    this.restrictToSourceOrigin = false,
    this.isTorrent = false,
    this.managedTorrent = false,
  });

  final Uri url;
  final String addonOrigin;
  final bool allowLocal;
  final Map<String, String> headers;
  final bool restrictToSourceOrigin;
  final bool isTorrent;
  final bool managedTorrent;

  bool permitsLocal(Uri target) => allowLocal && target.origin == addonOrigin;

  void checkDestination(Uri target) {
    addonHttpUri(target.toString());
    if ((restrictToSourceOrigin && target.origin != addonOrigin) ||
        (!permitsLocal(target) && isLocalAddonHost(target.host)) ||
        (target.scheme == 'http' && target.origin != url.origin)) {
      throw const AddonException(
        'Media destination is outside its network permission.',
      );
    }
  }

  bool get canPlay => platform.canPlay(this);

  Future<AddonMediaSession> open({
    AddonCancellation? cancellation,
    bool offline = false,
    void Function(TorrentProgress)? onProgress,
  }) => platform.open(
    this,
    cancellation: cancellation,
    offline: offline,
    onProgress: onProgress,
  );
}

abstract interface class AddonMediaSession {
  Uri get uri;
  Future<void> close();
}

bool get addonMediaPlaybackAvailable => platform.available;
