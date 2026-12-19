import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_colors.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/widgets/media_poster_card.dart';
import 'package:mirushin/features/catalog/application/catalog_library.dart';
import 'package:mirushin/features/media_details/application/anilist_connections.dart';
import 'package:mirushin/features/media_details/presentation/anilist_connections.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/features/tracking/domain/anilist_connections.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef Json = Map<String, dynamic>;

AniListApiClient client(
  Json Function(String query, Json variables) handler, {
  bool signedIn = false,
}) {
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (o, h) {
          final doc = o.data as Json;
          final result = handler(
            doc['query'] as String,
            doc['variables'] as Json,
          );
          if (result['timeout'] == true) {
            h.reject(
              DioException(
                requestOptions: o,
                type: DioExceptionType.receiveTimeout,
              ),
            );
          } else {
            h.resolve(Response(requestOptions: o, data: {'data': result}));
          }
        },
      ),
    );
  return AniListApiClient(
    dio: dio,
    accessToken: signedIn ? 'test-token' : null,
  );
}

Json media(int id, {bool manga = false}) => {
  'id': id,
  'type': manga ? 'MANGA' : 'ANIME',
  'isAdult': false,
  'title': {'romaji': 'Title $id'},
};
Json person(int id, String name) => {
  'id': id,
  'name': {'full': name},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await AppLocalizations.load(const Locale('en'));
    await AppLocalizations.load(const Locale('ru'));
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('entity IDs never open the title with the same number', () {
    for (final kind in EntityKind.values) {
      final key = (kind: kind, id: 1);
      expect(parseEntityKey(key.encoded), key);
      expect(
        AppRoutes.mediaDetailsPath(key.encoded),
        '/anilist/${kind.name}/1',
      );
      expect(
        titleKeyFor(
          MediaItem.fromJson({
            'id': key.encoded,
            'type': 'anime',
            'externalIds': {'anilist': '1'},
          }),
        ),
        isNull,
      );
    }
    expect(parseEntityKey('anilist:manga:1'), isNull);
    expect(parseEntityKey('anilist:staff:0'), isNull);
    expect(
      titleKeyFor(
        MediaItem.fromJson({
          'id': 'tmdb:movie:1',
          'type': 'anime',
          'externalIds': {'anilist': '1'},
        }),
      ),
      isNull,
    );
    expect(
      titleKeyFor(MediaItem.fromJson({'id': 'shikimori:1', 'type': 'anime'})),
      isNull,
    );
    expect(titleKeyFor(MediaItem.fromJson({'id': 'mal:7', 'type': 'manga'})), (
      anilist: null,
      mal: 7,
      manga: true,
    ));
  });

  test(
    'MAL match is typed, links preserve translations, cast retains role notes',
    () async {
      final api = client((query, vars) {
        expect(query, contains(r'Media(idMal:$id,type:ANIME'));
        expect(vars['id'], 34572);
        return {
          'Media': {
            ...media(97940),
            'idMal': 34572,
            'coverImage': {'large': 'https://s4.anilist.co/cover.jpg'},
            'externalLinks': [
              for (final lang in ['EN', 'ES', 'EN'])
                {
                  'site': 'Read',
                  'language': lang,
                  'type': 'STREAMING',
                  'url': 'https://example.org/$lang',
                },
              {
                'site': 'Info',
                'url': 'https://example.org/about',
                'type': 'INFO',
              },
              {'site': 'Invalid', 'url': 'javascript:bad()'},
            ],
            'studios': {
              'edges': [
                for (final main in [true, false])
                  {
                    'isMain': main,
                    'node': {'id': 1, 'name': 'Pierrot'},
                  },
              ],
            },
            'relations': {
              'edges': [
                {'relationType': 'SOURCE', 'node': media(86123, manga: true)},
              ],
            },
            'characters': {
              'pageInfo': {'hasNextPage': true},
              'edges': [
                {
                  'role': 'MAIN',
                  'node': person(123285, 'Asta'),
                  'voiceActorRoles': [
                    {
                      'voiceActor': {
                        ...person(123286, 'Gakuto'),
                        'languageV2': 'Japanese',
                      },
                    },
                    {
                      'voiceActor': {
                        ...person(125129, 'Nao'),
                        'languageV2': 'Japanese',
                      },
                      'roleNotes': 'Child',
                    },
                  ],
                },
              ],
            },
          },
        };
      });
      final result = (await api.titleConnections((
        anilist: null,
        mal: 34572,
        manga: false,
      )))!;
      expect(result.links.map((l) => l.language), ['EN', 'ES', '']);
      expect(result.posterUrl, 'https://s4.anilist.co/cover.jpg');
      expect(result.studios.map((e) => e.main), [true, false]);
      expect(result.sections.keys, [
        CreditSection.recommendations,
        CreditSection.relations,
        CreditSection.characters,
        CreditSection.staff,
      ]);
      expect(
        result.sections[CreditSection.relations]!.items.single.media!.id,
        'anilist:manga:86123',
      );
      final cast = result.sections[CreditSection.characters]!;
      expect(cast.more, isTrue);
      expect(cast.items.single.voices.last.notes, 'Child');
      expect(cast.items.single.voices.first.actor.key.kind, EntityKind.staff);
      final mismatch = client(
        (query, vars) => {
          'Media': {...media(97940), 'idMal': 34572},
        },
      );
      expect(
        await mismatch.titleConnections((
          anilist: null,
          mal: 34572,
          manga: true,
        )),
        isNull,
      );
      expect(
        await mismatch.titleConnections((anilist: null, mal: 7, manga: false)),
        isNull,
      );
    },
  );

  test('one person can have several roles in the same work', () async {
    final api = client(
      (query, vars) => {
        'Staff': {
          ...person(123286, 'Gakuto'),
          'acting': {
            'edges': [
              {
                'characters': [person(123285, 'Asta')],
                'node': media(97940),
              },
            ],
          },
          'animeStaff': {
            'edges': [
              {'staffRole': 'ED12', 'node': media(97940)},
            ],
          },
        },
      },
    );
    final profile = await api.entityProfile((
      kind: EntityKind.staff,
      id: 123286,
    ));
    expect(
      profile.sections[CreditSection.acting]!.items.single.person!.name,
      'Asta',
    );
    expect(
      profile.sections[CreditSection.animeStaff]!.items.single.role,
      'ED12',
    );
    expect(profile.favourite, isNull);
  });

  test(
    'ambiguous toggle is reconciled, never replayed or applied to another kind',
    () async {
      final changed = <String>[];
      final api = client((query, variables) {
        expect(variables['id'], 1);
        if (query.startsWith('mutation')) {
          final key = EntityKind.values.singleWhere(
            (kind) => query.contains('${kind.name}Id:'),
          );
          changed.add(key.name);
          return {'timeout': true};
        }
        final kind = EntityKind.values.singleWhere(
          (k) => query.contains('${k.field}(id:'),
        );
        return {
          kind.field: {'isFavourite': changed.contains(kind.name)},
        };
      }, signedIn: true);
      final container = ProviderContainer(
        overrides: [
          aniListViewerIdProvider.overrideWithValue(10),
          aniListSignedInProvider.overrideWithValue(true),
          aniListProfileClientProvider.overrideWithValue(api),
        ],
      );
      addTearDown(container.dispose);
      final writes = container.read(entityWritesProvider.notifier);
      for (final kind in EntityKind.values) {
        final key = (kind: kind, id: 1);
        await Future.wait([
          writes.setFavourite(key, true),
          writes.setFavourite(key, true),
        ]);
        await writes.setFavourite(key, true);
      }
      expect(changed, ['character', 'staff', 'studio']);
      expect(container.read(entityWritesProvider), isEmpty);
    },
  );

  test('a guest cannot mutate favourites', () async {
    var sent = false;
    final container = ProviderContainer(
      overrides: [
        aniListViewerIdProvider.overrideWithValue(null),
        aniListSignedInProvider.overrideWithValue(false),
        aniListProfileClientProvider.overrideWithValue(
          client((_, _) {
            sent = true;
            return {};
          }),
        ),
      ],
    );
    addTearDown(container.dispose);
    await expectLater(
      container.read(entityWritesProvider.notifier).setFavourite((
        kind: EntityKind.staff,
        id: 1,
      ), true),
      throwsStateError,
    );
    expect(sent, isFalse);
  });

  const asta = CatalogEntity((kind: EntityKind.character, id: 123285), 'Asta');
  const voice = CatalogEntity(
    (kind: EntityKind.staff, id: 123286),
    'Gakuto',
    language: 'Japanese',
  );
  const cast = Credit(
    person: asta,
    role: 'Main',
    voices: [
      (actor: voice, notes: ''),
      (
        actor: CatalogEntity(
          (kind: EntityKind.staff, id: 125129),
          'Nao',
          language: 'Japanese',
        ),
        notes: 'Child',
      ),
      (
        actor: CatalogEntity(
          (kind: EntityKind.staff, id: 3),
          'Dallas',
          language: 'English',
        ),
        notes: '',
      ),
    ],
  );
  const shelf = CreditsOverview(
    id: 97940,
    sections: {
      CreditSection.characters: CreditPage([cast], more: true),
    },
  );

  testWidgets(
    'character and voice actor open independent destinations and voice language persists',
    (tester) async {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: shelf),
          ),
          GoRoute(
            path: AppRoutes.entity,
            builder: (_, state) => Scaffold(body: Text(state.uri.path)),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(
            routerConfig: router,
            theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [AppLocalizations.delegate],
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Asta'));
      await tester.pumpAndSettle();
      expect(find.text('/anilist/character/123285'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gakuto'));
      await tester.pumpAndSettle();
      expect(find.text('/anilist/staff/123286'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('+1'));
      await tester.pumpAndSettle();
      expect(find.text('Nao'), findsOneWidget);
      await tester.tap(find.text('Nao'));
      await tester.pumpAndSettle();
      expect(find.text('/anilist/staff/125129'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Voice language'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'English'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Dallas'), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getString(
          'catalog.voiceLanguage',
        ),
        'English',
      );
    },
  );

  testWidgets(
    'compact Russian layout, language selector and service choices fit a phone',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('ru'),
            theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.35)),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    ServiceButtons([
                      for (final lang in ['English', 'Spanish'])
                        ServiceLink(
                          'MANGA Plus',
                          Uri.parse('https://example.org/$lang'),
                          language: lang,
                        ),
                    ]),
                    shelf,
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('MANGA Plus'), findsOneWidget);
      await tester.tap(find.text('MANGA Plus'));
      await tester.pumpAndSettle();
      expect(find.text('Английский'), findsOneWidget);
      expect(find.text('Испанский'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'View all loads the next page once and retains earlier characters',
    (tester) async {
      var calls = 0;
      final api = client((query, vars) {
        calls++;
        expect(vars['page'], 2);
        return {
          'Media': {
            'id': 97940,
            'characters': {
              'pageInfo': {'hasNextPage': false},
              'edges': [
                {'node': person(123285, 'Asta'), 'role': 'MAIN'},
                {'node': person(456, 'Yuno'), 'role': 'MAIN'},
              ],
            },
          },
        };
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [anilistApiClientProvider.overrideWithValue(api)],
          child: MaterialApp(
            theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            localizationsDelegates: const [AppLocalizations.delegate],
            home: const Scaffold(body: SingleChildScrollView(child: shelf)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('View all'));
      await tester.pumpAndSettle();
      if (find.text('Show more').evaluate().isNotEmpty) {
        await tester.tap(find.text('Show more'));
        await tester.pumpAndSettle();
      }
      expect(calls, 1);
      expect(find.text('Asta'), findsOneWidget);
      expect(find.text('Yuno'), findsOneWidget);
      expect(find.text('Show more'), findsNothing);
    },
  );
  testWidgets(
    'recommendation shelf and View all use library badges and yellow stars',
    (tester) async {
      MediaItem title(int id, {bool manga = false}) => MediaItem.fromJson({
        'id': manga ? 'anilist:manga:$id' : 'anilist:$id',
        'title': manga ? 'Manga $id' : 'Title $id',
        'type': manga ? 'manga' : 'anime',
        'externalIds': {'anilist': '$id', 'anilist_is_adult': 'false'},
        'statusLabel': 'FINISHED',
        'rating': 8.2,
      });
      final anime = title(1);
      final manga = title(1, manga: true);
      AniListAnimeListFolder folder(MediaItem item, AniListListStatus status) =>
          AniListAnimeListFolder(
            name: status.label,
            status: status,
            entries: [
              AniListAnimeListEntry(
                id: 1,
                status: status,
                progress: 1,
                mediaItem: item,
              ),
            ],
          );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            catalogLibraryProvider(CatalogLibraryScope.anime).overrideWithValue(
              CatalogLibrary(
                anime: [folder(anime, AniListListStatus.completed)],
              ),
            ),
            catalogLibraryProvider(CatalogLibraryScope.manga).overrideWithValue(
              CatalogLibrary(manga: [folder(manga, AniListListStatus.current)]),
            ),
          ],
          child: MaterialApp(
            theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            localizationsDelegates: const [AppLocalizations.delegate],
            home: Scaffold(
              body: CreditsOverview(
                id: 42,
                sections: {
                  CreditSection.recommendations: CreditPage([
                    Credit(media: anime),
                    Credit(media: manga),
                    for (int id = 2; id <= 6; id++) Credit(media: title(id)),
                  ]),
                },
              ),
            ),
          ),
        ),
      );
      void checkPosters() {
        final cards = tester.widgetList<MediaPosterCard>(
          find.byType(MediaPosterCard),
        );
        expect(cards.take(3).map((card) => card.statusBadgeLabel), [
          'Completed',
          'Reading',
          null,
        ]);
        expect(find.text('Completed'), findsOneWidget);
        expect(find.text('Reading'), findsOneWidget);
        final stars = tester.widgetList<Icon>(find.byIcon(Icons.star_rounded));
        expect(stars.length, cards.length);
        expect(
          stars.map((icon) => icon.color),
          everyElement(AppColors.warning),
        );
        expect(tester.takeException(), isNull);
      }

      await tester.pumpAndSettle();
      checkPosters();
      await tester.tap(find.text('View all'));
      await tester.pumpAndSettle();
      checkPosters();
      expect(find.text('Manga · Finished'), findsOneWidget);
    },
  );
  testWidgets(
    'recommendations append at the end, excluding duplicate and restricted entries',
    (tester) async {
      final calls = <int>[];
      final api = client((query, vars) {
        calls.add(vars['page'] as int);
        return {
          'Media': {
            'id': 97940,
            'recommendations': {
              'pageInfo': {'hasNextPage': false},
              'nodes': [
                for (final id in [4, 5, 6])
                  {
                    'mediaRecommendation': {...media(id), 'isAdult': id == 6},
                  },
              ],
            },
          },
        };
      });
      await tester.binding.setSurfaceSize(const Size(390, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final first = [
        for (int id = 1; id <= 4; id++)
          Credit(
            media: MediaItem.fromJson({
              'id': 'anilist:$id',
              'type': 'anime',
              'title': 'Title $id',
              'externalIds': {'anilist': '$id', 'anilist_is_adult': 'false'},
            }),
          ),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            anilistApiClientProvider.overrideWithValue(api),
            catalogLibraryProvider(
              CatalogLibraryScope.anime,
            ).overrideWithValue(CatalogLibrary()),
          ],
          child: MaterialApp(
            theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            localizationsDelegates: const [AppLocalizations.delegate],
            home: Scaffold(
              body: SingleChildScrollView(
                child: CreditsOverview(
                  id: 97940,
                  sections: {
                    CreditSection.recommendations: CreditPage(
                      first,
                      more: true,
                    ),
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.drag(find.byType(ListView), const Offset(-330, 0));
      await tester.pumpAndSettle();
      expect(calls, [2]);
      expect(find.text('Title 4'), findsOneWidget);
      expect(find.text('Title 5'), findsOneWidget);
      expect(find.text('Title 6'), findsNothing);
    },
  );

  testWidgets('staff bio keeps formatted links and collapsible spoilers', (
    tester,
  ) async {
    final api = client(
      (query, vars) => {
        'Staff': {
          ...person(123, 'Actor'),
          'description':
              '[Profile](https://example.org/profile?id=32) | [Twitter](https://twitter.com/test)\n\n'
              '__Non-Anime Roles:__\n~!<i>Secret role</i>!~',
        },
      },
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aniListProfileClientProvider.overrideWithValue(api),
          aniListSignedInProvider.overrideWithValue(false),
        ],
        child: MaterialApp(
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: const Scaffold(
            body: EntityProfilePage(
              entityKey: (kind: EntityKind.staff, id: 123),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Profile | Twitter', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('https://', findRichText: true), findsNothing);
    expect(find.textContaining('__Non', findRichText: true), findsNothing);
    expect(
      find.textContaining('Secret role', findRichText: true),
      findsNothing,
    );
    await tester.tap(find.textContaining('Spoiler', findRichText: true));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Secret role', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets(
    'guest profile separates character, voice and title routes and never exposes title actions',
    (tester) async {
      final api = client(
        (query, vars) => {
          'Character': {
            ...person(123285, 'Asta'),
            'description': 'Black Bulls',
            'favourites': 12,
            'isFavourite': false,
            'anime': {
              'edges': [
                {
                  'node': media(97940),
                  'voiceActorRoles': [
                    {
                      'voiceActor': {
                        ...person(123286, 'Gakuto'),
                        'languageV2': 'Japanese',
                      },
                    },
                  ],
                },
              ],
            },
          },
        },
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            aniListProfileClientProvider.overrideWithValue(api),
            aniListSignedInProvider.overrideWithValue(false),
          ],
          child: MaterialApp(
            theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            localizationsDelegates: const [AppLocalizations.delegate],
            home: const Scaffold(
              body: EntityProfilePage(
                entityKey: (kind: EntityKind.character, id: 123285),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Asta'), findsOneWidget);
      expect(find.text('Black Bulls'), findsOneWidget);
      expect(find.text('Voice actors'), findsOneWidget);
      expect(find.text('Gakuto'), findsOneWidget);
      expect(find.text('Watch'), findsNothing);
      expect(find.text('Edit'), findsNothing);
      expect(find.byTooltip('Add to favourites'), findsOneWidget);
    },
  );
}
