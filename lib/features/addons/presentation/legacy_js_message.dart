import 'package:flutter/widgets.dart';

import '../../../app/localization/app_localizations.dart';

String legacyJsMessage(BuildContext context, String message) {
  const hostHint = 'Add the source hostname to ALLOWED_HOSTS and reconnect.';
  if (message.startsWith('$hostHint (') && message.endsWith(')')) {
    final host = message.substring(hostHint.length + 2, message.length - 1);
    return context.tf('Add {host} to ALLOWED_HOSTS and reconnect.', {
      'host': host,
    });
  }
  return context.l10n.message(message);
}
