@TestOn('vm')
library;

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
import 'package:mirushin/features/watch/application/resume_choice.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

final now = DateTime(2026, 12, 29, 12);
HomeSnapshot fixture({MediaItem video = anime, bool hidden = false}) =>
    HomeSnapshot(
      now: now,
      russian: true,
      policy: const ContentSafetyPolicy(),
      signedIn: true,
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
        (id: anime.id, at: now, progress: 2, completed: false),
        (
          id: manga.id,
          at: now.subtract(const Duration(days: 1)),
          progress: 3,
          completed: true,
        ),
        (
          id: anime.id,
          at: now.subtract(const Duration(days: 8)),
          progress: 1,
          completed: false,
        ),
      ],
      characters: const [character],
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
      expect(data.length, 14);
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
      expect(values(data, 'stats'), ['≈ 48 мин', '2', '0', '0']);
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
    'all 14 platform providers use the same identifiers, in a single iOS extension',
    () {
      final ios = File('ios/Widgets/MiruShinWidgets.swift').readAsStringSync();
      final android = File(
        'android/app/src/main/kotlin/com/emp0ry/mirushin/widgets/HomeWidgets.kt',
      ).readAsStringSync();
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      final project = File(
        'ios/Runner.xcodeproj/project.pbxproj',
      ).readAsStringSync();
      expect(
        RegExp('com.apple.product-type.app-extension').allMatches(project),
        hasLength(1),
      );
      expect(
        ios,
        contains(
          '.supportedFamilies([.systemSmall, .systemMedium, .systemLarge])',
        ),
      );
      for (final key in HomeKind.values.map((k) => k.name)) {
        expect(ios, contains('let kind = WidgetKind.$key }'));
        expect(android, contains('("$key", R.string.widget_'));
        expect(manifest, contains('@xml/widget_$key"'));
        final xml = File(
          'android/app/src/main/res/xml/widget_$key.xml',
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
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(homeWidgetChannel, (
      MethodCall call,
    ) async {
      expect(call.method, 'update');
      writes.add(call.arguments['json'] as String);
      return true;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(homeWidgetChannel, null),
    );
    final container = ProviderContainer(
      overrides: [
        activeWidgetsProvider.overrideWith((ref) async => {HomeKind.read}),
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
          home: Scaffold(body: HomeWidgetSettingsPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Home screen widgets'), findsOneWidget);
    await tester.tap(find.text('Continue watching'));
    await tester.pumpAndSettle();
    expect(find.text('Hide personal data'), findsOneWidget);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(
      container.read(widgetPrefsProvider).requireValue[HomeKind.watch]!.private,
      isFalse,
    );
  });
}
