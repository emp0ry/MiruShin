import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
import 'package:mirushin/features/addons/application/addon_chapter.dart';
import 'package:mirushin/features/addons/application/addon_playback.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/protocol/addon_media.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:mirushin/shared/models/media_item.dart';

void main() {
  test('session opt-in enables user addons only on independent clients', () {
    final addon = NetworkAddon(
      key: 'fixture',
      url: Uri.parse('https://source.example/manifest.json'),
      rawManifest: {
        'id': 'fixture',
        'name': 'Test',
        'version': '1.0.0',
        'resources': ['stream'],
        'types': ['movie'],
        'catalogs': [],
        'behaviorHints': {'adult': true, 'p2p': true},
      },
      rawCapabilities: null,
      allowLocal: false,
    );
    expect(addon.manifest.p2p, isTrue);
    expect(addon.rating, ContentRating.adult);
    const poster = 'https://image.tmdb.org/t/p/w500/example.jpg';
    final title = MediaItem.fromJson({
      'id': 'tmdb:movie:47',
      'sourceProvider': 'TMDB',
      'type': 'movie',
      'title': 'The Archive',
      'posterUrl': poster,
      'externalIds': {
        'tmdb': '47',
        'tmdb_adult': 'true',
        ...ContentSafetyPolicy.providerArtwork(poster, ''),
      },
    });
    for (final profile in DistributionProfile.values) {
      final independent = const [
        DistributionProfile.desktop,
        DistributionProfile.androidIndependent,
        DistributionProfile.iosIndependent,
      ].contains(profile);
      ContentSafetyPolicy guest({
        bool optIn = true,
        bool minor = false,
        bool blur = true,
      }) => ContentSafetyPolicy(
        distribution: profile,
        guestDeclared: true,
        deviceAdultOptIn: optIn,
        knownMinor: minor,
        blurSensitiveArtwork: blur,
      );
      expect(guest().allowsSources(title), independent);
      expect(guest().allowsAddonClaim(addon.rating), independent);
      expect(
        guest().artworkFor(title),
        independent ? ArtworkVisibility.blurred : ArtworkVisibility.placeholder,
      );
      expect(
        guest(blur: false).artworkFor(title),
        independent ? ArtworkVisibility.normal : ArtworkVisibility.placeholder,
      );
      expect(
        guest(blur: false).artworkFor(
          title.copyWith(posterUrl: 'https://other.example/test.jpg'),
        ),
        ArtworkVisibility.placeholder,
      );
      expect(guest().allowsRecommendation(title), isFalse);
      for (final policy in [guest(optIn: false), guest(minor: true)]) {
        expect(policy.allowsInstalledAddonSources(title), isFalse);
        expect(policy.allowsAddonClaim(addon.rating), isFalse);
      }
      expect(guest().allowsAddonClaim(ContentRating.explicit), isFalse);
      expect(guest().allowsAddonClaim(ContentRating.prohibited), isFalse);
    }
  });
  test('selected adult catalog video uses ordinary standard streams', () async {
    final addon = NetworkAddon(
      key: 'fixture',
      url: Uri.parse('https://source.example/manifest.json'),
      rawManifest: {
        'id': 'fixture',
        'name': 'Fixture',
        'version': '1.0.0',
        'resources': ['stream'],
        'types': ['movie'],
        'catalogs': [],
      },
      rawCapabilities: null,
      allowLocal: false,
    );
    final transport = AddonTransport(
      fetch:
          (
            uri, {
            required allowLocal,
            required cancellation,
            required maxBytes,
            required accept,
          }) async {
            expect(uri.origin, addon.url.origin);
            const base = 'https://source.example';
            final streams = [
              {'url': '$base/eligible.mp4', 'classification': 'teen'},
              {'url': '$base/unknown.mp4'},
              {'url': '$base/explicit.mp4', 'classification': 'explicit'},
              {
                'url': 'https://other.example/eligible.mp4',
                'classification': 'teen',
              },
              {'externalUrl': '$base/external', 'classification': 'teen'},
            ];
            return AddonPayload(
              Uint8List.fromList(utf8.encode(jsonEncode({'streams': streams}))),
            );
          },
    );
    addTearDown(transport.close);
    final title = MediaItem.fromJson({
      'id': 'tmdb:47',
      'type': 'movie',
      'title': 'The Archive',
      'posterUrl': 'https://metadata.example/unclassified.jpg',
      'externalIds': {'tmdb_adult': 'true'},
    });
    final card = AddonMedia({
      'id': 'tt1234567',
      'type': 'movie',
      'name': 'The Archive',
    }, expectedType: 'movie');
    const episode = AddonEpisode('tt1234567', '', 1, 1, {});
    for (final profile in DistributionProfile.values) {
      final policy = ContentSafetyPolicy(
        distribution: profile,
        adultEligible: true,
        tmdbAdultOptIn: true,
      );
      final playback = AddonPlayback(
        AddonProtocol(transport),
        [addon],
        AddonCancellation(),
        policy: policy,
      );
      final automatic = playback.resolve(
        null,
        card,
        episode,
        libraryItem: title,
      );
      if (profile.allowsAdultDesignatedCatalog) {
        final result = await automatic;
        expect(result.item!.servers, hasLength(3));
        expect(result.item!.posterUrl, isEmpty);
        expect(result.item!.allowedBy(policy), isTrue);
      } else {
        await expectLater(automatic, throwsA(isA<AddonException>()));
      }
      if (profile.allowsOrdinaryMature) {
        final mature = title.copyWith(
          externalIds: {'tmdb_adult': 'false', 'tmdb_certification': '18'},
        );
        final guest = ContentSafetyPolicy(distribution: profile);
        final result = await AddonPlayback(
          AddonProtocol(transport),
          [addon],
          AddonCancellation(),
          policy: guest,
        ).resolve(null, card, episode, libraryItem: mature);
        expect(result.item!.servers, hasLength(3));
        expect(result.item!.allowedBy(guest), isTrue);
        expect(
          result.item!.allowedBy(
            ContentSafetyPolicy(distribution: profile, knownMinor: true),
          ),
          isFalse,
        );
      }
      final selected = playback.resolve(
        null,
        card,
        episode,
        libraryItem: title,
        preferredAddonKey: addon.key,
      );
      if (!profile.allowsSelectedAddonSources) {
        await expectLater(selected, throwsA(isA<AddonException>()));
        continue;
      }
      final result = await selected;
      final item = result.item!;
      expect(
        item.servers.map((server) => server.addonMedia!.url.toString()),
        unorderedEquals([
          'https://source.example/eligible.mp4',
          'https://source.example/unknown.mp4',
          'https://other.example/eligible.mp4',
        ]),
      );
      expect(result.external, [Uri.parse('https://source.example/external')]);
      expect(item.posterUrl, isEmpty);
      expect(item.allowedBy(policy), isTrue);
      expect(
        item.allowedBy(ContentSafetyPolicy(distribution: profile)),
        isFalse,
      );
      expect(
        item.allowedBy(
          ContentSafetyPolicy(
            distribution: profile,
            knownMinor: true,
            adultEligible: true,
            tmdbAdultOptIn: true,
          ),
        ),
        isFalse,
      );
    }
  });
  test(
    'linked reader accepts unlabelled chapters and rejects explicit page labels',
    () async {
      final addon = NetworkAddon(
        key: 'reader',
        url: Uri.parse('https://reader.example/manifest.json'),
        rawManifest: {
          'id': 'reader',
          'name': 'Reader',
          'version': '1.0.0',
          'resources': ['catalog'],
          'types': ['manga'],
          'catalogs': [],
        },
        rawCapabilities: {
          'namespace': 'org.mirushin.addon',
          'version': 1,
          'capabilities': {'reader': 1},
        },
        allowLocal: false,
      );
      var restricted = false;
      final transport = AddonTransport(
        fetch:
            (
              uri, {
              required allowLocal,
              required cancellation,
              required maxBytes,
              required accept,
            }) async {
              return AddonPayload(
                Uint8List.fromList(
                  utf8.encode(
                    jsonEncode({
                      'chapterId': 'verified:1',
                      'pages': [
                        {
                          'url': 'https://cdn.example/generated.png',
                          if (restricted) 'artworkClassification': 'explicit',
                        },
                      ],
                    }),
                  ),
                ),
              );
            },
      );
      addTearDown(transport.close);
      final library = AddonLibrary(
        AddonProtocol(transport),
        addon,
        AddonCancellation(),
      );
      final title = AddonMedia(
        {'id': 'verified', 'type': 'manga', 'name': 'Verified title'},
        expectedType: 'manga',
        extended: true,
      );
      await expectLater(
        addonChapterPages(library, title, 'verified:1'),
        throwsA(isA<AddonException>()),
      );
      expect(
        await addonChapterPages(
          library,
          title,
          'verified:1',
          verifiedLibraryTitle: true,
        ),
        [Uri.parse('https://cdn.example/generated.png')],
      );
      restricted = true;
      await expectLater(
        addonChapterPages(
          library,
          title,
          'verified:1',
          verifiedLibraryTitle: true,
          refresh: true,
        ),
        throwsA(isA<AddonException>()),
      );
    },
  );
}
