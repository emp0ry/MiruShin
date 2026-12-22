import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AppLocalizations {
  const AppLocalizations(this.locale, this._values, this._fallbackValues);

  final Locale locale;
  final Map<String, String> _values;
  final Map<String, String> _fallbackValues;

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('ru'),
    Locale('ja'),
  ];

  static final Map<String, Map<String, String>> _cache =
      <String, Map<String, String>>{};

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static Future<AppLocalizations> load(Locale locale) async {
    final String code = _supportedCode(locale);
    final Map<String, String> fallbackValues = await _loadValues('en');
    final Map<String, String> values = code == 'en'
        ? fallbackValues
        : await _loadValues(code);
    return AppLocalizations(locale, values, fallbackValues);
  }

  String t(String key) {
    return _values[key] ?? _fallbackValues[key] ?? key;
  }

  String tf(String key, Map<String, Object?> values) {
    String result = t(key);
    for (final MapEntry<String, Object?> entry in values.entries) {
      result = result.replaceAll('{${entry.key}}', '${entry.value ?? ''}');
    }
    return result;
  }

  /// Localizes names the app itself gives to untitled items, such as
  /// "Episode 4". Real titles are returned unchanged.
  String numbered(String title) {
    final Match? match = RegExp(
      r'^(Episode|Season|Server) (\d+(?:\.\d+)?)(?= · |$)',
    ).firstMatch(title);
    if (match == null) return title;
    final String label = tf('${match[1]} {number}', <String, Object?>{
      'number': match[2],
    });
    return '$label${title.substring(match.end)}';
  }

  /// Localizes a status or error text that may carry a variable part.
  String message(String text) {
    final Match? http = RegExp(
      r'^(Request failed with|The addon server returned) HTTP (\d+)\.$',
    ).firstMatch(text);
    if (http != null) {
      return tf('${http[1]} HTTP {status}.', <String, Object?>{
        'status': http[2],
      });
    }
    final Match? database = RegExp(
      r'^Local library database error \((\d+)\)\. Please retry sync\.$',
    ).firstMatch(text);
    if (database != null) {
      return tf(
        'Local library database error ({code}). Please retry sync.',
        <String, Object?>{'code': database[1]},
      );
    }
    for (final String prefix in _detailedMessages) {
      if (text.startsWith('$prefix: ')) {
        return '${t(prefix)}: ${message(text.substring(prefix.length + 2))}';
      }
    }
    return t(text);
  }

  static const List<String> _detailedMessages = <String>[
    'Next episode failed',
    'Episode selection failed',
    'Player route failed',
    'Could not create room',
    'Could not join room',
  ];

  static String _supportedCode(Locale locale) {
    return supportedLocales.any(
          (Locale supportedLocale) =>
              supportedLocale.languageCode == locale.languageCode,
        )
        ? locale.languageCode
        : 'en';
  }

  static Future<Map<String, String>> _loadValues(String code) async {
    final Map<String, String>? cached = _cache[code];
    if (cached != null) return cached;

    final String raw = await rootBundle.loadString('lib/l10n/app_$code.arb');
    final Map<String, dynamic> decoded =
        jsonDecode(raw) as Map<String, dynamic>;
    final Map<String, String> values = <String, String>{};
    for (final MapEntry<String, dynamic> entry in decoded.entries) {
      if (entry.key.startsWith('@')) continue;
      final dynamic value = entry.value;
      if (value is String) values[entry.key] = value;
    }
    _cache[code] = values;
    return values;
  }
}

extension AppLocalizationsX on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);

  String t(String key) => l10n.t(key);

  String tf(String key, Map<String, Object?> values) => l10n.tf(key, values);
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) {
    return AppLocalizations.supportedLocales.any(
      (Locale supportedLocale) =>
          supportedLocale.languageCode == locale.languageCode,
    );
  }

  @override
  Future<AppLocalizations> load(Locale locale) {
    return AppLocalizations.load(locale);
  }

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}
