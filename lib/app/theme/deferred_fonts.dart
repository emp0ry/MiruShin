import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'app_fonts.dart';

/// Fonts that the web build loads after the page has opened.
///
/// Flutter downloads every font in the manifest before the first frame. The
/// release step `tool/web_fonts.py` keeps only the primary face there and lists
/// the others in [manifest]. Without that file, as in a development build, all
/// fonts are already in the regular manifest and there is nothing to do.
class DeferredFonts {
  DeferredFonts({
    AssetBundle? bundle,
    Future<void> Function(String family, List<ByteData> files)? register,
    this.retryDelays = const [
      Duration(seconds: 2),
      Duration(seconds: 10),
      Duration(seconds: 30),
    ],
  }) : _bundle = bundle ?? rootBundle,
       _register = register ?? _registerFont;

  static const manifest = 'DeferredFonts.json';
  static final DeferredFonts instance = DeferredFonts();

  final AssetBundle _bundle;
  final Future<void> Function(String family, List<ByteData> files) _register;
  final List<Duration> retryDelays;

  final Map<String, List<String>> _regional = {};
  final Map<String, List<String>> _waiting = {};
  final Set<String> _wanted = {};
  final Map<String, Completer<void>> _done = {};
  bool _open = false;
  Future<void>? _running;

  /// Loads the common faces one after another. With [japanese] the returned
  /// future completes once the Japanese interface can be drawn.
  Future<void> start({bool japanese = false}) async {
    final Map<String, dynamic> lists;
    try {
      lists =
          jsonDecode(
                await _retry(() => _bundle.loadString(manifest, cache: false)),
              )
              as Map<String, dynamic>;
    } on Object {
      return;
    }
    void read(String name, Map<String, List<String>> into) {
      for (final family in lists[name] as List) {
        into[family['family'] as String] = [
          for (final font in family['fonts'] as List) font['asset'] as String,
        ];
      }
    }

    final common = <String, List<String>>{};
    read('common', common);
    read('regional', _regional);
    if (japanese) {
      final face = common.remove(AppFonts.rounded);
      if (face != null) _waiting[AppFonts.rounded] = face;
    }
    _waiting.addAll(common);
    _open = true;
    final ready = japanese && _waiting.containsKey(AppFonts.rounded)
        ? (_done[AppFonts.rounded] = Completer<void>()).future
        : null;
    want(const []);
    if (ready != null) await ready;
  }

  /// Asks for regional faces when a title in that language appears.
  void want(Iterable<String> families) {
    _wanted.addAll(families);
    if (!_open) return;
    for (final family in _wanted) {
      final files = _regional.remove(family);
      if (files != null) _waiting[family] = files;
    }
    _wanted.clear();
    if (_waiting.isNotEmpty) _running ??= _run();
  }

  /// Completes when nothing is left to load.
  Future<void> get idle async {
    while (_running != null) {
      await _running;
    }
  }

  Future<void> _run() async {
    while (_waiting.isNotEmpty) {
      final family = _waiting.keys.first;
      final files = _waiting.remove(family)!;
      try {
        final data = <ByteData>[
          for (final file in files) await _retry(() => _bundle.load(file)),
        ];
        await _register(family, data);
      } on Object catch (error) {
        debugPrint('Could not load the font $family: ${error.runtimeType}');
      }
      _done.remove(family)?.complete();
    }
    _running = null;
  }

  Future<T> _retry<T>(Future<T> Function() load) async {
    for (final delay in retryDelays) {
      try {
        return await load();
      } on Object {
        await Future<void>.delayed(delay);
      }
    }
    return load();
  }

  static Future<void> _registerFont(String family, List<ByteData> files) {
    final loader = FontLoader(family);
    for (final file in files) {
      loader.addFont(Future.value(file));
    }
    return loader.load();
  }
}

/// Rebuilds a widget that measures text itself after new fonts have arrived.
mixin RebuildOnFonts<T extends StatefulWidget> on State<T> {
  @override
  void initState() {
    super.initState();
    PaintingBinding.instance.systemFonts.addListener(fontsChanged);
  }

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(fontsChanged);
    super.dispose();
  }

  @protected
  void fontsChanged() {
    if (mounted) setState(() {});
  }
}
