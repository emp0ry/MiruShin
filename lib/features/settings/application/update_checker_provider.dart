import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/content/distribution_profile.dart';
import '../../../core/platform/private_qa.dart';
import '../domain/ios_update_models.dart';
import '../domain/update_models.dart';
import 'android_updates.dart';
import 'ios_updates.dart';

export '../domain/update_models.dart' show UpdateInfo;

// The website and installed PWA update independently of GitHub releases.
// Play builds must not offer an APK from another distribution channel.
const bool supportsNativeUpdates =
    !kIsWeb &&
    !PrivateQa.isolated &&
    DistributionProfile.current != DistributionProfile.googlePlay &&
    DistributionProfile.current != DistributionProfile.appleAppStore &&
    DistributionProfile.current != DistributionProfile.iosNotarized;

final updateCheckerProvider = FutureProvider<UpdateInfo?>((ref) async {
  if (!supportsNativeUpdates) return null;
  try {
    final ios = ref.watch(iosUpdateInstallerProvider);
    if (ios != null && !ios.independent) return null;
    // Read once per check. Returning from a share sheet only refreshes handler
    // availability, not the GitHub request or an in-flight download.
    final detection = ios == null
        ? null
        : await ref.read(iosDetectionProvider.future);
    if (!ref.mounted || detection?.managed == true) return null;
    final Response<dynamic> response =
        await Dio(
          BaseOptions(connectTimeout: const Duration(seconds: 10)),
        ).get<dynamic>(
          'https://api.github.com/repos/emp0ry/MiruShin/releases/latest',
          options: Options(
            headers: <String, String>{'Accept': 'application/vnd.github+json'},
            sendTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 10),
          ),
        );
    final Map<String, dynamic> data = response.data as Map<String, dynamic>;
    if (detection != null) {
      return await iosRelease(
        release: data,
        current: AppConstants.appVersion,
        os: detection.os,
        readSource: () async => (await Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 8),
            receiveTimeout: const Duration(seconds: 8),
          ),
        ).get<dynamic>(iosSourceUrl)).data,
      );
    }
    final String tagName = (data['tag_name'] as String? ?? '').trim();
    final String htmlUrl =
        (data['html_url'] as String?)?.trim() ??
        AppConstants.githubLatestReleaseUrl;
    final String releaseNotes = (data['body'] as String? ?? '').trim();
    final List<UpdateAsset> assets =
        (data['assets'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<Map<String, dynamic>>()
            .map(_parseAsset)
            .whereType<UpdateAsset>()
            .toList(growable: false);

    if (tagName.isEmpty ||
        data['draft'] == true ||
        data['prerelease'] == true) {
      return null;
    }

    final build = releaseBuild(tagName, data['name'] as String?);
    final latest = build == null
        ? tagName
        : '${tagName.split('+').first}+$build';
    final hasUpdate = isNewerVersion(latest, AppConstants.appVersion);
    if (!ref.mounted) return null;
    final android = ref.read(androidUpdateInstallerProvider);
    if (!hasUpdate && android != null) {
      // Android might still be reading the file when it returns control
      // to Flutter. Only clear it once we're running the updated app.
      await android.clearCache().catchError((Object _) {});
    }
    return UpdateInfo(
      tagName: tagName,
      buildNumber: build,
      releaseUrl: android == null
          ? htmlUrl
          : AppConstants.githubLatestReleaseUrl,
      hasUpdate: hasUpdate,
      assets: assets,
      releaseNotes: releaseNotes,
    );
  } catch (_) {
    return null;
  }
});

UpdateAsset? _parseAsset(Map<String, dynamic> data) {
  final String name = (data['name'] as String? ?? '').trim();
  final String downloadUrl = (data['browser_download_url'] as String? ?? '')
      .trim();
  final Uri? uri = Uri.tryParse(downloadUrl);
  if (name.isEmpty || uri == null || uri.scheme != 'https') return null;

  return UpdateAsset(
    name: name,
    downloadUrl: downloadUrl,
    size: (data['size'] as num?)?.toInt() ?? 0,
    digest: (data['digest'] as String?)?.trim(),
  );
}
