@TestOn('mac-os')
library;

import 'dart:async';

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

AniListAnimeListFolder _library(int episode, DateTime airingAt) =>
    AniListAnimeListFolder(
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
            posterUrl: '',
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
    calls.clear();
    pending = [];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return switch (call.method) {
        'initialize' || 'requestPermissions' => true,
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
