import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/features/player/application/discord_connection.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/application/player_settings.dart';
import 'package:mirushin/features/player/data/discord_mobile_presence.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PlayingEngine extends Fake implements PlayerEngine {
  @override
  final ValueNotifier<PlayerEngineState> state = ValueNotifier(
    const PlayerEngineState(isInitialized: true, isPlaying: true),
  );

  @override
  PlayerEngineState get value => state.value;

  @override
  Future<void> dispose() async => state.dispose();
}

void main() {
  test(
    'Discord excludes adult titles, sources, clips and downloaded episodes',
    () {
      MediaPlaybackItem playback({
        Map<String, String> ids = const {},
        MediaItem? media,
        Set<ContentRating> ratings = const {},
      }) => MediaPlaybackItem(
        id: 'anilist:1',
        mediaType: MediaType.anime,
        title: 'Test',
        servers: const [],
        externalIds: ids,
        contentMedia: media,
        sourceRatings: ratings,
      );

      for (final ids in [
        {'anilist_is_adult': 'true'},
        {'tmdb_adult': 'true'},
        {'mal_nsfw': 'black'},
        {'mal_rating': 'rx'},
        {'shikimori_rating': 'rx'},
        {'tmdb_certification': '18'},
        {'tmdb_certification': '18+'},
        {'tmdb_certification': 'R18+'},
        {'tmdb_certification': 'NC-17'},
        {'poster_classification': 'explicit'},
        {'addon_source_ratings': 'general,adult'},
      ]) {
        expect(playback(ids: ids).canShareOnDiscord, isFalse, reason: '$ids');
        final media = MediaItem.fromJson({'externalIds': ids});
        expect(
          playback(media: media).canShareOnDiscord,
          isFalse,
          reason: '$ids',
        );
      }
      for (final rating in [
        ContentRating.sexualized,
        ContentRating.adult,
        ContentRating.nsfw,
        ContentRating.explicit,
        ContentRating.prohibited,
      ]) {
        expect(
          playback(ratings: {ContentRating.teen, rating}).canShareOnDiscord,
          isFalse,
        );
      }
      expect(
        playback(ids: {'anilist_is_adult': 'false'}).canShareOnDiscord,
        isTrue,
      );
      expect(
        playback(
          ids: {'mal_rating': 'r+', 'addon_source_ratings': 'general,mature'},
          ratings: {ContentRating.mature},
        ).canShareOnDiscord,
        isTrue,
      );
    },
  );

  testWidgets('18+ clears the prior status and cancels pending updates', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    DiscordMobilePresence.debugSupported = true;
    addTearDown(DiscordMobilePresence.reset);
    messenger.setMockMethodCallHandler(DiscordMobilePresence.channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await c.read(settingsProvider.notifier).ready;
    await c.read(discordConnectionProvider.notifier).ready;
    await c.read(playerSettingsProvider.future);
    final controller = c.read(playbackControllerProvider.notifier);
    final engine = _PlayingEngine();
    final settings = c.read(settingsProvider.notifier);
    Future<void> play(String title, {bool adult = false}) async {
      controller.debugSetPlaybackState(
        PlaybackState(
          engine: engine,
          item: MediaPlaybackItem(
            id: title,
            title: title,
            mediaType: MediaType.anime,
            servers: const [],
            externalIds: {'anilist_is_adult': adult.toString()},
          ),
        ),
      );
      // A preference change requests a fresh update for the active item.
      settings.setDiscordRpcEnabled(true);
      await tester.pump();
    }

    await play('First');
    await play('Queued');
    expect(calls.map((call) => call.method), ['show']);
    await play('Private', adult: true);
    await tester.pump(const Duration(seconds: 5));
    expect(calls.map((call) => call.method), ['show', 'clear']);
    expect(c.read(settingsProvider).discordRpcEnabled, isTrue);
    await play('Next');
    await tester.pump(const Duration(seconds: 5));
    expect(calls.map((call) => call.method), ['show', 'clear', 'show']);
    expect(calls.last.arguments['activity']['details'], 'Next');
  });
}
