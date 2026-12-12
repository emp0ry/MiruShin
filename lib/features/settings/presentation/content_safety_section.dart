import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/content/distribution_profile.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../mirushin_id/application/content_eligibility_provider.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../application/content_safety_preferences.dart';
import 'widgets/settings_widgets.dart';

class ContentSafetySection extends ConsumerWidget {
  const ContentSafetySection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final preferences = ref.watch(contentSafetyPreferencesProvider);
    final controls = ref.read(contentSafetyPreferencesProvider.notifier);
    final account = ref.watch(contentEligibilityProvider);
    final deviceOptedIn = ref.watch(deviceAdultMetadataOptInProvider);
    final available =
        policy.allowsNeutralAdultMetadata &&
        (account.adultEligible || policy.deviceAdultConfirmed);
    final supported = DistributionProfile.current.allowsNeutralAdultMetadata;
    return SettingsSection(
      title: 'Content & Safety',
      icon: Icons.shield_outlined,
      children: [
        SwitchListTile(
          key: const ValueKey('content-safety-mature'),
          contentPadding: EdgeInsets.zero,
          title: Text(context.t('Show mature content')),
          value: policy.allowsMature,
          onChanged: policy.knownMinor || !supported || preferences.isLoading
              ? null
              : controls.setShowMature,
        ),
        if (supported)
          SwitchListTile(
            key: const ValueKey('mirushin-id-tmdb-adult-opt-in'),
            contentPadding: EdgeInsets.zero,
            title: Text(context.t('Show adult metadata')),
            subtitle: Text(
              context.t(
                available
                    ? account.adultEligible &&
                              DistributionProfile.current.remembersAdultOptIn
                          ? 'Remember for this account on this device. Age eligibility is checked again.'
                          : 'Show age-restricted catalog details for this session.'
                    : 'Age confirmation is required.',
              ),
            ),
            value: available && (account.tmdbAdultOptIn || deviceOptedIn),
            onChanged: available
                ? (enabled) {
                    ref.read(mirushinIdProvider)?.setTmdbAdultOptIn(enabled);
                    ref
                        .read(deviceAdultMetadataOptInProvider.notifier)
                        .setEnabled(enabled);
                  }
                : null,
          ),
        if (supported)
          SwitchListTile(
            key: const ValueKey('content-safety-artwork-blur'),
            contentPadding: EdgeInsets.zero,
            title: Text(context.t('Blur sensitive artwork')),
            value:
                !policy.allowsSensitiveArtwork || policy.blurSensitiveArtwork,
            onChanged: !policy.allowsSensitiveArtwork || preferences.isLoading
                ? null
                : controls.setBlurSensitiveArtwork,
          ),
      ],
    );
  }
}
