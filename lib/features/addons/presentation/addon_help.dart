import 'package:flutter/material.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';

/// Opens a short explanation of what an addon is and how to get one.
class AddonHelpButton extends StatelessWidget {
  const AddonHelpButton({super.key});

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: () => showDialog<void>(
      context: context,
      builder: (context) => const _AddonHelpDialog(),
    ),
    icon: const Icon(Icons.help_outline_rounded),
    label: Text(context.t('How addons work')),
  );
}

class _AddonHelpDialog extends StatelessWidget {
  const _AddonHelpDialog();

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.t('How addons work')),
    content: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, text) in [
              context.t(
                'MiruShin shows the catalog and keeps your library. It does not include video or manga.',
              ),
              context.t(
                'An addon connects MiruShin to a source. Addons are made by other people, so install only those you trust.',
              ),
              context.t(
                'Copy the manifest address from the addon author. It usually ends in /manifest.json. Stremio addons work too.',
              ),
              context.t(
                'Open Addons, tap Add and paste the address. Then return to the title and choose Watch or Read.',
              ),
            ].indexed) ...[
              if (index > 0) const SizedBox(height: AppSpacing.md),
              Text(text),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.t('Close')),
      ),
    ],
  );
}
