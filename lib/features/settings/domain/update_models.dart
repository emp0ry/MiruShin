enum DesktopUpdatePlatform { windows, macos, linux }

class UpdateAsset {
  const UpdateAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
    this.digest,
  });

  final String name;
  final String downloadUrl;
  final int size;
  final String? digest;

  String? get sha256Digest => normalizeSha256Digest(digest);
}

class UpdateInfo {
  const UpdateInfo({
    required this.tagName,
    required this.releaseUrl,
    required this.hasUpdate,
    this.assets = const <UpdateAsset>[],
    this.releaseNotes = '',
    this.buildNumber,
    this.iosMinimum,
    this.iosProblem,
  });

  final String tagName;
  final String releaseUrl;
  final bool hasUpdate;
  final List<UpdateAsset> assets;
  final String releaseNotes;
  final int? buildNumber;
  final String? iosMinimum;
  final String? iosProblem;

  // Keep artifact names and Android's versionName separate from the release ID.
  String get marketingTag => tagName.split('+').first;
  String get versionLabel =>
      buildNumber == null ? tagName : '$marketingTag+$buildNumber';
}

final stableTag = RegExp(r'^v(\d+\.\d+\.\d+)(?:\+([1-9]\d*))?$');

/// The first release keeps its historical tag. Rebuilds use a unique +N
/// tag. Both carry the full version in the generated release title.
int? releaseBuild(String tag, String? title) {
  final parsed = stableTag.firstMatch(tag);
  if (parsed == null) return null;
  final named = RegExp(
    r'^MiruShin v(\d+\.\d+\.\d+)\+([1-9]\d*)$',
  ).firstMatch(title ?? '');
  if (named != null &&
      (named[1] != parsed[1] || (parsed[2] != null && named[2] != parsed[2]))) {
    throw const FormatException('Conflicting release build');
  }
  final number = parsed[2] ?? named?[2];
  return number == null ? null : int.parse(number);
}

bool matchesReleaseAsset(String url, String tag, String name) {
  const root = 'https://github.com/emp0ry/MiruShin/releases/download';
  return url == '$root/$tag/$name' ||
      url == '$root/${Uri.encodeComponent(tag)}/$name';
}

/// Match the executing ABI. A missing split must never select a different ABI.
UpdateAsset? selectAndroidUpdateAsset(UpdateInfo update, String abi) {
  final tag = update.tagName;
  if (!const {'arm64-v8a', 'armeabi-v7a', 'x86_64'}.contains(abi) ||
      !update.hasUpdate ||
      !stableTag.hasMatch(tag)) {
    return null;
  }
  final prefix = 'MiruShin-android-${update.marketingTag}';
  final split = update.assets.any(
    (a) => a.name.startsWith('$prefix-') && a.name.endsWith('.apk'),
  );
  final name = split ? '$prefix-$abi.apk' : '$prefix.apk';
  final asset = update.assets.where((a) => a.name == name).singleOrNull;
  if (asset == null ||
      !matchesReleaseAsset(asset.downloadUrl, tag, name) ||
      asset.size <= 0 ||
      asset.size > 1024 * 1024 * 1024 ||
      asset.sha256Digest == null) {
    return null;
  }
  return asset;
}

UpdateAsset? selectDesktopUpdateAsset(
  List<UpdateAsset> assets,
  DesktopUpdatePlatform platform,
) {
  final List<UpdateAsset> candidates = assets
      .where((UpdateAsset asset) {
        final String name = asset.name.toLowerCase();
        return switch (platform) {
          DesktopUpdatePlatform.windows =>
            name.contains('windows') &&
                (name.endsWith('.exe') || name.endsWith('.msi')),
          DesktopUpdatePlatform.macos =>
            name.contains('macos') && name.endsWith('.dmg'),
          DesktopUpdatePlatform.linux =>
            name.contains('linux') && name.endsWith('.appimage'),
        };
      })
      .toList(growable: false);

  if (candidates.isEmpty) return null;
  if (platform == DesktopUpdatePlatform.windows) {
    for (final UpdateAsset asset in candidates) {
      final String name = asset.name.toLowerCase();
      if (name.contains('setup') && name.endsWith('.exe')) return asset;
    }
    for (final UpdateAsset asset in candidates) {
      if (asset.name.toLowerCase().endsWith('.msi')) return asset;
    }
  }
  return candidates.first;
}

bool isNewerVersion(String latest, String current) {
  final List<int>? latestParts = _numericVersionParts(latest);
  final List<int>? currentParts = _numericVersionParts(current);
  if (latestParts == null || currentParts == null) return false;

  final int length = latestParts.length > currentParts.length
      ? latestParts.length
      : currentParts.length;
  for (int index = 0; index < length; index++) {
    final int latestPart = index < latestParts.length ? latestParts[index] : 0;
    final int currentPart = index < currentParts.length
        ? currentParts[index]
        : 0;
    if (latestPart != currentPart) return latestPart > currentPart;
  }
  // Legacy releases without a build are comparable by marketing version only.
  final nextBuild = _buildNumber(latest);
  final installedBuild = _buildNumber(current);
  return nextBuild != null &&
      installedBuild != null &&
      nextBuild > installedBuild;
}

int? _buildNumber(String version) {
  final match = RegExp(
    r'^[vV]?\d+(?:\.\d+)*\+(\d+)$',
  ).firstMatch(version.trim());
  return match == null ? null : int.tryParse(match[1]!);
}

String? normalizeSha256Digest(String? digest) {
  if (digest == null) return null;
  final Match? match = RegExp(
    r'^sha256:([0-9a-f]{64})$',
    caseSensitive: false,
  ).firstMatch(digest.trim());
  return match?.group(1)?.toLowerCase();
}

List<int>? _numericVersionParts(String version) {
  String value = version.trim();
  if (value.toLowerCase().startsWith('v')) value = value.substring(1);
  value = value.split('+').first.split('-').first;
  if (value.isEmpty) return null;

  final List<int> parts = <int>[];
  for (final String part in value.split('.')) {
    final int? number = int.tryParse(part);
    if (number == null || number < 0) return null;
    parts.add(number);
  }
  return parts;
}
