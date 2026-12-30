import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../../app/theme/app_colors.dart';

final _formats = <String, NumberFormat>{};

/// A score with one decimal in the app language, such as 8.5 or 8,5.
String scoreLabel(BuildContext context, num score) {
  final locale = Localizations.localeOf(context).toString();
  return _formats
      .putIfAbsent(locale, () => NumberFormat('0.0', locale))
      .format(score);
}

/// Keep scores, separators and surrounding metadata in their usual style.
Text ratingText(String label, {TextStyle? style}) {
  final parts = label.split('★');
  if (parts.length == 1) return Text(label, style: style);
  const star = TextSpan(
    text: '★',
    style: TextStyle(color: AppColors.ratingStar),
  );
  return Text.rich(
    TextSpan(
      children: [
        for (final (index, part) in parts.indexed) ...[
          if (index > 0) star,
          if (part.isNotEmpty) TextSpan(text: part),
        ],
      ],
    ),
    style: style,
  );
}
