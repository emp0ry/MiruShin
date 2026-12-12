import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
import 'package:mirushin/features/metadata/data/tmdb_metadata_provider.dart';
import 'package:mirushin/shared/models/media_item.dart';

const _limited = ContentSafetyPolicy();
const _adult = ContentSafetyPolicy(
  adultEligible: true,
  tmdbAdultOptIn: true,
  aniListAdultOptIn: true,
);
const _store = ContentSafetyPolicy(
  storeEdition: true,
  adultEligible: true,
  tmdbAdultOptIn: true,
  aniListAdultOptIn: true,
);

MediaItem _media(Map<String, String> ids, {List<String> genres = const []}) =>
    MediaItem(
      id: 'fixture',
      title: 'Fixture',
      originalTitle: 'Fixture',
      overview: '',
      type: MediaType.anime,
      year: 2025,
      posterUrl: '',
      backdropUrl: '',
      rating: 8,
      genres: genres,
      sourceProvider: 'Fixture',
      externalIds: ids,
      statusLabel: '',
    );

void main() {
  test('reviewed fields admit only the known eligible catalog record', () {
    const cdn =
        'https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/'
        'bx8861-DZKseZpdtBwp.jpg';
    const media = MediaItem(
      id: 'anilist:8861',
      title: 'Yosuga no Sora',
      originalTitle: 'ヨスガノソラ',
      overview: 'The provider description remains independently unclassified.',
      type: MediaType.anime,
      year: 2010,
      posterUrl: cdn,
      backdropUrl: 'https://fixture.test/unreviewed-banner.jpg',
      rating: 7,
      genres: ['Drama', 'Ecchi'],
      sourceProvider: 'AniList',
      externalIds: {'anilist': '8861', 'anilist_is_adult': 'true'},
      statusLabel: 'FINISHED',
    );
    const eligibleWeb = ContentSafetyPolicy(
      distribution: DistributionProfile.officialWeb,
      adultEligible: true,
      aniListAdultOptIn: true,
    );
    const eligibleStore = ContentSafetyPolicy(
      distribution: DistributionProfile.appleAppStore,
      adultEligible: true,
      aniListAdultOptIn: true,
    );
    expect(eligibleWeb.allowsMedia(media), isTrue);
    expect(eligibleWeb.forDisplay(media).overview, contains('grandparents'));
    expect(eligibleWeb.forDisplay(media).posterUrl, isEmpty);
    expect(eligibleWeb.forDisplay(media).backdropUrl, isEmpty);
    expect(eligibleWeb.reviewedPosterFor(media)?.url, cdn);
    expect(
      eligibleWeb.reviewedPosterFor(
        media.copyWith(posterUrl: 'https://fixture.test/changed.jpg'),
      ),
      isNull,
    );
    expect(eligibleWeb.allowsSources(media), isFalse);
    expect(eligibleWeb.allowsClassifiedUserVideo(media), isFalse);
    for (final policy in [_limited, eligibleStore]) {
      expect(policy.allowsMedia(media), isFalse);
      expect(policy.forDisplay(media).overview, isEmpty);
      expect(policy.reviewedPosterFor(media), isNull);
    }
    expect(
      eligibleWeb.allowsMedia(media.copyWith(genres: ['Hentai'])),
      isFalse,
    );
  });

  test(
    'adult metadata preserves bibliographic fields but blocks unclassified artwork and sources',
    () {
      final item = _media({'tmdb_adult': 'true'}).copyWith(
        overview: 'Discard this unclassified text',
        posterUrl: 'https://fixture.test/poster',
        backdropUrl: 'https://fixture.test/banner',
      );
      for (final profile in [
        DistributionProfile.appleAppStore,
        DistributionProfile.googlePlay,
        DistributionProfile.microsoftStore,
        DistributionProfile.officialWeb,
        DistributionProfile.desktop,
        DistributionProfile.androidIndependent,
        DistributionProfile.iosIndependent,
        DistributionProfile.iosNotarized,
      ]) {
        final policy = ContentSafetyPolicy(
          distribution: profile,
          adultEligible: true,
          tmdbAdultOptIn: true,
        );
        expect(policy.allowsMedia(item), isTrue);
        expect(policy.allowsSources(item), isFalse);
        expect(policy.allowsRecommendation(item), isFalse);
        final card = policy.forDisplay(item);
        expect(card.title, 'Fixture');
        expect(card.originalTitle, 'Fixture');
        expect(
          (card.id, card.year, card.externalIds),
          (item.id, item.year, item.externalIds),
        );
        expect([
          card.overview,
          card.posterUrl,
          card.backdropUrl,
        ], everyElement(isEmpty));
      }
    },
  );

  test('eligible profiles retain screened bibliographic aliases', () {
    final item = _media({'tmdb_adult': 'true'}).copyWith(
      aliases: [
        'Fixture',
        '<i>Festival Title</i>',
        'Festival Title',
        'https://fixture.test/redirect',
        'Studio &amp; Co.',
        'Explicit Sex Collection',
      ],
    );
    for (final profile in DistributionProfile.values) {
      final policy = ContentSafetyPolicy(
        distribution: profile,
        adultEligible: true,
        tmdbAdultOptIn: true,
      );
      expect(
        policy.forDisplay(item).aliases,
        profile.showsExtendedAdultDetails
            ? ['Festival Title', 'Studio & Co.']
            : isEmpty,
      );
      expect(
        policy
            .forDisplay(
              item.copyWith(
                externalIds: {
                  ...item.externalIds,
                  'title_classification': 'explicit',
                },
              ),
            )
            .aliases,
        isEmpty,
      );
    }
    expect(_limited.forDisplay(item).aliases, isEmpty);
  });

  test('artwork and description evidence must match the individual field', () {
    const overview = 'An archivist returns to an isolated village.';
    const poster = 'https://fixture.test/poster';
    const backdrop = 'https://fixture.test/banner';
    final item =
        _media(
          {
            'tmdb_adult': 'true',
            'description_classification': 'mature',
            'classified_description_sha256': sha256
                .convert(utf8.encode(overview))
                .toString(),
            'poster_classification': 'sensitive',
            'poster_classified_url': poster,
            'backdrop_classification': 'explicit',
            'backdrop_classified_url': backdrop,
          },
          genres: ['Drama', 'Thriller'],
        ).copyWith(
          title: '<i>Village Archive</i>',
          overview: overview,
          posterUrl: poster,
          backdropUrl: backdrop,
        );
    for (final profile in DistributionProfile.values.where(
      (profile) => profile.allowsNeutralAdultMetadata,
    )) {
      final policy = ContentSafetyPolicy(
        distribution: profile,
        adultEligible: true,
        tmdbAdultOptIn: true,
      );
      final presentation = policy.forDisplay(item, supportsBlur: true);
      expect(presentation.title, 'Village Archive');
      expect(presentation.overview, overview);
      expect(presentation.genres, ['Drama', 'Thriller']);
      expect(presentation.posterUrl, poster);
      expect(presentation.backdropUrl, isEmpty);
      expect(policy.artworkFor(item), ArtworkVisibility.blurred);
      expect(
        policy.artworkFor(
          item.copyWith(posterUrl: 'https://fixture.test/other'),
        ),
        ArtworkVisibility.placeholder,
      );
      expect(
        policy
            .forDisplay(
              item.copyWith(overview: 'Unclassified replacement text'),
            )
            .overview,
        isEmpty,
      );
      final reveal = ContentSafetyPolicy(
        distribution: profile,
        adultEligible: true,
        tmdbAdultOptIn: true,
        blurSensitiveArtwork: false,
      );
      expect(reveal.artworkFor(item), ArtworkVisibility.normal);
      expect(
        reveal.artworkFor(item, backdrop: true),
        ArtworkVisibility.placeholder,
      );
      expect(reveal.allowsSources(item), isFalse);
    }
    expect(_limited.forDisplay(item).title, 'Age-restricted title');
    expect(
      _adult.forDisplay(item.copyWith(title: 'Hentai catalog fixture')).title,
      'Age-restricted title',
    );
    expect(
      _adult.forDisplay(item.copyWith(title: 'Sex Education Archive')).title,
      'Sex Education Archive',
    );
  });

  test('confirmed device age enables opt-in for AniList only', () {
    const policy = ContentSafetyPolicy(
      distribution: DistributionProfile.appleAppStore,
      deviceAdultConfirmed: true,
      aniListAdultOptIn: true,
      tmdbAdultOptIn: true,
    );
    expect(policy.allowsAniListAdult, isTrue);
    expect(policy.allowsTmdbAdult, isFalse);
    expect(policy.allowsSources(_media({'anilist_is_adult': 'true'})), isFalse);
  });

  test('artwork choices are independent of record and source visibility', () {
    final sensitive = _media({
      'anilist_is_adult': 'false',
      'artwork_classification': 'sensitive',
    }).copyWith(posterUrl: 'https://fixture.test/poster');
    final explicit = sensitive.copyWith(
      externalIds: {
        ...sensitive.externalIds,
        'artwork_classification': 'explicit',
      },
    );
    expect(_limited.allowsSources(sensitive), isTrue);
    expect(_limited.forDisplay(sensitive).posterUrl, isEmpty);
    expect(_adult.artworkFor(sensitive), ArtworkVisibility.blurred);
    expect(_adult.forDisplay(sensitive).posterUrl, isEmpty);
    expect(
      _adult.forDisplay(sensitive, supportsBlur: true).posterUrl,
      sensitive.posterUrl,
    );
    const noBlur = ContentSafetyPolicy(
      adultEligible: true,
      blurSensitiveArtwork: false,
    );
    expect(noBlur.artworkFor(sensitive), ArtworkVisibility.normal);
    expect(noBlur.artworkFor(explicit), ArtworkVisibility.placeholder);
    expect(noBlur.forDisplay(explicit, supportsBlur: true).posterUrl, isEmpty);
  });

  test('TMDB omits include_adult for detail, videos and trending', () async {
    final paths = <String, RequestOptions>{};
    final dio = Dio(BaseOptions(baseUrl: 'https://fixture.example.com'));
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          paths[request.path] = request;
          handler.resolve(
            Response(
              requestOptions: request,
              data: switch (request.path) {
                '/authentication' => {'success': true},
                '/movie/1' => {'id': 1, 'title': 'Fixture', 'adult': false},
                _ => {'results': []},
              },
            ),
          );
        },
      ),
    );
    final provider = TmdbMetadataProvider(
      readAccessToken: 'local-fixture',
      dio: dio,
      policy: _adult,
    );
    expect(await provider.getDetails('tmdb:movie:1'), isNotNull);
    await provider.getTrending();
    expect(await provider.verifyCredentials(), isTrue);
    expect(
      paths['/authentication']?.headers['Authorization'],
      'Bearer local-fixture',
    );
    expect(
      paths['/movie/1']?.queryParameters['append_to_response'],
      'release_dates',
    );
    expect(paths, contains('/trending/all/week'));
    for (final request in paths.values) {
      expect(request.queryParameters, isNot(contains('include_adult')));
    }
  });
  test(
    'provider fields and precedence remain intact after a cache roundtrip',
    () {
      final cases =
          <(String, Map<String, String>, List<String>, (bool, bool, bool))>[
            ('TMDB general', {'tmdb_adult': 'false'}, [], (true, true, true)),
            ('TMDB adult', {'tmdb_adult': 'true'}, [], (false, true, false)),
            (
              'TMDB ordinary mature',
              {'tmdb_adult': 'false', 'tmdb_certification': 'TV-MA'},
              [],
              (true, true, false),
            ),
            (
              'AniList adult',
              {'anilist_is_adult': 'true'},
              [],
              (false, true, false),
            ),
            (
              'AniList explicit',
              {'anilist_is_adult': 'true'},
              ['Hentai'],
              (false, false, false),
            ),
            ('MAL white', {'mal_nsfw': 'white'}, [], (true, true, true)),
            (
              'MAL gray without rating',
              {'mal_nsfw': 'gray'},
              [],
              (false, true, false),
            ),
            (
              'MAL mature',
              {'mal_nsfw': 'gray', 'mal_rating': 'r+'},
              [],
              (true, true, false),
            ),
            (
              'MAL white with RX',
              {'mal_nsfw': 'white', 'mal_rating': 'rx'},
              [],
              (false, false, false),
            ),
            ('MAL black', {'mal_nsfw': 'black'}, [], (false, false, false)),
            (
              'Shikimori mature',
              {'shikimori_rating': 'r_plus'},
              ['Drama'],
              (true, true, false),
            ),
            (
              'Shikimori explicit despite AniList flag',
              {'shikimori_rating': 'rx', 'anilist_is_adult': 'false'},
              [],
              (false, false, false),
            ),
            (
              'Missing classification',
              {'mal': '7'},
              ['Drama'],
              (false, false, false),
            ),
            (
              'Ambiguous classification',
              {'mal_nsfw': 'maybe'},
              [],
              (false, false, false),
            ),
          ];
      for (final (name, ids, genres, expected) in cases) {
        final item = MediaItem.fromJson(_media(ids, genres: genres).toJson());
        expect(
          (
            _limited.allowsMedia(item),
            _adult.allowsMedia(item),
            _store.allowsMedia(item),
          ),
          expected,
          reason: name,
        );
      }
    },
  );

  test('a tracker preference and a TMDB request cannot confer adulthood', () {
    const trackerOnly = ContentSafetyPolicy(
      aniListAdultOptIn: true,
      tmdbAdultOptIn: true,
    );
    const adultWithoutConsent = ContentSafetyPolicy(adultEligible: true);
    for (final policy in [trackerOnly, adultWithoutConsent]) {
      expect(policy.allowsMedia(_media({'anilist_is_adult': 'true'})), isFalse);
      expect(policy.allowsMedia(_media({'tmdb_adult': 'true'})), isFalse);
    }
  });

  test('a later response cannot downgrade a known classification', () {
    final metadata = ContentSafetyPolicy.mergeClassifications(
      {
        'anilist_is_adult': 'true',
        'mal_nsfw': 'black',
        'poster_classification': 'explicit',
      },
      {
        'anilist_is_adult': 'false',
        'mal_nsfw': 'white',
        'mal_rating': 'pg',
        'poster_classification': 'general',
      },
    );
    expect(metadata['anilist_is_adult'], 'true');
    expect(metadata['mal_nsfw'], 'black');
    expect(metadata['poster_classification'], 'explicit');
    expect(_adult.allowsMedia(_media(metadata)), isFalse);
  });

  test(
    'TMDB queries request the safe catalog and reject unexpected results',
    () async {
      for (final (policy, expected) in [
        (_limited, [1]),
        (_adult, [1, 2]),
        (_store, [1]),
      ]) {
        final dio = Dio(BaseOptions(baseUrl: 'https://fixture.example.com'));
        final requests = <RequestOptions>[];
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (request, handler) {
              requests.add(request);
              handler.resolve(
                Response(
                  requestOptions: request,
                  data: {
                    'results': [
                      {'id': 1, 'title': 'General', 'adult': false},
                      {'id': 2, 'title': 'Adult-designated', 'adult': true},
                      {'id': 3, 'title': 'Unknown'},
                    ],
                  },
                ),
              );
            },
          ),
        );
        final client = TmdbMetadataProvider(
          readAccessToken: 'local-fixture',
          dio: dio,
          policy: policy,
        );
        final items = await client.discoverPageAdvanced(
          filter: 'Popular',
          type: MediaType.movie,
          page: 1,
        );
        expect(
          requests.single.queryParameters['include_adult'],
          policy.allowsTmdbAdult,
        );
        expect(
          items.map((item) => int.parse(item.externalIds['tmdb']!)),
          expected,
        );
        dio.close();
      }
    },
  );
}
