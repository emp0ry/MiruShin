import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'download_integrity.dart';

const downloadedChapterFileName = 'pages.json';
const _maximumPageSize = 12 * 1024 * 1024;

String _pagePath(String directory, int index) =>
    p.join(directory, 'page-$index.img');

class DownloadedChapter {
  const DownloadedChapter(this.directory, this.sizes, this.rtl);

  final String directory;
  final List<int> sizes;
  final bool rtl;

  static Future<DownloadedChapter> open(String path) async {
    final file = File(path);
    if (await file.length() > 8192) {
      throw const FormatException('Invalid chapter index.');
    }
    final json = jsonDecode(await file.readAsString());
    if (json is! Map ||
        json['version'] != 1 ||
        json['sizes'] is! List ||
        json['rtl'] is! bool) {
      throw const FormatException('Invalid chapter index.');
    }
    final sizes = (json['sizes'] as List).cast<int>();
    if (sizes.isEmpty ||
        sizes.length > 500 ||
        sizes.any((size) => size <= 0 || size > _maximumPageSize)) {
      throw const FormatException('Invalid chapter page sizes.');
    }
    final directory = p.dirname(path);
    for (final (index, size) in sizes.indexed) {
      if (await File(_pagePath(directory, index)).length() != size) {
        throw const FormatException('A downloaded page is incomplete.');
      }
    }
    return DownloadedChapter(
      directory,
      List.unmodifiable(sizes),
      json['rtl'] as bool,
    );
  }

  Future<Uint8List> readPage(int index) async {
    final expected = sizes[index];
    final file = File(_pagePath(directory, index));
    if (await file.length() != expected) {
      throw const FormatException('A downloaded page is incomplete.');
    }
    final bytes = await file.readAsBytes();
    if (bytes.length != expected) {
      throw const FormatException('A downloaded page is incomplete.');
    }
    return bytes;
  }

  static Future<void> save({
    required String directory,
    required int pageCount,
    required bool rtl,
    required Future<Uint8List> Function(int) loadPage,
    required void Function() checkCancelled,
    required void Function(int done, int bytes) onProgress,
  }) async {
    if (pageCount <= 0 || pageCount > 500) {
      throw const FormatException('Invalid chapter page count.');
    }
    final indexFile = File(p.join(directory, downloadedChapterFileName));
    if (await indexFile.exists()) {
      try {
        await open(indexFile.path);
        return;
      } on Object {
        await indexFile.delete();
      }
    }
    final sizes = <int>[];
    var byteCount = 0;
    for (var index = 0; index < pageCount; index++) {
      checkCancelled();
      final bytes = await loadPage(index);
      checkCancelled();
      if (bytes.isEmpty ||
          bytes.length > _maximumPageSize ||
          byteCount + bytes.length > 512 * 1024 * 1024) {
        throw const FormatException('The chapter exceeds the download limit.');
      }
      await writeDownloadFileAtomically(
        File(_pagePath(directory, index)),
        bytes,
      );
      sizes.add(bytes.length);
      byteCount += bytes.length;
      onProgress(sizes.length, byteCount);
    }
    checkCancelled();
    await writeDownloadFileAtomically(
      indexFile,
      utf8.encode(jsonEncode({'version': 1, 'rtl': rtl, 'sizes': sizes})),
    );
  }
}
