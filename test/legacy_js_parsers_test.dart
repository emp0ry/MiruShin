import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';
import 'package:mirushin/features/addons/domain/legacy_js_parsers.dart';

void main() {
  group('Legacy Web video', () {
    const insecure = {'streamUrl': 'http://example.org/video'};
    const headers = {
      'streamUrl': 'https://example.org/stream',
      'headers': {'Referer': 'https://example.org/'},
    };
    const valid = {'streamUrl': 'https://example.org/watch.m3u8'};
    test('retains only compatible links in a mixed response', () {
      final streams = parseLegacyWebStreams([headers, insecure, valid]);
      expect(streams.single.url, valid['streamUrl']);
    });

    for (final (payload, reason) in [
      ([insecure], 'HTTP video'),
      ([headers], 'Could not verify the video link'),
      (
        [
          {
            ...headers,
            'headers': {'Authorization': 'secret'},
          },
        ],
        'custom video headers',
      ),
      ([], 'No playable video'),
      (
        [
          {'streamUrl': 'https://user@example.org/watch'},
        ],
        'No playable video',
      ),
    ]) {
      test('explains $reason without exposing the URL for $payload', () {
        expect(
          () => parseLegacyWebStreams(payload),
          throwsA(
            isA<LegacyJsAddonException>().having(
              (e) => e.message,
              'message',
              allOf(contains(reason), isNot(contains('example.org'))),
            ),
          ),
        );
      });
    }
  });

  test('search parser handles stringified JSON and scores title matches', () {
    final List<LegacyJsSearchResult> results = parseLegacyJsSearchResults(
      payload:
          '[{"title":"Frieren Beyond Journey End","image":"poster.jpg","href":"/frieren"}]',
      addonId: 'addon',
      addonName: 'Demo',
      languageCode: 'en',
      query: 'Frieren',
      titleVariants: const <LegacyJsTitleVariant>[
        LegacyJsTitleVariant(languageCode: 'en', title: 'Frieren'),
      ],
    );

    expect(results, hasLength(1));
    expect(results.single.href, '/frieren');
    expect(results.single.score, greaterThan(0.8));
  });

  test(
    'web search resolves artwork without rewriting the addon identifier',
    () {
      String cover(String image, {String base = 'https://addon.example/'}) {
        const href = 'opaque:release-id';
        final result = parseLegacyJsSearchResults(
          payload: [
            {'title': 'Show', 'poster': image, 'href': href},
          ],
          addonId: 'addon',
          addonName: 'Demo',
          imageBaseUrl: base,
          languageCode: 'en',
          query: 'Show',
          titleVariants: const [],
        ).single;
        expect(result.href, href);
        return result.image;
      }

      expect(cover('/cover.webp'), 'https://addon.example/cover.webp');
      expect(
        cover('//cdn.example/poster.jpg'),
        'https://cdn.example/poster.jpg',
      );
      expect(
        cover('https://cdn.example/image?a=1&amp;b=2'),
        'https://cdn.example/image?a=1&b=2',
      );
      expect(cover('art.jpg', base: ''), isEmpty);
      expect(cover(''), isEmpty);
    },
  );

  test('episode parser sorts episodes and keeps metadata', () {
    final List<LegacyJsEpisode> episodes = parseLegacyJsEpisodes(
      <String, dynamic>{
        'episodes': <Map<String, dynamic>>[
          <String, dynamic>{
            'number': 2,
            'href': 'ep-2',
            'title': 'Second',
            'description': 'Mini description',
          },
          <String, dynamic>{'number': 1, 'href': 'ep-1', 'title': 'First'},
        ],
      },
    );

    expect(episodes.map((LegacyJsEpisode episode) => episode.href), <String>[
      'ep-1',
      'ep-2',
    ]);
    expect(episodes.last.description, 'Mini description');
  });

  test('episode parser preserves source order when episode numbers reset', () {
    final List<LegacyJsEpisode> episodes = parseLegacyJsEpisodes(
      <String, dynamic>{
        'episodes': <Map<String, dynamic>>[
          <String, dynamic>{'number': 1, 'href': 's1-e1'},
          <String, dynamic>{'number': 2, 'href': 's1-e2'},
          <String, dynamic>{'number': 1, 'href': 's2-e1'},
          <String, dynamic>{'number': 2, 'href': 's2-e2'},
        ],
      },
    );

    expect(episodes.map((LegacyJsEpisode episode) => episode.href), <String>[
      's1-e1',
      's1-e2',
      's2-e1',
      's2-e2',
    ]);
  });

  test('stream parser accepts streams, headers, and subtitles', () {
    final List<LegacyJsStreamCandidate> streams = parseLegacyJsStreamCandidates(
      <String, dynamic>{
        'streams': <Map<String, dynamic>>[
          <String, dynamic>{
            'title': 'Server A',
            'streamUrl': 'https://cdn.example.com/video.m3u8',
            'headers': <String, dynamic>{'Referer': 'https://source.example'},
            'subtitles': <Map<String, dynamic>>[
              <String, dynamic>{
                'url': 'https://cdn.example.com/en.vtt',
                'language': 'en',
                'label': 'English',
              },
            ],
          },
        ],
      },
    );

    expect(streams, hasLength(1));
    expect(streams.single.url, contains('.m3u8'));
    expect(streams.single.headers['Referer'], 'https://source.example');
    expect(streams.single.subtitles.single.label, 'English');
  });

  test('title similarity prefers exact and contains matches', () {
    expect(legacyJsTitleSimilarity('Spirited Away', 'Spirited Away'), 1);
    expect(
      legacyJsTitleSimilarity('Spirited Away Movie 2001', 'Spirited Away'),
      greaterThan(0.8),
    );
    expect(
      legacyJsTitleSimilarity('Completely Different', 'Spirited Away'),
      lessThan(0.5),
    );
  });
}
