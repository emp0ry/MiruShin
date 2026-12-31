import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/navigation/overlay_observer.dart';
import 'package:mirushin/core/platform/tv_platform.dart';
import 'package:mirushin/core/widgets/sheet_drag_handle.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/application/player_host.dart';
import 'package:mirushin/features/player/application/player_settings.dart';
import 'package:mirushin/features/player/data/pip_controller.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/presentation/player_host_layer.dart';
import 'package:mirushin/features/player/presentation/player_page.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/small_player.dart';

MediaPlaybackItem _item(
  int number, {
  Map<String, String> ids = const {},
  MediaItem? media,
}) => MediaPlaybackItem(
  id: 'episode-$number',
  contentMedia: media,
  title: 'Episode $number',
  mediaType: MediaType.anime,
  externalIds: ids,
  servers: const [
    MediaServer(
      id: 'server',
      name: 'Server',
      sourceName: 'Test',
      url: 'https://example.invalid/video.m3u8',
      streamType: StreamType.hls,
    ),
  ],
  currentEpisodeId: '1_$number',
  seasonNumber: 1,
  episodeNumber: number.toDouble(),
);

class _App {
  final playback = FakePlayback();
  final results = <Object?>[];
  final routes = <Object?>[];
  final titles = <(String, Object?)>{};
  MediaItem? media;
  Map<String, String> ids = const {};
  late GoRouter router;
  late ProviderContainer container;

  PlayerHost get host => container.read(playerHostProvider.notifier);
  PlayerHostState get state => container.read(playerHostProvider);

  Future<void> start(
    WidgetTester t, {
    Size size = const Size(1280, 800),
    PlayerSettings settings = const PlayerSettings(),
    bool tv = false,
    bool shell = false,
    PipController pip = const UnsupportedPipController(),
  }) async {
    SharedPreferences.setMockInitialValues({
      'mirushin.player.settings': jsonEncode(settings.toJson()),
    });
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    FakeSurface.mounts = 0;
    final pages = [
      GoRoute(path: '/', builder: (_, _) => _Home(this)),
      GoRoute(
        path: '/other',
        builder: (context, _) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: context.pop,
              child: const Text('Other page'),
            ),
          ),
        ),
      ),
      for (final path in [AppRoutes.mediaDetails, AppRoutes.offlineTitle])
        GoRoute(
          path: path,
          builder: (_, state) {
            titles.add((state.uri.path, state.extra));
            return Scaffold(
              body: Text('Page of ${state.pathParameters['id']}'),
            );
          },
        ),
    ];
    router = GoRouter(
      observers: [OverlayObserver()],
      routes: [
        if (shell)
          ShellRoute(builder: (_, _, child) => child, routes: pages)
        else
          ...pages,
        playerRoute(onOpen: routes.add),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          playbackControllerProvider.overrideWith(() => playback),
          watchPartyProvider.overrideWith(IdleWatchParty.new),
          isAndroidTvProvider.overrideWithValue(tv),
          pipControllerProvider.overrideWithValue(pip),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          builder: playerLayer(router),
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
        ),
      ),
    );
    await t.pumpAndSettle();
    container = ProviderScope.containerOf(
      t.element(find.byType(PlayerHostLayer)),
      listen: false,
    );
  }

  Future<void> open(WidgetTester t, int number) async {
    await t.tap(find.text('Open $number'));
    await settle(t);
  }

  Future<void> back(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await settle(t);
  }
}

class _Home extends StatelessWidget {
  const _Home(this.app);
  final _App app;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        for (final number in [1, 2])
          TextButton(
            onPressed: () async => app.results.add(
              await openPlayer(
                context,
                _item(number, media: app.media, ids: app.ids),
                tag: number,
              ),
            ),
            child: Text('Open $number'),
          ),
        TextButton(
          onPressed: () => context.push('/other'),
          child: const Text('Go'),
        ),
        TextButton(
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            builder: (_) => const SizedBox(height: 200, child: Text('Menu')),
          ),
          child: const Text('Open menu'),
        ),
      ],
    ),
  );
}

/// The app's window as Windows sees it, in pixels of the screen.
class _Window {
  _Window(this.t, {double scale = 1}) {
    t.view.devicePixelRatio = scale;
    _apply();
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('mirushin/window'),
      _call,
    );
    addTearDown(pip.dispose);
  }

  static const start = Rect.fromLTWH(100, 60, 1280, 800);
  final WidgetTester t;
  final pip = DesktopPipController();
  Rect rect = start;
  bool fullscreen = false;
  bool borderless = false;
  bool onTop = false;
  int moves = 0;

  void _apply() =>
      t.view.physicalSize = fullscreen ? const Size(1920, 1080) : rect.size;

  Future<Object?> _call(MethodCall call) async {
    double at(String key) => ((call.arguments as Map)[key] as int).toDouble();
    switch (call.method) {
      case 'isFullscreen':
        return fullscreen;
      case 'setFullscreen':
        fullscreen = call.arguments as bool;
      case 'getWindowRect':
        return {
          'x': rect.left.toInt(),
          'y': rect.top.toInt(),
          'width': rect.width.toInt(),
          'height': rect.height.toInt(),
        };
      case 'setWindowSize':
        rect = rect.topLeft & Size(at('width'), at('height'));
      case 'setWindowRect':
        rect = Rect.fromLTWH(at('x'), at('y'), at('width'), at('height'));
      case 'moveToCorner':
        rect = Offset(1904 - rect.width, 1024 - rect.height) & rect.size;
      case 'setBorderless':
        borderless = call.arguments as bool;
      case 'setAlwaysOnTop':
        onTop = call.arguments as bool;
      case 'startWindowDrag':
        moves++;
    }
    _apply();
    return call.method == 'setFullscreen' ? fullscreen : null;
  }

  /// The place in the window of a point on the screen.
  Offset within(Offset screen) =>
      (screen - rect.topLeft) / t.view.devicePixelRatio;

  Future<TestGesture> point(Offset screen) async {
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: within(screen));
    addTearDown(mouse.removePointer);
    await settle(t);
    return mouse;
  }

  Future<void> pull(TestGesture mouse, Offset from, Offset by) async {
    await mouse.moveTo(within(from));
    await mouse.down(within(from));
    await t.pump();
    for (var i = 1; i <= 20; i++) {
      await mouse.moveTo(within(from + by * (i / 20)));
      await t.pump(const Duration(milliseconds: 16));
    }
    await mouse.up();
    await settle(t);
  }
}

/// The player has timers of its own, so nothing ever settles completely.
Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Rect _picture(WidgetTester t) => t.getRect(find.byType(PlayerPage));

Matcher _near(Offset at) => within<Offset>(distance: .5, from: at);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  setUp(() {
    for (final channel in [
      SystemChannels.platform,
      const MethodChannel('mirushin/window'),
    ]) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => null,
      );
    }
  });

  void on(
    TargetPlatform platform,
    String name,
    Future<void> Function(WidgetTester) body,
  ) => testWidgets(name, (t) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body(t);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 10));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final (size, fromHandle) in [
    (const Size(1392, 495), false),
    (const Size(320, 568), true),
    (const Size(568, 320), true),
  ]) {
    on(TargetPlatform.android, 'drag scrolled player settings on $size', (
      t,
    ) async {
      final app = _App();
      await app.start(t, size: size);
      t.view.padding = const FakeViewPadding(top: 24, bottom: 16);
      await app.open(t, 1);
      await t.tap(find.byIcon(Icons.settings_rounded));
      await settle(t);

      final sheet = find.byType(BottomSheet);
      final title = find.text('Player Settings');
      final list = find.descendant(of: sheet, matching: find.byType(ListView));
      final header = t.getRect(title);
      final body = t.getRect(list);
      expect(t.getTopLeft(sheet).dy, greaterThanOrEqualTo(24));
      expect(body.bottom, lessThanOrEqualTo(size.height - 16));
      expect(body.height, greaterThan(size.height * .90 - 96));
      expect(find.text('Player engine').hitTestable(), findsOneWidget);
      if (size.width > 1000) {
        expect(find.text('Keyboard shortcuts').hitTestable(), findsOneWidget);
      }

      await t.drag(list, const Offset(0, -240));
      await settle(t);
      expect(find.text('Player engine').hitTestable(), findsNothing);
      expect(t.getRect(title), header);
      final target = fromHandle ? find.byType(SheetDragHandle) : title;
      final drag = await t.startGesture(t.getCenter(target));
      await drag.moveBy(const Offset(0, 24)); // Cross the drag threshold.
      await drag.moveBy(const Offset(0, 60));
      await t.pump();
      expect(t.getRect(title).top, greaterThan(header.top));
      await drag.moveBy(Offset(0, size.height * .5));
      await drag.up();
      await settle(t);
      expect(sheet, findsNothing);
      expect(find.byType(PlayerPage), findsOneWidget);
    });
  }

  on(TargetPlatform.iOS, 'a short quality menu fits its one choice', (t) async {
    final app = _App();
    await app.start(t, size: const Size(844, 390));
    await app.open(t, 1);
    await t.tap(find.byIcon(Icons.high_quality_rounded));
    await settle(t);
    final sheet = find.byType(BottomSheet);
    expect(t.getSize(sheet).height, lessThan(200));
    await t.tap(find.descendant(of: sheet, matching: find.byTooltip('Close')));
    await settle(t);
    expect(sheet, findsNothing);
  });

  on(TargetPlatform.macOS, 'holding Space speeds up as far as the engine can', (
    t,
  ) async {
    final app = _App();
    await app.start(t, settings: const PlayerSettings(playbackSpeed: 1.5));
    await app.open(t, 1);
    final engine = app.playback.engine;

    Future<void> hold(double shown) async {
      engine.speeds.clear();
      await t.sendKeyDownEvent(LogicalKeyboardKey.space);
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 40));
        await t.sendKeyRepeatEvent(LogicalKeyboardKey.space);
      }
      expect(engine.speeds, [shown]);
      expect(engine.value.playbackSpeed, shown);
      expect(find.text(shown == 2 ? 'x2' : 'x$shown'), findsOneWidget);
      await t.sendKeyUpEvent(LogicalKeyboardKey.space);
      await settle(t);
      expect(engine.speeds, [shown, 1.5]);
      expect(app.playback.state.temporarySpeedActive, isFalse);
    }

    await hold(2.5);
    // A backend can still advertise a lower maximum.
    engine.maxPlaybackSpeed = 2;
    await hold(2.0);
    expect(app.playback.log.where((line) => !line.startsWith('load')), isEmpty);
  });

  on(TargetPlatform.macOS, 'Escape cancels entry before AppKit receives it', (
    t,
  ) async {
    final app = _App();
    await app.start(
      t,
      settings: const PlayerSettings(macosEdgeToEdgeFullscreen: true),
    );
    await app.open(t, 1);
    final gate = Completer<void>();
    final requests = <bool>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.arguments == SystemUiMode.immersiveSticky.toString()) {
          await gate.future;
        }
        return null;
      },
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('mirushin/window'),
      (call) async {
        if (call.method != 'setFullscreen') return null;
        requests.add(call.arguments as bool);
        return call.arguments;
      },
    );
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.pump();
    expect(requests, isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    gate.complete();
    await settle(t);
    expect(requests, [false]);
    expect(app.state.small, isFalse);
    expect(app.state.active, isTrue);
  });

  on(
    TargetPlatform.macOS,
    'Back during fullscreen entry waits before shrinking',
    (t) async {
      final app = _App();
      await app.start(t);
      final transition = Completer<void>();
      final calls = <String>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('mirushin/window'),
        (call) async {
          if (call.method == 'setFullscreen') {
            calls.add('fullscreen ${call.arguments}');
            await transition.future;
            return call.arguments;
          }
          if (call.method == 'configurePlayerFullscreen') {
            calls.add('configure ${(call.arguments as Map)['enabled']}');
          }
          if (call.method == 'endPlayerFullscreen') calls.add('end');
          return null;
        },
      );
      await app.open(t, 1);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pump();
      await app.back(t);
      expect(app.state.small, isFalse);
      expect(calls, ['configure false', 'fullscreen true', 'fullscreen false']);
      transition.complete();
      await settle(t);
      expect(app.state.small, isTrue);
      expect(calls.last, 'end');
      await app.container
          .read(playerSettingsProvider.notifier)
          .setMacosEdgeToEdgeFullscreen(true);
      await settle(t);
      expect(
        calls.last,
        'end',
        reason: 'The small player must leave the app window alone',
      );
      app.host.expand();
      await settle(t);
      expect(calls.last, 'configure true');
      expect(app.playback.log, ['load episode-1']);
    },
  );

  on(TargetPlatform.macOS, 'Back leaves the same player in a small window', (
    t,
  ) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    expect(find.byType(PlayerPage), findsOneWidget);
    expect(find.byType(PlayerAnchor), findsOneWidget);
    expect(_picture(t).width, 1280);
    final page = t.state(find.byType(PlayerPage));

    await app.back(t);
    expect(app.state.small, isTrue);
    expect(find.byType(PlayerAnchor), findsNothing);
    final window = _picture(t);
    expect(window.width, closeTo(1280 * .27, 1));
    expect(window.right, closeTo(1260, 1));
    expect(window.bottom, closeTo(780, 1));

    // The pages work as usual meanwhile.
    await t.tap(find.text('Go'));
    await settle(t);
    expect(find.text('Other page'), findsOneWidget);
    expect(_picture(t).topLeft, _near(window.topLeft));

    await t.tapAt(window.center);
    await settle(t);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: window.center);
    addTearDown(mouse.removePointer);
    await settle(t);
    expect(
      t.getCenter(find.byTooltip('Close player')).dx,
      lessThan(t.getCenter(find.byTooltip('Back to player')).dx),
    );
    await t.tap(find.byTooltip('Back to player'));
    await settle(t);
    expect(app.state.small, isFalse);
    expect(_picture(t).size, const Size(1280, 800));
    expect(find.byType(PlayerAnchor), findsOneWidget);

    // Back again returns to the page the user is on by now.
    await app.back(t);
    expect(find.text('Other page'), findsOneWidget);
    expect(app.state.small, isTrue);

    expect(t.state(find.byType(PlayerPage)), same(page));
    expect(FakeSurface.mounts, 1);
    expect(app.playback.log, ['load episode-1']);
    expect(app.results, isEmpty);

    await t.tap(find.byTooltip('Close player'));
    await settle(t);
    expect(find.byType(PlayerPage), findsNothing);
    expect(find.text('Other page'), findsOneWidget);
    expect(app.playback.log, ['load episode-1', 'stop episode-1']);
    expect(app.results, [null]);
    expect(app.state.active, isFalse);
  });

  MediaItem media(String id, String type) => MediaItem.fromJson({
    'id': id,
    'title': 'Title',
    'type': type,
    'externalIds': {'anilist_is_adult': 'false', 'tmdb_adult': 'false'},
  });

  for (final (id, type) in [
    ('anilist:123', 'anime'),
    ('tmdb:movie:5', 'movie'),
    ('tmdb:tv:7', 'series'),
  ]) {
    on(TargetPlatform.macOS, 'the title opens its page under the player: $id', (
      t,
    ) async {
      final app = _App()..media = media(id, type);
      // The choice is about Back only.
      await app.start(
        t,
        settings: const PlayerSettings(shrinkOnBack: false),
        shell: true,
      );
      await app.open(t, 1);
      final page = t.state(find.byType(PlayerPage));

      await t.tap(find.byTooltip('Open title'));
      await settle(t);
      expect(app.state.small, isTrue);
      expect(find.text('Page of $id'), findsOneWidget);
      expect(app.titles, {(AppRoutes.mediaDetailsPath(id), app.media)});

      // The page is there already, so another one is not put over it.
      app.host.expand();
      await settle(t);
      expect(app.state.small, isFalse);
      expect(find.byType(PlayerAnchor), findsOneWidget);
      await t.tap(find.byTooltip('Open title'));
      await settle(t);
      expect(app.state.small, isTrue);
      expect(find.text('Page of $id'), findsOneWidget);
      await app.back(t);
      expect(find.text('Open 1'), findsOneWidget);

      expect(t.state(find.byType(PlayerPage)), same(page));
      expect(FakeSurface.mounts, 1);
      expect(app.playback.log, ['load episode-1']);
    });
  }

  on(TargetPlatform.android, 'the title of a download without a catalog', (
    t,
  ) async {
    final app = _App()
      ..media = media('addon:abc', 'series')
      ..ids = const {'mirushin_offline_download_id': '1'};
    await app.start(t, size: const Size(390, 844), shell: true);
    await app.open(t, 1);
    await t.tap(find.text('Episode 1').first);
    await settle(t);
    expect(app.state.small, isTrue);
    expect(app.titles.single.$1, AppRoutes.offlineTitlePath('addon:abc'));
  });

  on(TargetPlatform.macOS, 'a title without a page is not a button', (t) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    expect(find.text('Episode 1'), findsWidgets);
    expect(find.byTooltip('Open title'), findsNothing);
  });

  on(TargetPlatform.macOS, 'the title of a finished stream closes the player', (
    t,
  ) async {
    final app = _App()..media = media('anilist:123', 'anime');
    await app.start(t, settings: const PlayerSettings(autoplayNext: false));
    await app.open(t, 1);
    app.playback.end();
    await settle(t);
    await t.tap(find.byTooltip('Open title'), warnIfMissed: false);
    await settle(t);
    expect(app.state.active, isFalse);
    expect(find.byType(PlayerPage), findsNothing);
    expect(find.text('Page of anilist:123'), findsOneWidget);
    expect(app.playback.log, ['load episode-1', 'stop episode-1']);
  });

  on(TargetPlatform.macOS, 'the buttons of the window control the stream', (
    t,
  ) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    await app.back(t);
    double shown() => t
        .widget<AnimatedOpacity>(
          find.ancestor(
            of: find.byTooltip('Close player'),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .opacity;
    expect(shown(), 0);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: _picture(t).center);
    addTearDown(mouse.removePointer);
    await settle(t);
    expect(shown(), 1);

    final seconds = const PlayerSettings().seekInterval.inSeconds;
    await t.tap(find.byTooltip('Back $seconds s'));
    await t.tap(find.byTooltip('Forward $seconds s'));
    expect(app.playback.log.skip(1), ['seek -$seconds', 'seek $seconds']);
    await t.tap(find.byTooltip('Pause'));
    await settle(t);
    expect(
      app.container.read(playbackControllerProvider).desiredPlaying,
      isFalse,
    );
    expect(find.byTooltip('Play'), findsOneWidget);

    // A paused window keeps its buttons in sight.
    await mouse.moveTo(Offset.zero);
    await settle(t);
    expect(shown(), 1);
    await t.tap(find.byTooltip('Play'));
    await settle(t);
    expect(shown(), 0);
  });

  on(TargetPlatform.macOS, 'the window goes where it is dragged', (t) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    await app.back(t);
    final start = _picture(t);

    await t.timedDrag(
      find.byType(FakeSurface),
      const Offset(-400, -200),
      const Duration(seconds: 1),
      warnIfMissed: false,
    );
    await settle(t);
    final free = _picture(t);
    expect(free.width, closeTo(start.width, .5));
    expect(free.left, inInclusiveRange(start.left - 520, start.left - 300));
    expect(free.top, inInclusiveRange(start.top - 300, start.top - 130));

    // Never off the screen, and drawn to an edge that is near.
    await t.timedDrag(
      find.byType(FakeSurface),
      const Offset(-3000, -3000),
      const Duration(seconds: 1),
      warnIfMissed: false,
    );
    await settle(t);
    expect(_picture(t).topLeft, _near(const Offset(20, 20)));

    // It stays there for the next time.
    app.host.expand();
    await settle(t);
    await app.back(t);
    expect(_picture(t).topLeft, _near(const Offset(20, 20)));
    expect(FakeSurface.mounts, 1);
  });

  on(TargetPlatform.macOS, 'its sides and corners change the size', (t) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    await app.back(t);
    final start = _picture(t);
    double aspect(Rect rect) => rect.width / rect.height;
    Future<void> pull(Offset from, Offset by) async {
      final mouse = await t.startGesture(from, kind: PointerDeviceKind.mouse);
      for (var i = 0; i < 20; i++) {
        await mouse.moveBy(by / 20);
        await t.pump(const Duration(milliseconds: 16));
      }
      await mouse.up();
      await mouse.removePointer();
      await settle(t);
    }

    // The far corner stays where it is, and so do the proportions.
    await pull(start.topLeft + const Offset(3, 3), const Offset(-160, -90));
    final large = _picture(t);
    expect(large.width, closeTo(start.width + 160, 8));
    expect(large.bottomRight, _near(start.bottomRight));
    expect(aspect(large), closeTo(aspect(start), .01));

    await pull(large.centerLeft + const Offset(2, 0), const Offset(100, 0));
    final less = _picture(t);
    expect(less.width, closeTo(large.width - 100, 8));
    expect(less.right, closeTo(start.right, .5));

    await pull(less.topCenter + const Offset(0, 2), const Offset(0, 1000));
    expect(_picture(t).width, closeTo(200, .5));
    await pull(
      _picture(t).topLeft + const Offset(2, 2),
      const Offset(-2000, 0),
    );
    final most = _picture(t);
    expect(most.width, lessThan(1280 * .8));
    expect(most.left, greaterThan(20));
    expect(most.top, greaterThanOrEqualTo(20));
    expect(aspect(most), closeTo(aspect(start), .01));
    expect(FakeSurface.mounts, 1);

    // Remembered for the next stream and the next start.
    app.host.close();
    await settle(t);
    await app.open(t, 2);
    await app.back(t);
    expect(_picture(t).width, closeTo(most.width, .5));
    expect(
      app.container.read(playerSettingsProvider).value!.windowWidth,
      closeTo(most.width, .5),
    );

    // The buttons in the corners still work under the mouse.
    final expand = t.getCenter(find.byTooltip('Back to player'));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: expand);
    addTearDown(mouse.removePointer);
    await settle(t);
    await mouse.down(expand);
    await mouse.up();
    await settle(t);
    expect(app.state.small, isFalse);
    expect(app.state.growing, isFalse);
    expect(find.byType(PlayerAnchor), findsOneWidget);
  });

  on(TargetPlatform.macOS, 'it makes room for a sheet, not for a dialog', (
    t,
  ) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    await app.back(t);
    final window = _picture(t);
    await t.tap(find.text('Open menu'));
    await settle(t);
    expect(_picture(t).top, closeTo(20, .5));
    await app.back(t);
    expect(_picture(t).topLeft, _near(window.topLeft));
    showDialog<void>(
      context: t.element(find.text('Go')),
      builder: (_) => const AlertDialog(title: Text('Question')),
    ).ignore();
    await settle(t);
    expect(find.text('Question'), findsOneWidget);
    expect(_picture(t).topLeft, _near(window.topLeft));
    await app.back(t);
  });

  on(TargetPlatform.iOS, 'two fingers change the size on a phone', (t) async {
    final app = _App();
    await app.start(t, size: const Size(390, 844));
    await app.open(t, 1);
    await app.back(t);
    final start = _picture(t);
    final left = await t.startGesture(start.center - const Offset(30, 0));
    final right = await t.startGesture(start.center + const Offset(30, 0));
    for (var i = 0; i < 20; i++) {
      await left.moveBy(const Offset(-3, 0));
      await right.moveBy(const Offset(3, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await left.up();
    await right.up();
    await settle(t);
    final large = _picture(t);
    expect(large.width, greaterThan(start.width * 1.3));
    expect(large.width, lessThanOrEqualTo(370.5));
    expect(large.left, greaterThanOrEqualTo(9.5));
    expect(large.right, lessThanOrEqualTo(380.5));
    expect(large.bottom, lessThanOrEqualTo(754.5));
    expect(app.state.small, isTrue);
  });

  double timelineShown(WidgetTester t) => t
      .widget<AnimatedOpacity>(
        find
            .ancestor(
              of: find.byType(PlayerTimeline),
              matching: find.byType(AnimatedOpacity),
            )
            .first,
      )
      .opacity;

  on(TargetPlatform.macOS, 'its timeline comes with the mouse and seeks', (
    t,
  ) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    await app.back(t);
    final window = _picture(t);
    expect(timelineShown(t), 0);
    // A pause shows the buttons, not the timeline.
    await app.playback.togglePlay();
    await settle(t);
    expect(timelineShown(t), 0);
    await app.playback.togglePlay();
    await settle(t);

    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: window.topCenter + const Offset(0, 50));
    addTearDown(mouse.removePointer);
    await settle(t);
    expect(timelineShown(t), 1);

    // The time stands between the buttons and the timeline.
    final time = t.getRect(find.text('6:00 / 24:00'));
    expect(time.left, greaterThan(window.left));
    expect(time.bottom, lessThan(t.getCenter(find.byType(Slider)).dy - 6));
    expect(
      time.top,
      greaterThan(t.getRect(find.byIcon(Icons.pause_rounded)).bottom),
    );

    final track = t.getRect(find.byType(Slider)).deflate(10);
    Offset at(double part) =>
        Offset(track.left + track.width * part, track.center.dy);
    await mouse.moveTo(at(.5));
    await settle(t);
    await mouse.down(at(.5));
    await mouse.up();
    await settle(t);
    expect(app.playback.log.last, 'seek to 12');

    // A pull along it neither moves the window nor changes its size, and may
    // go on outside.
    await mouse.down(at(.5));
    for (final part in [.6, .7, .75]) {
      await mouse.moveTo(at(part));
      await t.pump(const Duration(milliseconds: 16));
    }
    await mouse.moveTo(at(.75) + const Offset(0, -400));
    await settle(t);
    expect(timelineShown(t), 1);
    expect(app.playback.log.last, 'seek to 12');
    await mouse.up();
    await settle(t);
    expect(app.playback.log.last, 'seek to 18');
    expect(_picture(t), window);
    expect(timelineShown(t), 0);
    expect(app.state.small, isTrue);
  });

  on(TargetPlatform.iOS, 'its timeline follows a finger', (t) async {
    final app = _App();
    await app.start(t, size: const Size(390, 844));
    await app.open(t, 1);
    await app.back(t);
    final window = _picture(t);
    final track = t.getRect(find.byType(Slider)).deflate(10);
    Offset at(double part) =>
        Offset(track.left + track.width * part, track.center.dy);

    // Out of sight it takes no touch.
    await t.tapAt(at(.5));
    await settle(t);
    expect(app.playback.log, ['load episode-1']);
    expect(timelineShown(t), 1);

    final finger = await t.startGesture(at(.25));
    for (final part in [.4, .5, .6, .75]) {
      await finger.moveTo(at(part));
      await t.pump(const Duration(milliseconds: 16));
    }
    // It stays for as long as the finger does, and the time makes room.
    await t.pump(const Duration(seconds: 5));
    await settle(t);
    expect(timelineShown(t), 1);
    await finger.up();
    await settle(t);
    expect(app.playback.log.last, 'seek to 18');
    expect(_picture(t), window);
    await t.pump(const Duration(seconds: 3));
    await settle(t);
    expect(timelineShown(t), 0);

    // Even in the smallest window nothing covers the time.
    final corner = await t.startGesture(window.topLeft + const Offset(4, 4));
    await corner.moveBy(const Offset(40, 30));
    await corner.moveBy(const Offset(60, 40));
    await corner.up();
    await settle(t);
    expect(_picture(t).width, closeTo(200, .5));
    final time = t.getRect(find.text('6:00 / 24:00'));
    final pause = t.getRect(find.byIcon(Icons.pause_rounded));
    expect(time.top, greaterThanOrEqualTo(pause.bottom - .5));
    expect(time.bottom, lessThan(t.getCenter(find.byType(Slider)).dy - 6));
  });

  on(TargetPlatform.iOS, 'on a phone it stands above the navigation', (
    t,
  ) async {
    final app = _App();
    await app.start(t, size: const Size(390, 844));
    await app.open(t, 1);
    await app.back(t);
    final window = _picture(t);
    expect(window.right, closeTo(380, .5));
    expect(window.bottom, closeTo(844 - 80 - 10, .5));

    // Buttons come with a tap and go by themselves.
    double shown() => t
        .widget<AnimatedOpacity>(
          find.ancestor(
            of: find.byTooltip('Close player'),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .opacity;
    expect(shown(), 0);
    await t.tapAt(window.center);
    await settle(t);
    expect(shown(), 1);
    expect(app.state.small, isTrue);
    await t.pump(const Duration(seconds: 3));
    await settle(t);
    expect(shown(), 0);

    // Let go anywhere, it moves to the nearer side.
    await t.timedDrag(
      find.byType(FakeSurface),
      const Offset(-130, -300),
      const Duration(seconds: 1),
      warnIfMissed: false,
    );
    await settle(t);
    final side = _picture(t);
    expect(side.left, closeTo(10, .5));
    expect(side.top, lessThan(window.top - 200));

    // Out of the way of a menu, and back.
    await t.tap(find.text('Open menu'));
    await settle(t);
    expect(_picture(t).topLeft, _near(const Offset(10, 10)));
    await app.back(t);
    expect(find.text('Menu'), findsNothing);
    expect(_picture(t).top, closeTo(side.top, 1));
    expect(FakeSurface.mounts, 1);
  });

  on(TargetPlatform.macOS, 'another stream takes over the whole screen', (
    t,
  ) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    await app.back(t);

    // The episode that is playing only comes back to the front.
    await app.open(t, 1);
    expect(app.state.small, isFalse);
    expect(app.playback.log, ['load episode-1']);
    await app.back(t);

    await app.open(t, 2);
    expect(app.state.small, isFalse);
    expect(_picture(t).width, 1280);
    expect(app.playback.log, [
      'load episode-1',
      'stop episode-1',
      'load episode-2',
    ]);
    expect(app.results, [null, null]);
    expect(find.byType(PlayerPage), findsOneWidget);
  });

  on(TargetPlatform.macOS, 'the next episode goes on in the window', (t) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    await app.back(t);
    final window = _picture(t);
    app.playback.end();
    await settle(t);
    expect(app.results, isEmpty);
    await t.pump(const Duration(seconds: 5));
    await settle(t);
    final result = app.results.single! as PlayerNextEpisodeResult;
    expect(app.state.waiting, same(result.handoff));
    expect(app.state.small, isTrue);
    expect(find.byType(PlayerPage), findsNothing);
    expect(find.byTooltip('Close player'), findsOneWidget);

    final next = app.host.open(_item(2), handoff: result.handoff, tag: 2);
    await settle(t);
    expect(_picture(t).topLeft, _near(window.topLeft));
    expect(app.playback.log.last, 'load episode-2');

    // Only the current holder may use the window.
    expect(
      await app.host.open(_item(1), handoff: result.handoff, tag: 1),
      isNull,
    );
    expect(app.playback.log.last, 'load episode-2');

    app.host.close();
    await settle(t);
    expect(await next, isNull);
    expect(app.state.active, isFalse);
  });

  on(TargetPlatform.macOS, 'a next episode that fails leaves no window', (
    t,
  ) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    await app.back(t);
    app.playback.end();
    await settle(t);
    await t.pump(const Duration(seconds: 6));
    await settle(t);
    final handoff = playerHandoffOf(app.results.single)!;
    app.host.abandon(handoff, failed: true);
    await settle(t);
    expect(app.state.active, isFalse);
    expect(find.text('Next episode failed'), findsOneWidget);
    expect(await app.host.open(_item(2), handoff: handoff), isNull);
    await settle(t);
    expect(find.byType(PlayerPage), findsNothing);
  });

  on(TargetPlatform.macOS, 'without autoplay the window waits for a press', (
    t,
  ) async {
    final app = _App();
    await app.start(t, settings: const PlayerSettings(autoplayNext: false));
    await app.open(t, 1);
    await app.back(t);
    app.playback.end();
    await settle(t);
    await t.pump(const Duration(seconds: 10));
    await settle(t);
    expect(app.results, isEmpty);
    await t.tap(find.byTooltip('Next Episode'));
    await settle(t);
    expect(playerHandoffOf(app.results.single), isNotNull);
  });

  on(TargetPlatform.macOS, 'a player never made small has no handoff', (
    t,
  ) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    app.playback.end();
    await settle(t);
    await t.pump(const Duration(seconds: 6));
    await settle(t);
    expect(app.results.single, isA<PlayerNextEpisodeResult>());
    expect(playerHandoffOf(app.results.single), isNull);
    expect(app.state.active, isFalse);
    expect(find.byType(PlayerAnchor), findsNothing);
  });

  on(TargetPlatform.macOS, 'Back closes when there is nothing to go on with', (
    t,
  ) async {
    final app = _App();
    await app.start(t, settings: const PlayerSettings(shrinkOnBack: false));
    await app.open(t, 1);
    await app.back(t);
    expect(app.state.active, isFalse);
    expect(app.results, [null]);
    expect(find.text('Open 1'), findsOneWidget);

    await t.pumpWidget(const SizedBox());
    final failed = _App();
    await failed.start(t);
    await failed.open(t, 1);
    failed.playback.fail();
    await settle(t);
    await failed.back(t);
    expect(failed.state.active, isFalse);
    expect(failed.results, [null]);
  });

  on(TargetPlatform.macOS, 'a page over the player makes it small', (t) async {
    final app = _App();
    await app.start(t);
    await app.open(t, 1);
    app.router.push('/other');
    await settle(t);
    expect(app.state.small, isTrue);
    await t.tap(find.text('Other page'));
    await settle(t);
    expect(app.state.small, isFalse);
    expect(_picture(t).width, 1280);

    // A link elsewhere takes the route away; the stream goes on.
    app.router.go('/other');
    await settle(t);
    expect(app.state.small, isTrue);
    expect(find.byType(PlayerAnchor), findsNothing);
    expect(FakeSurface.mounts, 1);
    expect(app.playback.log, ['load episode-1']);
  });

  Future<(_App, _Window)> pip(
    WidgetTester t, {
    double scale = 1,
    PlayerSettings settings = const PlayerSettings(),
  }) async {
    final app = _App();
    final window = _Window(t);
    await app.start(t, settings: settings, pip: window.pip);
    t.view.devicePixelRatio = scale;
    window._apply();
    await app.open(t, 1);
    await t.sendKeyEvent(LogicalKeyboardKey.keyP);
    await settle(t);
    return (app, window);
  }

  on(TargetPlatform.windows, 'PiP has the buttons and the timeline', (t) async {
    final (app, window) = await pip(t);
    final page = t.state(find.byType(PlayerPage));
    expect(window.rect, const Rect.fromLTWH(1424, 754, 480, 270));
    expect((window.borderless, window.onTop), (true, true));
    expect(app.state.small, isFalse);
    expect(timelineShown(t), 0);

    app.playback.say('Subtitle');
    await t.pump();
    expect(
      t.widget<Text>(find.text('Subtitle')).style!.fontSize,
      lessThan(const PlayerSettings().subtitleFontSize),
    );

    final mouse = await window.point(
      window.rect.topCenter + const Offset(0, 9),
    );
    expect(timelineShown(t), 1);
    expect(find.text('6:00 / 24:00'), findsOneWidget);
    expect(
      t.getCenter(find.byTooltip('Close player')).dx,
      lessThan(t.getCenter(find.byTooltip('Back to player')).dx),
    );
    final seconds = const PlayerSettings().seekInterval.inSeconds;
    await t.tap(find.byTooltip('Back $seconds s'));
    await t.tap(find.byTooltip('Forward $seconds s'));
    expect(app.playback.log.skip(1), ['seek -$seconds', 'seek $seconds']);
    await t.tap(find.byTooltip('Pause'));
    await settle(t);
    expect(app.playback.state.desiredPlaying, isFalse);
    await t.tap(find.byTooltip('Play'));

    final track = t.getRect(find.byType(Slider)).deflate(10);
    final half = Offset(track.center.dx, track.center.dy);
    await mouse.moveTo(half);
    await mouse.down(half);
    await mouse.moveTo(half + Offset(track.width / 4, 0));
    await mouse.up();
    await settle(t);
    expect(app.playback.log.last, 'seek to 18');
    expect(window.moves, 0);

    // The keyboard goes on as in the full player, without its menus.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(app.playback.log.last, 'seek $seconds');
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(t);
    expect(app.playback.state.desiredPlaying, isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.keyE);
    await t.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await settle(t);
    expect(app.state.session!.navigator.currentState!.canPop(), isFalse);

    await t.tap(find.byTooltip('Back to player'));
    await settle(t);
    expect(window.rect, _Window.start);
    expect((window.borderless, window.onTop), (false, false));
    expect(find.byTooltip('Close player'), findsNothing);
    expect(t.state(find.byType(PlayerPage)), same(page));
    expect(FakeSurface.mounts, 1);
    expect(app.results, isEmpty);
  });

  on(TargetPlatform.windows, 'PiP moves and changes its size', (t) async {
    for (final scale in [1.0, 1.5]) {
      final (app, window) = await pip(t, scale: scale);
      final start = window.rect;
      expect(start.width, scale == 1 ? 480 : 540);
      final mouse = await window.point(start.center);
      await window.pull(
        mouse,
        start.topLeft + Offset(60 * scale, 60 * scale),
        const Offset(-90, 0),
      );
      expect(window.moves, 1);
      expect(window.rect, start);

      // The far side or corner stays where it is, and so do the proportions.
      void check(Rect before, double by, Alignment fixed) {
        expect(window.rect.width, closeTo(before.width + by, 16));
        expect(window.rect.size.aspectRatio, closeTo(16 / 9, .02));
        expect(
          fixed.withinRect(window.rect),
          within<Offset>(distance: 1.5, from: fixed.withinRect(before)),
        );
      }

      await window.pull(
        mouse,
        start.topLeft + const Offset(4, 4),
        const Offset(-200, -30),
      );
      check(start, 200, Alignment.bottomRight);
      final large = window.rect;
      await window.pull(
        mouse,
        large.centerLeft + const Offset(3, 0),
        const Offset(100, 0),
      );
      check(large, -100, Alignment.centerRight);
      final less = window.rect;
      await window.pull(
        mouse,
        less.topCenter + const Offset(0, 3),
        const Offset(0, -90),
      );
      check(less, 160, Alignment.bottomCenter);
      await window.pull(
        mouse,
        window.rect.bottomRight - const Offset(4, 4),
        const Offset(-900, 0),
      );
      final least = window.rect;
      expect(least.width, scale == 1 ? 280 : 336);
      expect(find.byTooltip('Close player'), findsOneWidget);
      expect(window.moves, 1);

      // The size is kept for the next time, the window's own for the return.
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t);
      expect(window.rect, _Window.start);
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await settle(t);
      expect(window.rect.width, least.width);
      expect(FakeSurface.mounts, 1);
      expect(app.playback.log, ['load episode-1']);
      await mouse.removePointer();
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 10));
    }
  });

  on(TargetPlatform.windows, 'the cross of PiP closes the player', (t) async {
    final app = _App();
    final window = _Window(t);
    await app.start(t, pip: window.pip);
    await app.open(t, 1);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await settle(t);
    expect(window.fullscreen, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.keyP);
    await settle(t);
    expect(window.fullscreen, isFalse);
    expect(window.rect.width, 480);

    // Full screen comes back with the full player.
    await t.sendKeyEvent(LogicalKeyboardKey.keyP);
    await settle(t);
    expect(window.fullscreen, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await settle(t);
    expect(window.fullscreen, isFalse);

    await t.sendKeyEvent(LogicalKeyboardKey.keyP);
    await settle(t);
    await window.point(window.rect.center);
    await t.tap(find.byTooltip('Close player'));
    await settle(t);
    expect(app.state.active, isFalse);
    expect(app.results, [null]);
    expect(app.playback.log, ['load episode-1', 'stop episode-1']);
    expect(window.rect, _Window.start);
    expect(
      (window.fullscreen, window.borderless, window.onTop),
      (false, false, false),
    );
    expect(find.text('Open 1'), findsOneWidget);
  });

  on(TargetPlatform.windows, 'the next episode goes on in PiP', (t) async {
    final (app, window) = await pip(t);
    final small = window.rect;
    app.playback.end();
    await settle(t);
    await t.pump(const Duration(seconds: 5));
    await settle(t);
    final handoff = playerHandoffOf(app.results.single)!;
    expect(app.state.waiting, same(handoff));
    expect(window.rect, small);
    expect(find.byTooltip('Close player'), findsOneWidget);

    app.host.open(_item(2), handoff: handoff, tag: 2).ignore();
    await settle(t);
    expect(app.playback.log.last, 'load episode-2');
    expect(window.rect, small);
    expect(window.onTop, isTrue);

    // One that fails gives the pages their window back.
    app.playback.end();
    await settle(t);
    await t.pump(const Duration(seconds: 6));
    await settle(t);
    expect(window.rect, small);
    app.host.abandon(app.state.waiting, failed: true);
    await settle(t);
    expect(app.state.active, isFalse);
    expect(window.rect, _Window.start);
    expect((window.borderless, window.onTop), (false, false));
    expect(find.text('Next episode failed'), findsOneWidget);
  });

  on(TargetPlatform.windows, 'a page over PiP gets the whole window', (
    t,
  ) async {
    final (app, window) = await pip(t);
    app.router.push('/other');
    await settle(t);
    expect(window.rect, _Window.start);
    expect(app.state.small, isTrue);
    expect(_picture(t).width, lessThan(500));
    expect(app.playback.log, ['load episode-1']);
  });

  on(TargetPlatform.android, 'TV and trailers keep the plain route', (t) async {
    final tv = _App();
    await tv.start(t, tv: true);
    await tv.open(t, 1);
    expect(tv.routes.last, isA<MediaPlaybackItem>());
    expect(tv.state.active, isFalse);

    await t.pumpWidget(const SizedBox());
    final app = _App();
    await app.start(t);
    app.host.open(_item(3, ids: {'mirushin_trailer': 'true'})).ignore();
    await settle(t);
    expect(app.routes.last, isA<MediaPlaybackItem>());
    expect(app.state.active, isFalse);
  });
}
