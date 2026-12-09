import '../protocol/addon_urls.dart';
import 'addon_media_session.dart';

const bool available = false;

Future<AddonMediaSession> open(AddonMediaAccess access) async {
  throw const AddonException(
    'Protected addon video playback requires the native app.',
  );
}
