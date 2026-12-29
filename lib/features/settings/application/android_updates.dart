import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/content/distribution_profile.dart';
import '../../../core/platform/private_qa.dart';
import '../data/android_update_installer.dart';
import '../data/android_update_installer.dart'
    if (dart.library.io) '../data/android_update_installer_io.dart'
    as platform;

final androidUpdateInstallerProvider = Provider<AndroidUpdateInstaller?>((ref) {
  if (PrivateQa.isolated ||
      DistributionProfile.current != DistributionProfile.androidIndependent) {
    return null;
  }
  return platform.createAndroidUpdateInstaller();
});

final updateNetworkProvider =
    StreamProvider.autoDispose<List<ConnectivityResult>>(
      (ref) => Connectivity().onConnectivityChanged,
    );

final canAutoDownloadProvider = Provider.autoDispose<bool>((ref) {
  final network = ref.watch(updateNetworkProvider);
  // The release check already reached GitHub. If network detection fails,
  // let the download try, and pause only on a reported disconnection.
  return network.hasError ||
      (network.value?.any((type) => type != ConnectivityResult.none) ?? false);
});
