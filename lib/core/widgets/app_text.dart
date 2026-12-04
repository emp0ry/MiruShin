import 'package:flutter/widgets.dart';

import 'emoji_presentation_data.dart';

/// Text with an explicit Unicode presentation preference for standardized
/// two-code-point variants. All spans retain the original Unicode, so
/// selection, copying and semantics work the same way as a plain [Text].
///
/// The main Twemoji fallback font handles ordinary emoji and multi-code-point
/// sequences without a span, including characters in editable fields.
class AppText extends Text {
  const AppText(
    super.data, {
    super.key,
    super.style,
    super.strutStyle,
    super.textAlign,
    super.textDirection,
    super.locale,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.semanticsLabel,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
  });

  @override
  Widget build(BuildContext context) {
    final spans = emojiPresentationSpans(data!);
    if (spans == null) return super.build(context);
    return Text.rich(
      TextSpan(children: spans),
      style: style,
      strutStyle: strutStyle,
      textAlign: textAlign,
      textDirection: textDirection,
      locale: locale,
      softWrap: softWrap,
      overflow: overflow,
      textScaler: textScaler,
      maxLines: maxLines,
      semanticsLabel: semanticsLabel,
      textWidthBasis: textWidthBasis,
      textHeightBehavior: textHeightBehavior,
      selectionColor: selectionColor,
    );
  }
}

List<TextSpan>? emojiPresentationSpans(String text) {
  if (!text.contains('\uFE0E') && !text.contains('\uFE0F')) return null;
  final spans = <TextSpan>[];
  StringBuffer plain = StringBuffer();
  for (final grapheme in text.characters) {
    final last = grapheme.codeUnitAt(grapheme.length - 1);
    if (last == 0xfe0e || last == 0xfe0f) {
      final points = grapheme.runes;
      if (points.length == 2 && emojiPresentationBases.contains(points.first)) {
        if (plain.isNotEmpty) {
          spans.add(TextSpan(text: plain.toString()));
          plain = StringBuffer();
        }
        spans.add(
          TextSpan(
            text: grapheme,
            style: last == 0xfe0f
                ? const TextStyle(fontFamily: 'Twemoji Color')
                : const TextStyle(
                    fontFamily: 'Noto Sans Symbols 2',
                    fontFamilyFallback: ['Twemoji Text'],
                  ),
          ),
        );
        continue;
      }
    }
    plain.write(grapheme);
  }
  if (spans.isEmpty) return null;
  if (plain.isNotEmpty) spans.add(TextSpan(text: plain.toString()));
  return spans;
}
