import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/content/age_assurance.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';

void main() {
  test(
    'distribution matrix retains lawful and platform-supported capabilities',
    () {
      final capabilities = [
        // Executable modules, addon downloads, torrents, adult-designated metadata.
        (DistributionProfile.appleAppStore, (false, false, false, false)),
        (DistributionProfile.googlePlay, (false, true, false, false)),
        (DistributionProfile.microsoftStore, (false, true, true, false)),
        (DistributionProfile.officialWeb, (false, false, false, false)),
        (DistributionProfile.desktop, (true, true, true, true)),
        (DistributionProfile.androidIndependent, (true, true, true, true)),
        (DistributionProfile.iosIndependent, (true, true, true, true)),
        (DistributionProfile.iosNotarized, (false, true, false, false)),
      ];
      for (final (profile, expected) in capabilities) {
        expect(
          (
            profile.allowsExecutableAddons,
            profile.allowsAddonDownloads,
            profile.allowsTorrents,
            profile.allowsAdultDesignatedCatalog,
          ),
          expected,
          reason: profile.name,
        );
        final guest = ContentSafetyPolicy(distribution: profile);
        expect(guest.allowsAddonClaim(ContentRating.mature), isTrue);
        expect(guest.allowsTmdbAdult, isFalse);
        final eligible = ContentSafetyPolicy(
          distribution: profile,
          adultEligible: true,
          aniListAdultOptIn: true,
          tmdbAdultOptIn: true,
        );
        expect(eligible.allowsTmdbAdult, isTrue);
        expect(eligible.allowsAniListAdult, isTrue);
        final independent = const {
          DistributionProfile.officialWeb,
          DistributionProfile.desktop,
          DistributionProfile.androidIndependent,
          DistributionProfile.iosIndependent,
        }.contains(profile);
        expect(profile.allowsClassifiedUserVideo, independent);
        expect(profile.showsExtendedAdultDetails, independent);
        expect(profile.remembersAdultOptIn, independent);
        expect(eligible.allowsAddonClaim(ContentRating.explicit), isFalse);
        expect(eligible.allowsAddonClaim(ContentRating.prohibited), isFalse);
      }
    },
  );

  test('distribution targets cannot be interchanged', () {
    expect(
      DistributionProfile.appleAppStore.supportsTarget(
        web: false,
        platform: 'iOS',
      ),
      isTrue,
    );
    expect(
      DistributionProfile.appleAppStore.supportsTarget(
        web: false,
        platform: 'macOS',
      ),
      isFalse,
    );
    expect(
      DistributionProfile.desktop.supportsTarget(
        web: false,
        platform: 'android',
      ),
      isFalse,
    );
    expect(
      DistributionProfile.googlePlay.supportsTarget(
        web: false,
        platform: 'android',
      ),
      isTrue,
    );
    expect(
      DistributionProfile.microsoftStore.supportsTarget(
        web: false,
        platform: 'windows',
      ),
      isTrue,
    );
    expect(
      DistributionProfile.officialWeb.supportsTarget(
        web: true,
        platform: 'windows',
      ),
      isTrue,
    );
    expect(
      DistributionProfile.invalid.supportsTarget(
        web: true,
        platform: 'windows',
      ),
      isFalse,
    );
  });

  test('marketplace addon downloads require an affirmative source claim', () {
    for (final profile in [
      DistributionProfile.googlePlay,
      DistributionProfile.microsoftStore,
      DistributionProfile.iosNotarized,
    ]) {
      expect(
        profile.allowsAddonDownloadClaim(
          sourceAllows: false,
          sourceDenies: false,
        ),
        isFalse,
      );
      expect(
        profile.allowsAddonDownloadClaim(
          sourceAllows: true,
          sourceDenies: false,
        ),
        isTrue,
      );
      expect(
        profile.allowsAddonDownloadClaim(
          sourceAllows: true,
          sourceDenies: true,
        ),
        isFalse,
      );
    }
    expect(
      DistributionProfile.appleAppStore.allowsAddonDownloadClaim(
        sourceAllows: true,
        sourceDenies: false,
      ),
      isFalse,
    );
    expect(
      DistributionProfile.desktop.allowsAddonDownloadClaim(
        sourceAllows: false,
        sourceDenies: false,
      ),
      isTrue,
    );
  });

  test('a minor or pending platform verification cannot be overridden', () {
    for (final raw in ['under18', 'verification-required']) {
      final age = AgeAssurance.fromPlatform(raw);
      expect(age.restrictsMature, isTrue);
      final policy = ContentSafetyPolicy(
        knownMinor: age.restrictsMature,
        adultEligible: true,
        aniListAdultOptIn: true,
        tmdbAdultOptIn: true,
      );
      expect(policy.allowsTmdbAdult, isFalse);
      expect(policy.allowsAniListAdult, isFalse);
      expect(
        AddonContentPolicy.fromPolicy(policy).allows([ContentRating.mature]),
        isFalse,
      );
      expect(policy.allowsAddonClaim(ContentRating.teen), isTrue);
    }
    expect(
      AgeAssurance.fromPlatform('adult-confirmed').source,
      AgeAssuranceSource.platformConfirmed,
    );
    expect(
      AgeAssurance.fromPlatform('adult-declared').source,
      AgeAssuranceSource.platformDeclared,
    );
    expect(AgeAssurance.fromPlatform({'age': 22}).band, AgeBand.unknown);
  });

  test(
    'mature classification is independent of sexualized or explicit content',
    () {
      expect(
        ContentSafetyPolicy.classifyCertification('TV-MA'),
        ContentRating.mature,
      );
      expect(
        ContentSafetyPolicy.classifyCertification('R18+'),
        ContentRating.mature,
      );
      expect(
        ContentSafetyPolicy.classifyGenres(['Horror', 'Violence']),
        ContentRating.unknown,
      );
      expect(
        ContentSafetyPolicy.classifyGenres(['Ecchi']),
        ContentRating.sexualized,
      );
      expect(
        ContentSafetyPolicy.classifyGenres(['Hentai']),
        ContentRating.explicit,
      );
    },
  );
}
