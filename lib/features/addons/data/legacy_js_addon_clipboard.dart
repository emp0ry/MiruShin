import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:super_clipboard/super_clipboard.dart';

import '../domain/legacy_js_models.dart';

class LegacyJsAddonClipboardFile {
  const LegacyJsAddonClipboardFile({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

class LegacyJsLocalAddonFiles {
  const LegacyJsLocalAddonFiles({required this.manifest, required this.script});

  final LegacyJsAddonClipboardFile manifest;
  final LegacyJsAddonClipboardFile script;

  factory LegacyJsLocalAddonFiles.fromFiles(
    List<LegacyJsAddonClipboardFile> files,
  ) {
    if (files.length != 2) {
      throw const LegacyJsAddonException(
        'Clipboard must contain exactly one .json file and one .js file.',
      );
    }
    LegacyJsAddonClipboardFile? manifest;
    LegacyJsAddonClipboardFile? script;
    for (final LegacyJsAddonClipboardFile file in files) {
      switch (p.extension(file.name).toLowerCase()) {
        case '.json':
          if (manifest != null) {
            throw const LegacyJsAddonException(
              'Clipboard must contain exactly one .json file and one .js file.',
            );
          }
          manifest = file;
        case '.js':
          if (script != null) {
            throw const LegacyJsAddonException(
              'Clipboard must contain exactly one .json file and one .js file.',
            );
          }
          script = file;
        default:
          throw const LegacyJsAddonException(
            'Clipboard must contain exactly one .json file and one .js file.',
          );
      }
    }
    if (manifest == null || script == null) {
      throw const LegacyJsAddonException(
        'Clipboard must contain exactly one .json file and one .js file.',
      );
    }
    return LegacyJsLocalAddonFiles(manifest: manifest, script: script);
  }
}

class LegacyJsAddonClipboardContent {
  const LegacyJsAddonClipboardContent({this.localFiles, this.text = ''});

  final LegacyJsLocalAddonFiles? localFiles;
  final String text;
}

class LegacyJsAddonClipboardReader {
  const LegacyJsAddonClipboardReader();

  static const int _maximumFileBytes = kIsWeb ? 512 * 1024 : 16 * 1024 * 1024;

  Future<LegacyJsAddonClipboardContent> readSystemClipboard() async {
    final SystemClipboard? clipboard = SystemClipboard.instance;
    if (clipboard != null) {
      try {
        return await read(await clipboard.read());
      } on LegacyJsAddonException {
        rethrow;
      } on Object {
        // Fall through to Flutter's text-only clipboard on unsupported or
        // restricted platforms.
      }
    }
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    return LegacyJsAddonClipboardContent(text: data?.text ?? '');
  }

  Future<LegacyJsAddonClipboardContent> read(ClipboardReader reader) async {
    final List<_NamedClipboardReader> namedReaders = <_NamedClipboardReader>[];
    for (final ClipboardDataReader item in reader.items) {
      final String name = (await item.getSuggestedName())?.trim() ?? '';
      if (name.isNotEmpty) {
        namedReaders.add(_NamedClipboardReader(item: item, name: name));
      }
    }
    if (namedReaders.isNotEmpty) {
      if (namedReaders.length != 2) {
        throw const LegacyJsAddonException(
          'Clipboard must contain exactly one .json file and one .js file.',
        );
      }
      final List<LegacyJsAddonClipboardFile> files =
          <LegacyJsAddonClipboardFile>[];
      for (final _NamedClipboardReader named in namedReaders) {
        final String extension = p.extension(named.name).toLowerCase();
        if (extension != '.json' && extension != '.js') {
          throw const LegacyJsAddonException(
            'Clipboard must contain exactly one .json file and one .js file.',
          );
        }
        files.add(await _readFile(named));
      }
      return LegacyJsAddonClipboardContent(
        localFiles: LegacyJsLocalAddonFiles.fromFiles(files),
      );
    }
    return LegacyJsAddonClipboardContent(
      text: await reader.readValue(Formats.plainText) ?? '',
    );
  }

  Future<LegacyJsAddonClipboardFile> _readFile(
    _NamedClipboardReader named,
  ) async {
    final Completer<LegacyJsAddonClipboardFile> completer =
        Completer<LegacyJsAddonClipboardFile>();
    final ReadProgress? progress = named.item.getFile(
      null,
      (DataReaderFile file) async {
        try {
          final int? size = file.fileSize;
          if (size != null && size > _maximumFileBytes) {
            throw const LegacyJsAddonException(
              'Clipboard addon file is too large.',
            );
          }
          final Uint8List bytes = await file.readAll();
          if (bytes.length > _maximumFileBytes) {
            throw const LegacyJsAddonException(
              'Clipboard addon file is too large.',
            );
          }
          if (!completer.isCompleted) {
            completer.complete(
              LegacyJsAddonClipboardFile(
                name: file.fileName?.trim().isNotEmpty == true
                    ? file.fileName!.trim()
                    : named.name,
                bytes: bytes,
              ),
            );
          }
        } on Object catch (error, stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        }
      },
      onError: (Object error) {
        if (!completer.isCompleted) {
          completer.completeError(error);
        }
      },
    );
    if (progress == null && !completer.isCompleted) {
      completer.completeError(
        LegacyJsAddonException(
          'Could not read ${named.name} from the clipboard.',
        ),
      );
    }
    return completer.future;
  }
}

class _NamedClipboardReader {
  const _NamedClipboardReader({required this.item, required this.name});

  final ClipboardDataReader item;
  final String name;
}
