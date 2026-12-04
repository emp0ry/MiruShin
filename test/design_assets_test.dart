import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/theme/app_fonts.dart';
import 'package:mirushin/core/widgets/app_text.dart';
import 'package:mirushin/features/catalog/application/catalog_mode.dart';

void main() {
  test('navigation uses the original v3.0.3 Material icon pairs', () {
    final items = appNavigationItemsForMode(CatalogMode.anilist);
    expect(items.map((item) => (item.icon, item.selectedIcon)), [
      (Icons.dashboard_outlined, Icons.dashboard_rounded),
      (Icons.explore_outlined, Icons.explore_rounded),
      (Icons.video_library_outlined, Icons.video_library_rounded),
      (Icons.calendar_month_outlined, Icons.calendar_month_rounded),
      (Icons.extension_outlined, Icons.extension_rounded),
      (Icons.person_outline_rounded, Icons.person_rounded),
      (Icons.settings_outlined, Icons.settings_rounded),
    ]);
  });

  test('Han fallback cascades select the regional drawing first', () {
    expect(AppFonts.forLocale(const Locale('ja')).take(3), [
      AppFonts.rounded,
      AppFonts.emoji,
      'Noto Sans JP',
    ]);
    expect(AppFonts.forLocale(const Locale('zh', 'CN')).first, 'Noto Sans SC');
    expect(AppFonts.forLocale(const Locale('zh', 'TW')).first, 'Noto Sans TC');
    expect(AppFonts.forLocale(const Locale('zh', 'HK')).take(2), [
      'Noto Sans HK',
      'Noto Sans TC',
    ]);
    expect(AppFonts.forLocale(const Locale('ko')).take(2), [
      'Noto Sans KR',
      'Noto Sans JP',
    ]);
  });

  test('emoji presentation keeps copyable Unicode and complete clusters', () {
    const original = '👩🏽‍🚀 🇦🇲 1️⃣ ❤️ ☕︎ ❤️‍🔥 ☕️';
    final spans = emojiPresentationSpans(original)!;
    expect(spans.map((span) => span.toPlainText()).join(), original);
    expect(spans.where((span) => span.style != null).map((span) => span.text), [
      '❤️',
      '☕︎',
      '☕️',
    ]);
    expect(
      spans
          .where((span) => span.style != null)
          .map((span) => span.style!.fontFamily),
      ['Twemoji Color', 'Noto Sans Symbols 2', 'Twemoji Color'],
    );
    expect(emojiPresentationSpans('hello'), isNull);
  });
}
