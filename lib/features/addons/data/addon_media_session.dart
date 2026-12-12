import '../protocol/addon_urls.dart';
import 'addon_media_session_stub.dart'
    if (dart.library.io) 'addon_media_session_io.dart'
    if (dart.library.js_interop) 'addon_media_session_web.dart'
    as platform;
import 'addon_transport.dart';

class AddonMediaAccess {
  const AddonMediaAccess({
    required this.url,
    required this.addonOrigin,
    required this.allowLocal,
    this.headers = const {},
    this.restrictToSourceOrigin = false,
  });

  final Uri url;
  final String addonOrigin;
  final bool allowLocal;
  final Map<String, String> headers;
  final bool restrictToSourceOrigin;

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
  }) => platform.open(this, cancellation: cancellation, offline: offline);
}

abstract interface class AddonMediaSession {
  Uri get uri;
  Future<void> close();
}

bool get addonMediaPlaybackAvailable => platform.available;
