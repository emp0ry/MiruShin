@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/security/app_secure_storage.dart';
import 'package:mirushin/core/utils/settings_preferences.dart';
import 'package:mirushin/features/home_widgets/widget_background.dart';
import 'package:mirushin/features/home_widgets/widget_bridge.dart';
import 'package:mirushin/features/home_widgets/widget_kind.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/application/local_library_provider.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/features/settings/data/workspace_preferences_store.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/watch/application/resume_choice.dart';
import 'package:mirushin/main.dart' as app;
import 'package:mirushin/shared/models/library_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Library extends LocalLibraryController {
  @override
  List<LibraryItem> build() => const [];
}

class _Locked extends Fake implements AppSecureStorage {
  @override
  Future<String?> readAniListAccessToken() async => null;
  @override
  Future<DateTime?> readAniListExpiresAt() async => null;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const channel = homeWidgetChannel;
  final calls = <MethodCall>[];
  var kinds = <String>[];
  Future<bool>? write;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    kinds = ['feed'];
    write = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'active' => kinds,
        'update' => await (write ?? Future.value(true)),
        'complete' => null,
        _ => throw MissingPluginException(),
      };
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<Object?> tap() {
    final reply = Completer<ByteData?>();
    messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('refresh')),
      reply.complete,
    );
    return reply.future.then(
      (data) => data == null ? null : channel.codec.decodeEnvelope(data),
    );
  }

  test(
    'headless entry point finishes after a saved private snapshot',
    () async {
      SharedPreferences.setMockInitialValues({
        'home_widgets.options.v1': '{"feed":{"private":true}}',
        SettingsPreferences.selectedLibraryAniListIdKey: 18,
        workspacePreferenceKey(
          'anilist:18',
          SettingsPreferences.appLanguageKey,
        ): 'ru',
      });
      await app.refreshHomeWidgets();
      expect(calls.map((call) => call.method), [
        'active',
        'update',
        'complete',
      ]);
      final update = calls[1].arguments;
      expect(update['force'], true);
      expect(update['images'], isEmpty);
      final card = jsonDecode(update['json'])['feed'];
      expect(card['empty'], 'Данные скрыты');
      expect(card['items'], isEmpty);
      expect(calls.last.arguments, true);
    },
  );

  test('cold launch reads the local library and closes its database', () async {
    final temp = await Directory.systemTemp.createTemp('mirushin-widget-');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(paths, (_) async => temp.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(paths, null);
      await temp.delete(recursive: true);
    });
    kinds = ['library', 'shortcuts'];
    await app.refreshHomeWidgets();
    expect(calls.map((call) => call.method), ['active', 'update', 'complete']);
    expect(jsonDecode(calls[1].arguments['json']).keys, contains('library'));
    expect(calls.last.arguments, true);
  });

  test(
    'locked credentials cannot turn a signed-in snapshot into a guest',
    () async {
      SharedPreferences.setMockInitialValues({
        SettingsPreferences.anilistViewerIdKey: 42,
      });
      expect(await refreshSavedWidgets(storage: _Locked()), isFalse);
      expect(calls, isEmpty);
    },
  );

  test('shortcut-only installations never refresh', () async {
    kinds = ['shortcuts'];
    await app.refreshHomeWidgets();
    expect(calls.map((call) => call.method), ['active', 'complete']);
    expect(calls.last.arguments, false);
  });

  const empty = TrackerLocalAnimeLibrary(folders: [], pendingMutations: []);
  const activity = AniListActivity(
    id: 1,
    type: 'ANIME_LIST',
    primaryUser: AniListUserSnippet(id: 123, name: 'Haru'),
    media: MediaItem(
      id: 'anilist:21',
      title: 'Sky',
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
      statusLabel: 'RELEASING',
      episodeCount: 12,
      runtimeMinutes: 24,
    ),
    progressLabel: '5',
  );
  const result = AniListPagedChunk<AniListActivity>(
    items: [activity],
    hasNextPage: false,
  );
  final requests = <Completer<AniListPagedChunk<AniListActivity>>>[];
  ProviderContainer container({bool withLibrary = false}) {
    requests.clear();
    final choices = ResumeChoices('test');
    addTearDown(choices.dispose);
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        activeWidgetsProvider.overrideWith(
          (ref) async => {HomeKind.feed, if (withLibrary) HomeKind.library},
        ),
        resumeChoicesProvider.overrideWithValue(choices),
        localLibraryProvider.overrideWith(_Library.new),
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
        trackerLocalAnimeLibraryProvider.overrideWith((ref) async => empty),
        trackerLocalMangaLibraryProvider.overrideWith((ref) async => empty),
        metadataContentPolicyProvider.overrideWithValue(
          const ContentSafetyPolicy(),
        ),
        aniListActivitiesProvider.overrideWith((ref, query) {
          final pending = Completer<AniListPagedChunk<AniListActivity>>();
          requests.add(pending);
          return pending.future;
        }),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  testWidgets(
    'paused app joins taps and replies only after the refresh is saved',
    (tester) async {
      final scope = container();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: const MaterialApp(home: HomeWidgetBridge()),
        ),
      );
      await tester.pumpAndSettle();
      requests.single.complete(
        const AniListPagedChunk(items: [], hasNextPage: false),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      calls.clear();
      final saved = Completer<bool>();
      write = saved.future;
      final answers = <Object?>[];
      final a = tap().then(answers.add);
      final b = tap().then(answers.add);
      await tester.idle();
      expect(requests, hasLength(2));
      expect(calls, isEmpty);
      requests.last.complete(result);
      await tester.pump(const Duration(milliseconds: 180));
      expect(calls.single.method, 'update');
      expect(calls.single.arguments['force'], true);
      final snapshot = jsonDecode(calls.single.arguments['json']);
      expect(snapshot['feed']['items'].single['title'], 'Haru');
      expect(answers, isEmpty);
      saved.complete(true);
      await Future.wait([a, b]);
      expect(answers, [true, true]);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox());
      expect(await tap(), isNull);
    },
  );

  testWidgets('slow feed preserves its cache key while the library refreshes', (
    tester,
  ) async {
    final scope = container(withLibrary: true);
    final refreshing = scope
        .read(widgetRefreshProvider.notifier)
        .refreshInPlace(russian: false);
    await tester.idle();
    await tester.pump(const Duration(milliseconds: 4200));
    expect(await refreshing, true);
    final cards = jsonDecode(calls.single.arguments['json']);
    expect(cards['library']['cacheKey'], isNotEmpty);
    expect(cards['feed']['fallbackKey'], isNotEmpty);
    expect(cards['feed']['cacheKey'], isNull);
    requests.single.complete(result);
    await tester.pump();
    expect(calls, hasLength(1));
  });

  testWidgets('a partial headless snapshot cannot replace a verified feed', (
    tester,
  ) async {
    final scope = container(withLibrary: true);
    final refresh = scope
        .read(widgetRefreshProvider.notifier)
        .refreshInPlace(russian: false, headless: true);
    await tester.idle();
    requests.single.completeError(StateError('offline'));
    await tester.pump(const Duration(milliseconds: 180));
    expect(await refresh, false);
    expect(calls, isEmpty);
  });

  testWidgets('a rejected native write preserves existing resume grants', (
    tester,
  ) async {
    const key = 'home_widgets.resume.v1';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(key, ['previous/grant']);
    write = Future.value(false);
    final scope = container();
    final refresh = scope
        .read(widgetRefreshProvider.notifier)
        .refreshInPlace(russian: false);
    await tester.idle();
    requests.single.complete(result);
    await tester.pump(const Duration(milliseconds: 180));
    expect(calls.single.method, 'update');
    expect(await refresh, false);
    expect(prefs.getStringList(key), ['previous/grant']);
  });

  testWidgets('privacy change while waiting cancels the stale publish', (
    tester,
  ) async {
    final scope = container();
    final refreshing = scope
        .read(widgetRefreshProvider.notifier)
        .refreshInPlace(russian: false);
    await tester.idle();
    expect(requests, hasLength(1));
    await scope
        .read(widgetPrefsProvider.notifier)
        .save(HomeKind.feed, const WidgetOptions(private: true));
    requests.single.complete(result);
    await tester.pump(const Duration(milliseconds: 180));
    expect(await refreshing, false);
    expect(calls, isEmpty);
  });

  testWidgets('a late reply cannot publish after the system deadline', (
    tester,
  ) async {
    final scope = container();
    final refreshing = scope
        .read(widgetRefreshProvider.notifier)
        .refreshInPlace(russian: false);
    await tester.idle();
    await tester.pump(const Duration(seconds: 7));
    expect(await refreshing, false);
    requests.single.complete(result);
    await tester.pump(const Duration(seconds: 1));
    expect(calls, isEmpty);
  });
}
