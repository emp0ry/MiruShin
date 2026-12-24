import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/core/platform/tv_platform.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/application/player_host.dart';
import 'package:mirushin/features/player/application/tv_controller.dart';
import 'package:mirushin/features/player/data/pip_controller.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/domain/remote_playback.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/player/engine/remote_player_engine.dart';
import 'package:mirushin/features/player/presentation/player_host_layer.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/small_player.dart';
import 'support/tv.dart';

class _Playback extends FakePlayback {
  final volumes = <double>[];

  @override
  Future<void> playOn(RemoteTarget? target, {bool resume = true}) async {
    final engine = target?.createEngine(const RemoteMediaDetails());
    await engine?.open(PlayerSource(url: state.server!.url));
    state = state.copyWith(engine: engine ?? FakeEngine());
  }

  @override
  Future<void> setVolume(double volume) async => volumes.add(volume);
}

class _AndroidPip extends UnsupportedPipController {
  const _AndroidPip();

  @override
  bool get isSupported => true;
}

void main() {
  setUpAll(() => AppLocalizations.load(const Locale('en')));

  late FakeTvBackend backend;
  late _Playback playback;

  Future<void> start(WidgetTester t, {bool androidTv = false}) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    backend = FakeTvBackend();
    playback = _Playback();
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const Scaffold()),
        playerRoute(),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          playbackControllerProvider.overrideWith(() => playback),
          tvBackendProvider.overrideWithValue(backend),
          watchPartyProvider.overrideWith(IdleWatchParty.new),
          isAndroidTvProvider.overrideWithValue(androidTv),
          pipControllerProvider.overrideWithValue(const _AndroidPip()),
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
    ProviderScope.containerOf(
          t.element(find.byType(PlayerHostLayer)),
          listen: false,
        )
        .read(playerHostProvider.notifier)
        .open(
          const DirectPlayerRouteArgs(
            item: MediaPlaybackItem(
              id: 'episode',
              title: 'Black Clover',
              mediaType: MediaType.anime,
              servers: [
                MediaServer(
                  id: 'server',
                  name: 'Server',
                  sourceName: 'Test',
                  url: 'https://example.invalid/video.m3u8',
                  streamType: StreamType.hls,
                ),
              ],
            ),
          ),
          router: router,
        );
    await settle(t);
  }

  Future<void> openSheet(WidgetTester t) async {
    await t.tap(find.byTooltip('Play on TV'));
    await settle(t);
  }

  testWidgets('a TV is found, chosen and left again', (t) async {
    await start(t);
    expect(find.text('Zoom'), findsOneWidget);
    await openSheet(t);
    expect(find.text('AirPlay'), findsOneWidget);
    expect(find.text('Looking for Chromecast…'), findsOneWidget);

    backend.found.add([kFakeTv]);
    await settle(t);
    expect(find.text('Chromecast Ultra'), findsOneWidget);
    await t.tap(find.text('Living room'));
    await settle(t);
    // The list closes by itself and the picture is on the TV.
    expect(find.text('Looking for Chromecast…'), findsNothing);
    expect(find.text('Playing on Living room'), findsOneWidget);
    expect(find.text('Zoom'), findsNothing);
    expect(backend.found.hasListener, isFalse);

    // The controls stay for as long as there is no picture to cover.
    await t.pump(const Duration(seconds: 20));
    expect(find.byTooltip('Play on TV').hitTestable(), findsOneWidget);

    await openSheet(t);
    expect(find.text('Playing here'), findsOneWidget);
    await t.drag(find.byType(Slider).last, const Offset(-60, 0));
    await t.pump(const Duration(seconds: 2));
    expect(playback.volumes, isNotEmpty);

    await t.tap(find.text('Stop'));
    await settle(t);
    expect(find.text('Playing on Living room'), findsNothing);
    expect(find.text('Zoom'), findsOneWidget);
    expect(backend.connections.single.closed, isTrue);
  });

  testWidgets('the list says what went wrong', (t) async {
    await start(t);
    backend.connectFailure = RemoteFailure.unreachable;
    await openSheet(t);
    backend.found.add([kFakeTv]);
    await settle(t);
    await t.tap(find.text('Living room'));
    await settle(t);
    expect(find.text(RemoteFailure.unreachable.message), findsWidgets);
    expect(find.text('Living room'), findsOneWidget);
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('an empty network gets advice', (t) async {
    await start(t);
    await openSheet(t);
    await t.pump(const Duration(seconds: 7));
    expect(find.textContaining('No Chromecast found.'), findsOneWidget);
  });

  testWidgets('a TV has no button for other TVs', (t) async {
    await start(t, androidTv: true);
    expect(find.byTooltip('Play on TV'), findsNothing);
  });
}

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 60));
  }
}
