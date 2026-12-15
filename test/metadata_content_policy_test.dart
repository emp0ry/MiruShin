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

MediaItem _media(
  Map<String, String> ids, {
  List<String> genres = const [],
  String id = 'fixture',
  String source = 'Fixture',
  MediaType type = MediaType.anime,
}) => MediaItem(
  id: id,
  title: 'Fixture',
  originalTitle: 'Fixture',
  overview: '',
  type: type,
  year: 2025,
  posterUrl: '',
  backdropUrl: '',
  rating: 8,
  genres: genres,
  sourceProvider: source,
  externalIds: ids,
  statusLabel: '',
);

void main() {
  test('provider synopses scale across admitted adult catalog records', () {
    final cases = [
      (
        id: 'anilist:101',
        source: 'AniList',
        type: MediaType.anime,
        flags: {'anilist': '101', 'anilist_is_adult': 'true'},
      ),
      (
        id: 'anilist:manga:102',
        source: 'AniList Manga',
        type: MediaType.manga,
        flags: {'anilist': '102', 'anilist_is_adult': 'true'},
      ),
      (
        id: 'mal:manga:103',
        source: 'MyAnimeList',
        type: MediaType.manga,
        flags: {'mal': '103', 'mal_nsfw': 'gray'},
      ),
      (
        id: 'tmdb:movie:201',
        source: 'TMDB',
        type: MediaType.movie,
        flags: {'tmdb': '201', 'tmdb_adult': 'true'},
      ),
      (
        id: 'tmdb:tv:202',
        source: 'TMDB',
        type: MediaType.series,
        flags: {'tmdb': '202', 'tmdb_adult': 'true'},
      ),
    ];
    const web = ContentSafetyPolicy(
      distribution: DistributionProfile.officialWeb,
      adultEligible: true,
      tmdbAdultOptIn: true,
      aniListAdultOptIn: true,
    );
    const noAniListAdult = ContentSafetyPolicy(
      distribution: DistributionProfile.officialWeb,
      adultEligible: true,
      tmdbAdultOptIn: true,
    );
    for (final (id: id, source: source, type: type, flags: flags) in cases) {
      final media = _media(flags, id: id, source: source, type: type).copyWith(
        overview: '<i>Two students</i> start a detective club.',
        posterUrl: 'https://fixture.test/unclassified.jpg',
      );
      expect(web.allowsMedia(media), isTrue);
      expect(
        web.forDisplay(media).overview,
        'Two students start a detective club.',
      );
      expect(web.forDisplay(media).posterUrl, isEmpty);
      expect(web.allowsSources(media), isFalse);
      expect(_limited.forDisplay(media).overview, isEmpty);
      expect(_store.forDisplay(media).overview, isEmpty);
      expect(
        web
            .forDisplay(
              media.copyWith(
                externalIds: {
                  ...flags,
                  'description_classification': 'explicit',
                },
              ),
            )
            .overview,
        isEmpty,
      );
      const documentary =
          'A documentary discusses pornography and sexual violence.';
      expect(
        web.forDisplay(media.copyWith(overview: documentary)).overview,
        documentary,
      );
      expect(web.allowsMedia(media.copyWith(genres: ['Hentai'])), isTrue);
      if (source.startsWith('AniList')) {
        expect(noAniListAdult.allowsMedia(media), isFalse);
      }
      if (type != MediaType.manga) {
        final ordinaryLabel = media.copyWith(genres: ['Ecchi']);
        expect(web.allowsMedia(ordinaryLabel), isTrue);
        expect(web.allowsClassifiedUserVideo(ordinaryLabel), isTrue);
      }
    }
  });

  test('independent catalog cover is exact, asset-specific and blurred', () {
    final adult =
        _media(
          {'anilist': '991', 'anilist_is_adult': 'true', 'mal': '44'},
          id: 'anilist:991',
          source: 'AniList',
        ).copyWith(
          posterUrl: 'https://fixture.test/original.jpg',
          backdropUrl: 'https://fixture.test/original-banner.jpg',
        );
    const cover = 'https://cdn.myanimelist.net/images/anime/123/42.jpg';
    final alternate = _media(
      {'mal': '44', 'mal_nsfw': 'white'},
      id: 'mal:44',
      source: 'MyAnimeList',
    ).copyWith(posterUrl: cover);
    final presentation = _adult.withAlternateCatalogCover(adult, alternate);
    expect(_adult.artworkFor(presentation), ArtworkVisibility.blurred);
    expect(_adult.forDisplay(presentation).posterUrl, isEmpty);
    expect(
      _adult.forDisplay(presentation, supportsBlur: true).posterUrl,
      cover,
    );
    expect(
      _adult.forDisplay(presentation, supportsBlur: true).backdropUrl,
      isEmpty,
    );
    expect(
      _adult.allowsSources(presentation),
      _adult.distribution.allowsAdultDesignatedCatalog,
    );
    expect(_limited.alternateCatalogCover(adult), isNull);
    for (final untrusted in [
      _media(
        alternate.externalIds,
        id: 'mal:4',
        source: 'MyAnimeList',
      ).copyWith(posterUrl: cover),
      _media(
        alternate.externalIds,
        id: 'mal:manga:44',
        source: 'MyAnimeList',
        type: MediaType.manga,
      ).copyWith(posterUrl: cover),
      alternate.copyWith(posterUrl: 'https://fixture.test/replacement.jpg'),
      alternate.copyWith(externalIds: {'mal': '44', 'mal_nsfw': 'black'}),
    ]) {
      expect(_adult.withAlternateCatalogCover(adult, untrusted), same(adult));
    }
  });

  test('Shikimori supplies only its own exact rated anime cover', () {
    final adult = _media(
      {'anilist': '991', 'anilist_is_adult': 'true', 'mal': '44'},
      id: 'anilist:991',
      source: 'AniList',
    );
    const ids = {
      'shikimori': '72',
      'mal': '44',
      'shikimori_rating': 'r_plus',
      'shikimori_is_censored': 'false',
    };
    final rated =
        _media(
          ids,
          id: 'shikimori:72',
          source: 'Shikimori',
          genres: ['Ecchi'],
        ).copyWith(
          posterUrl: 'https://shikimori.io/uploads/poster/animes/72/main.jpg',
        );
    final presentation = _adult.withAlternateCatalogCover(adult, rated);
    expect(_adult.artworkFor(presentation), ArtworkVisibility.blurred);
    expect(
      _adult.forDisplay(presentation, supportsBlur: true).posterUrl,
      rated.posterUrl,
    );
    for (final flags in [
      {...ids, 'mal': '45'},
      {...ids, 'shikimori_rating': 'rx'},
      {...ids, 'shikimori_rating': ''},
      {...ids, 'shikimori_is_censored': 'true'},
    ]) {
      expect(
        _adult.withAlternateCatalogCover(
          adult,
          rated.copyWith(externalIds: flags),
        ),
        same(adult),
      );
    }
  });

  test(
    'adult records retain catalog fields while the profile controls source access',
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
        expect(
          policy.allowsSources(item),
          profile.allowsAdultDesignatedCatalog,
        );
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
            ? [
                'Festival Title',
                'https://fixture.test/redirect',
                'Studio & Co.',
                'Explicit Sex Collection',
              ]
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
      expect(reveal.allowsSources(item), profile.allowsAdultDesignatedCatalog);
    }
    expect(_limited.forDisplay(item).title, 'Age-restricted title');
    expect(
      _adult.forDisplay(item.copyWith(title: 'Hentai catalog fixture')).title,
      'Hentai catalog fixture',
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

  test(
    'provider grades, not prose, control unseen titles and source eligibility',
    () {
      const samples = [
        'The surgeon discusses breast anatomy and reproductive health.',
        'The survivor reports sexual violence, abuse and trauma.',
        'A museum exhibit addresses artistic nudity and mature relationships.',
        'A monster tale depicts horror, violence, and gore.',
        'A therapist discusses psychosexual development and PTSD.',
        'Essex sextet: sexagesimal notation, punctuation… and names with XXX.',
        'Сюжет исследует насилие, сексуальность и травму.',
        '性教育と暴力の記憶。「ポルノ」という語をめぐる議論。',
        'تتناول القصة العُنف والصحة النّفسية والعلاقات.',
        'فارسی: نیم‌فاصله، سلامت و روابط انسانی',
      ];
      for (final overview in samples) {
        final ordinary = _media({
          'anilist_is_adult': 'false',
        }).copyWith(title: 'Unseen work', overview: overview);
        final mature = _media({
          'tmdb_adult': 'false',
          'tmdb_certification': 'TV-MA',
        }).copyWith(title: 'Unseen series', overview: overview);
        final documentary = _media(
          {'tmdb_adult': 'true', 'tmdb': '42'},
          id: 'tmdb:movie:42',
          source: 'TMDB',
          type: MediaType.movie,
        ).copyWith(overview: overview);
        for (final work in [ordinary, mature]) {
          expect(_limited.allowsMedia(work), isTrue, reason: overview);
          expect(_limited.allowsSources(work), isTrue, reason: overview);
          expect(_limited.forDisplay(work).overview, overview);
        }
        expect(_adult.allowsSelectedAddonSources(documentary), isTrue);
        expect(_adult.forDisplay(documentary).overview, overview);
        expect(_limited.allowsInstalledAddonSources(documentary), isFalse);
        expect(
          _adult.allowsMedia(
            _media({'mal_nsfw': 'black'}).copyWith(overview: overview),
          ),
          isFalse,
        );
      }
    },
  );

  test(
    'technical cleanup strips embeds while a field veto leaves source access intact',
    () {
      final item = _media({'anilist_is_adult': 'false'}).copyWith(
        overview:
            '<p>性教育 &amp; folklore<br>نیم‌فاصله</p>'
            '<script>unsafe script</script><iframe src="https://example.invalid"></iframe>'
            '<a href="javascript:unsafe()">visible label</a>\u202e!',
      );
      final display = _limited.forDisplay(item);
      expect(display.overview, '性教育 & folklore\nنیم‌فاصلهvisible label!');
      final restrictedField = item.copyWith(
        externalIds: {
          ...item.externalIds,
          'description_classification': 'prohibited',
        },
      );
      expect(_limited.forDisplay(restrictedField).overview, isEmpty);
      expect(_limited.allowsSources(restrictedField), isTrue);
    },
  );

  test(
    'canonical identity keeps unrelated foreign ratings from controlling a work',
    () {
      final item = _media(
        {
          'anilist': '23',
          'anilist_is_adult': 'false',
          'mal': '78',
          'mal_nsfw': 'black',
        },
        id: 'anilist:23',
        source: 'AniList',
      );
      expect(_limited.allowsSources(item), isTrue);
      final flagged = _media(
        {
          'mal': '78',
          'mal_nsfw': 'black',
          'anilist': '23',
          'anilist_is_adult': 'false',
        },
        id: 'mal:78',
        source: 'MyAnimeList',
      );
      expect(
        _adult.allowsInstalledAddonSources(flagged),
        _adult.distribution.allowsAdultDesignatedCatalog,
      );
      expect(
        _adult.allowsInstalledAddonSources(
          flagged.copyWith(
            externalIds: {...flagged.externalIds, 'mal_rating': 'rx'},
          ),
        ),
        isFalse,
      );
      expect(_limited.allowsMedia(flagged), isFalse);
      expect(
        ContentSafetyPolicy.classifyMal(null, 'pg_13'),
        ContentRating.teen,
      );
      expect(
        ContentSafetyPolicy.classifyTmdb(null, 'TV-14'),
        ContentRating.teen,
      );
    },
  );

  test(
    'exact independent catalog can fill both artwork slots without changing source policy',
    () {
      final target = _media(
        {'mal': '77', 'mal_nsfw': 'gray', 'anilist': '44'},
        id: 'mal:manga:77',
        source: 'MyAnimeList',
        type: MediaType.manga,
      );
      final alternate =
          _media(
            {'mal': '77', 'anilist': '44', 'anilist_is_adult': 'false'},
            id: 'anilist:manga:44',
            source: 'AniList Manga',
            type: MediaType.manga,
          ).copyWith(
            posterUrl:
                'https://s4.anilist.co/file/anilistcdn/media/manga/cover/synthetic.png',
            backdropUrl:
                'https://s4.anilist.co/file/anilistcdn/media/manga/banner/synthetic.jpg',
          );
      final result = _adult.withAlternateCatalogCover(target, alternate);
      expect(_adult.artworkFor(result), ArtworkVisibility.blurred);
      expect(
        _adult.artworkFor(result, backdrop: true),
        ArtworkVisibility.blurred,
      );
      expect(
        _adult.forDisplay(result, supportsBlur: true).backdropUrl,
        alternate.backdropUrl,
      );
      expect(_adult.allowsSelectedAddonSources(result), isTrue);
      expect(
        _adult.withAlternateCatalogCover(
          target,
          alternate.copyWith(
            externalIds: {...alternate.externalIds, 'mal': '999'},
          ),
        ),
        same(target),
      );
      final backdropVeto = target.copyWith(
        externalIds: {
          ...target.externalIds,
          'backdrop_classification': 'explicit',
        },
      );
      final second = _adult.withAlternateCatalogCover(backdropVeto, alternate);
      expect(_adult.artworkFor(second), ArtworkVisibility.blurred);
      expect(
        _adult.artworkFor(second, backdrop: true),
        ArtworkVisibility.placeholder,
      );
    },
  );

  test('same TMDB certification text is interpreted within its region', () {
    expect(
      ContentSafetyPolicy.classifyTmdb(false, 'R18', region: 'NZ'),
      ContentRating.mature,
    );
    expect(
      ContentSafetyPolicy.classifyTmdb(false, 'R18', region: 'GB'),
      ContentRating.explicit,
    );
    expect(ContentSafetyPolicy.classifyTmdb(false, 'R18'), ContentRating.adult);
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
              'AniList coarse classification with a genre label',
              {'anilist_is_adult': 'true'},
              ['Hentai'],
              (false, true, false),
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
