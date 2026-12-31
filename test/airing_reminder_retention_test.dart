@TestOn('mac-os')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/cache/metadata_cache_store.dart';
import 'package:mirushin/features/metadata/application/metadata_cache_provider.dart';
import 'package:mirushin/features/notifications/airing_notification_scheduler.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/tracking/application/anilist_library_provider.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Settings extends SettingsController {
  final _loaded = Completer<void>();

  @override
  Future<void> get ready => _loaded.future;

  @override
  SettingsState build() => const SettingsState();

  void finish({String token = '', int? viewer}) {
    state = state.copyWith(anilistAccessToken: token, anilistViewerId: viewer);
    _loaded.complete();
  }
}

AniListAnimeListFolder _library(
  int episode,
  DateTime airingAt,
) => AniListAnimeListFolder(
  name: 'Watching',
  status: AniListListStatus.current,
  entries: [
    AniListAnimeListEntry(
      id: 1,
      status: AniListListStatus.current,
      progress: 0,
      nextEpisode: episode,
      airingAt: airingAt,
      mediaItem: const MediaItem(
        id: 'anilist:21',
        title: 'Example',
        originalTitle: '',
        overview: '',
        type: MediaType.anime,
        year: 2026,
        posterUrl:
            'https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/bx21.jpg',
        backdropUrl: '',
        rating: 8,
        genres: [],
        sourceProvider: 'AniList',
        externalIds: {'anilist': '21', 'anilist_is_adult': 'false'},
        statusLabel: '',
      ),
    ),
  ],
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final calls = <MethodCall>[];
  var pending = <Map<String, Object?>>[];

  Iterable<String> removals() =>
      calls.map((call) => call.method).where((name) => name.contains('cancel'));

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    AiringNotificationScheduler.resetForTesting();
    calls.clear();
    pending = [];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return switch (call.method) {
        'initialize' ||
        'requestPermissions' ||
        'requestNotificationsPermission' => true,
        'pendingNotificationRequests' => pending,
        _ => null,
      };
    });
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  Future<_Settings> openLibrary() async {
    final container = ProviderContainer(
      overrides: [
        settingsProvider.overrideWith(_Settings.new),
        metadataCacheStoreProvider.overrideWithValue(
          const MetadataCacheStore(),
        ),
      ],
    );
    addTearDown(container.dispose);
    final library = container.listen(anilistAnimeListProvider, (_, _) {});
    await pumpEventQueue();
    // The signed-in rebuild would contact AniList.
    library.close();
    return container.read(settingsProvider.notifier) as _Settings;
  }

  test('startup keeps reminders while the saved session is loading', () async {
    final settings = await openLibrary();
    expect(removals(), isEmpty);
    settings.finish(token: 'token', viewer: 42);
    await pumpEventQueue();
    expect(removals(), isEmpty);
  });

  test('a signed-out library still removes every reminder', () async {
    final settings = await openLibrary();
    settings.finish();
    await pumpEventQueue();
    expect(removals(), ['cancelAll']);
  });

  for (final platform in [TargetPlatform.macOS, TargetPlatform.android]) {
    test(
      'a $platform episode keeps its poster until the system can consume it',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        if (platform == TargetPlatform.android) {
          AndroidFlutterLocalNotificationsPlugin.registerWith();
        }
        final root = await Directory.systemTemp.createTemp('mirushin-poster-');
        addTearDown(() => root.delete(recursive: true));
        final bytes = Uint8List.fromList([137, 80, 78, 71]);
        AiringNotificationScheduler.resetForTesting(
          cacheRoot: () async => root,
          loadPoster: (_) async => bytes,
        );
        final when = DateTime.now().add(const Duration(hours: 3));
        final library = [_library(45, when)];
        await AiringNotificationScheduler.syncAnimeList(library, enabled: true);
        final requests = calls.where((call) => call.method == 'zonedSchedule');
        expect(requests, hasLength(2));
        final data = requests.last.arguments;
        final settings = data['platformSpecifics'];
        final String path;
        if (platform == TargetPlatform.android) {
          path = settings['largeIcon'] as String;
          expect(settings['styleInformation']['bigPicture'], path);
        } else {
          path = settings['attachments'].single['filePath'] as String;
          expect(settings['attachments'].single['hideThumbnail'], isFalse);
        }
        final image = File(path);
        expect(await image.readAsBytes(), bytes);
        pending = [
          {'id': data['id'], 'payload': data['payload']},
        ];
        await AiringNotificationScheduler.syncAnimeList(library, enabled: true);
        expect(requests, hasLength(2));
        expect(await image.exists(), isTrue);
        if (platform == TargetPlatform.android) {
          await image.delete();
          await AiringNotificationScheduler.syncAnimeList(
            library,
            enabled: true,
          );
          expect(requests, hasLength(3));
          expect(await image.readAsBytes(), bytes);
        } else {
          await image.setLastModified(
            DateTime.now().subtract(const Duration(days: 1)),
          );
        }
        await AiringNotificationScheduler.syncAnimeList([], enabled: true);
        expect(await image.exists(), isFalse);
        expect(removals(), ['cancel']);
      },
    );
  }

  test('a refresh in the last minute keeps a pending reminder', () async {
    const id = 21 * 1000 + 45;
    pending = [
      {'id': id, 'title': '', 'body': '', 'payload': '/media/anilist:21'},
    ];
    final soon = DateTime.now().add(const Duration(seconds: 40));
    await AiringNotificationScheduler.syncAnimeList([
      _library(45, soon),
    ], enabled: true);
    expect(removals(), isEmpty);
    expect(calls.where((call) => call.method == 'zonedSchedule'), isEmpty);

    // A title which is no longer followed must still lose its reminder.
    await AiringNotificationScheduler.syncAnimeList([], enabled: true);
    expect(removals(), ['cancel']);
  });
}
