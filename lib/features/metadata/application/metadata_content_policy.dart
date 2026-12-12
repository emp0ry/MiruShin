import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/content/content_safety_policy.dart';
import '../../../core/content/distribution_profile.dart';
import '../../../core/content/platform_age_provider.dart';
import '../../mirushin_id/application/content_eligibility_provider.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../settings/application/content_safety_preferences.dart';

final metadataContentPolicyProvider = Provider<ContentSafetyPolicy>((ref) {
  final eligibility = ref.watch(contentEligibilityProvider);
  final minor = ref.watch(mirushinKnownMinorProvider);
  final deviceAdult = ref.watch(deviceConfirmedAdultProvider);
  final deviceOptIn = ref.watch(deviceAdultMetadataOptInProvider);
  final choices =
      ref.watch(contentSafetyPreferencesProvider).value ??
      ContentSafetyPreferences.defaults;
  final platformRestricted = ref.watch(
    platformAgeProvider.select(
      (value) =>
          value.value?.restrictsMature == true ||
          (DistributionProfile.current.hasNativeAgeProvider &&
              value.isLoading &&
              !value.hasValue),
    ),
  );
  return ContentSafetyPolicy(
    storeEdition: ContentSafetyPolicy.current.storeEdition,
    knownMinor: minor || platformRestricted,
    adultEligible: eligibility.adultEligible,
    deviceAdultConfirmed: deviceAdult,
    deviceAdultOptIn: deviceOptIn,
    tmdbAdultOptIn: eligibility.tmdbAdultOptIn,
    aniListAdultOptIn:
        (eligibility.tmdbAdultOptIn || deviceOptIn) &&
        ref.watch(aniListEffectiveAdultContentProvider),
    showMature: choices.showMature,
    blurSensitiveArtwork: choices.blurSensitiveArtwork,
  );
});
