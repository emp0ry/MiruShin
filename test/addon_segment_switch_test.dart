import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/application/skip_markers_provider.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/domain/video_segments.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'player segment provider drops the previous stream and episode timings',
    () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final _TimingEngine engine = _TimingEngine();
      addTearDown(engine.state.dispose);

      MediaServer source(String key, String episode, int start) => MediaServer(
        id: key,
        name: key,
        sourceName: 'Fixture',
        url: 'https://example.net/video.mp4',
        timing: StreamTiming(
          videoId: episode,
          mediaType: 'series',
          releaseId: key,
          duration: const Duration(minutes: 1),
          segments: [
            VideoSegment(
              'opening',
              Duration(seconds: start),
              Duration(seconds: start + 4),
            ),
          ],
        ),
      );
      final MediaServer first = source('release-a', 'video-1', 3);
      final MediaServer second = source('release-b', 'video-1', 12);
      final MediaServer next = source('release-c', 'video-2', 8);
      final MediaPlaybackItem initialItem = MediaPlaybackItem(
        id: 'mock-series',
        title: 'Mock series',
        mediaType: MediaType.series,
        currentEpisodeId: 'video-1',
        servers: [first, second],
      );
      final PlaybackState initial = PlaybackState(
        item: initialItem,
        engine: engine,
        server: first,
      );
      final _FixturePlayback controller = _FixturePlayback(initial);
      final ProviderContainer container = ProviderContainer(
        overrides: [playbackControllerProvider.overrideWith(() => controller)],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(skipMarkersProvider, (_, _) {});
      addTearDown(subscription.close);

      Future<Duration?> opening() async =>
          (await container.read(skipMarkersProvider.future)).openingStart;

      // A real backend can publish its duration after the controller leaves
      // loading state, without replacing the engine or PlaybackState.
      engine.state.value = const PlayerEngineState();
      expect(await opening(), isNull);
      engine.state.value = const PlayerEngineState(
        isInitialized: true,
        duration: Duration(minutes: 1),
      );
      expect(await opening(), const Duration(seconds: 3));
      controller.change(initial.copyWith(server: second));
      expect(await opening(), const Duration(seconds: 12));

      final MediaPlaybackItem nextItem = MediaPlaybackItem(
        id: 'mock-series',
        title: 'Mock series',
        mediaType: MediaType.series,
        currentEpisodeId: 'video-2',
        episodeNumber: 2,
        servers: [next],
      );
      controller.change(
        initial.copyWith(item: nextItem, server: next, loading: true),
      );
      expect(await opening(), isNull);
      controller.change(initial.copyWith(item: nextItem, server: next));
      expect(await opening(), const Duration(seconds: 8));
    },
  );
}

class _FixturePlayback extends PlaybackController {
  _FixturePlayback(this.initial);

  final PlaybackState initial;

  @override
  PlaybackState build() => initial;

  void change(PlaybackState value) => state = value;
}

class _TimingEngine extends Fake implements PlayerEngine {
  @override
  final ValueNotifier<PlayerEngineState> state = ValueNotifier(
    const PlayerEngineState(
      isInitialized: true,
      duration: Duration(minutes: 1),
    ),
  );

  @override
  PlayerEngineState get value => state.value;

  @override
  List<VideoSegment> get embeddedSegments => const [];
}
