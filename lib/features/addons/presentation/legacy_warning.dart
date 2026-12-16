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
        title: Text(
          context.t(
            kIsWeb
                ? action == 'Enable Legacy Engine'
                      ? 'Enable Legacy Engine'
                      : 'Allow this Sora addon?'
                : 'Legacy Addon — Security Warning',
          ),
        ),
        content: SingleChildScrollView(
          child: Text(
            context.t(
              kIsWeb
                  ? action == 'Enable Legacy Engine'
                        ? 'Installed Sora addons can send searches and title data to domains allowed by your Worker. Only enable addons you trust.'
                        : 'This addon runs in an isolated browser environment. Its author can send search terms and title data to domains you allow on your Worker. Only install modules you trust.'
                  : 'Legacy Sora addons execute untrusted third-party JavaScript on your device. '
                        'They can make network requests and may affect your security and privacy. '
                        'MiruShin does not verify or maintain these addons. Continue only if you trust '
                        'the authors. Legacy support is deprecated and will be removed in a future release.',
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
