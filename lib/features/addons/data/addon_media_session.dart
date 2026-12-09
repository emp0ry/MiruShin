import '../protocol/addon_urls.dart';
import 'addon_media_session_stub.dart'
    if (dart.library.io) 'addon_media_session_io.dart'
    as platform;

class AddonMediaAccess {
  const AddonMediaAccess({
    required this.url,
    required this.addonOrigin,
    required this.allowLocal,
    this.headers = const {},
  });

  final Uri url;
  final String addonOrigin;
  final bool allowLocal;
  final Map<String, String> headers;

  bool permitsLocal(Uri target) => allowLocal && target.origin == addonOrigin;

  void checkDestination(Uri target) {
    addonHttpUri(target.toString());
    if ((!permitsLocal(target) && isLocalAddonHost(target.host)) ||
        (target.scheme == 'http' && target.origin != url.origin)) {
      throw const AddonException(
        'Media destination is outside its network permission.',
      );
    }
  }

  Future<AddonMediaSession> open() => platform.open(this);
}

abstract interface class AddonMediaSession {
  Uri get uri;
  Future<void> close();
}

bool get addonMediaPlaybackAvailable => platform.available;
