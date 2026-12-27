import '../../../core/content/content_safety_policy.dart';
import '../../../core/content/distribution_profile.dart';
import '../domain/legacy_js_models.dart';
import '../domain/legacy_js_reader.dart';
import '../protocol/addon_protocol.dart';
import 'addon_capabilities.dart';

/// Scope the exception to a user-imported reader. The engine checks consent
/// for the installed ID and the paired Worker separately on every operation.
AddonContentPolicy legacyReaderPolicy(
  LegacyJsInstalledAddon addon,
  ContentSafetyPolicy content,
) {
  if (content.distribution == DistributionProfile.officialWeb &&
      content.adultMetadataEnabled &&
      !content.guestDeclared &&
      (content.adultEligible || content.deviceAdultConfirmed) &&
      addon.enabled &&
      addon.manifestUrl.startsWith('mirushin-local-addon://clipboard/') &&
      readerRating(addon.manifest.raw) == AddonRating.adult &&
      legacyReadingTypes(addon.manifest).isNotEmpty &&
      legacyVideoTypes(addon.manifest).isEmpty) {
    return _ImportedWebReader(content);
  }
  return AddonContentPolicy.fromPolicy(content);
}

// An opt-in to read is not permission to load a gallery of adult covers.
bool hideWebReaderCovers(LegacyJsInstalledAddon addon) =>
    DistributionProfile.current == DistributionProfile.officialWeb &&
    readerRating(addon.manifest.raw) == AddonRating.adult;

class _ImportedWebReader extends AddonContentPolicy {
  const _ImportedWebReader(super.content) : super.fromPolicy();

  @override
  bool allows(Iterable<AddonRating> levels) =>
      super.allows(levels.where((rating) => rating != AddonRating.adult));
}
