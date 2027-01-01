import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/features/player/application/discord_presence.dart';
import 'package:mirushin/features/player/application/player_settings.dart';
import 'package:mirushin/features/player/data/discord_mobile_presence.dart';
import 'package:mirushin/features/player/data/discord_rpc_service.dart';
import 'package:mirushin/features/reader/reader_discord.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Capture the desktop IPC frames without connecting to a user's Discord.
class _Socket extends Fake implements Socket {
  _Socket(this.activities);
  final List<Map?> activities;
  final input = StreamController<Uint8List>();

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => input.stream.listen(onData, onDone: onDone);

  @override
  void add(List<int> data) {
    final frame = jsonDecode(utf8.decode(data.sublist(8)));
    if (frame['cmd'] == 'SET_ACTIVITY') {
      activities.add(frame['args']['activity'] as Map?);
    }
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() => input.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test(
    'desktop pages preserve the chapter clock and restore the mini player',
    () async {
      final activities = <Map?>[];
      final container = ProviderContainer();
      await container.read(settingsProvider.notifier).ready;
      await container.read(playerSettingsProvider.future);
      container.read(settingsProvider.notifier).setDiscordRpcEnabled(true);
      final service = container.read(discordPresenceProvider);
      final reader = ReaderDiscordSession();
      final ReaderDiscord book = (
        service: service,
        manga: (
          title: 'Paper Moon',
          chapter: 3.5,
          chapters: 20,
          poster: 'https://images.example/cover.jpg',
          url: 'https://mirushin.emp0ry.com/anilist/manga/77',
        ),
      );
      Future<void> settle() => Future<void>.delayed(Duration.zero);
      await IOOverrides.runZoned(
        () async {
          try {
            reader.update(book, 11, 25);
            await settle();
            final first = activities.single!;
            expect(first['state'], 'Chapter 3.5 of 20 · Page 12 of 25');
            expect(first['details'], 'Paper Moon');
            expect(first['assets']['large_image'], book.manga!.poster);
            expect(first['assets']['large_url'], book.manga!.url);
            expect(first['buttons'][0]['url'], book.manga!.url);
            expect(first['buttons'][1]['label'], 'Download MiruShin');
            expect(first['timestamps'].keys, ['start']);

            service.playback(null);
            service.playback(
              const DiscordRpcPresence(
                title: 'Background video',
                mediaType: MediaType.anime,
                position: Duration.zero,
                duration: Duration(minutes: 24),
              ),
            );
            reader.update(book, 11, 25);
            await settle();
            expect(activities, hasLength(1));
            reader.update(book, 12, 25);
            await settle();
            expect(
              activities.last!['state'],
              'Chapter 3.5 of 20 · Page 13 of 25',
            );
            expect(activities.last!['timestamps'], first['timestamps']);

            reader.update(book.withPageRatings([ContentRating.adult]), 13, 25);
            await settle();
            expect(activities.last, isNull);
            reader.dispose();
            await settle();
            expect(activities.last!['details'], 'Background video');
            service.playback(null);
            await settle();
            expect(activities.last, isNull);
          } finally {
            reader.dispose();
            container.dispose();
            await DiscordRpcService.dispose();
          }
        },
        socketConnect:
            (host, port, {sourceAddress, sourcePort = 0, timeout}) async =>
                _Socket(activities),
      );
    },
    skip: !Platform.isLinux && !Platform.isMacOS,
  );

  testWidgets('catalog, addon and downloaded 18+ labels block presence', (
    t,
  ) async {
    DiscordMobilePresence.debugSupported = true;
    addTearDown(DiscordMobilePresence.reset);
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await c.read(settingsProvider.notifier).ready;
    await c.read(playerSettingsProvider.future);
    c.read(settingsProvider.notifier).setDiscordRpcEnabled(true);
    await t.pump();
    final manga = MediaItem.fromJson({
      'id': 'mal:manga:12',
      'type': 'manga',
      'title': 'Paper Moon',
      'externalIds': {'anilist': '77', 'anilist_is_adult': 'false'},
    });
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: Consumer(
          builder: (context, ref, _) {
            ReaderDiscord? resolve(
              MediaItem? media, {
              List<ContentRating> ratings = const [],
            }) => readerDiscord(
              ref,
              media: media,
              sourceTitle: 'Edition https://source.invalid/private',
              chapter: null,
              ratings: ratings,
            );
            for (final ids in [
              {'anilist_is_adult': 'true'},
              {'addon_source_ratings': 'general,adult'},
              {'poster_classification': 'explicit'},
            ]) {
              expect(resolve(manga.copyWith(externalIds: ids))!.manga, isNull);
            }
            expect(
              resolve(manga, ratings: [ContentRating.sexualized])!.manga,
              isNull,
            );
            expect(
              resolve(null, ratings: [ContentRating.adult])!.manga,
              isNull,
            );
            final unlinked = resolve(null)!.manga!;
            expect(unlinked.title, 'Edition');
            expect(unlinked.poster, isEmpty);
            expect(unlinked.url, isNull);
            expect(
              resolve(manga)!.manga!.url,
              'https://mirushin.emp0ry.com/anilist/manga/77',
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await t.pumpAndSettle();
  });
}
