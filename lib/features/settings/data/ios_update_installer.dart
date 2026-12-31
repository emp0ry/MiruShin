import 'dart:ui' show Rect;

import 'package:dio/dio.dart';

import '../domain/ios_update_models.dart';
import '../domain/update_models.dart';

IosUpdateInstaller? createIosUpdateInstaller() => null;

abstract interface class IosUpdateInstaller {
  bool get independent;
  Future<IosDetection> detect();
  Future<bool> open(Uri uri);
  Future<({String path, int build})> prepare(
    UpdateInfo info,
    CancelToken cancel,
    ProgressCallback progress,
  );
  Future<bool> share(String path, Rect origin);
  Future<void> clearCache();
}
