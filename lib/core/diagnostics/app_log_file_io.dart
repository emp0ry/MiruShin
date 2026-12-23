import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app_log_file.dart';

String get appLogSystem =>
    '${Platform.operatingSystem} · ${Platform.operatingSystemVersion}';

Future<AppLogFile?> openAppLogFile([Directory? directory]) async {
  final folder =
      directory ??
      Directory(p.join((await getApplicationSupportDirectory()).path, 'log'));
  await folder.create(recursive: true);
  final current = File(p.join(folder.path, 'current.log'));
  final last = File(p.join(folder.path, 'previous.log'));
  if (await current.exists()) await current.rename(last.path);
  return _AppLogFile(
    current,
    last,
    await last.exists() ? await last.readAsString() : '',
  );
}

class _AppLogFile extends AppLogFile {
  _AppLogFile(this._current, this._last, this.previous);

  static const _limit = 512 * 1024;
  final File _current;
  final File _last;
  @override
  final String previous;
  int _written = 0;

  /// Writes at once, so that the last line before a crash is not lost.
  @override
  void append(String value) {
    try {
      _written += value.length;
      if (_written > _limit) {
        final all = text();
        _written = all.length;
        _current.writeAsStringSync(all);
      } else {
        _current.writeAsStringSync(value, mode: FileMode.append);
      }
    } on FileSystemException {
      // A full or read-only disk must not disturb the app.
    }
  }

  @override
  void clear() {
    _written = 0;
    for (final file in [_current, _last]) {
      try {
        if (file.existsSync()) file.deleteSync();
      } on FileSystemException {
        // The next launch replaces the file.
      }
    }
  }
}
