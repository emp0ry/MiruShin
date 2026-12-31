import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _languages = ['en', 'ru', 'ja'];

/// Names that are written the same in every language.
const _names = {
  'AMOLED',
  'CGI',
  'DILF',
  'Dark OLED',
  'Discord',
  'Discord RPC',
  'FVP / MDK',
  'JetBrains Mono',
  'Legacy JS',
  'M PLUS Rounded 1c',
  'MiruShin',
  'MiruShin ID',
  'MPV / MediaKit',
  'OK',
  'OLED',
  'Rubik',
  'TMDB Read Access Token',
  'VTuber',
  'app_name',
  'app_tagline',
};

/// Services and technical names that a widget shows without a translation.
const _untranslated = {
  'AirPlay',
  'AniList',
  'AniList Discord',
  'Image',
  'JSON',
  'HEX',
  'MiruShin backup',
  'MiruShin · AniList',
  'MyAnimeList',
  'MyAnimeList / Shikimori',
  'Shikimori',
  'Legacy Web',
  'TXT',
  'The Movie Database',
  'US',
  'Web Push',
};

/// Names and technical terms that stay in English inside a translated text.
const _terms = {
  'MiruShin', 'AniList', 'MyAnimeList', 'Shikimori', 'AnimeShin', 'AniSkip', //
  'Anira',
  'Legacy JS',
  'Legacy',
  'Stremio',
  'Extended',
  'TMDB',
  'MAL',
  'Discord',
  'Rich', 'Presence', 'Google', 'Cloudflare', 'Worker', 'Web', 'Push',
  'Android', 'iOS', 'macOS', 'Windows', 'Linux', 'iPhone', 'iPad', 'WebView',
  'AppImage', 'GitHub', 'YouTube', 'IMDb', 'Fanart', 'TheTVDB', 'Safari',
  'Chrome', 'Supabase', 'BitTorrent', 'WebTorrent', 'LGBTQ', 'CGI', 'OVA',
  'ONA', 'Flash', 'FVP', 'MDK', 'MPV', 'MediaKit', 'JSON', 'XML', 'HTTP',
  'HTTPS', 'CORS', 'TLS', 'SHA', 'UTF', 'URL', 'API', 'PIN', 'POST', 'WSS',
  'WebSocket', 'JavaScript', 'DASH', 'HLS', 'OAuth', 'OLED', 'CSS', 'HTML',
  'Client', 'Read', 'Access', 'Token', 'localhost', 'client', 'app', 'auth',
  'manifest', 'workers', 'dev', 'cookie', 'Analytics',
  'mirushin', 'TVDB', 'Apple', 'AirPlay', 'Chromecast', 'VPN',
  'IPA', 'LiveContainer', 'TrollStore', 'Lite', 'AltStore', 'SideStore',
  'AltServer', 'AppSync',
};

final _values = {
  for (final language in _languages)
    language:
        (jsonDecode(File('lib/l10n/app_$language.arb').readAsStringSync())
                as Map<String, dynamic>)
            .map((key, value) => MapEntry(key, value as String)),
};

const _literal = r"""(?:'(?:[^'\\\n]|\\.)*'|"(?:[^"\\\n]|\\.)*")""";

/// Joins adjacent literals and drops the ones that are built at run time.
Iterable<String> _texts(String source) sync* {
  for (final match in RegExp(
    '$_literal(?:\\s*$_literal)*',
  ).allMatches(source)) {
    final text = RegExp(_literal)
        .allMatches(match[0]!)
        .map((part) => part[0]!.substring(1, part[0]!.length - 1))
        .join();
    if (RegExp(r'(?<!\\)\$').hasMatch(text)) continue;
    yield text.replaceAll(r"\'", "'").replaceAll(r'\n', '\n');
  }
}

/// The first argument of a call whose opening bracket ends at [start].
String _argument(String source, int start) {
  var depth = 0;
  String? quote;
  for (var i = start; i < source.length; i++) {
    final char = source[i];
    if (quote != null) {
      if (char == r'\') {
        i++;
      } else if (char == quote) {
        quote = null;
      }
    } else if (char == "'" || char == '"') {
      quote = char;
    } else if ('([{'.contains(char)) {
      depth++;
    } else if (')]}'.contains(char)) {
      if (depth-- == 0) return source.substring(start, i);
    } else if (char == ',' && depth == 0) {
      return source.substring(start, i);
    }
  }
  return '';
}

Iterable<(String, String)> _sources() => Directory('lib')
    .listSync(recursive: true)
    .whereType<File>()
    .where((file) => file.path.endsWith('.dart'))
    .map(
      (file) => (
        file.path,
        file
            .readAsLinesSync()
            .where((line) => !line.trimLeft().startsWith('//'))
            .join('\n'),
      ),
    );

bool _isSentence(String text) => RegExp(r'^[A-Z{]').hasMatch(text);

void main() {
  test('every language has the same texts and placeholders', () {
    final keys = _values['en']!.keys.toSet();
    final placeholder = RegExp(r'\{\w+\}');
    Set<String> placeholders(String text) =>
        placeholder.allMatches(text).map((match) => match[0]!).toSet();
    for (final language in _languages) {
      final values = _values[language]!;
      expect(keys.difference(values.keys.toSet()), isEmpty, reason: language);
      expect(values.keys.toSet().difference(keys), isEmpty, reason: language);
      for (final entry in values.entries) {
        expect(
          placeholders(entry.value),
          placeholders(_values['en']![entry.key]!),
          reason: '$language: ${entry.key}',
        );
      }
    }
  });

  test('Russian and Japanese texts are really translated', () {
    for (final language in ['ru', 'ja']) {
      final same = [
        for (final MapEntry(:key, :value) in _values[language]!.entries)
          if (value == _values['en']![key] &&
              RegExp(
                '[A-Za-z]{3}',
              ).hasMatch(value.replaceAll(RegExp(r'\{\w+\}'), '')) &&
              !_names.contains(key))
            key,
      ];
      expect(same, isEmpty, reason: language);
    }
  });

  test('a translated text does not keep an English word', () {
    final word = RegExp(r'[A-Za-z_]{3,}');
    // Placeholders, addresses, file extensions and setting names.
    final fixed = RegExp(
      r'\$?\{[^}]*\}|\$\w+|https?:\S*|\.[a-z]+|[A-Z]+(?:_[A-Z]+)+|[a-z]+_[a-z]+',
    );
    for (final language in ['ru', 'ja']) {
      final mixed = [
        for (final MapEntry(:key, :value) in _values[language]!.entries)
          if (RegExp('[а-яёА-ЯЁぁ-ヿ一-鿿]').hasMatch(value))
            for (final match in word.allMatches(value.replaceAll(fixed, '')))
              if (!_terms.contains(match[0]) &&
                  RegExp('\\b${match[0]}\\b').hasMatch(_values['en']![key]!))
                '$key: ${match[0]}',
      ];
      expect(mixed, isEmpty, reason: language);
    }
  });

  test('every text passed to a translation call is in the catalogs', () {
    final missing = <String>{};
    for (final (path, source) in _sources()) {
      for (final call in RegExp(r'\.(?:t|tf|message)\(').allMatches(source)) {
        for (final text in _texts(_argument(source, call.end))) {
          if (_isSentence(text) && !_values['en']!.containsKey(text)) {
            missing.add('$path: $text');
          }
        }
      }
    }
    expect(missing, isEmpty);
  });

  test('widgets do not show a fixed English text', () {
    final missing = <String>{};
    final shown = RegExp(
      '(?:\\bText\\(|\\b(?:title|subtitle|message|label|tooltip|hintText|'
      'labelText|helperText|semanticLabel|actionLabel):)\\s*(?:const\\s+)?'
      '($_literal(?:\\s*$_literal)*)',
    );
    for (final (path, source) in _sources()) {
      if (!path.contains('/presentation/') && !path.contains('/widgets/')) {
        continue;
      }
      for (final match in shown.allMatches(source)) {
        for (final text in _texts(match[1]!)) {
          if (RegExp(r'^[A-Z].*[A-Za-z]').hasMatch(text) &&
              !_untranslated.contains(text) &&
              !_values['en']!.containsKey(text)) {
            missing.add('$path: $text');
          }
        }
      }
    }
    expect(missing, isEmpty);
  });
}
