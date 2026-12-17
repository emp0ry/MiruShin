import '../protocol/addon_urls.dart';
import 'addon_transport.dart';

const bool available = false;

Future<AddonPayload> fetch(
  Uri uri, {
  required bool allowLocal,
  required AddonCancellation cancellation,
  required int maxBytes,
  required String accept,
  bool reader = false,
}) async {
  throw const AddonException(
    'Network addons require the native MiruShin app in this build.',
  );
}
