import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/domain/sora_models.dart';
import 'package:mirushin/features/addons/domain/sora_parsers.dart';
import 'package:mirushin/features/metadata/domain/anime_episode_metadata.dart';
import 'package:mirushin/features/watch/application/watch_session.dart';
import 'package:mirushin/features/watch/presentation/watch_episode_tile.dart';
import 'package:mirushin/shared/models/media_item.dart';

void main() {
  const media = 'https://video.example.org/video.mp4';
  const nativeHints = {
    'User-Agent': 'Native',
    'Referer': 'https://example.org/',
  };
  const direct = {'streamUrl': media, 'headers': nativeHints, 'title': 'Voice'};
  test(
    'only exact media from the public document drops native header hints',
    () {
      final candidate = parseSoraWebStreams(
        [direct],
        directMedia: {media},
      ).single;
      expect(candidate.headers, isEmpty);
      expect(candidate.raw.containsKey('headers'), isFalse);
      expect(candidate.url, media);
      expect(
        () => parseSoraWebStreams([direct], directMedia: {'$media?other'}),
        throwsA(isA<SoraAddonException>()),
      );
    },
  );
  test('only missing document proof requests a new playlist', () {
    expect(
      () => parseSoraWebStreams([direct]),
      throwsA(isA<SoraUnverifiedVideoLink>()),
    );
    expect(
      () => parseSoraWebStreams([
        {
          ...direct,
          'headers': {...nativeHints, 'Cookie': 'private'},
        },
      ]),
      throwsA(
        allOf(isA<SoraAddonException>(), isNot(isA<SoraUnverifiedVideoLink>())),
      ),
    );
  });

  test(
    'a playlist retry retains the episode and refuses an ambiguous replacement',
    () {
      final episode = parseSoraEpisodes([
        {'href': 'old', 'number': 5, 'season': 2},
      ]).single.copyWith(metadataTitle: 'Title');
      final rotated = episode.copyWith(href: 'new', metadataTitle: '');
      final other = rotated.copyWith(raw: {'season': 1});
      expect(refreshedSoraEpisode(episode, [other]), isNull);
      final selected = refreshedSoraEpisode(episode, [other, rotated]);
      expect(selected?.href, 'new');
      expect(selected?.metadataTitle, 'Title');
      expect(
        refreshedSoraEpisode(episode, [
          rotated,
          rotated.copyWith(href: 'third'),
        ]),
        isNull,
      );
      expect(refreshedSoraEpisode(episode, [rotated, episode])?.href, 'old');
    },
  );

  test('a native origin hint must match the referring site', () {
    for (final origin in ['https://example.org', 'https://other.example.org']) {
      final candidate = {
        ...direct,
        'headers': {...nativeHints, 'Origin': origin},
      };
      List<SoraStreamCandidate> parse() =>
          parseSoraWebStreams([candidate], directMedia: {media});
      if (origin == 'https://example.org') {
        expect(parse().single.headers, isEmpty);
      } else {
        expect(parse, throwsA(isA<SoraAddonException>()));
      }
    }
  });

  test(
    'the browser never forwards or silently discards authentication requirements',
    () {
      for (final header in ['Cookie', 'Authorization', 'Origin', 'X-Token']) {
        expect(
          () => parseSoraWebStreams(
            [
              {
                ...direct,
                'headers': {...nativeHints, header: 'test'},
              },
            ],
            directMedia: {media},
          ),
          throwsA(isA<SoraAddonException>()),
        );
      }
    },
  );
  test(
    'multiple document qualities retain their labels without native headers',
    () {
      const second = 'https://video.example.org/small.mp4';
      final choices = parseSoraWebStreams(
        {
          'streams': [
            {...direct, 'url1080': media, 'url360': second},
          ],
        },
        directMedia: {media, second},
      );
      expect(choices.map((c) => c.raw['quality']), ['1080p', '360p']);
      expect(choices.every((c) => c.headers.isEmpty), isTrue);
    },
  );
  test(
    'episode previews use the next distinct image and respect disabled external visuals',
    () {
      const item = MediaItem(
        id: 'test',
        title: 'Test',
        originalTitle: 'Test',
        overview: '',
        type: MediaType.anime,
        year: 2026,
        posterUrl: 'poster',
        backdropUrl: '',
        rating: 0,
        genres: [],
        sourceProvider: 'test',
        externalIds: {},
        statusLabel: '',
      );
      List<String> previews(bool allow) => watchEpisodeImageUrls(
        episode: const SoraEpisode(
          number: 7,
          href: 'episode',
          title: '',
          image: 'module',
          description: '',
          duration: '',
          metadataImage: 'secondary',
        ),
        metadata: const AnimeEpisodeMetadata(
          aniZipImage: 'first',
          aniListThumbnail: ' secondary ',
        ),
        tmdbMetadata: null,
        item: item,
        allowExternalVisuals: allow,
      );
      expect(previews(true), ['first', 'secondary', 'module', 'poster']);
      expect(previews(false), ['module']);
    },
  );
}
