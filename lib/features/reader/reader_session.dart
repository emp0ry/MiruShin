import 'dart:math' as math;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/material.dart';

import 'reader_document.dart';

/// Geometry is kept separate from loading. Changing an estimate must never
/// change the page that owns the viewport anchor.
class ReaderSessionController {
  ReaderSessionController(this.count, this.prefs, this.document, this.index);
  final int count;
  final ReaderPreferences prefs;
  final ReaderDocument document;
  int index;
  late final sizes = {...document.sizes};
  bool autoStrip = false;
  double zoom = 1;

  ReadingMode get mode {
    final chosen = ReadingMode.values[prefs[ReaderOption.mode]];
    return chosen == ReadingMode.automatic
        ? (autoStrip ? ReadingMode.webtoon : ReadingMode.single)
        : chosen;
  }

  bool get horizontal =>
      document.blocks.isEmpty && mode == ReadingMode.horizontal;
  bool get continuous =>
      horizontal || mode == ReadingMode.vertical || mode == ReadingMode.webtoon;
  bool get rtl => prefs[ReaderOption.direction] == 2;
  void measure(int i, Size size) {
    sizes[i] = size;
    if (i == index && size.aspectRatio <= 1 / 3) autoStrip = true;
  }

  bool _pairsAt(int first) =>
      first + 1 < count &&
      (sizes[first]?.aspectRatio ?? 0) <= 1 &&
      (sizes[first + 1]?.aspectRatio ?? 0) <= 1;

  bool _usesSpreads(double width) => mode == ReadingMode.spread && width >= 680;

  List<int> group(int page, double width) {
    if (!_usesSpreads(width) || (page == 0 && prefs.has(ReaderOption.cover))) {
      return [page];
    }
    int n = prefs.has(ReaderOption.cover) ? 1 : 0;
    while (n < count) {
      final pair = _pairsAt(n);
      if (n == page || (pair && n + 1 == page)) return [n, if (pair) n + 1];
      n += pair ? 2 : 1;
    }
    return [page];
  }

  List<Rect> rects = [];
  Size canvas = Size.zero;
  Size viewport = Size.zero;
  List<int> shown = [];
  // A zoomed spread has one scroll position. Saving it relative to either
  // page would clip coordinates when the viewport straddles the gutter.
  Rect get positionBounds => !continuous && document.blocks.isEmpty && zoom > 1
      ? Offset.zero & canvas
      : rects[index];

  // The next turn starts immediately after this one, even when the
  // current page is the cover or a full-width scan. A strip looks ahead by one.
  List<int> get nextImages {
    if (shown.isEmpty) return const [];
    final first = (continuous ? index : shown.last) + 1;
    if (first >= count) return const [];
    return [
      first,
      if (_usesSpreads(viewport.width) && _pairsAt(first)) first + 1,
    ];
  }

  bool get isPair => !continuous && shown.length == 2;

  Rect zoomBounds(int page) => isPair
      ? rects[shown.first].expandToInclude(rects[shown.last])
      : rects[page];

  Size fittedSize(int page, {required bool pair}) {
    final spacing = prefs[ReaderOption.spacing].toDouble();
    final width = pair ? (viewport.width - spacing) / 2 : viewport.width;
    final s = sizes[page] ?? const Size(720, 1080);
    final x = width / s.width, y = viewport.height / s.height;
    final fit = ReaderFit.values[prefs[ReaderOption.fit]];
    double scale = switch (fit) {
      ReaderFit.width => x,
      ReaderFit.height => y,
      ReaderFit.original => 1,
      ReaderFit.screen => math.min(x, y),
      ReaderFit.automatic =>
        pair
            ? math.min(x, y)
            : horizontal
            ? y
            : continuous || s.height >= s.width * 3
            ? math.min(width, prefs[ReaderOption.width].toDouble()) / s.width
            : math.min(x, y),
    };
    if (pair) scale = math.min(scale, math.min(x, y));
    return s * scale;
  }

  void layoutImages(Size view, bool reverse) {
    // Keep the open spread together while zoomed. A late size report may
    // make a page eligible for its own turn, but must not remove it mid-pan.
    final keepPair =
        zoom > 1 &&
        isPair &&
        _usesSpreads(view.width) &&
        viewport == view &&
        shown.contains(index);
    viewport = view;
    final spacing = mode == ReadingMode.webtoon
        ? 0.0
        : prefs[ReaderOption.spacing].toDouble();
    if (!keepPair) {
      shown = continuous
          ? List.generate(count, (i) => i)
          : group(index, view.width);
    }
    final pair = isPair;
    final gap = pair ? spacing * zoom : spacing;
    var main = 0.0, cross = 0.0;
    final boxes = <Size>[];
    for (final i in shown) {
      final box = fittedSize(i, pair: pair) * zoom;
      boxes.add(box);
      final side = horizontal || pair;
      main += (side ? box.width : box.height) + gap;
      cross = math.max(cross, side ? box.height : box.width);
    }
    final side = horizontal || pair;
    main -= gap;
    // Like a poster, scale the fitted scene including its letterboxing.
    // Limit the margins so a pan cannot leave the whole image off screen.
    double extent(double viewport, double content) {
      final minimum = continuous
          ? viewport
          : math.min(viewport * zoom, content + viewport);
      final size = math.max(content, minimum);
      // Even roundoff on a provisional scan can give the inner scrollable
      // the page swipe for the rest of the chapter.
      return size - viewport < precisionErrorTolerance ? viewport : size;
    }

    canvas = Size(
      extent(view.width, side ? main : cross),
      extent(view.height, side ? cross : main),
    );
    double start = ((side ? canvas.width : canvas.height) - main) / 2;
    rects = List.filled(count, Rect.zero);
    for (int n = 0; n < shown.length; n++) {
      final box = boxes[n];
      final left = side
          ? (reverse ? canvas.width - start - box.width : start)
          : (canvas.width - box.width) / 2;
      rects[shown[n]] = Rect.fromLTWH(
        left,
        side ? (canvas.height - box.height) / 2 : start,
        box.width,
        box.height,
      );
      start += (side ? box.width : box.height) + gap;
    }
  }

  int at(double offset, bool reverse) {
    if (shown.length == 1 || (!continuous && document.blocks.isEmpty)) {
      return index;
    }
    var lo = 0, hi = shown.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      final r = rects[shown[mid]];
      final end = horizontal
          ? (reverse ? canvas.width - r.left : r.right)
          : r.bottom;
      if (end <= offset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return shown[lo];
  }
}
