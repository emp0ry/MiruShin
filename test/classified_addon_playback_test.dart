import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
import 'package:mirushin/features/addons/application/addon_playback.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/protocol/addon_media.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:mirushin/shared/models/media_item.dart';

void main() {
  test(
    'adult catalog video requires a selected source and an eligible stream',
    () async {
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
                Uint8List.fromList(
                  utf8.encode(jsonEncode({'streams': streams})),
                ),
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
        await expectLater(
          playback.resolve(null, card, episode, libraryItem: title),
          throwsA(isA<AddonException>()),
        );
        final selected = playback.resolve(
          null,
          card,
          episode,
          libraryItem: title,
          preferredAddonKey: addon.key,
        );
        if (!profile.allowsClassifiedUserVideo) {
          await expectLater(selected, throwsA(isA<AddonException>()));
          continue;
        }
        final result = await selected;
        final item = result.item!;
        final server = item.servers.single;
        expect(server.addonMedia!.url.path, '/eligible.mp4');
        expect(server.addonDownload, isNull);
        expect(result.external, isEmpty);
        expect(item.posterUrl, isEmpty);
        expect(item.allowedBy(policy), isTrue);
        expect(
          item.allowedBy(ContentSafetyPolicy(distribution: profile)),
          isFalse,
        );
        expect(
          () => server.addonMedia!.checkDestination(
            Uri.parse('https://other.example/file'),
          ),
          throwsA(isA<AddonException>()),
        );
      }
    },
  );
}
