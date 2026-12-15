import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/content/age_assurance.dart';
import '../../../core/content/distribution_profile.dart';
import '../../../core/content/platform_age_provider.dart';
import '../../mirushin_id/application/content_eligibility_provider.dart';
import 'settings_state.dart';

final deviceConfirmedAdultProvider = Provider<bool>((ref) {
  final age = ref.watch(platformAgeProvider).value;
  return age?.band == AgeBand.adult &&
      age?.source == AgeAssuranceSource.platformConfirmed &&
      !age!.verificationRequired;
});

final canDeclareGuestAgeProvider = Provider<bool>((ref) {
  final session = ref.watch(contentAccountProvider);
  final platform = ref.watch(platformAgeProvider).value;
  return DistributionProfile.current.allowsGuestDeclaration &&
      !session.loading &&
      session.owner == null &&
      !session.minor &&
      !session.eligible &&
      platform != null &&
      !platform.restrictsMature &&
      !ref.watch(deviceConfirmedAdultProvider);
});

final guestDeclarationProvider = NotifierProvider<GuestDeclaration, bool>(
  GuestDeclaration.new,
);

/// Session only. The declaration is never sent to a service or backed up.
class GuestDeclaration extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(canDeclareGuestAgeProvider);
    ref.watch(
      settingsProvider.select(
        (s) => (
          s.anilistViewerId,
          s.anilistAccessToken,
          s.malViewerId,
          s.malAccessToken,
        ),
      ),
    );
    return false;
  }

  void declare(bool adult) {
    state = adult && ref.read(canDeclareGuestAgeProvider);
  }
}

final deviceAdultMetadataOptInProvider =
    NotifierProvider<DeviceAdultMetadataOptIn, bool>(
      DeviceAdultMetadataOptIn.new,
    );

class DeviceAdultMetadataOptIn extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(deviceConfirmedAdultProvider);
    ref.watch(guestDeclarationProvider);
    ref.watch(
      contentAccountProvider.select((s) => (s.owner, s.minor, s.eligible)),
    );
    ref.watch(
      settingsProvider.select((s) => (s.anilistViewerId, s.anilistAccessToken)),
    );
    return false;
  }

  void setEnabled(bool enabled) {
    state =
        enabled &&
        (ref.read(deviceConfirmedAdultProvider) ||
            ref.read(guestDeclarationProvider));
  }
}

typedef ContentSafetyChoices = ({bool showMature, bool blurSensitiveArtwork});

// main already has the recovered store. Use it synchronously to avoid
// starting a safe-only catalog fetch just before applying saved choices.
final contentPreferencesStoreProvider = Provider<SharedPreferences?>(
  (_) => null,
);

final contentSafetyPreferencesProvider =
    AsyncNotifierProvider<ContentSafetyPreferences, ContentSafetyChoices>(
      ContentSafetyPreferences.new,
    );

class ContentSafetyPreferences extends AsyncNotifier<ContentSafetyChoices> {
  static const _matureKey = 'settings.contentSafety.showMature';
  static const _blurKey = 'settings.contentSafety.blurSensitiveArtwork';
  static const defaults = (showMature: true, blurSensitiveArtwork: true);

  @override
  FutureOr<ContentSafetyChoices> build() {
    final store = ref.watch(contentPreferencesStoreProvider);
    if (store != null) return _read(store);
    return SharedPreferences.getInstance().then(_read);
  }

  ContentSafetyChoices _read(SharedPreferences local) {
    return (
      showMature: local.getBool(_matureKey) ?? defaults.showMature,
      blurSensitiveArtwork:
          local.getBool(_blurKey) ?? defaults.blurSensitiveArtwork,
    );
  }

  void setShowMature(bool value) {
    final current = state.value ?? defaults;
    state = AsyncData((
      showMature: value,
      blurSensitiveArtwork: current.blurSensitiveArtwork,
    ));
    unawaited(_save(_matureKey, value));
  }

  void setBlurSensitiveArtwork(bool value) {
    final current = state.value ?? defaults;
    state = AsyncData((
      showMature: current.showMature,
      blurSensitiveArtwork: value,
    ));
    unawaited(_save(_blurKey, value));
  }

  Future<void> _save(String key, bool value) async {
    try {
      final local = await SharedPreferences.getInstance();
      await local.setBool(key, value);
    } on Exception {
      // The in-memory choice continues to apply for the current session.
    }
  }
}
