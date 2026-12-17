import 'dart:convert';

import 'package:flutter/services.dart';

enum ReaderAction {
  left('Page left', ['Arrow Left']),
  right('Page right', ['Arrow Right']),
  up('Scroll up', ['Arrow Up'], true),
  down('Scroll down', ['Arrow Down'], true),
  forward('Next viewport', ['Space', 'Page Down']),
  back('Previous viewport', ['Shift+Space', 'Page Up']),
  first('First page', ['Home']),
  last('Last page', ['End']),
  jump('Go to page', ['G']),
  previous('Previous chapter', ['[']),
  next('Next chapter', [']']),
  plus('Zoom in', ['=', 'Shift+=', 'Numpad Add'], true),
  minus('Zoom out', ['-', 'Numpad Subtract'], true),
  reset('Reset zoom', ['0']),
  mode('Reading mode', ['M']),
  width('Reading width', ['W']),
  fit('Scale mode', ['Z']),
  fullscreen('Fullscreen', ['F']),
  auto('Automatic scrolling', ['A']),
  faster('Faster', ['Shift+Arrow Up'], true),
  slower('Slower', ['Shift+Arrow Down'], true),
  bookmark('Bookmark', ['B']),
  bookmarks('Bookmarks', ['Shift+B']),
  chapters('Chapters', ['C']),
  overview('Page overview', ['O']),
  settings('Reader settings', ['S']),
  search('Search', ['Ctrl+F', 'Meta+F']),
  appearance('Appearance', ['T']),
  controls('Show controls', ['H']),
  help('Keyboard shortcuts', ['Shift+/', 'F1']),
  exit('Back', ['Escape']);

  const ReaderAction(this.label, this.keys, [this.repeat = false]);
  final String label;
  final List<String> keys;
  final bool repeat;
}

String? readerChord(KeyEvent event) {
  final key = event.logicalKey;
  if (key == LogicalKeyboardKey.unidentified ||
      key.keyLabel.isEmpty ||
      {
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.shiftRight,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.controlRight,
        LogicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.metaRight,
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.altRight,
      }.contains(key)) {
    return null;
  }
  final k = HardwareKeyboard.instance;
  return [
    if (k.isControlPressed) 'Ctrl',
    if (k.isMetaPressed) 'Meta',
    if (k.isAltPressed) 'Alt',
    if (k.isShiftPressed) 'Shift',
    key == LogicalKeyboardKey.space ? 'Space' : key.keyLabel,
  ].join('+');
}

class ReaderBindings {
  final _bindings = <ReaderAction, List<String>>{};
  List<String> keys(ReaderAction a) => _bindings[a] ?? a.keys;
  ReaderAction? lookup(String key) =>
      ReaderAction.values.where((a) => keys(a).contains(key)).firstOrNull;
  bool assign(ReaderAction action, String key) {
    if (key.isEmpty ||
        key.length > 80 ||
        lookup(key) != null ||
        keys(action).length >= 6) {
      return false;
    }
    _bindings[action] = [...keys(action), key];
    return true;
  }

  void remove(ReaderAction a, String key) =>
      _bindings[a] = [...keys(a)]..remove(key);
  void reset([ReaderAction? action]) {
    if (action == null) {
      _bindings.clear();
      return;
    }
    for (final key in action.keys) {
      final other = lookup(key);
      if (other != null && other != action) remove(other, key);
    }
    _bindings.remove(action);
  }

  String save() =>
      jsonEncode({for (final e in _bindings.entries) e.key.name: e.value});
  void restore(String? data) {
    if (data == null) return;
    try {
      final map = jsonDecode(data);
      if (map is! Map) return;
      for (final action in ReaderAction.values) {
        final list = map[action.name];
        if (list is List &&
            list.length <= 6 &&
            list.every((v) => v is String && v.isNotEmpty && v.length <= 80)) {
          _bindings[action] = list.cast<String>();
        }
      }
      final all = ReaderAction.values.expand(keys);
      if (all.length != all.toSet().length) reset();
    } on FormatException {
      reset();
    }
  }
}
