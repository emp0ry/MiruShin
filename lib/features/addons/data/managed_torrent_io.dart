import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../protocol/addon_urls.dart';
import '../protocol/torrent_source.dart';

class ManagedTorrentEngine {
  Process? _process;
  Future<TorrentCompanion?>? _starting;
  bool _closing = false;
  Future<void>? _closed;

  static String? get _directory {
    if (!torrentBuildIncluded) return null;
    final executable = p.dirname(Platform.resolvedExecutable);
    if (Platform.isMacOS) {
      return p.normalize(
        p.join(executable, '..', 'Resources', 'TorrentEngine'),
      );
    }
    if (Platform.isLinux || Platform.isWindows) {
      return p.join(executable, 'data', 'torrent-engine');
    }
    return null;
  }

  static String? get _nodeName => switch (Abi.current()) {
    Abi.macosArm64 => 'node-arm64',
    Abi.macosX64 => 'node-x64',
    Abi.linuxX64 => 'node',
    Abi.windowsX64 => 'node.exe',
    _ => null,
  };

  bool get available {
    final directory = _directory;
    final node = _nodeName;
    return directory != null &&
        node != null &&
        File(p.join(directory, node)).existsSync() &&
        File(p.join(directory, 'companion.mjs')).existsSync();
  }

  Future<TorrentCompanion?> start() async {
    if (!available || _closing) return null;
    return _starting ??= _start();
  }

  Future<TorrentCompanion?> _start() async {
    Process? child;
    try {
      final directory = _directory!;
      child = await Process.start(
        p.join(directory, _nodeName!),
        [p.join(directory, 'companion.mjs'), '--managed'],
        workingDirectory: directory,
        // Keep Node module loaders and configuration from the parent out of
        // the child. Windows needs SystemRoot for its standard libraries.
        includeParentEnvironment: false,
        environment: {
          if (Platform.isWindows && Platform.environment['SystemRoot'] != null)
            'SystemRoot': Platform.environment['SystemRoot']!,
          if (Platform.isWindows && Platform.environment['TEMP'] != null)
            'TEMP': Platform.environment['TEMP']!,
        },
      );
      _process = child;
      if (_closing) {
        await _stop(child);
        return null;
      }
      unawaited(child.stderr.drain<void>());
      final endpoint = Completer<String>();
      final stdout = child.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              if (!endpoint.isCompleted &&
                  line.startsWith('http://127.0.0.1:')) {
                endpoint.complete(line);
              }
            },
            onError: (Object error, StackTrace stack) {
              if (!endpoint.isCompleted) endpoint.completeError(error, stack);
            },
            onDone: () {
              if (!endpoint.isCompleted) endpoint.complete('');
            },
          );
      unawaited(
        child.exitCode.then((_) async {
          await stdout.cancel();
          if (identical(_process, child)) {
            _process = null;
            _starting = null;
          }
        }),
      );
      final url = await endpoint.future.timeout(const Duration(seconds: 8));
      return _closing ? null : TorrentCompanion(url, managed: true);
    } on Object {
      if (child != null) await _stop(child);
      if (_closing) return null;
      throw const AddonException('Could not start the bundled torrent engine.');
    } finally {
      if (child == null) _starting = null;
    }
  }

  static Future<void> _stop(Process process) async {
    try {
      await (() async {
        await process.stdin.close();
        await process.exitCode;
      })().timeout(const Duration(milliseconds: 2500));
    } on Object {
      process.kill(ProcessSignal.sigkill);
    }
  }

  Future<void> close() => _closed ??= _close();

  Future<void> _close() async {
    _closing = true;
    if (_process case final Process process) {
      await _stop(process);
    } else if (_starting case final Future<TorrentCompanion?> starting) {
      // An in-flight Process.start checks _closing as soon as it gets a PID.
      try {
        await starting.timeout(const Duration(milliseconds: 2500));
      } on Object {
        // stdin is also closed by the OS when MiruShin exits.
      }
    }
  }
}
