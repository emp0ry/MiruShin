import 'addon_urls.dart';

/// A queued source can be resolved again without persisting its media URL.
typedef AddonDownloadTarget = ({
  String addonKey,
  String mediaType,
  String mediaId,
  String videoId,
  String sourceId,
  String? videoFingerprint,
});

AddonDownloadTarget? parseAddonDownloadTarget(Map<String, Object?> data) {
  final Object? addon = data['addon'];
  final Object? type = data['type'];
  final Object? media = data['media'];
  final Object? video = data['video'];
  final Object? source = data['source'];
  final Object? fingerprint = data['videoFingerprint'];
  if (addon is! String ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(addon) ||
      type is! String ||
      !const {'anime', 'movie', 'series'}.contains(type) ||
      media is! String ||
      !downloadableAddonId(media) ||
      video is! String ||
      !downloadableAddonId(video) ||
      source is! String ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(source)) {
    return null;
  }
  return (
    addonKey: addon,
    mediaType: type,
    mediaId: media,
    videoId: video,
    sourceId: source,
    videoFingerprint:
        fingerprint is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(fingerprint)
        ? fingerprint
        : null,
  );
}

bool downloadableAddonId(String value) =>
    safeAddonRouteValue(value) &&
    RegExp(r'^[A-Za-z0-9_.:/-]{1,256}$').hasMatch(value) &&
    !value.contains('://');
