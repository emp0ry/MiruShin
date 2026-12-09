import '../protocol/addon_urls.dart';
import 'addon_media_session.dart';
import 'addon_transport.dart';

const bool available = false;

bool canPlay(AddonMediaAccess access) => false;

Future<AddonMediaSession> open(
  AddonMediaAccess access, {
  AddonCancellation? cancellation,
  required bool offline,
}) async {
  throw const AddonException(
    'Protected addon video playback requires the native app.',
  );
}
