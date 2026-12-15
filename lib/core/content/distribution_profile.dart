/// Capabilities of the artifact selected at build time. Provider data,
/// preferences and backend responses cannot change the distribution profile.
enum DistributionProfile {
  appleAppStore,
  googlePlay,
  microsoftStore,
  officialWeb,
  desktop,
  androidIndependent,
  iosIndependent,
  iosNotarized,
  invalid;

  static const _stagedProfile = '';
  static const nameFromBuild = String.fromEnvironment('MIRUSHIN_DISTRIBUTION');
  static const _legacyDefine = bool.hasEnvironment('MIRUSHIN_EDITION');
  static const _release = bool.fromEnvironment('dart.vm.product');
  static const _web = bool.fromEnvironment('dart.library.js_interop');
  static const _stagingConflict =
      _stagedProfile != '' && nameFromBuild != _stagedProfile;
  static const _requiresStaging =
      nameFromBuild == 'apple-app-store' ||
      nameFromBuild == 'google-play' ||
      nameFromBuild == 'microsoft-store' ||
      nameFromBuild == 'ios-notarized';

  static const current =
      _legacyDefine ||
          _stagingConflict ||
          (_release && nameFromBuild == '') ||
          (_release && _requiresStaging && _stagedProfile == '') ||
          (_release && _web && nameFromBuild != 'official-web') ||
          (_release && !_web && nameFromBuild == 'official-web')
      ? invalid
      : nameFromBuild == 'apple-app-store'
      ? appleAppStore
      : nameFromBuild == 'google-play'
      ? googlePlay
      : nameFromBuild == 'microsoft-store'
      ? microsoftStore
      : nameFromBuild == 'official-web'
      ? officialWeb
      : nameFromBuild == 'desktop'
      ? desktop
      : nameFromBuild == 'android-independent'
      ? androidIndependent
      : nameFromBuild == 'ios-independent'
      ? iosIndependent
      : nameFromBuild == 'ios-notarized'
      ? iosNotarized
      : nameFromBuild != ''
      ? invalid
      : _web
      ? officialWeb
      : desktop;

  static const releaseConfiguration = _ReleaseConfiguration(current != invalid);

  bool get allowsExecutableAddons => switch (this) {
    desktop || androidIndependent || iosIndependent => true,
    _ => false,
  };

  // These paths remain experimental on independent builds. The Apple
  // submission profile has no rights declaration protocol for remote files.
  bool get allowsAddonDownloads => switch (this) {
    desktop ||
    androidIndependent ||
    iosIndependent ||
    iosNotarized ||
    microsoftStore ||
    googlePlay => true,
    _ => false,
  };

  bool allowsAddonDownloadClaim({
    required bool sourceAllows,
    required bool sourceDenies,
  }) {
    if (!allowsAddonDownloads || sourceDenies) return false;
    return switch (this) {
      googlePlay || microsoftStore || iosNotarized => sourceAllows,
      _ => true,
    };
  }

  bool get allowsTorrents => switch (this) {
    desktop || androidIndependent || iosIndependent || microsoftStore => true,
    _ => false,
  };

  bool get allowsAdultDesignatedCatalog => switch (this) {
    desktop || androidIndependent || iosIndependent => true,
    _ => false,
  };

  bool get allowsSelectedAddonSources => switch (this) {
    desktop || androidIndependent || iosIndependent || officialWeb => true,
    _ => false,
  };

  bool get showsExtendedAdultDetails => switch (this) {
    desktop || androidIndependent || iosIndependent || officialWeb => true,
    _ => false,
  };

  // A session declaration is never a verified signal. Only independent
  // clients can combine it with explicit opt-in to use installed sources.
  bool get allowsGuestDeclaration => switch (this) {
    desktop || androidIndependent || iosIndependent || officialWeb => true,
    _ => false,
  };

  bool get remembersAdultOptIn => allowsSelectedAddonSources;

  bool supportsTarget({required bool web, required String platform}) =>
      switch (this) {
        appleAppStore ||
        iosIndependent ||
        iosNotarized => !web && platform == 'iOS',
        googlePlay || androidIndependent => !web && platform == 'android',
        microsoftStore => !web && platform == 'windows',
        desktop =>
          !web && const {'macOS', 'windows', 'linux'}.contains(platform),
        officialWeb => web,
        invalid => false,
      };

  bool get allowsNeutralAdultMetadata => this != invalid;

  bool get allowsOrdinaryMature => this != invalid;

  bool get hasNativeAgeProvider => this == appleAppStore || this == googlePlay;
}

class _ReleaseConfiguration {
  const _ReleaseConfiguration(bool valid)
    : assert(
        !DistributionProfile._release || valid,
        'Release builds need an explicit, supported MIRUSHIN_DISTRIBUTION.',
      );

  void validateTarget({required bool web, required String platform}) {
    if (DistributionProfile._release &&
        !DistributionProfile.current.supportsTarget(
          web: web,
          platform: platform,
        )) {
      throw StateError(
        'MIRUSHIN_DISTRIBUTION does not match the release target.',
      );
    }
  }
}
