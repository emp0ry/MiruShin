import 'addon_urls.dart';

/// A queued source can be resolved again without persisting its media URL.
typedef AddonDownloadTarget = ({
  String addonKey,
  String mediaType,
  String mediaId,
  String videoId,
  String sourceId,
});

AddonDownloadTarget? parseAddonDownloadTarget(Map<String, Object?> data) {
  final Object? addon = data['addon'];
  final Object? type = data['type'];
  final Object? media = data['media'];
  final Object? video = data['video'];
  final Object? source = data['source'];
  if (addon is! String ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(addon) ||
      type is! String ||
      !const {'movie', 'series'}.contains(type) ||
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
  );
}

bool downloadableAddonId(String value) =>
    safeAddonRouteValue(value) &&
    RegExp(r'^[A-Za-z0-9_.:/-]{1,256}$').hasMatch(value) &&
    !value.contains('://');
