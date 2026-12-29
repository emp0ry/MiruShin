import 'package:dio/dio.dart';

import '../domain/update_models.dart';

/// Browsers never load the file system or the Android installer channel.
AndroidUpdateInstaller? createAndroidUpdateInstaller() => null;

abstract interface class AndroidUpdateInstaller {
  String get abi;

  Future<void> prepare(
    UpdateAsset asset,
    CancelToken cancel,
    ProgressCallback progress,
  );

  Future<void> install(UpdateAsset asset, String version);
  Future<void> clearCache();
}
