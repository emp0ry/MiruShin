import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/domain/sora_browser_links.dart';
import 'package:mirushin/features/addons/domain/sora_models.dart';

String packet(Map<String, dynamic> value) =>
    'module:${Uri.encodeComponent(jsonEncode(value))}';

const page = 'https://catalog.example.org/title.html';
const player =
    'https://player.example.org/video/clip?translations=false&only_episode=true&only_season=true&episode=13';

List<SoraBrowserLink> choices(
  String href, {
  String title = page,
  Set<String> hosts = const {'catalog.example.org', 'player.example.org'},
}) => soraBrowserLinks(
  baseUrl: 'https://catalog.example.org/',
  hosts: hosts,
  source: SoraSearchResult(
    addonId: 'test',
    addonName: 'Fixture',
    title: 'One',
    image: '',
    href: packet({'animeUrl': title}),
    languageCode: 'en',
    query: 'One',
    score: 1,
  ),
  episode: SoraEpisode(
    number: 13,
    href: href,
    title: '',
    description: '',
    image: '',
    duration: '',
  ),
);

void main() {
  test(
    'keeps the supplied episode URL and voice choice, without duplicates',
    () {
      final second = player.replaceFirst('clip', 'clip2');
      final options = choices(
        packet({
          'options': [
            {'iframe_url': 'https://other.example.org/watch'},
            {'iframe_url': player, 'dubbing': 'Voice A'},
            {'iframe_url': player},
            {'iframe_url': second, 'dubbing': 'Voice B'},
          ],
        }),
      );
      expect(options.map((o) => o.label), ['Voice A', 'Voice B']);
      expect(options.map((o) => o.uri.toString()), [player, second]);
      expect(options.every((o) => o.player), isTrue);
    },
  );
  test('the title page must agree with the selection and manifest', () {
    final ep = packet({
      'animeUrl': page,
      'options': [
        {'id': 1234},
      ],
    });
    final result = choices(ep).single;
    expect(result.player, isFalse);
    expect(result.uri.toString(), page);
    expect(choices(ep, title: 'https://catalog.example.org/another'), isEmpty);
    expect(choices(ep, hosts: {}), isEmpty);
    const other = 'https://player.example.org/title';
    expect(choices(packet({'animeUrl': other}), title: other), isEmpty);
  });
  test('no unsafe, unapproved or credential-bearing destinations', () {
    for (final url in [
      'http://player.example.org/video',
      'https://user@player.example.org/video',
      'https://player.example.org/video?auth=private',
      'https://player.example.org/video?episode=1&episode=2',
      'https://player.example.org/video?episode=redacted',
      'https://player.example.org/video#ref',
      'https://player.example.org:8123/video',
      'https://player.example.org/video%0a1',
      'https://127.0.0.1/watch',
      'https://localhost/watch',
      'https://mirushin.emp0ry.com/app/',
      'https://a.workers.dev/watch',
      'https://other.example.org/video',
      'data:text/html,test',
    ]) {
      expect(
        choices(
          packet({
            'options': [
              {'iframe_url': url},
            ],
          }),
          hosts: {
            'player.example.org',
            '127.0.0.1',
            'localhost',
            'a.workers.dev',
            'mirushin.emp0ry.com',
          },
        ),
        isEmpty,
      );
    }
  });
  test('opaque IDs and malformed payloads have no fallback', () {
    for (final href in [
      'id:123',
      'abc:%7B%ff',
      'abc:%7Bbad',
      'https://example.org/',
      'module:%7B%7D',
      'module:%7B%',
    ]) {
      expect(choices(href), isEmpty);
    }
  });
}
