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
  'Discord RPC',
  'FVP / MDK',
  'Google Drive',
  'JetBrains Mono',
  'Legacy Sora',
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
  'Sora Web',
  'TXT',
  'The Movie Database',
  'US',
  'Web Push',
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
