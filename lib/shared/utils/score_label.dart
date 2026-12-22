import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

final _formats = <String, NumberFormat>{};

/// A score with one decimal in the app language, such as 8.5 or 8,5.
String scoreLabel(BuildContext context, num score) {
  final locale = Localizations.localeOf(context).toString();
  return _formats
      .putIfAbsent(locale, () => NumberFormat('0.0', locale))
      .format(score);
}
