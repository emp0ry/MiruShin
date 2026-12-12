import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/content/platform_age_provider.dart';
import 'widgets/settings_widgets.dart';

class PlatformAgeSection extends ConsumerWidget {
  const PlatformAgeSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final age = ref.watch(platformAgeProvider);
    final restricted = age.value?.restrictsMature == true;
    return SettingsSection(
      title: 'Device age range',
      icon: Icons.shield_outlined,
      children: [
        SettingsRow(
          title: 'Share an age range from this device',
          subtitle: restricted
              ? 'This device has age restrictions or needs verification.'
              : 'This setting applies on this device.',
          trailing: TextButton(
            onPressed: age.isLoading
                ? null
                : ref.read(platformAgeProvider.notifier).request,
            child: Text(context.t('Check age range')),
          ),
        ),
      ],
    );
  }
}
