import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../app/localization/app_localizations.dart';

Future<bool> confirmLegacyAddon(
  BuildContext context, {
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        constraints: const BoxConstraints(maxWidth: 540),
        title: Text(
          context.t(
            kIsWeb
                ? action == 'Enable Legacy Engine'
                      ? 'Enable Legacy Engine'
                      : 'Allow this Legacy JS addon?'
                : 'Legacy JS security warning',
          ),
        ),
        content: SingleChildScrollView(
          child: Text(
            context.t(
              kIsWeb
                  ? action == 'Enable Legacy Engine'
                        ? 'Installed Legacy JS addons can send searches and title data to domains allowed by your Worker. Only enable addons you trust.'
                        : 'This addon runs in an isolated browser environment. Its author can send search terms and title data to domains you allow on your Worker. Only install modules you trust.'
                  : 'Legacy JS addons run third-party JavaScript on your device. '
                        'They can make network requests and put your security and privacy at risk. '
                        'MiruShin does not review or maintain these addons. Only continue if you trust the authors.\n\n'
                        'Legacy JS support is deprecated and will be removed in a future release.',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.t(action)),
          ),
        ],
      ),
    ) ??
    false;
