import 'dart:convert';

import 'package:file_selector/file_selector.dart';

/// Only the labelled values in the setup text are credentials. The rest may
/// include a title, installation instructions and unrelated URLs.
class WorkerPairingFile {
  const WorkerPairingFile._(this.address, this.key);

  final String address;
  final String key;

  static Future<WorkerPairingFile> read(
    XFile file, {
    required bool sora,
  }) async {
    const limit = 16 * 1024;
    if (await file.length() > limit) throw const FormatException();
    final bytes = await file.readAsBytes();
    if (bytes.length > limit) throw const FormatException();
    final lines = const LineSplitter()
        .convert(utf8.decode(bytes))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();

    String field(String label) {
      final matches = lines.indexed.where(
        (entry) => entry.$2.toLowerCase() == label,
      );
      if (matches.length != 1 || matches.first.$1 + 1 >= lines.length) {
        throw const FormatException();
      }
      return lines[matches.first.$1 + 1];
    }

    final address = field('worker address');
    final key = field('pairing key');
    final uri = Uri.tryParse(address);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        RegExp(r'[\s\\@]').hasMatch(address) ||
        (sora && uri.path.isNotEmpty && uri.path != '/') ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(key) ||
        lines.first.toLowerCase().contains(
          sora ? 'watch with friends' : 'sora web',
        )) {
      throw const FormatException();
    }
    return WorkerPairingFile._(address, key);
  }
}
