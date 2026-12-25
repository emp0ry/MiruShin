import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/application/player_host.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/player/presentation/player_host_layer.dart';
import 'package:mirushin/features/player/presentation/player_page.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/features/watch_party/domain/watch_party_models.dart';

/// The player's route as the app builds it.
GoRoute playerRoute({void Function(Object? extra)? onOpen}) => GoRoute(
  path: AppRoutes.watchPlay,
  builder: (_, state) {
    onOpen?.call(state.extra);
    if (state.extra is PlayerAnchorArgs) return const PlayerAnchor();
    final args = playerArgsFrom(state.extra)!;
    return PlayerPage(item: args.item);
  },
);

/// The layers of the app: the pages, and the player over them.
TransitionBuilder playerLayer(GoRouter router) =>
    (_, child) => Stack(
      children: [
        child!,
        Positioned.fill(
          child: Overlay.wrap(child: PlayerHostLayer(router: router)),
        ),
      ],
    );

class IdleWatchParty extends WatchPartyController {
  @override
  WatchPartyRoomState build() => WatchPartyRoomState.idle;
}

/// Plays whatever it is given, without a stream.
class FakePlayback extends PlaybackController {
  final log = <String>[];
  final loaded = <MediaPlaybackItem>[];
  VoidCallback? prepare;
  int _generation = 0;

  FakeEngine get engine => state.engine! as FakeEngine;

  @override
  PlaybackState build() => const PlaybackState();

  @override
  int get playbackGeneration => _generation;

  @override
  bool get allowsEpisodeNavigation => true;

  @override
  PlaybackRouteHint? get provenPlaybackRoute => null;

  @override
  Future<void> load(
    MediaPlaybackItem item, {
    PlaybackRouteHint? preferredPlaybackRoute,
  }) async {
    _generation++;
    log.add('load ${item.id}');
    loaded.add(item);
    state = PlaybackState(
      item: item,
      engine: FakeEngine(),
      server: item.servers.first,
      quality:
          item.servers.first.qualities
              .where((quality) => quality.label == item.initialQualityId)
              .firstOrNull ??
          StreamQuality.auto,
      controlsVisible: true,
      desiredPlaying: true,
    );
  }

  @override
  Future<void> stop() async {
    // The page also stops the stream while it is being disposed.
    await null;
    if (!ref.mounted || state.item == null) return;
    log.add('stop ${state.item!.id}');
    state = const PlaybackState();
  }

  void end() =>
      state = state.copyWith(autoNextVisible: true, confirmedEnded: true);

  void say(String text) => state = state.copyWith(
    subtitleCues: [
      SubtitleCue(
        start: Duration.zero,
        end: const Duration(hours: 1),
        text: text,
      ),
    ],
  );

  void fail() => state = state.copyWith(
    error: const PlayerError(title: 'Playback failed', message: ''),
  );

  @override
  Future<void> pause() async => state = state.copyWith(desiredPlaying: false);

  @override
  Future<void> togglePlay() async =>
      state = state.copyWith(desiredPlaying: !state.desiredPlaying);

  @override
  Future<void> seekBy(Duration offset, {Duration? flushDelay}) async =>
      log.add('seek ${offset.inSeconds}');

  @override
  Future<void> seekTo(Duration position) async =>
      log.add('seek to ${position.inMinutes}');

  @override
  Future<void> retry() async {}

  @override
  Future<void> markCurrentEpisodeWatched() async {}

  @override
  Future<void> waitForFinalProgressSave() async {}

  @override
  void setNextEpisodeHandler(void Function()? handler) {}

  @override
  void setPrepareNextEpisodeHandler(void Function()? handler) =>
      prepare = handler;
}

class FakeEngine extends PlayerEngine {
  final speeds = <double>[];

  @override
  double maxPlaybackSpeed = 3;

  @override
  final ValueNotifier<PlayerEngineState> state = ValueNotifier(
    const PlayerEngineState(
      position: Duration(minutes: 6),
      duration: Duration(minutes: 24),
      isInitialized: true,
      isPlaying: true,
      hasVideoSurface: true,
    ),
  );

  @override
  void addListener(VoidCallback listener) => state.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => state.removeListener(listener);

  @override
  Widget buildVideoSurface(BuildContext context) => FakeSurface(this);

  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = false,
  }) async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seekTo(Duration position) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    speeds.add(speed);
    state.value = state.value.copyWith(
      playbackSpeed: math.min(speed, maxPlaybackSpeed),
    );
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> dispose() async {}
}

/// Counts how often the picture is put into the tree. A second time would
/// pause it in browsers.
class FakeSurface extends StatefulWidget {
  FakeSurface(this.engine) : super(key: ObjectKey(engine));

  final FakeEngine engine;
  static int mounts = 0;

  @override
  State<FakeSurface> createState() => _FakeSurfaceState();
}

class _FakeSurfaceState extends State<FakeSurface> {
  @override
  void initState() {
    super.initState();
    FakeSurface.mounts++;
  }

  @override
  void activate() {
    super.activate();
    FakeSurface.mounts++;
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
