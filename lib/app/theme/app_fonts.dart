import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';

import '../../shared/models/media_item.dart';
import 'deferred_fonts.dart';

/// Local font cascade. Regional CJK faces contain only the differences from
/// the next face in the cascade. Prioritizing their outlines resolves shared
/// Han code points before the Japanese primary face.
abstract final class AppFonts {
  static const primary = 'Rubik';
  static const rounded = 'M PLUS Rounded 1c';
  static const mono = 'JetBrains Mono';
  static const emoji = 'Twemoji';
  static const _scripts = [
    'Noto Sans Armenian',
    'Noto Sans Georgian',
    'Noto Sans Arabic',
    'Noto Sans Hebrew',
    'Noto Sans Thai',
    'Noto Sans Devanagari',
    'Noto Sans Bengali',
    'Noto Sans',
    'Noto Sans Symbols 2',
    // A few signs for the first web screen, until the faces above arrive.
    // See tool/web_fonts.py.
    if (kIsWeb) 'MiruShin Start',
  ];

  static List<String> forLocale(Locale? locale) {
    final language = locale?.languageCode.toLowerCase();
    final region = locale?.countryCode?.toUpperCase();
    if (language == 'ko') {
      return const [
        'Noto Sans KR',
        'Noto Sans JP',
        'Noto Sans SC',
        rounded,
        emoji,
        ..._scripts,
      ];
    }
    if (language == 'zh') {
      final String first;
      if (region == 'HK' || region == 'MO') {
        first = 'Noto Sans HK';
      } else if (locale?.scriptCode?.toLowerCase() == 'hant' ||
          region == 'TW') {
        first = 'Noto Sans TC';
      } else {
        first = 'Noto Sans SC';
      }
      return [
        first,
        if (first == 'Noto Sans HK') 'Noto Sans TC',
        if (first != 'Noto Sans SC') 'Noto Sans SC',
        rounded,
        emoji,
        ..._scripts,
      ];
    }
    if (language == 'ja') {
      return const [
        rounded,
        emoji,
        'Noto Sans JP',
        primary,
        'Noto Sans SC',
        ..._scripts,
      ];
    }
    return const [
      primary,
      emoji,
      rounded,
      'Noto Sans JP',
      'Noto Sans SC',
      ..._scripts,
    ];
  }

  /// A title may have a known language even when the interface uses another.
  /// Apply metadata only to its original spelling, never to a translation.
  static TextStyle? forMediaTitle(MediaItem media, TextStyle? style) {
    if (media.originalLanguage.isEmpty || media.title != media.originalTitle) {
      return style;
    }
    final parts = media.originalLanguage.replaceAll('_', '-').split('-');
    if (!const {'zh', 'ja', 'ko'}.contains(parts.first.toLowerCase())) {
      return style;
    }
    final locale = Locale.fromSubtags(
      languageCode: parts.first.toLowerCase(),
      scriptCode: parts.where((p) => p.length == 4).firstOrNull,
      countryCode: parts.skip(1).where((p) => p.length == 2).firstOrNull,
    );
    final faces = forLocale(locale);
    DeferredFonts.instance.want(faces);
    return (style ?? const TextStyle()).copyWith(
      fontFamily: faces.first,
      fontFamilyFallback: faces.sublist(1),
      locale: locale,
    );
  }
}
