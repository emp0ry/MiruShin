import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/utils/serial_async_executor.dart';
import '../domain/download_identity.dart';
import '../domain/download_models.dart';
import 'download_integrity.dart';

/// Persists the downloads registry and resolves on-disk paths.
///
/// Layout under `{applicationSupport}/downloads`:
/// ```
/// registry.json
/// {mediaId}/{addonId}/S{season}E{ep}/{streamVariant}/
///     video.mp4 | index.m3u8 (+ seg_*.ts, key.bin)
///     sub_{lang}.{ext}
/// ```
/// The registry stores paths **relative** to the root so they survive the
/// sandbox container path changing between launches.
class DownloadStore {
  static const String _registryFile = 'registry.json';
  final SerialAsyncExecutor _registry = SerialAsyncExecutor();

  Future<Directory> root() async {
    final Directory support = await getApplicationSupportDirectory();
    final Directory dir = Directory(p.join(support.path, 'downloads'));
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<String> rootPath() async => (await root()).path;

  /// Absolute path to an episode's video file.
  String videoPath(String rootPath, DownloadedEpisode episode) =>
      p.join(rootPath, episode.relDir, episode.videoFileName);

  /// Relative directory for a new episode download.
  String relDirFor({
    required String mediaId,
    required String addonId,
    required int seasonNumber,
    required double episodeNumber,
    DownloadStreamPreference streamPreference = DownloadStreamPreference.empty,
  }) {
    final String epToken =
        (episodeNumber == episodeNumber.roundToDouble()
                ? episodeNumber.round().toString()
                : episodeNumber.toString())
            .replaceAll('.', '_');
    return p.join(
      sanitizeForPath(mediaId),
      sanitizeForPath(addonId),
      'S${seasonNumber}E$epToken',
      downloadStreamVariantPathToken(streamPreference),
    );
  }

  bool hasPlayableFile(String rootPath, DownloadedEpisode episode) {
    return File(videoPath(rootPath, episode)).existsSync();
  }

  Future<Directory> ensureEpisodeDir(
    String rootPath,
    DownloadedEpisode episode,
  ) async {
    final Directory dir = Directory(p.join(rootPath, episode.relDir));
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<List<DownloadedEpisode>> load() => _registry.run(() async {
    final dir = await root();
    for (final name in [_registryFile, '$_registryFile.previous']) {
      try {
        final file = File(p.join(dir.path, name));
        if (!await file.exists()) continue;
        return _decodeRegistry(await file.readAsString());
      } on Object catch (error) {
        debugPrint('Download registry could not be read: $error');
      }
    }
    return <DownloadedEpisode>[];
  });

  List<DownloadedEpisode> _decodeRegistry(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      throw const FormatException('Invalid download registry.');
    }
    return decoded
        .cast<Map<String, dynamic>>()
        .map(DownloadedEpisode.fromJson)
        .where((episode) => episode.id.isNotEmpty)
        .toList(growable: false);
  }

  Future<void> save(List<DownloadedEpisode> episodes) =>
      _registry.run(() async {
        final dir = await root();
        final file = File(p.join(dir.path, _registryFile));
        if (await file.exists()) {
          final current = await file.readAsString();
          var valid = true;
          try {
            _decodeRegistry(current);
          } on Object {
            valid = false;
          }
          if (valid) {
            await writeDownloadFileAtomically(
              File('${file.path}.previous'),
              utf8.encode(current),
            );
          }
        }
        await writeDownloadFileAtomically(
          file,
          utf8.encode(
            jsonEncode(episodes.map((episode) => episode.toJson()).toList()),
          ),
        );
      });

  /// Removes the on-disk files for an episode (its whole directory).
  Future<void> deleteEpisodeFiles(DownloadedEpisode episode) async {
    try {
      final String rootPath = await this.rootPath();
      final Directory dir = Directory(p.join(rootPath, episode.relDir));
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
      // Best effort: prune now-empty addon/media parent directories.
      await _pruneEmptyParents(rootPath, dir.parent);
    } catch (error) {
      debugPrint('DownloadStore.deleteEpisodeFiles failed: $error');
    }
  }

  Future<void> _pruneEmptyParents(String rootPath, Directory dir) async {
    Directory current = dir;
    while (p.isWithin(rootPath, current.path)) {
      if (!current.existsSync()) {
        current = current.parent;
        continue;
      }
      final bool empty = current.listSync().isEmpty;
      if (!empty) break;
      final Directory parent = current.parent;
      await current.delete();
      current = parent;
    }
  }

  /// Total bytes used by all downloads on disk.
  Future<int> totalSizeBytes() async {
    try {
      final Directory dir = await root();
      int total = 0;
      await for (final FileSystemEntity entity in dir.list(recursive: true)) {
        if (entity is File) {
          total += await entity.length();
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  Future<void> deleteAll() => _registry.run(() async {
    try {
      final Directory dir = await root();
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
      await dir.create(recursive: true);
    } catch (error) {
      debugPrint('DownloadStore.deleteAll failed: $error');
    }
  });
}
