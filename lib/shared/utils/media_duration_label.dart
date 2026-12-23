import 'package:flutter/widgets.dart';

import '../../app/localization/app_localizations.dart';
import '../models/media_item.dart';
import 'media_status_formatter.dart';

/// The running time of a title, or its episode count when that is unknown.
String mediaDurationLabel(BuildContext context, MediaItem item) {
  if (item.runtimeMinutes case final int minutes) {
    return context.tf('{minutes} min', {'minutes': minutes});
  }
  if (item.episodeCount case final int count) {
    return context.tf('{count} episodes', {'count': count});
  }
  return context.t(mediaStatusOrFallback(item.statusLabel));
}

/// "9:05", or "1:09:05" from an hour on.
String clockLabel(int seconds) {
  String two(int value) => value.toString().padLeft(2, '0');
  final hours = seconds ~/ 3600;
  final minutes = seconds % 3600 ~/ 60;
  return hours > 0
      ? '$hours:${two(minutes)}:${two(seconds % 60)}'
      : '$minutes:${two(seconds % 60)}';
}
