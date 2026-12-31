import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/content/distribution_profile.dart';
import '../../../core/platform/private_qa.dart';
import '../domain/ios_update_models.dart';
import '../domain/update_models.dart';
import 'ios_update_installer.dart';

IosUpdateInstaller? createIosUpdateInstaller() {
  if (!Platform.isIOS || PrivateQa.isolated) return null;
  return IpaInstaller(
    independent:
        DistributionProfile.current == DistributionProfile.iosIndependent,
  );
}

class IpaInstaller implements IosUpdateInstaller {
  IpaInstaller({
    required this.independent,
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

  static const _channel = MethodChannel('mirushin/ios_update');
  @override
  final bool independent;
  final Dio _dio;
  final Future<Directory> Function() cacheRoot;

  @override
  Future<IosDetection> detect() async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'detect',
      independent,
    );
    if (result == null) throw const FormatException();
    return IosDetection(
      os: result['os'] as String,
      distributor: result['distributor'] as String,
      evidence: (result['evidence'] as List).whereType<String>().toSet(),
      available: (result['available'] as List).whereType<String>().toSet(),
    );
  }

  @override
  Future<bool> open(Uri uri) async =>
      independent && await launchUrl(uri, mode: LaunchMode.externalApplication);

  Future<Directory> _directory() async =>
      Directory('${(await cacheRoot()).path}/mirushin-ipa-updates');

  @override
  Future<void> clearCache() async {
    final dir = await _directory();
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  @override
  Future<({String path, int build})> prepare(
    UpdateInfo info,
    CancelToken cancel,
    ProgressCallback progress,
  ) async {
    final asset = selectIosUpdateAsset(info);
    if (!independent || asset == null) throw const FormatException();
    final dir = await _directory();
    // The only exportable file is renamed after both digest and plist checks.
    // Keep it available after handoff until a later transfer or confirmed update.
    await clearCache();
    await dir.create(recursive: true);
    final partial = File('${dir.path}/download.part');
    try {
      await _dio.download(
        asset.downloadUrl,
        partial.path,
        cancelToken: cancel,
        options: Options(receiveDataWhenStatusError: false, maxRedirects: 4),
        onReceiveProgress: (received, _) {
          if (received > asset.size) {
            cancel.cancel('oversize');
            return;
          }
          progress(received, asset.size);
        },
      );
      if (cancel.isCancelled) throw cancel.cancelError!;
      if (await partial.length() != asset.size) throw const FormatException();
      final plists = await compute(readIosPackage, (
        path: partial.path,
        digest: asset.sha256Digest!,
      ));
      if (cancel.isCancelled) throw cancel.cancelError!;
      final build = await _channel.invokeMethod<int>('validate', {
        ...plists,
        'version': info.marketingTag.substring(1),
        'build': info.buildNumber,
        'minimum': info.iosMinimum,
      });
      if (build == null ||
          build < 1 ||
          info.buildNumber != null && build != info.buildNumber) {
        throw const FormatException();
      }
      if (cancel.isCancelled) throw cancel.cancelError!;
      final saved = await partial.rename('${dir.path}/${asset.name}');
      return (path: saved.path, build: build);
    } finally {
      if (await partial.exists()) await partial.delete();
    }
  }

  @override
  Future<bool> share(String path, Rect origin) async {
    if (!independent) return false;
    final result = await SharePlus.instance.share(
      ShareParams(
        files: [XFile(path, mimeType: 'application/octet-stream')],
        sharePositionOrigin: origin,
      ),
    );
    return result.status == ShareResultStatus.success;
  }
}

/// Read only the two bounded property lists. Never unpack an application into
/// the running sandbox, load its executable, or trust a path from the archive.
Future<Map<String, Uint8List>> readIosPackage(
  ({String path, String digest}) request,
) async {
  final actual = await sha256.bind(File(request.path).openRead()).first;
  if (actual.toString() != request.digest) throw const FormatException();
  final input = InputFileStream(request.path);
  try {
    const app = 'Payload/Runner.app/';
    const widget = '${app}PlugIns/MiruShinWidgets.appex/';
    final zip = ZipDirectory()..read(input);
    final plists = <String, Uint8List>{};
    for (final header in zip.fileHeaders) {
      final name = header.filename;
      if (name.startsWith('Payload/') &&
              name != 'Payload/' &&
              !name.startsWith(app) ||
          name.contains('../') ||
          name.startsWith('/') ||
          name.contains('\\') ||
          name.startsWith('${app}PlugIns/') &&
              name != '${app}PlugIns/' &&
              !name.startsWith(widget)) {
        throw const FormatException();
      }
      final key = switch (name) {
        '${app}Info.plist' => 'app',
        '${widget}Info.plist' => 'widget',
        _ => null,
      };
      if (key == null) continue;
      final file = header.file;
      if (plists.containsKey(key) ||
          file == null ||
          file.filename != name ||
          header.uncompressedSize > 256 * 1024 ||
          header.compressedSize > 256 * 1024 ||
          header.generalPurposeBitFlag.isOdd ||
          file.flags.isOdd ||
          (header.externalFileAttributes >> 16 & 0xf000) == 0xa000 ||
          !const {0, 8}.contains(header.compressionMethod)) {
        throw const FormatException();
      }
      final bytes = file.getStream().toUint8List();
      if (bytes.isEmpty ||
          bytes.length != header.uncompressedSize ||
          getCrc32(bytes) != header.crc32) {
        throw const FormatException();
      }
      plists[key] = bytes;
    }
    if (plists.length != 2) throw const FormatException();
    return plists;
  } finally {
    await input.close();
  }
}
