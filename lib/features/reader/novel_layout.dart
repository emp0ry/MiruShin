import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../app/theme/app_fonts.dart';
import 'reader_document.dart';

/// Measure with the very same TextSpan, constraints, locale and text scale
/// used for selection. Stored offsets use the source text, excluding indents.
class NovelLayout {
  final rects = <Rect>[];
  final spans = <TextSpan>[];
  final stops = <double>[0];
  final _taps = <TapGestureRecognizer>[];
  final prefix = <int>[];
  final directions = <TextDirection>[];
  final TextScaler scaler;
  final Locale locale;
  final TextAlign align;
  final List<NovelBlock> blocks;
  final List<int> lengths = [0];
  double height = 0;
  late final double pageHeight;
  NovelLayout(
    this.blocks,
    ReaderPreferences prefs,
    Size view,
    TextStyle base,
    this.scaler,
    this.locale,
    Color link,
    ValueChanged<String> visit,
    String search,
  ) : align = [
        TextAlign.start,
        TextAlign.justify,
        TextAlign.center,
      ][prefs[ReaderOption.align]] {
    final margin = prefs[ReaderOption.margin].toDouble();
    final width = math.min(
      math.max(64.0, view.width - 2 * margin),
      prefs[ReaderOption.novelWidth].toDouble(),
    );
    final left = (view.width - width) / 2;
    final fontSize = prefs[ReaderOption.size].toDouble();
    final family = [
      AppFonts.primary,
      AppFonts.rounded,
      'serif',
      AppFonts.mono,
    ][prefs[ReaderOption.font]];
    final style = base.copyWith(
      fontSize: fontSize,
      fontFamily: family,
      height: prefs[ReaderOption.height] / 100,
      letterSpacing: prefs[ReaderOption.tracking] / 10,
      fontWeight: FontWeight.values[prefs[ReaderOption.weight] - 1],
    );
    final pad = math.min(view.height / 8, math.max(16.0, margin));
    pageHeight = view.height - 2 * pad;
    height =
        prefs.panelMode != ReaderPanelMode.pinned &&
            !prefs.has(ReaderOption.paged)
        ? math.max(pad, 66.0)
        : pad;
    var limit = pad + pageHeight;
    void line(double top, double bottom) {
      if (bottom > limit + 0.01 && top > stops.last + pad + 1) {
        stops.add(top - pad);
        limit = top + pageHeight;
      }
    }

    final highlight = search.isEmpty
        ? null
        : RegExp(RegExp.escape(search), caseSensitive: false, unicode: true);
    for (final b in blocks) {
      final heading = b.kind == 'heading';
      final prefixText = b.kind == 'p'
          ? '\u2002' * (prefs[ReaderOption.indent] / (fontSize / 2)).round()
          : '';
      prefix.add(prefixText.length);
      directions.add(
        RegExp(r'^[^\p{L}]*[\u0590-\u08ff]', unicode: true).hasMatch(b.text)
            ? TextDirection.rtl
            : TextDirection.ltr,
      );
      lengths.add(lengths.last + b.text.length + 1);
      final plain =
          b.runs.length == 1 &&
          !b.runs.first.bold &&
          !b.runs.first.italic &&
          b.runs.first.target == null &&
          highlight == null;
      final children = <InlineSpan>[];
      if (!plain) {
        for (final run in b.runs) {
          final target = run.target;
          TapGestureRecognizer? tap;
          if (target != null) {
            tap = TapGestureRecognizer()..onTap = (() => visit(target));
            _taps.add(tap);
          }
          void append(String value, bool hit) {
            if (value.isEmpty) return;
            children.add(
              TextSpan(
                text: value,
                recognizer: tap,
                style: TextStyle(
                  fontStyle: run.italic ? FontStyle.italic : null,
                  fontWeight: run.bold ? FontWeight.bold : null,
                  color: hit
                      ? Colors.black
                      : target == null
                      ? null
                      : link,
                  decoration: target != null ? TextDecoration.underline : null,
                  backgroundColor: hit ? Colors.amber.shade200 : null,
                ),
              ),
            );
          }

          int start = 0;
          if (highlight != null) {
            for (final m in highlight.allMatches(run.text)) {
              append(run.text.substring(start, m.start), false);
              append(m.group(0)!, true);
              start = m.end;
            }
          }
          append(run.text.substring(start), false);
        }
      }
      spans.add(
        TextSpan(
          text: plain
              ? prefixText + b.text
              : prefixText.isEmpty
              ? null
              : prefixText,
          children: plain ? null : children,
          style: heading
              ? style.copyWith(
                  fontWeight: FontWeight.bold,
                  fontSize: fontSize * 1.32,
                )
              : b.kind == 'blockquote'
              ? style.copyWith(fontStyle: FontStyle.italic)
              : style,
        ),
      );
      double h;
      if (b.image != null) {
        h = math.min(pageHeight, width * 1.15);
        line(height, height + h);
      } else {
        final p = painter(spans.length - 1, width);
        h = p.height;
        if (h + height > limit) {
          for (final l in p.computeLineMetrics()) {
            line(
              height + l.baseline - l.ascent,
              height + l.baseline + l.descent,
            );
          }
        }
        p.dispose();
      }
      rects.add(Rect.fromLTWH(left, height, width, h));
      height += h + prefs[ReaderOption.paragraph];
    }
    height = math.max(
      view.height,
      height +
          (prefs.panelMode == ReaderPanelMode.pinned
              ? pad
              : math.max(90.0, pad)),
    );
    if (prefs.has(ReaderOption.paged)) height = stops.last + view.height;
  }

  TextPainter painter(int i, double width) => TextPainter(
    text: spans[i],
    textDirection: directions[i],
    textAlign: align,
    textScaler: scaler,
    locale: locale,
  )..layout(minWidth: width, maxWidth: width);
  int _lastIndex = -1;
  TextPainter? _cached;
  int position(int i, double y) {
    if (blocks[i].image != null) return 0;
    if (i != _lastIndex) {
      _cached?.dispose();
      _cached = painter(i, rects[i].width);
      _lastIndex = i;
    }
    final p = _cached!;
    final offset = p.getPositionForOffset(
      Offset(directions[i] == TextDirection.rtl ? rects[i].width : 0, y + 1),
    );
    final result = p.getLineBoundary(offset).start - prefix[i];
    return result.clamp(0, blocks[i].text.length);
  }

  double offset(int i, int character) {
    final r = rects[i];
    if (character == 0 || blocks[i].image != null) return r.top;
    final p = painter(i, r.width);
    final result = p
        .getOffsetForCaret(
          TextPosition(
            offset: prefix[i] + character.clamp(0, blocks[i].text.length),
          ),
          Rect.zero,
        )
        .dy;
    p.dispose();
    return r.top + result;
  }

  int page(double y) {
    int lo = 0, hi = stops.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (stops[mid] > y + 0.1) {
        hi = mid - 1;
      } else {
        lo = mid;
      }
    }
    return lo;
  }

  void dispose() {
    _cached?.dispose();
    for (final tap in _taps) {
      tap.dispose();
    }
  }
}
