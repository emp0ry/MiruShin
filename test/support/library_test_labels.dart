import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';
import 'package:mirushin/app/localization/app_localizations.dart';

/// Use the English keys for widget tests without loading assets in Chrome.
class LibraryTestLabels extends LocalizationsDelegate<AppLocalizations> {
  const LibraryTestLabels();
  @override
  bool isSupported(Locale locale) => locale.languageCode == 'en';
  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture(AppLocalizations(locale, const {}, const {}));
  @override
  bool shouldReload(LibraryTestLabels old) => false;
}
