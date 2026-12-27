@TestOn('browser')
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/player/engine/video_player_engine.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _position = Duration(seconds: 72);
const _item = MediaPlaybackItem(
  id: 'local',
  title: 'Local',
  mediaType: MediaType.anime,
  ignoreProgress: true,
  servers: [
    MediaServer(
      id: 'fixture',
      name: 'Video',
      sourceName: 'Local',
      url: 'https://example.invalid/video.m3u8',
      streamType: StreamType.hls,
    ),
  ],
);

class _BrowserEngine extends VideoPlayerEngine {
  _BrowserEngine({this.stuck = false});
  final bool stuck;
  final opened = Completer<Duration?>();
  @override
  bool sourceDiscarded = false;
  Completer<void>? playGate;
  final playStarted = Completer<void>();
  int pauses = 0;
  int plays = 0;
  final seeks = <Duration>[];

  @override
  final ValueNotifier<PlayerEngineState> state = ValueNotifier(
    const PlayerEngineState(
      position: _position,
      duration: Duration(minutes: 4),
      isInitialized: true,
      hasVideoSurface: true,
    ),
  );

  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = true,
  }) async {
    opened.complete(startAt);
  }

  @override
  Future<void> play() async {
    plays++;
    if (!playStarted.isCompleted) playStarted.complete();
    if (playGate != null) await playGate!.future;
    if (stuck) return Completer<void>().future;
    state.value = state.value.copyWith(isPlaying: true);
  }

  @override
  Future<void> pause() async {
    pauses++;
    state.value = state.value.copyWith(isPlaying: false);
  }

  @override
  Future<void> seekTo(Duration position) async {
    seeks.add(position);
    state.value = state.value.copyWith(position: position);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer container;
  late PlaybackController controller;
  late _BrowserEngine original, replacement;
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'mirushin.player.settings': '{"seekPreviewsEnabled":false}',
    });
    original = _BrowserEngine(stuck: true);
    replacement = _BrowserEngine();
    container = ProviderContainer(
      overrides: [
        playerEngineBuilderProvider.overrideWithValue(
          ({
            double? initialAspectRatio,
            required PlayerBackend backend,
            required bool youtubeEmbed,
          }) => replacement,
        ),
      ],
    );
    controller = container.read(playbackControllerProvider.notifier);
    controller.debugSetPlaybackState(
      PlaybackState(
        item: _item,
        server: _item.servers.single,
        engine: original,
        quality: StreamQuality.auto,
      ),
    );
  });
  tearDown(() async {
    await controller.stop();
    container.dispose();
  });

  test('an unresolved HTML play promise cannot block a newer pause', () async {
    final playing = controller.togglePlay();
    final pause = controller.pause();
    await Future.wait([playing, pause]).timeout(const Duration(seconds: 3));
    final state = container.read(playbackControllerProvider);
    expect(state.playPauseOperationInFlight, isFalse);
    expect(state.resumeStabilizing, isFalse);
    expect(state.desiredPlaying, isFalse);
    expect(original.pauses, 1);
    expect(original.seeks, isEmpty);
    expect(replacement.opened.isCompleted, isFalse);
  });

  test(
    'an empty HTML element reopens directly at the paused position',
    () async {
      original.sourceDiscarded = true;
      await controller.togglePlay();
      expect(
        await replacement.opened.future.timeout(const Duration(seconds: 2)),
        _position,
      );
      expect(original.seeks, isEmpty);
      expect(original.plays, 0);
    },
  );

  test('a pause while the replacement starts is respected', () async {
    original.sourceDiscarded = true;
    final gate = replacement.playGate = Completer<void>();
    await controller.togglePlay();
    await replacement.playStarted.future.timeout(const Duration(seconds: 2));
    await controller.pause();
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final state = container.read(playbackControllerProvider);
    expect(state.engine, same(replacement));
    expect(state.desiredPlaying, isFalse);
    expect(replacement.pauses, 1);
  });

  test('a newer seek wins while the HTML play promise is pending', () async {
    const target = Duration(seconds: 34);
    final playing = controller.togglePlay();
    await controller.seekTo(target);
    await playing.timeout(const Duration(seconds: 3));
    original.state.value = original.state.value.copyWith(
      position: target + const Duration(seconds: 1),
      isPlaying: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(original.seeks, [target]);
    expect(
      container.read(playbackControllerProvider).resumeStabilizing,
      isFalse,
    );
  });

  test('a pending play recovers once at its saved position', () async {
    await controller.togglePlay().timeout(const Duration(seconds: 3));
    final position = await replacement.opened.future.timeout(
      const Duration(seconds: 12),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(position, _position);
    expect(original.seeks, [_position]);
    expect(original.plays, 2);
    expect(replacement.plays, 1);
    final state = container.read(playbackControllerProvider);
    expect(state.engine, same(replacement));
    expect(state.desiredPlaying, isTrue);
    expect(state.resumeStabilizing, isFalse);
    expect(state.loading, isFalse);
  });
}
