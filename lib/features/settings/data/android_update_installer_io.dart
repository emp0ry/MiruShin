import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../domain/update_models.dart';
import 'android_update_installer.dart';

// A 64-bit CPU may run a 32-bit Android TV system. Use the running VM's
// ABI, which also keeps updates on the installed APK's versionCode track.
String? androidApkAbi(Abi abi) => switch (abi) {
  Abi.androidArm64 => 'arm64-v8a',
  Abi.androidArm => 'armeabi-v7a',
  Abi.androidX64 => 'x86_64',
  _ => null,
};

AndroidUpdateInstaller? createAndroidUpdateInstaller() {
  final abi = androidApkAbi(Abi.current());
  return abi == null ? null : ApkInstaller(abi: abi);
}

class ApkInstaller implements AndroidUpdateInstaller {
  ApkInstaller({
    required this.abi,
    Dio? dio,
    this.cacheRoot = getTemporaryDirectory,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 20),
               receiveTimeout: const Duration(seconds: 60),
             ),
           );

  static const _channel = MethodChannel('mirushin/android_update');
  @override
  final String abi;
  final Dio _dio;
  final Future<Directory> Function() cacheRoot;

  Future<Directory> _directory() async =>
      Directory('${(await cacheRoot()).path}/mirushin-updates');

  @override
  Future<void> clearCache() async {
    final directory = await _directory();
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  @override
  Future<void> prepare(
    UpdateAsset asset,
    CancelToken cancel,
    ProgressCallback progress,
  ) async {
    final digest = asset.sha256Digest!;
    final directory = await _directory();
    final apk = File('${directory.path}/$digest.apk');
    // Only a complete, verified download is ever renamed to .apk. Android
    // revalidates it, including the signer, before opening the installer.
    if (await apk.exists() && await apk.length() == asset.size) return;
    await clearCache();
    await directory.create(recursive: true);
    final partial = File('${apk.path}.part');
    try {
      var lastPercent = -1;
      await _dio.download(
        asset.downloadUrl,
        partial.path,
        cancelToken: cancel,
        options: Options(
          headers: const {'Accept': 'application/octet-stream'},
          receiveDataWhenStatusError: false,
        ),
        onReceiveProgress: (received, _) {
          if (received > asset.size) {
            throw const FormatException('Invalid APK size');
          }
          final percent = received * 100 ~/ asset.size;
          if (percent != lastPercent) {
            lastPercent = percent;
            progress(received, asset.size);
          }
        },
      );
      if (cancel.isCancelled) return;
      if (await partial.length() != asset.size) {
        throw const FormatException('Invalid APK size');
      }
      // Send just the path. A closure here can capture the progress callback
      // and its CancelToken, which cannot cross an isolate boundary.
      if (await compute(_sha256, partial.path) != digest) {
        throw const FormatException('Invalid APK digest');
      }
      if (!cancel.isCancelled) await partial.rename(apk.path);
    } finally {
      if (await partial.exists()) await partial.delete();
    }
  }

  static Future<String> _sha256(String path) async =>
      (await sha256.bind(File(path).openRead()).first).toString();

  @override
  Future<void> install(UpdateAsset asset, String version) async {
    try {
      await _channel.invokeMethod<void>('install', {
        'sha256': asset.sha256Digest!,
        'version': version,
      });
    } on PlatformException catch (e) {
      if (e.code == 'invalid_apk') await clearCache();
      rethrow;
    }
  }
}
