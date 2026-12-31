@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mirushin/app/deep_links/mirushin_deep_link.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/features/home_widgets/widget_bridge.dart';
import 'package:mirushin/features/home_widgets/widget_data.dart';
import 'package:mirushin/features/home_widgets/widget_kind.dart';
import 'package:mirushin/features/home_widgets/widget_resume.dart';
import 'package:mirushin/features/home_widgets/widget_settings.dart';
import 'package:mirushin/features/home_widgets/widget_sources.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/watch/application/resume_choice.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/calendar_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

const anime = MediaItem(
  id: 'anilist:21',
  title: 'Sky',
  originalTitle: '',
  overview: '',
  type: MediaType.anime,
  year: 2026,
  posterUrl:
      'https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/bx21.jpg',
  backdropUrl:
      'https://s4.anilist.co/file/anilistcdn/media/anime/banner/21.jpg',
  rating: 8,
  genres: [],
  sourceProvider: 'AniList',
  externalIds: {'anilist': '21', 'anilist_is_adult': 'false'},
  statusLabel: 'RELEASING',
  episodeCount: 12,
  runtimeMinutes: 24,
);
const manga = MediaItem(
  id: 'anilist:manga:23',
  title: 'Cloud',
  originalTitle: '',
  overview: '',
  type: MediaType.manga,
  year: 2026,
  posterUrl: '',
  backdropUrl: '',
  rating: 8,
  genres: [],
  sourceProvider: 'AniList Manga',
  externalIds: {
    'anilist': '23',
    'anilist_type': 'MANGA',
    'anilist_is_adult': 'false',
  },
  statusLabel: 'FINISHED',
  episodeCount: 48,
);
const character = MediaItem(
  id: 'anilist:character:68',
  title: 'Akari',
  originalTitle: '',
  overview: '',
  type: MediaType.anime,
  year: 0,
  posterUrl: 'https://s4.anilist.co/file/anilistcdn/character/large/68.jpg',
  backdropUrl: '',
  rating: 0,
  genres: [],
  sourceProvider: 'AniList Character',
  externalIds: {'anilist': '68', 'anilist_kind': 'CHARACTER'},
  statusLabel: 'AniList',
);

MediaItem entity(String kind, int id) => MediaItem.fromJson({
  ...character.toJson(),
  'id': 'anilist:$kind:$id',
  'title': '$kind $id',
  'posterUrl': kind == 'studio'
      ? ''
      : 'https://s4.anilist.co/file/anilistcdn/$kind/large/$id.jpg',
  'externalIds': {'anilist': '$id', 'anilist_kind': kind.toUpperCase()},
});

final now = DateTime(2026, 12, 29, 12);
HomeSnapshot fixture({
  MediaItem video = anime,
  bool hidden = false,
  AniListUserProfile? profile,
  List<CalendarItem> calendar = const [],
  bool signedIn = true,
}) => HomeSnapshot(
  now: now,
  russian: true,
  policy: const ContentSafetyPolicy(),
  profile: profile,
  signedIn: signedIn,
  calendar: calendar,
  entries: [
    AniListAnimeListEntry(
      id: 1,
      status: AniListListStatus.current,
      progress: 5,
      nextEpisode: 8,
      airingAt: now.add(const Duration(hours: 2)),
      mediaItem: video,
      private: hidden,
      notes: 'secret notes',
    ),
    const AniListAnimeListEntry(
      id: 2,
      status: AniListListStatus.current,
      progress: 15,
      mediaItem: manga,
    ),
  ],
  extra: {video.id: video},
  choices: {
    anime.id: const ResumeChoice(
      addon: 'secret addon',
      addonName: 'x',
      number: 6,
      stream: 'secret transport',
    ),
    manga.id: const ResumeChoice(
      addon: 'x',
      addonName: 'x',
      number: 16,
      label: 'Глава 16',
      page: 12,
      pages: 20,
      read: 0.6,
    ),
  },
  checkpoints: {
    anime.id: {
      (1, 6.0): EpisodeProgress(
        positionSeconds: 480,
        durationSeconds: 1440,
        updatedAt: now,
      ),
    },
  },
  events: [
    (id: anime.id, at: now, progress: 2, volumes: 0, part: 5, completed: false),
    (
      id: manga.id,
      at: now.subtract(const Duration(days: 1)),
      progress: 3,
      volumes: 1,
      part: 15,
      completed: true,
    ),
    (
      id: anime.id,
      at: now.subtract(const Duration(days: 8)),
      progress: 1,
      volumes: 0,
      part: 3,
      completed: false,
    ),
  ],
  favourites: {
    AniListFavouriteKind.characters: [character, entity('character', 9)],
    AniListFavouriteKind.anime: [video],
    AniListFavouriteKind.manga: const [manga],
    AniListFavouriteKind.staff: [entity('staff', 33)],
    AniListFavouriteKind.studios: [entity('studio', 12)],
  },
  friends: const [
    AniListActivity(
      id: 1,
      type: 'ANIME_LIST',
      primaryUser: AniListUserSnippet(id: 123, name: 'Haru'),
      media: anime,
      text: 'secret message',
      progressLabel: '5',
    ),
  ],
);

List cards(WidgetData data, String kind) =>
    (data[kind] as Map)['items'] as List;
List values(WidgetData data, String kind) =>
    ((data[kind] as Map)['metrics'] as List).map((e) => e['value']).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting('ru'));
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'all home layouts receive useful typed data, safe artwork and real links',
    () async {
      final snapshot = fixture();
      final data = snapshot.build(HomeKind.values.toSet(), {});
      expect(data.length, 20);
      final access = WidgetResumeAccess(await SharedPreferences.getInstance());
      access.attach('account', data);
      for (final card in data.values.cast<WidgetData>()) {
        expect(
          MiruShinDeepLink.tryParse(card['link'] as String),
          isA<MiruShinWidgetDeepLink>(),
        );
        final rows = card['items'] as List;
        expect(
          rows.isNotEmpty || (card['metrics'] as List).isNotEmpty,
          isTrue,
          reason: card['title'] as String,
        );
        for (final row in rows) {
          expect(
            MiruShinDeepLink.tryParse(row['link']),
            isA<MiruShinWidgetDeepLink>(),
          );
          expect(row['progress'], isA<double>());
          expect(row['time'], isA<int>());
        }
      }
      expect(cards(data, 'watch').single['detail'], '8:00 / 24:00');
      expect(cards(data, 'read').single['detail'], 'Стр. 13 / 20');
      expect(cards(data, 'shortcuts'), hasLength(4));
      expect(
        cards(data, 'schedule').single['time'],
        now.add(const Duration(hours: 2)).millisecondsSinceEpoch ~/ 1000,
      );
      expect(cards(data, 'countdown'), cards(data, 'schedule'));
      expect(
        cards(data, 'updates').map((e) => e['detail']),
        containsAll(['+2', '+33']),
      );
      expect(cards(data, 'character').single['title'], 'Akari');
      expect(snapshot.artwork.values, contains(character.posterUrl));
      expect(values(data, 'stats'), ['≈ 2 ч', '5', '15', '0']);
      expect(values(data, 'weekly'), ['2', '1', '+1']);
      expect(values(data, 'streak'), ['2', '3', '2']);
      expect((data['activity'] as Map)['days'], hasLength(161));
      expect(jsonEncode(data), isNot(contains('secret')));
      expect(jsonEncode(data), isNot(contains('https://')));
      final url = Uri.parse(cards(data, 'read').single['link']);
      final token = url.pathSegments.last;
      expect(access.allows('account', manga.id, token), isTrue);
      expect(access.allows('other', manga.id, token), isFalse);
      expect(access.allows('account', anime.id, token), isFalse);
      access.clear();
      expect(access.allows('account', manga.id, token), isFalse);
    },
  );

  test(
    'private, hidden and blocked artwork are never exposed in native data',
    () {
      final snapshot = fixture(hidden: true);
      final data = snapshot.build(HomeKind.values.toSet(), {
        HomeKind.stats: const WidgetOptions(private: true),
      });
      expect(jsonEncode(data), isNot(contains('"Sky"')));
      expect(snapshot.artwork.values, isNot(contains(anime.posterUrl)));
      expect(values(data, 'stats'), isEmpty);
      final blocked = fixture(
        video: anime.copyWith(
          externalIds: {
            ...anime.externalIds,
            'backdrop_classification': 'explicit',
          },
        ),
      );
      blocked.build({HomeKind.watch}, {});
      expect(blocked.artwork.values, [anime.posterUrl]);
      final adult = fixture(
        video: anime.copyWith(
          externalIds: {...anime.externalIds, 'tmdb_adult': 'true'},
        ),
      );
      expect(cards(adult.build({HomeKind.watch}, {}), 'watch'), isEmpty);
    },
  );

  test(
    'period and type filters are independent and private widgets have no content',
    () {
      final snapshot = fixture();
      final data = snapshot.build(HomeKind.values.toSet(), {
        HomeKind.stats: const WidgetOptions(
          period: WidgetPeriod.week,
          media: WidgetMedia.anime,
          theme: WidgetTheme.dark,
        ),
        HomeKind.streak: const WidgetOptions(media: WidgetMedia.manga),
        HomeKind.history: const WidgetOptions(private: true),
      });
      expect((data['stats'] as Map)['theme'], 'dark');
      expect(values(data, 'stats'), ['≈ 48 мин', '2', '1', '0']);
      expect(values(data, 'streak'), ['0', '1', '1']);
      expect(cards(data, 'history'), isEmpty);
      expect(cards(data, 'read'), isNotEmpty);
      final locked = fixture();
      final none = locked.build(HomeKind.values.toSet(), {
        for (final k in HomeKind.values) k: const WidgetOptions(private: true),
      });
      for (final card in none.values.cast<WidgetData>()) {
        expect(card['items'], isEmpty);
        expect(card['days'], isEmpty);
        expect(card['metrics'], isEmpty);
      }
      expect(locked.artwork, isEmpty);
    },
  );

  test(
    'AniList profile days merge once with local days, only for the current viewer',
    () {
      AniListActivityDay day(int offset, int count) => (
        date:
            DateTime(
              now.year,
              now.month,
              now.day - offset,
              10,
            ).millisecondsSinceEpoch ~/
            1000,
        count: count,
        level: 1,
      );
      final profile = AniListUserProfile(
        id: 42,
        name: 'private viewer',
        activityHistory: [
          day(0, 1),
          day(1, 2),
          day(1, 3),
          day(2, 4),
          day(-1, 8),
          day(161, 7),
        ],
      );
      const kinds = {HomeKind.activity, HomeKind.weekly, HomeKind.streak};
      final data = fixture(profile: profile).build(kinds, {});
      expect(values(data, 'activity'), ['3', '4', '3']);
      expect(values(data, 'weekly'), ['10', '1', '+9']);
      expect(jsonEncode(data), isNot(contains(profile.name)));
      expect(
        (data['streak'] as Map)['days'],
        (data['activity'] as Map)['days'],
      );
      final filtered = fixture(profile: profile).build(kinds, {
        HomeKind.streak: const WidgetOptions(media: WidgetMedia.manga),
        HomeKind.activity: const WidgetOptions(useProfile: false),
        HomeKind.weekly: const WidgetOptions(private: true),
      });
      expect(values(filtered, 'streak'), ['0', '1', '1']);
      expect(values(filtered, 'activity'), ['2', '3', '2']);
      expect(values(filtered, 'weekly'), isEmpty);
      expect(
        values(
          fixture(profile: profile, signedIn: false).build(kinds, {}),
          'activity',
        ),
        ['2', '3', '2'],
      );
    },
  );

  test(
    'a slow or failed friends refresh can reuse only the same public card',
    () async {
      const empty = TrackerLocalAnimeLibrary(folders: [], pendingMutations: []);
      const scope = (workspace: 'local-a', owner: 'account-a', viewer: 42);
      const kinds = {HomeKind.feed, HomeKind.shortcuts};
      final requests = <Completer<AniListPagedChunk<AniListActivity>>>[];
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          activeWidgetsProvider.overrideWith((ref) async => kinds),
          aniListSignedInProvider.overrideWithValue(true),
          aniListViewerIdProvider.overrideWithValue(42),
          trackerLocalAnimeLibraryProvider.overrideWith((ref) async => empty),
          trackerLocalMangaLibraryProvider.overrideWith((ref) async => empty),
          metadataContentPolicyProvider.overrideWithValue(
            const ContentSafetyPolicy(),
          ),
          aniListActivitiesProvider.overrideWith((ref, query) {
            expect(query, widgetFeedQuery(42));
            final response = Completer<AniListPagedChunk<AniListActivity>>();
            requests.add(response);
            return response.future;
          }),
        ],
      );
      addTearDown(container.dispose);
      final targets = container.listen(widgetTargetsProvider, (_, _) {});
      addTearDown(targets.close);
      await container.read(widgetPrefsProvider.future);
      await container.read(activeWidgetsProvider.future);
      final source = homeSnapshotProvider((
        mask: (1 << HomeKind.feed.index) | (1 << HomeKind.shortcuts.index),
        russian: false,
      ));
      final sub = container.listen(source, (_, _) {});
      addTearDown(sub.close);
      WidgetData render([WidgetPrefs prefs = const {}]) =>
          sub.read().build(kinds, prefs, scope: scope);
      WidgetData feed() => render()['feed'] as WidgetData;
      expect(sub.read().waitingForLibrary, isTrue);
      await container.pump();
      expect(sub.read().waitingForLibrary, isFalse);
      expect(feed()['empty'], 'Updating…');
      requests.single.complete(
        AniListPagedChunk(items: fixture().friends, hasNextPage: false),
      );
      await container.pump();
      final card = feed();
      final key = card['cacheKey'];
      expect(key, isA<String>());
      expect((card['items'] as List).single['title'], 'Haru');
      expect((card['items'] as List).single['image'], isNotEmpty);
      expect(jsonEncode(card), isNot(contains(scope.owner)));

      container.read(widgetRefreshProvider.notifier).refresh();
      await container.pump();
      expect(requests, hasLength(2));
      expect(feed()['fallbackKey'], key);
      expect((render()['shortcuts'] as Map)['cacheKey'], isNotNull);
      requests.last.completeError(StateError('temporarily unavailable'));
      await container.pump();
      expect(feed()['fallbackKey'], key);
      expect(feed()['cacheKey'], isNull);
      expect(feed()['empty'], 'Refresh widgets in MiruShin');
      final changed = render({
        HomeKind.feed: const WidgetOptions(media: WidgetMedia.manga),
      });
      expect((changed['feed'] as Map)['fallbackKey'], isNot(key));
      final hidden = render({
        HomeKind.feed: const WidgetOptions(private: true),
      });
      expect((hidden['feed'] as Map)['fallbackKey'], isNull);
      final switched = sub.read().build(
        kinds,
        {},
        scope: (workspace: 'local-a', owner: 'account-a', viewer: 43),
      );
      expect((switched['feed'] as Map)['fallbackKey'], isNot(key));

      container.read(widgetRefreshProvider.notifier).refresh();
      await container.pump();
      requests.last.complete(
        const AniListPagedChunk(items: [], hasNextPage: false),
      );
      await container.pump();
      expect(feed()['cacheKey'], key);
      expect(feed()['fallbackKey'], isNull);
      expect(feed()['items'], isEmpty);
      expect(feed()['empty'], 'Nothing here yet');
    },
  );

  test(
    'cached resume links expire on a real empty result or privacy change',
    () async {
      const scope = (workspace: 'local', owner: 'account', viewer: 42);
      const active = {HomeKind.watch, HomeKind.read};
      final access = WidgetResumeAccess(await SharedPreferences.getInstance());
      final ready = fixture().build(active, {}, scope: scope);
      access.attach(scope.owner, ready);
      final token = Uri.parse(
        cards(ready, 'watch').single['link'] as String,
      ).pathSegments.last;
      final key = (ready['watch'] as Map)['cacheKey'];
      final pending = HomeSnapshot(
        now: now,
        russian: true,
        signedIn: true,
        policy: const ContentSafetyPolicy(),
        entries: const [],
        events: const [],
        pendingSources: const {HomeKind.watch},
      ).build(active, {}, scope: scope);
      expect((pending['watch'] as Map)['fallbackKey'], key);
      access.attach(scope.owner, pending);
      expect(access.allows(scope.owner, anime.id, token), isTrue);
      expect(access.allows('someone else', anime.id, token), isFalse);
      final hidden = fixture(hidden: true).build(active, {}, scope: scope);
      expect((hidden['watch'] as Map)['cacheKey'], isNot(key));
      access.attach(scope.owner, hidden);
      expect(access.allows(scope.owner, anime.id, token), isFalse);
    },
  );

  test(
    'an empty device uses the signed-in activity calendar after loading',
    () async {
      const empty = TrackerLocalAnimeLibrary(folders: [], pendingMutations: []);
      final completer = Completer<AniListUserProfile?>();
      int viewer = 42;
      final container = ProviderContainer(
        overrides: [
          aniListSignedInProvider.overrideWithValue(true),
          aniListViewerIdProvider.overrideWith((ref) => viewer),
          aniListViewerProfileProvider.overrideWith((ref) => completer.future),
          trackerLocalAnimeLibraryProvider.overrideWith((ref) async => empty),
          trackerLocalMangaLibraryProvider.overrideWith((ref) async => empty),
          widgetEventsProvider.overrideWith((ref) => Stream.value([])),
          metadataContentPolicyProvider.overrideWithValue(
            const ContentSafetyPolicy(),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(widgetPrefsProvider.future);
      final source = homeSnapshotProvider((
        mask: 1 << HomeKind.activity.index,
        russian: false,
      ));
      final listener = container.listen(source, (_, _) {});
      addTearDown(listener.close);
      WidgetData read() => listener.read().build({HomeKind.activity}, {});
      expect(values(read(), 'activity'), isEmpty);
      expect((read()['activity'] as Map)['empty'], 'Updating…');
      completer.complete(
        AniListUserProfile(
          id: 42,
          name: 'Test viewer',
          activityHistory: [
            (
              date: DateTime.now().millisecondsSinceEpoch ~/ 1000,
              count: 3,
              level: 1,
            ),
          ],
        ),
      );
      await container.read(aniListViewerProfileProvider.future);
      await container.pump();
      expect(values(read(), 'activity'), ['1', '1', '1']);
      viewer = 43;
      container.invalidate(aniListViewerIdProvider);
      await container.pump();
      expect(values(read(), 'activity'), isEmpty);
    },
  );

  test(
    'separate anime and manga stats use independent periods and all-time profile totals',
    () {
      const profile = AniListUserProfile(
        id: 42,
        name: 'Guest',
        animeStats: AniListUserStatistics(
          count: 17,
          episodesWatched: 82,
          minutesWatched: 180,
          statuses: [AniListStatisticValue(label: 'COMPLETED', count: 8)],
        ),
        mangaStats: AniListUserStatistics(
          count: 22,
          chaptersRead: 613,
          volumesRead: 57,
          statuses: [AniListStatisticValue(label: 'COMPLETED', count: 12)],
        ),
      );
      const kinds = {HomeKind.stats, HomeKind.animeStats, HomeKind.mangaStats};
      final data = fixture(profile: profile).build(kinds, {});
      expect(values(data, 'animeStats'), ['≈ 3 ч', '82', '17', '8']);
      expect(values(data, 'mangaStats'), ['613', '57', '22', '12']);
      expect(values(data, 'stats'), ['≈ 3 ч', '82', '613', '20']);
      final local = fixture(profile: profile).build(kinds, {
        HomeKind.animeStats: const WidgetOptions(period: WidgetPeriod.week),
        HomeKind.mangaStats: const WidgetOptions(period: WidgetPeriod.month),
        HomeKind.stats: const WidgetOptions(useProfile: false),
      });
      expect(values(local, 'animeStats'), ['≈ 48 мин', '2', '1', '0']);
      expect(values(local, 'mangaStats'), ['3', '1', '1', '1']);
      expect(values(local, 'stats'), ['≈ 2 ч', '5', '15', '0']);
    },
  );

  test('favourite selection, migration, privacy and typed links', () {
    final options = WidgetOptions.decode({'character': 'anilist:character:9'});
    expect(WidgetOptions.decode(options.toJson()).favourite, options.favourite);
    final snapshot = fixture();
    final kinds = HomeKind.values.where((k) => k.favouriteKind != null).toSet();
    final data = snapshot.build(kinds, {HomeKind.character: options});
    expect(cards(data, 'character').single['title'], 'character 9');
    expect(cards(data, 'favouriteStaff').single['title'], 'staff 33');
    expect(cards(data, 'favouriteStudio').single['image'], '');
    expect(snapshot.artwork.values, contains(entity('staff', 33).posterUrl));
    expect(cards(data, 'favouriteManga').single['title'], 'Cloud');
    expect(
      cards(fixture(hidden: true).build(kinds, {}), 'favouriteAnime'),
      isEmpty,
    );
    expect(
      cards(fixture(signedIn: false).build(kinds, {}), 'favouriteStaff'),
      isEmpty,
    );
    expect(
      widgetFavourite(
        character,
        AniListFavouriteKind.staff,
        const ContentSafetyPolicy(),
      ),
      isFalse,
    );
    for (final kind in ['staff', 'studio']) {
      expect(
        MiruShinDeepLink.tryParse('mirushin://widget/resume/anilist:$kind:2'),
        isNull,
      );
    }
  });

  test(
    'calendar can include AniList events without duplicates or hidden titles',
    () {
      final other = MediaItem.fromJson({
        ...anime.toJson(),
        'id': 'anilist:61',
        'title': 'Another series',
        'externalIds': {...anime.externalIds, 'anilist': '61'},
      });
      CalendarItem airing(MediaItem item, int episode, int minutes) =>
          CalendarItem(
            id: 'anilist-calendar:${item.externalIds['anilist']}:$episode',
            mediaItem: item,
            date: now.add(Duration(minutes: minutes)),
            title: item.title,
            description: '',
            type: CalendarItemType.animeAiring,
            isFromLibrary: false,
          );
      final calendar = [
        airing(other, 2, 10),
        airing(anime, 8, 60),
        airing(other, 1, -15),
      ];
      const kinds = {
        HomeKind.schedule,
        HomeKind.countdown,
        HomeKind.library,
        HomeKind.shortcuts,
      };
      const prefs = {
        HomeKind.schedule: WidgetOptions(schedule: WidgetSchedule.all),
        HomeKind.countdown: WidgetOptions(schedule: WidgetSchedule.watching),
        HomeKind.library: WidgetOptions(shelf: WidgetShelf.paused),
        HomeKind.shortcuts: WidgetOptions(shortcut: WidgetShortcut.downloads),
      };
      final data = fixture(calendar: calendar).build(kinds, prefs);
      expect(cards(data, 'schedule').map((v) => v['title']), [
        'Another series',
        'Sky',
      ]);
      expect(cards(data, 'countdown').single['title'], 'Sky');
      expect(cards(data, 'library'), isEmpty);
      expect(cards(data, 'shortcuts').first['link'], widgetUrl('downloads'));
      expect(cards(data, 'shortcuts'), hasLength(4));
      expect(
        cards(
          fixture(calendar: calendar, hidden: true).build(kinds, prefs),
          'schedule',
        ).single['title'],
        'Another series',
      );
    },
  );

  test(
    'a private library alias cannot resurface in the calendar, favourites or feed',
    () {
      final alias = MediaItem.fromJson({
        ...anime.toJson(),
        'id': 'mal:382',
        'externalIds': {...anime.externalIds, 'mal': '382'},
      });
      final hidden = fixture(video: alias, hidden: true);
      final snapshot = HomeSnapshot(
        now: now,
        russian: false,
        policy: hidden.policy,
        signedIn: true,
        events: const [],
        entries: hidden.entries,
        friends: fixture().friends,
        favourites: {
          AniListFavouriteKind.anime: const [anime],
          AniListFavouriteKind.characters: [entity('character', 21)],
        },
        calendar: [
          CalendarItem(
            id: 'anilist-calendar:21:8',
            mediaItem: anime,
            date: now.add(const Duration(hours: 1)),
            title: 'Sky',
            description: '',
            type: CalendarItemType.animeAiring,
            isFromLibrary: false,
          ),
        ],
      );
      final data = snapshot.build(
        {
          HomeKind.favouriteAnime,
          HomeKind.feed,
          HomeKind.schedule,
          HomeKind.character,
        },
        {HomeKind.schedule: const WidgetOptions(schedule: WidgetSchedule.all)},
      );
      expect(cards(data, 'character').single['title'], 'character 21');
      for (final key in ['feed', 'schedule', 'favouriteAnime']) {
        expect(cards(data, key), isEmpty);
      }
      expect(snapshot.artwork.values, isNot(contains(anime.posterUrl)));
      final visible = HomeSnapshot(
        now: now,
        russian: false,
        policy: hidden.policy,
        entries: fixture(video: alias).entries,
        friends: fixture().friends,
        events: const [],
      );
      expect(
        cards(
          visible.build(
            {HomeKind.feed},
            {HomeKind.feed: const WidgetOptions(libraryOnly: true)},
          ),
          'feed',
        ),
        hasLength(1),
      );
    },
  );

  test('unavailable sources are distinct from a genuinely empty calendar', () {
    for (final failed in [true, false]) {
      final snapshot = HomeSnapshot(
        now: now,
        russian: false,
        policy: const ContentSafetyPolicy(),
        events: const [],
        entries: const [],
        eventsError: failed,
      );
      final data = snapshot.build({HomeKind.activity}, {});
      if (failed) {
        expect(values(data, 'activity'), isEmpty);
        expect(
          (data['activity'] as Map)['empty'],
          'Refresh widgets in MiruShin',
        );
      } else {
        expect(values(data, 'activity'), ['0', '0', '0']);
      }
    }
  });

  test(
    'only installed sources are requested and a selection beyond the first page persists',
    () async {
      const empty = TrackerLocalAnimeLibrary(folders: [], pendingMutations: []);
      final requests = <FavouritePage>[];
      int calendarLoads = 0;
      final container = ProviderContainer(
        overrides: [
          aniListSignedInProvider.overrideWithValue(true),
          aniListViewerIdProvider.overrideWithValue(42),
          trackerLocalAnimeLibraryProvider.overrideWith((ref) async => empty),
          trackerLocalMangaLibraryProvider.overrideWith((ref) async => empty),
          metadataContentPolicyProvider.overrideWithValue(
            const ContentSafetyPolicy(),
          ),
          widgetCalendarProvider.overrideWith((ref) async {
            calendarLoads++;
            return const [];
          }),
          widgetFavouritePageProvider.overrideWith((ref, key) async {
            requests.add(key);
            return AniListPagedChunk(
              items: [entity('staff', 27)],
              hasNextPage: false,
            );
          }),
        ],
      );
      addTearDown(container.dispose);
      await container.read(widgetPrefsProvider.future);
      final settings = container.read(widgetPrefsProvider.notifier);
      await settings.save(
        HomeKind.favouriteStaff,
        const WidgetOptions(favourite: 'anilist:staff:27', favouritePage: 2),
      );
      container.invalidate(widgetPrefsProvider);
      final prefs = await container.read(widgetPrefsProvider.future);
      await container.read(trackerLocalAnimeLibraryProvider.future);
      await container.read(trackerLocalMangaLibraryProvider.future);
      final source = homeSnapshotProvider((
        mask:
            (1 << HomeKind.favouriteStaff.index) |
            (1 << HomeKind.countdown.index),
        russian: true,
      ));
      final listener = container.listen(source, (_, _) {});
      addTearDown(listener.close);
      await container.pump();
      expect(requests, [
        (kind: AniListFavouriteKind.staff, viewer: 42, page: 2),
      ]);
      final data = listener.read().build({HomeKind.favouriteStaff}, prefs);
      expect(cards(data, 'favouriteStaff').single['title'], 'staff 27');
      expect(calendarLoads, 0);
      await container
          .read(widgetPrefsProvider.notifier)
          .save(
            HomeKind.countdown,
            const WidgetOptions(schedule: WidgetSchedule.all),
          );
      await container.pump();
      expect(calendarLoads, 1);
    },
  );

  test('widget activity uses local progress and completions only', () async {
    final db = CanonicalLibraryDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        canonicalLibraryRepositoryProvider.overrideWithValue(
          CanonicalLibraryRepository(db),
        ),
      ],
    );
    addTearDown(container.dispose);
    final ms = DateTime.now().millisecondsSinceEpoch;
    await db
        .into(db.canonicalMediaRecords)
        .insert(
          CanonicalMediaRecordsCompanion.insert(
            localId: 'test',
            mediaKind: 'anime',
            mediaJson: jsonEncode(anime.toJson()),
            createdAtMs: ms,
            updatedAtMs: ms,
          ),
        );
    for (final row in [
      ('user', 'progress', 4),
      ('player', 'episodeCompleted', 0),
      ('user', 'streamPreference', 0),
      ('provider', 'progress', 5),
      ('migration', 'progress', 3),
      ('user', 'edit', 0),
    ]) {
      await db
          .into(db.libraryOperationRecords)
          .insert(
            LibraryOperationRecordsCompanion.insert(
              operationId: row.toString(),
              localId: 'test',
              deviceId: 'test',
              originKind: row.$1,
              intent: row.$2,
              fieldsJson: '[]',
              beforeJson: '{}',
              afterJson: jsonEncode({
                'state': {'progress': row.$3},
              }),
              baseRevisionsJson: '{}',
              resultingRevisionsJson: '{}',
              targetsJson: '[]',
              occurredAtMs: ms,
            ),
          );
    }
    final sub = container.listen(widgetEventsProvider, (_, _) {});
    addTearDown(sub.close);
    final events = await container.read(widgetEventsProvider.future);
    expect(events.map((e) => e.progress), unorderedEquals([0, 4]));
    expect(events.every((e) => e.id == anime.id), isTrue);
  });

  test(
    'all 20 widgets share identifiers and one extension per Apple platform',
    () {
      final ios = File('ios/Widgets/MiruShinWidgets.swift').readAsStringSync();
      final android = File(
        'android/app/src/main/kotlin/com/emp0ry/mirushin/widgets/HomeWidgets.kt',
      ).readAsStringSync();
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      for (final platform in ['ios', 'macos']) {
        final project = File(
          '$platform/Runner.xcodeproj/project.pbxproj',
        ).readAsStringSync();
        expect(
          RegExp('com.apple.product-type.app-extension').allMatches(project),
          hasLength(1),
        );
        expect(project, contains('MiruShinWidgets.swift in Sources'));
        expect(project, contains('RefreshWidgetsIntent.swift in Sources'));
        expect(project, contains('WidgetSnapshot.swift in Sources'));
        expect(project, contains('HomeWidgetBridge.swift in Sources'));
        expect(project, contains('MiruShinWidgets.appex in Embed'));
      }
      expect(
        ios,
        contains(
          '.supportedFamilies([.systemSmall, .systemMedium, .systemLarge])',
        ),
      );
      for (final key in HomeKind.values.map((k) => k.name)) {
        expect(ios, contains('let kind = WidgetKind.$key }'));
        expect(android, contains('("$key", R.string.widget_'));
        final resource = key.replaceAllMapped(
          RegExp('[A-Z]'),
          (m) => '_${m[0]!.toLowerCase()}',
        );
        expect(manifest, contains('@xml/widget_$resource"'));
        final xml = File(
          'android/app/src/main/res/xml/widget_$resource.xml',
        ).readAsStringSync();
        expect(xml, contains('android:resizeMode="horizontal|vertical"'));
      }
    },
  );

  testWidgets('cold launch keeps a pinned link until visibility changes', (
    tester,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'home_widgets.options.v1',
      '{"watch":{"private":true}}',
    );
    final access = WidgetResumeAccess(prefs);
    final previous = fixture().build({HomeKind.read}, {});
    access.attach('account', previous);
    final link = cards(previous, 'read').single['link'] as String;
    final token = Uri.parse(link).pathSegments.last;
    final choices = ResumeChoices('account');
    addTearDown(choices.dispose);
    final writes = <String>[];
    final forced = <bool>[];
    var discoveryFailed = false;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(homeWidgetChannel, (
      MethodCall call,
    ) async {
      expect(call.method, 'update');
      writes.add(call.arguments['json'] as String);
      forced.add(call.arguments['force'] as bool);
      return true;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(homeWidgetChannel, null),
    );
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        activeWidgetsProvider.overrideWith((ref) async {
          if (discoveryFailed) throw StateError('discovery failed');
          return {HomeKind.read};
        }),
        resumeChoicesProvider.overrideWithValue(choices),
        libraryWorkspaceScopeProvider.overrideWithValue(
          const LibraryWorkspaceScope(
            workspaceId: 'account',
            databaseName: 'widget_test',
            replicaNamespace: 'test',
            importsLegacyData: false,
          ),
        ),
        aniListSignedInProvider.overrideWithValue(true),
        aniListViewerIdProvider.overrideWithValue(42),
        metadataContentPolicyProvider.overrideWithValue(
          const ContentSafetyPolicy(),
        ),
        homeSnapshotProvider.overrideWith((ref, key) => fixture()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: HomeWidgetBridge()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(writes.single, contains(link));
    expect(access.allows('account', manga.id, token), isTrue);
    discoveryFailed = true;
    container.read(widgetRefreshProvider.notifier).refresh();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(writes, hasLength(1));
    expect(access.allows('account', manga.id, token), isTrue);
    discoveryFailed = false;
    container.read(widgetRefreshProvider.notifier).refresh();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(writes.last, contains(link));
    expect(forced.last, isTrue);
    await container
        .read(widgetPrefsProvider.notifier)
        .save(HomeKind.read, const WidgetOptions(private: true));
    await tester.pump();
    expect(writes.last, '{}');
    expect(access.allows('account', manga.id, token), isFalse);
    await tester.pump(const Duration(milliseconds: 500));
    expect(writes.last, isNot(contains(manga.title)));
    expect(writes.last, isNot(contains(token)));
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'history preserves earlier visits, excludes private rows and keeps one row per day',
    () {
      final snapshot = fixture();
      final visits = snapshot.history([
        AniListActivity(
          id: 9,
          type: 'ANIME_LIST',
          primaryUser: const AniListUserSnippet(id: 2, name: 'Me'),
          media: anime,
          statusLabel: 'Watched episode',
          progressLabel: '3',
          createdAt: now.subtract(const Duration(days: 5)),
        ),
        AniListActivity(
          id: 10,
          type: 'ANIME_LIST',
          primaryUser: const AniListUserSnippet(id: 2, name: 'Me'),
          media: anime,
          statusLabel: 'Watched episode',
          isPrivate: true,
          createdAt: now.subtract(const Duration(days: 4)),
        ),
      ]);
      expect(visits, hasLength(4));
      expect(visits.first.resume, isTrue);
      expect(visits.first.part, 6);
      expect(visits.first.fraction, closeTo(1 / 3, .001));
      expect(visits.last.part, 3);
      expect(visits.last.resume, isFalse);
      expect(visits[2].activity?.id, 9);
      expect(
        cards(snapshot.build({HomeKind.history}, {}), 'history'),
        hasLength(2),
      );
    },
  );

  test(
    'solid and transparent backgrounds are stored per widget and sent to both hosts',
    () {
      final settings = WidgetOptions.decode(
        const WidgetOptions(
          background: WidgetBackground.solid,
          color: 0x002233,
        ).toJson(),
      );
      final data = fixture().build(
        {HomeKind.read, HomeKind.watch, HomeKind.activity},
        {
          HomeKind.read: settings,
          HomeKind.watch: const WidgetOptions(
            background: WidgetBackground.transparent,
          ),
        },
      );
      expect((data['read'] as Map)['color'], 0x002233);
      expect((data['read'] as Map)['background'], 'solid');
      expect((data['watch'] as Map)['background'], 'transparent');
      expect((data['activity'] as Map)['background'], 'artwork');
      expect(
        WidgetOptions.decode({'color': -1}).color,
        const WidgetOptions().color,
      );
    },
  );

  testWidgets('widget settings persist independently across restarts', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        activeWidgetsProvider.overrideWith((ref) async => {HomeKind.watch}),
      ],
    );
    addTearDown(container.dispose);
    await container.read(widgetPrefsProvider.future);
    await container
        .read(widgetPrefsProvider.notifier)
        .save(
          HomeKind.watch,
          const WidgetOptions(private: true, theme: WidgetTheme.light),
        );
    container.invalidate(widgetPrefsProvider);
    final prefs = await container.read(widgetPrefsProvider.future);
    expect(prefs[HomeKind.watch]!.private, isTrue);
    expect(prefs[HomeKind.watch]!.theme, WidgetTheme.light);
    expect(prefs[HomeKind.read], isNull);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      homeWidgetChannel,
      (call) async => call.method == 'active' ? ['watch'] : true,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(homeWidgetChannel, null),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: [LibraryTestLabels()],
          home: Scaffold(body: HomeWidgetSettingsPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Home screen widgets'), findsOneWidget);
    await tester.tap(find.text('Continue watching'));
    await tester.pumpAndSettle();
    expect(find.text('Hide personal data'), findsOneWidget);
    Future<void> tapVisible(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
    }

    await tapVisible(find.text('My library only'));
    await tester.pumpAndSettle();
    await tapVisible(find.text('Hide personal data'));
    await tester.pumpAndSettle();
    expect(
      container.read(widgetPrefsProvider).requireValue[HomeKind.watch]!.private,
      isFalse,
    );
    expect(
      container
          .read(widgetPrefsProvider)
          .requireValue[HomeKind.watch]!
          .libraryOnly,
      isTrue,
    );
    await tapVisible(find.text('Automatic'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Solid colour').last);
    await tester.pumpAndSettle();
    await tapVisible(find.textContaining('Custom color'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '#123456');
    await tapVisible(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(
      container.read(widgetPrefsProvider).requireValue[HomeKind.watch]!.color,
      0x123456,
    );
    await tapVisible(find.text('Continue watching'));
    await tester.pumpAndSettle();
    await tapVisible(find.text('Upcoming episodes'));
    await tester.pumpAndSettle();
    await tapVisible(find.text('My library only'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All AniList airings').last);
    await tester.pumpAndSettle();
    container.invalidate(widgetPrefsProvider);
    final restored = await container.read(widgetPrefsProvider.future);
    expect(restored[HomeKind.schedule]!.schedule, WidgetSchedule.all);
    expect(restored[HomeKind.countdown], isNull);
    expect(restored[HomeKind.watch]!.libraryOnly, isTrue);
    await tester.pumpAndSettle();

    await tapVisible(find.text('My library'));
    await tester.pumpAndSettle();
    for (final (media, label) in [
      (WidgetMedia.both, 'Watching / Reading'),
      (WidgetMedia.anime, 'Watching'),
      (WidgetMedia.manga, 'Reading'),
    ]) {
      await container
          .read(widgetPrefsProvider.notifier)
          .save(
            HomeKind.library,
            WidgetOptions(media: media, shelf: WidgetShelf.current),
          );
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(DropdownButton<WidgetShelf>, label),
        findsOneWidget,
      );
    }
  });
}
