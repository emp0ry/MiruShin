import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import 'app_log_file.dart';
import 'app_log_file_stub.dart' if (dart.library.io) 'app_log_file_io.dart';

enum AppLogLevel { info, warning, error }

class AppLogEntry {
  const AppLogEntry(this.time, this.level, this.message, [this.repeats = 1]);

  final DateTime time;
  final AppLogLevel level;
  final String message;

  /// How many times in a row the same message came.
  final int repeats;

  static final _line = RegExp(
    r'^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}) ([IWE]) (?:\(×(\d+)\) )?(.*)$',
  );

  String get clock => _stamp.substring(11, 19);
  String get _stamp =>
      time.toIso8601String().replaceFirst('T', ' ').padRight(23, '0');

  @override
  String toString() =>
      '${_stamp.substring(0, 23)} ${level.name[0].toUpperCase()} '
      '${repeats > 1 ? '(×$repeats) ' : ''}'
      '${message.replaceAll('\n', '\n    ')}';

  static List<AppLogEntry> parse(String text) {
    final entries = <AppLogEntry>[];
    for (final line in text.split('\n')) {
      final match = _line.firstMatch(line);
      if (match != null) {
        entries.add(
          AppLogEntry(
            DateTime.parse(match[1]!),
            AppLogLevel.values.firstWhere(
              (level) => level.name[0].toUpperCase() == match[2],
            ),
            match[4]!,
            int.tryParse(match[3] ?? '') ?? 1,
          ),
        );
      } else if (entries.isNotEmpty && line.trim().isNotEmpty) {
        final last = entries.removeLast();
        entries.add(
          AppLogEntry(
            last.time,
            last.level,
            '${last.message}\n${line.replaceFirst('    ', '')}',
            last.repeats,
          ),
        );
      }
    }
    return entries;
  }
}

/// The app log of this launch. A native copy also survives a crash until the
/// launch after it. Nothing leaves the device unless the user shares it.
class AppLog extends ChangeNotifier {
  AppLog({this.capacity = 1000, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  static final instance = AppLog();

  final int capacity;
  final DateTime Function() _now;
  final _entries = ListQueue<AppLogEntry>();
  AppLogFile? _file;
  bool _muted = false;

  List<AppLogEntry> get entries => List.unmodifiable(_entries);

  /// What the last launch left behind. Empty in a browser.
  List<AppLogEntry> previous = const [];

  static final _failure = RegExp(
    r'\b(error|exception)\b|fail|unavailable|crash|timed out|could not|unable',
    caseSensitive: false,
  );
  static final _private = <(RegExp, String)>[
    (RegExp(r'\b[a-zA-Z][\w+.-]*://\S+'), '[link]'),
    (RegExp(r'\bmagnet:\S+', caseSensitive: false), '[link]'),
    (RegExp(r'[\w.+-]+@[\w-]+\.[\w.-]+'), '[e-mail]'),
    (
      RegExp(
        r'''\b(bearer\s+|(?:[\w-]*(?:token|secret|password|cookie|api_?key|authorization)["']?\s*[=:]\s*["']?))[^\s&"',;}]{6,}''',
        caseSensitive: false,
      ),
      r'$1[hidden]',
    ),
    (RegExp(r'\b(?=\w*\d)[\w-]{32,}\b'), '[hidden]'),
    (RegExp(r'\b\d{1,3}(?:\.\d{1,3}){3}\b'), '[address]'),
    (RegExp(r'(?<=[/\\](?:Users|home)[/\\])[^/\\\s]+'), '[user]'),
  ];

  /// Hides links, keys, addresses and account names of the computer.
  static String clean(String text) {
    var result = text.trimRight();
    for (final (pattern, replacement) in _private) {
      result = result.replaceAllMapped(
        pattern,
        (match) => replacement.startsWith(r'$1')
            ? '${match[1]}${replacement.substring(2)}'
            : replacement,
      );
    }
    return result.length > 4000 ? '${result.substring(0, 4000)}…' : result;
  }

  // Texture sizes from the video package say nothing about a problem.
  static final _noise = RegExp(
    r'^(VideoOutput\.|NativeVideoController: |\{(id|rect|handle|wid): )',
  );

  /// Sends everything the app prints here as well.
  void capturePrints() {
    final print = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null && !_noise.hasMatch(message)) {
        add(message.replaceFirst('[DEBUG] ', ''));
      }
      print(message, wrapWidth: wrapWidth);
    };
  }

  void add(String message, {AppLogLevel? level}) {
    if (_muted || message.trim().isEmpty) return;
    final text = clean(message);
    var entry = AppLogEntry(
      _now(),
      level ??
          (_failure.hasMatch(text) ? AppLogLevel.warning : AppLogLevel.info),
      text,
    );
    final last = _entries.lastOrNull;
    if (last != null && last.message == text && last.level == entry.level) {
      _entries.removeLast();
      entry = AppLogEntry(entry.time, entry.level, text, last.repeats + 1);
    } else {
      _file?.append('$entry\n');
    }
    _entries.add(entry);
    while (_entries.length > capacity) {
      _entries.removeFirst();
    }
    notifyListeners();
  }

  void error(Object error, [StackTrace? stack]) {
    final frames = '${stack ?? ''}'
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .take(16);
    add(['$error', ...frames].join('\n'), level: AppLogLevel.error);
  }

  /// Runs a handler that prints an error which is already in the log.
  void muted(VoidCallback handler) {
    _muted = true;
    try {
      handler();
    } finally {
      _muted = false;
    }
  }

  /// Keeps a copy on the device and reads the one from the last launch.
  Future<void> openFile([AppLogFile? file]) async {
    try {
      final opened = file ?? await openAppLogFile();
      if (opened == null) return;
      previous = AppLogEntry.parse(opened.previous);
      opened.text = () => _entries.map((entry) => '$entry\n').join();
      opened.append(opened.text());
      _file = opened;
      notifyListeners();
    } on Object catch (error) {
      add('The app log could not be saved: ${error.runtimeType}');
    }
  }

  void clear() {
    _entries.clear();
    previous = const [];
    _file?.clear();
    notifyListeners();
  }
}
