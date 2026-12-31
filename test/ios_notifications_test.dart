import 'dart:async';
import 'dart:io' show Directory, File;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/security/app_secure_storage.dart';
import 'package:mirushin/core/utils/settings_preferences.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/notifications/airing_notification_scheduler.dart';
import 'package:mirushin/features/notifications/inbox_refresh.dart';
import 'package:mirushin/features/notifications/native_inbox_alerts.dart';
import 'package:mirushin/features/notifications/native_push_device.dart';
import 'package:mirushin/features/profile/application/anilist_user_settings_provider.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/features/profile/presentation/profile_page.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Settings extends SettingsController {
  @override
  Future<void> get ready => Future.value();

  @override
  SettingsState build() => SettingsState(
    anilistAccessToken: 'test',
    anilistViewerId: 42,
    anilistExpiresAt: DateTime.utc(2100),
  );
  void signOut() => state = const SettingsState();
}

class _Options extends AniListUserSettingsController {
  @override
  Future<AniListUserSettings> build() async =>
      const AniListUserSettings(viewerId: 42);

  void disable() => state = const AsyncData(
    AniListUserSettings(viewerId: 42, airingNotifications: false),
  );
}

class _Storage extends Fake implements AppSecureStorage {
  String? token = 'test';
  @override
  Future<String?> readAniListAccessToken() async => token;
  @override
  Future<DateTime?> readAniListExpiresAt() async => DateTime.utc(2100);
  @override
  Future<String?> readPushDevice() async => null;
}

class _Client extends AniListApiClient {
  int requests = 0;
  int time = 100;
  @override
  Future<List<Map<String, dynamic>>> notificationAlerts(
    int viewer,
    List<String> types,
  ) async {
    requests++;
    expect(viewer, 42);
    expect(types, ['FOLLOWING']);
    return [
      {'type': 'FOLLOWING', 'createdAt': time},
    ];
  }
}

const _cover =
    'https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/bx21.jpg';

AniListAnimeListFolder _library(
  int episode,
  DateTime airingAt, {
  String poster = '',
}) => AniListAnimeListFolder(
  name: 'Watching',
  status: AniListListStatus.current,
  entries: [
    AniListAnimeListEntry(
      id: 1,
      status: AniListListStatus.current,
      progress: 0,
      nextEpisode: episode,
      airingAt: airingAt,
      mediaItem: MediaItem(
        id: 'anilist:21',
        title: 'Example',
        originalTitle: '',
        overview: '',
        type: MediaType.anime,
        year: 2026,
        posterUrl: poster,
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
  const plugin = MethodChannel('dexterous.com/flutter/local_notifications');
  const device = AiringNotificationScheduler.iosNotifications;
  final calls = <MethodCall>[];
  final messenger = binding.defaultBinaryMessenger;
  var access = 'undecided';
  final routes = <String>[];
  final client = _Client();
  Map<String, dynamic>? launch;
  Future<void> Function(Map args)? inspectSchedule;
  var failCancellation = false;
  Future<Directory> posterCache() async {
    final root = await Directory.systemTemp.createTemp(
      'mirushin-ios-poster-test-',
    );
    addTearDown(() => root.delete(recursive: true));
    return root;
  }

  late NativePushController push;
  Iterable<MethodCall> sent(String method) =>
      calls.where((c) => c.method == method);

  setUpAll(() async {
    IOSFlutterLocalNotificationsPlugin.registerWith();
    await AppLocalizations.load(const Locale('en'));
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({
      SettingsPreferences.anilistViewerIdKey: 42,
    });
    access = 'undecided';
    calls.clear();
    routes.clear();
    launch = null;
    inspectSchedule = null;
    failCancellation = false;
    client.time = 100;
    client.requests = 0;
    push = NativePushController(storage: _Storage());
    messenger.setMockMethodCallHandler(device, (call) async {
      calls.add(call);
      return switch (call.method) {
        'access' => access,
        'openSettings' => true,
        _ => null,
      };
    });
    messenger.setMockMethodCallHandler(plugin, (call) async {
      calls.add(call);
      if (call.method == 'cancelAll' && failCancellation) {
        throw PlatformException(code: 'cancel_failed');
      }
      if (call.method == 'zonedSchedule') {
        await inspectSchedule?.call(call.arguments as Map);
      }
      if (call.method == 'requestPermissions') {
        if (access == 'undecided') access = 'allowed';
        return access == 'allowed';
      }
      return switch (call.method) {
        'initialize' => true,
        'pendingNotificationRequests' => <Object>[],
        'getNotificationAppLaunchDetails' => launch,
        _ => null,
      };
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(device, null);
    messenger.setMockMethodCallHandler(plugin, null);
    debugDefaultTargetPlatformOverride = null;
    push.dispose();
  });

  Future<ProviderContainer> open(WidgetTester tester) async {
    AiringNotificationScheduler.resetForTesting();
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer(
      overrides: [
        settingsProvider.overrideWith(_Settings.new),
        aniListUserSettingsProvider.overrideWith(_Options.new),
        anilistApiClientProvider.overrideWithValue(client),
        nativePushProvider.overrideWithValue(push),
        trackerLocalAnimeLibraryProvider.overrideWith(
          (_) async => TrackerLocalAnimeLibrary(
            canonical: true,
            folders: [
              _library(45, DateTime.now().add(const Duration(hours: 3))),
            ],
            pendingMutations: const [],
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: Stack(
              children: [
                const ProfileAniListSettingsPage(),
                NativeInboxListener(routes.add),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final button = find.text(label);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  test('notification targets admit only the inbox and AniList anime', () {
    expect(notificationRoute(AppRoutes.notifications), AppRoutes.notifications);
    for (final payload in [
      '/media/anilist:21',
      '/media/anilist%3A21',
      '/media/anilist:anime:21',
    ]) {
      expect(
        notificationRoute(payload),
        AppRoutes.mediaDetailsPath('anilist:21'),
      );
    }
    for (final payload in [
      null,
      '',
      '/media/anilist:0',
      '/media/anilist:21?x',
      '/media/anilist:manga:1',
      'https://example.org',
      '/settings',
    ]) {
      expect(notificationRoute(payload), isNull);
    }
  });

  test(
    'the episode poster upgrades the same pending iOS reminder with a local thumbnail',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      access = 'allowed';
      final png = Uint8List.fromList([137, 80, 78, 71]);
      final fetched = <String>[];
      final root = await posterCache();
      AiringNotificationScheduler.resetForTesting(
        cacheRoot: () async => root,
        loadPoster: (url) async {
          fetched.add(url);
          return png;
        },
      );
      File? staging;
      Uint8List? received;
      inspectSchedule = (args) async {
        final attachments = args['platformSpecifics']['attachments'] as List?;
        if (attachments == null) return;
        staging = File(attachments.single['filePath'] as String);
        received = await staging!.readAsBytes();
      };
      await AiringNotificationScheduler.syncAnimeList(
        [
          _library(
            26,
            DateTime.now().add(const Duration(hours: 2)),
            poster: _cover,
          ),
        ],
        enabled: true,
        locale: const Locale('en'),
      );
      final requests = sent(
        'zonedSchedule',
      ).map((call) => call.arguments).toList();
      expect(fetched, [_cover]);
      expect(requests, hasLength(2));
      for (final key in [
        'id',
        'payload',
        'scheduledDateTime',
        'title',
        'body',
      ]) {
        expect(requests.first[key], isNotNull, reason: key);
        expect(requests.last[key], requests.first[key], reason: key);
      }
      expect(requests.first['platformSpecifics']['attachments'], isNull);
      expect(requests.last['body'], 'Episode 26 is now available');
      expect(
        requests
            .last['platformSpecifics']['attachments']
            .single['hideThumbnail'],
        isFalse,
      );
      expect(staging!.path, endsWith('.png'));
      expect(received, png);
      expect(await staging!.exists(), isFalse);
    },
  );

  test(
    'offline and rejected attachments keep the original text reminder',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      access = 'allowed';
      final library = [
        _library(
          26,
          DateTime.now().add(const Duration(hours: 2)),
          poster: _cover,
        ),
      ];
      var online = false;
      final root = await posterCache();
      AiringNotificationScheduler.resetForTesting(
        cacheRoot: () async => root,
        loadPoster: (_) async => online ? Uint8List.fromList([1]) : null,
      );
      Map? pending;
      inspectSchedule = (args) async {
        if (args['platformSpecifics']['attachments'] != null) {
          throw PlatformException(code: 'rejected_attachment');
        }
        pending = args;
      };
      await AiringNotificationScheduler.syncAnimeList(library, enabled: true);
      expect(sent('zonedSchedule'), hasLength(1));
      expect(pending?['id'], 21026);
      online = true;
      await AiringNotificationScheduler.syncAnimeList(library, enabled: true);
      expect(sent('zonedSchedule'), hasLength(3));
      expect(pending?['payload'], AppRoutes.mediaDetailsPath('anilist:21'));
      expect(sent('cancel'), isEmpty);
    },
  );

  for (final reject in [false, true]) {
    test(
      'sign-out blocks late posters even if cancellation fails (rejected=$reject)',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        failCancellation = reject;
        access = 'allowed';
        final loading = Completer<void>();
        final image = Completer<Uint8List?>();
        final root = await posterCache();
        AiringNotificationScheduler.resetForTesting(
          cacheRoot: () async => root,
          loadPoster: (_) {
            loading.complete();
            return image.future;
          },
        );
        final syncing = AiringNotificationScheduler.syncAnimeList([
          _library(
            26,
            DateTime.now().add(const Duration(hours: 2)),
            poster: _cover,
          ),
        ], enabled: true);
        await loading.future;
        expect(sent('zonedSchedule'), hasLength(1));
        await AiringNotificationScheduler.cancelAll(includeDelivered: true);
        image.complete(Uint8List.fromList([1]));
        await syncing;
        expect(sent('cancelAll'), hasLength(1));
        expect(sent('zonedSchedule'), hasLength(1));
      },
    );
  }
  testWidgets(
    'iPhone profile requests access only on tap and schedules from the local library',
    (tester) async {
      final container = await open(tester);
      expect(find.text('Web Push'), findsNothing);
      expect(find.text('Allow notifications'), findsOneWidget);
      expect(sent('requestPermissions'), isEmpty);
      expect(sent('zonedSchedule'), isEmpty);
      await tap(tester, 'Allow notifications');
      expect(sent('requestPermissions'), hasLength(1));
      expect(
        sent('zonedSchedule').single.arguments['payload'],
        AppRoutes.mediaDetailsPath('anilist:21'),
      );
      await tap(tester, 'Send test notification');
      expect(sent('show').single.arguments['payload'], AppRoutes.notifications);
      expect(sent('setRefresh'), isEmpty);
      (container.read(aniListUserSettingsProvider.notifier) as _Options)
          .disable();
      await tester.pumpAndSettle();
      expect(sent('cancelAllPendingNotifications'), isNotEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  void background() {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      binding.handleAppLifecycleStateChanged(state);
    }
  }

  void resume() {
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      binding.handleAppLifecycleStateChanged(state);
    }
  }

  testWidgets(
    'denied permission opens iOS settings and is rechecked on return',
    (tester) async {
      access = 'denied';
      await open(tester);
      await tap(tester, 'Open iOS Settings');
      expect(sent('openSettings'), hasLength(1));
      expect(sent('requestPermissions'), isEmpty);
      background();
      access = 'allowed';
      resume();
      await tester.pumpAndSettle();
      expect(find.text('Send test notification'), findsOneWidget);
      expect(sent('zonedSchedule'), isNotEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'a previous Web Push connection never blocks the native event picker',
    (tester) async {
      access = 'allowed';
      await open(tester);
      push.value = PushDevice(
        address: 'https://personal.example.workers.dev',
        key: 'a' * 64,
        viewer: 42,
        ready: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('Web Push'), findsOneWidget);
      await tap(tester, 'Choose events');
      expect(find.textContaining('ANILIST_TOKEN'), findsNothing);
      await tap(tester, 'New follower');
      await tap(tester, 'Apply');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(inboxSelectionKey(42)), ['FOLLOWING']);
      expect(sent('setRefresh').last.arguments, isTrue);
      expect(push.value?.ready, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'episode launch and opt-in refresh do not leak after sign-out',
    (tester) async {
      launch = {
        'notificationLaunchedApp': true,
        'notificationResponse': {
          'notificationResponseType': 0,
          'payload': '/media/anilist:21',
        },
      };
      access = 'allowed';
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(inboxSelectionKey(42), ['FOLLOWING']);
      await prefs.setInt(inboxCursorKey(42), 100);
      final container = await open(tester);
      expect(routes, [AppRoutes.mediaDetailsPath('anilist:21')]);
      expect(sent('setRefresh').last.arguments, isTrue);
      await messenger.handlePlatformMessage(
        plugin.name,
        plugin.codec.encodeMethodCall(
          const MethodCall('didReceiveNotificationResponse', {
            'notificationResponseType': 0,
            'payload': AppRoutes.notifications,
          }),
        ),
        (_) {},
      );
      await tester.pump();
      expect(routes.last, AppRoutes.notifications);
      background();
      client.time = 101;
      final result = Completer<bool>();
      await messenger.handlePlatformMessage(
        device.name,
        device.codec.encodeMethodCall(const MethodCall('refresh')),
        (data) {
          result.complete(device.codec.decodeEnvelope(data!) == true);
        },
      );
      await tester.pump();
      expect(await result.future, isTrue);
      expect(sent('show'), hasLength(1));
      expect(prefs.getInt(inboxCursorKey(42)), 101);
      resume();
      await tester.pumpAndSettle();
      expect(sent('show'), hasLength(1));
      (container.read(settingsProvider.notifier) as _Settings).signOut();
      await tester.pumpAndSettle();
      expect(sent('setRefresh').last.arguments, isFalse);
      expect(sent('cancelAll'), isNotEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  test(
    'a background-only launch checks opt-in and credentials before fetching',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final storage = _Storage();
      final prefs = await SharedPreferences.getInstance();
      Future<String> check() =>
          refreshSavedInbox(storage: storage, createClient: (_) => client);
      expect(await check(), 'disabled');
      await prefs.setStringList(inboxSelectionKey(42), ['FOLLOWING', 'AIRING']);
      await prefs.setInt(inboxCursorKey(42), 99);
      expect(await check(), 'disabled');
      access = 'allowed';
      storage.token = null;
      expect(await check(), 'retry');
      expect(client.requests, 0);
      expect(prefs.getInt(inboxCursorKey(42)), 99);
      storage.token = 'test';
      expect(await check(), 'success');
      expect(await check(), 'success');
      expect(sent('show'), hasLength(1));
      expect(prefs.getInt(inboxCursorKey(42)), 100);
      await prefs.remove(SettingsPreferences.anilistViewerIdKey);
      expect(await check(), 'disabled');
      expect(client.requests, 2);
    },
  );
}
