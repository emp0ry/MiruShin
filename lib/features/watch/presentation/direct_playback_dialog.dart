import 'package:flutter/material.dart';

import '../../../app/localization/app_localizations.dart';

enum DirectPlaybackPermission { tab, always }

Future<DirectPlaybackPermission?> showDirectPlaybackDialog(
  BuildContext context, {
  required String addon,
  required String host,
}) {
  var remember = false;
  return showDialog<DirectPlaybackPermission>(
    context: context,
    builder: (context) {
      final theme = Theme.of(context);
      return StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          constraints: const BoxConstraints(maxWidth: 416),
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 20,
          ),
          scrollable: true,
          title: Row(
            children: [
              Icon(Icons.play_circle_outline, color: theme.colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  context.t('Connect directly?'),
                  style: theme.textTheme.titleLarge,
                ),
              ),
            ],
          ),
          contentPadding: const EdgeInsets.fromLTRB(24, 14, 24, 8),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                context.tf(
                  'Let {addon} get video links directly from {host}?',
                  {'addon': addon, 'host': host},
                ),
              ),
              const SizedBox(height: 8),
              Text(
                context.t(
                  'The site will see your IP address. No cookies or pairing key are sent.',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                value: remember,
                onChanged: (value) => setState(() => remember = value == true),
                title: Text(context.t('Always allow in all tabs')),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.t('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                context,
                remember
                    ? DirectPlaybackPermission.always
                    : DirectPlaybackPermission.tab,
              ),
              child: Text(
                remember
                    ? context.t('Always allow')
                    : context.t('Allow in this tab'),
              ),
            ),
          ],
        ),
      );
    },
  );
}
