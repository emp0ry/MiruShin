import 'dart:convert';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'reader_translations.dart';

String readerId(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

enum ReadingMode {
  automatic,
  webtoon,
  vertical,
  horizontal,
  single,
  verticalPage,
  spread,
}

enum ReaderFit { automatic, width, height, screen, original }

enum ReaderPanelMode { autoHide, pinned, tapOnly }

enum ReaderOption {
  mode(0, 0, 6),
  fit(0, 0, 4),
  direction(0, 0, 2),
  cover(1),
  spacing(12, 0, 64),
  width(960, 240, 2200),
  novelWidth(720, 240, 1600),
  margin(20, 0, 80),
  paged(0),
  size(19, 12, 48),
  weight(4, 3, 8),
  height(165, 100, 250),
  tracking(0, -10, 40),
  paragraph(14, 0, 60),
  indent(0, 0, 60),
  align(0, 0, 2),
  font(0, 0, 3),
  paper(0, 0, 5),
  color(0xfff6efe0, 0xff000000, 0xffffffff),
  light(100, 30, 100),
  gray(0),
  invert(0),
  speed(35, 5, 250),
  seconds(12, 3, 120),
  autoNext(0),
  crop(0),
  // Preserve the local storage key and existing 0/1 choices.
  pinned(0, 0, 2),
  awake(0),
  taps(1, 0, 2),
  mouse(0, 0, 2),
  haptics(0);

  const ReaderOption(this.initial, [this.min = 0, this.max = 1]);
  final int initial, min, max;
  bool get portable =>
      !const {awake, pinned, taps, mouse, haptics}.contains(this);
}

class ReaderPreferences {
  final Map<ReaderOption, int> _values = {};
  int operator [](ReaderOption key) => _values[key] ?? key.initial;
  void operator []=(ReaderOption key, int value) =>
      _values[key] = value.clamp(key.min, key.max);
  bool has(ReaderOption key) => this[key] != 0;
  ReaderPanelMode get panelMode =>
      ReaderPanelMode.values[this[ReaderOption.pinned]];
  void reset() => _values.clear();
  void apply(Map data, {bool portable = false}) {
    for (final k in ReaderOption.values) {
      final v = data[k.name];
      if (v is int && (!portable || k.portable) && v >= k.min && v <= k.max) {
        this[k] = v;
      }
    }
  }

  Map<String, int> json({bool portable = false}) => {
    for (final k in _values.keys)
      if (!portable || k.portable) k.name: this[k],
  };
}

@immutable
class ReaderPosition {
  const ReaderPosition(
    this.page, {
    this.x = 0,
    this.y = 0,
    this.character = 0,
    this.contextHash,
    this.zoom = 1,
  });
  final int page, character;
  final double x, y, zoom;
  final String? contextHash;
  Map<String, Object> json() => {
    'p': page,
    'x': x,
    'y': y,
    'c': character,
    'z': zoom,
    'h': ?contextHash,
  };
  static ReaderPosition? parse(Object? raw) {
    if (raw is! Map) return null;
    final p = raw['p'],
        x = raw['x'],
        y = raw['y'],
        c = raw['c'],
        z = raw['z'],
        h = raw['h'];
    if (p is! int ||
        p < 0 ||
        p >= 5000 ||
        x is! num ||
        !(x >= 0 && x <= 1) ||
        y is! num ||
        !(y >= 0 && y <= 1) ||
        c is! int ||
        c < 0 ||
        c > 64000 ||
        z is! num ||
        !(z >= 1 && z <= 5) ||
        (h != null &&
            (h is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(h)))) {
      return null;
    }
    return ReaderPosition(
      p,
      x: x.toDouble(),
      y: y.toDouble(),
      character: c,
      zoom: z.toDouble(),
      contextHash: h as String?,
    );
  }
}

class ReaderChapter {
  ReaderChapter(
    String sourceKey,
    this.title, {
    this.group = '',
    this.translation = '',
    this.downloaded = false,
    this.gapBefore,
  }) : id = readerId(sourceKey);
  final String id, title, group, translation;
  final bool downloaded;
  final String? gapBefore;
}

/// Explicit chapter selection resumes a bookmark. Turning past the edge of a
/// chapter instead enters its neighbour at the facing edge.
enum ReaderChapterEntry { resume, start, end }

typedef ReaderChapterTurn = void Function({ReaderChapterEntry entry});

class ReaderSourceAdapter {
  ReaderSourceAdapter({
    required Object identity,
    required this.title,
    required this.chapters,
    required this.index,
    required this.select,
    this.entry = ReaderChapterEntry.resume,
    this.sources,
    this.translations,
    this.offline = false,
    this.preload,
  }) : book = readerId(identity);
  final String book, title;
  final List<ReaderChapter> chapters;
  final int index;
  final ValueChanged<int> select;
  final ReaderChapterEntry entry;
  final VoidCallback? sources, preload;
  final ReaderTranslationMenu? translations;
  final bool offline;
  ReaderChapter get chapter => chapters[index];
}

class NovelRun {
  const NovelRun(
    this.text, {
    this.bold = false,
    this.italic = false,
    this.target,
  });
  final String text;
  final bool bold, italic;
  final String? target;
}

class NovelBlock {
  NovelBlock(this.runs, {this.kind = 'p', this.anchor, this.image});
  NovelBlock.plain(String text) : this([NovelRun(text)]);
  final String kind;
  final String? anchor;
  final Uri? image;
  final List<NovelRun> runs;
  late final String text = runs.map((r) => r.text).join();
  late final String fingerprint = readerId(text);
}

// Preserve old section indices solely at the v1 compatibility boundary.
List<int> legacySections(List<String> paragraphs) {
  var length = 0, section = 0;
  return [
    for (final p in paragraphs)
      () {
        if (length > 0 && length + p.length > 1600) {
          length = 0;
          section++;
        }
        length += p.length + (length > 0 ? 2 : 0);
        return section;
      }(),
  ];
}

class ReaderDocument {
  const ReaderDocument({
    this.blocks = const [],
    this.sizes = const {},
    this.illustration,
  });
  final List<NovelBlock> blocks;
  final Map<int, Size> sizes;
  final Future<Uint8List> Function(Uri)? illustration;
  int restore(ReaderPosition position, int count) {
    final index = position.page.clamp(0, count - 1);
    final hash = position.contextHash;
    if (blocks.isEmpty || hash == null || blocks[index].fingerprint == hash) {
      return index;
    }
    int nearest = -1;
    for (var i = 0; i < blocks.length; i++) {
      if (blocks[i].fingerprint == hash &&
          (nearest < 0 || (nearest - index).abs() > (i - index).abs())) {
        nearest = i;
      }
    }
    return nearest < 0 ? index : nearest;
  }
}
