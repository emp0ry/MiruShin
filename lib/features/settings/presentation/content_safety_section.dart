import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/content/distribution_profile.dart';
import '../../../core/platform/private_qa.dart';
import '../../../core/widgets/compact_switch.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../mirushin_id/application/content_eligibility_provider.dart';
import '../../mirushin_id/application/mirushin_id_controller.dart';
import '../../mirushin_id/presentation/mirushin_id_section.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../application/content_safety_preferences.dart';
import 'widgets/settings_widgets.dart';

class ContentSafetySection extends ConsumerWidget {
  const ContentSafetySection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(metadataContentPolicyProvider);
    final preferences = ref.watch(contentSafetyPreferencesProvider);
    final controls = ref.read(contentSafetyPreferencesProvider.notifier);
    final identity = ref.watch(mirushinIdProvider);
    final account = ref.watch(contentAccountProvider);
    final guest = ref.watch(canDeclareGuestAgeProvider);
    final supported = DistributionProfile.current.allowsNeutralAdultMetadata;
    final enabled = policy.adultMetadataEnabled;
    final access = enabled ? ref.watch(aniListCatalogAccessProvider) : null;
    final message = switch (access) {
      AniListCatalogAccess.disabled =>
        'AniList hides adult entries. Check your AniList preferences.',
      AniListCatalogAccess.checking => 'Checking your AniList preference…',
      AniListCatalogAccess.unavailable =>
        'AniList preference unavailable. Adult AniList entries are hidden.',
      _ when policy.knownMinor =>
        'Unavailable for the current age range or pending verification.',
      _ when !policy.hasAgeSignal => 'Age confirmation is required.',
      _
          when policy.guestDeclared &&
              DistributionProfile.current.allowsAdultDesignatedCatalog =>
        'For this session, you can use installed addons for these titles.',
      _ when policy.guestDeclared =>
        'This session only. Artwork and sources have separate controls.',
      _
          when account.eligible &&
              DistributionProfile.current.remembersAdultOptIn =>
        'Remember for this account on this device. Age eligibility is checked again.',
      _ => 'Show age-restricted catalog details for this session.',
    };
    return SettingsSection(
      title: 'Content & Safety',
      icon: Icons.shield_outlined,
      children: [
        CompactSwitchTile(
          key: const ValueKey('content-safety-mature'),
          contentPadding: EdgeInsets.zero,
          title: Text(context.t('Show mature content')),
          subtitle: supported
              ? Text(
                  context.t(
                    'Titles rated R or 17+. The 18+ switch is separate.',
                  ),
                )
              : null,
          value: policy.allowsMature,
          onChanged: policy.knownMinor || !supported || preferences.isLoading
              ? null
              : controls.setShowMature,
        ),
        if (supported)
          CompactSwitchTile(
            key: const ValueKey('mirushin-id-tmdb-adult-opt-in'),
            contentPadding: EdgeInsets.zero,
            title: Text(
              context.t(
                DistributionProfile.current.allowsAdultDesignatedCatalog
                    ? 'Show 18+ titles'
                    : 'Show adult metadata',
              ),
            ),
            subtitle: Text(
              [
                context.t(message),
                if (DistributionProfile.current ==
                    DistributionProfile.officialWeb)
                  context.t(
                    'To use imported 18+ readers on Web, confirm your email and age in MiruShin ID, connect your Worker and enable the reader.',
                  ),
              ].join(' '),
            ),
            value: enabled,
            onChanged: !policy.hasAgeSignal
                ? null
                : (value) {
                    if (account.eligible) {
                      identity?.setTmdbAdultOptIn(value);
                    } else {
                      ref
                          .read(deviceAdultMetadataOptInProvider.notifier)
                          .setEnabled(value);
                    }
                  },
          ),
        if (guest)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('content-guest-declaration'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => ref
                  .read(guestDeclarationProvider.notifier)
                  .declare(!policy.guestDeclared),
              child: Text(
                context.t(
                  policy.guestDeclared
                      ? 'Clear age declaration'
                      : 'I am 18 or older · this session only',
                ),
              ),
            ),
          )
        else if (supported &&
            !policy.hasAgeSignal &&
            !policy.knownMinor &&
            !account.loading &&
            PrivateQa.allowAccountCallback &&
            identity != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              icon: const Icon(Icons.manage_accounts_outlined),
              onPressed: () => openMirushinAccount(context, identity),
              label: Text(
                context.t(
                  identity.user == null ? 'Set up MiruShin ID' : 'Confirm age',
                ),
              ),
            ),
          ),
        if (supported)
          CompactSwitchTile(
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
