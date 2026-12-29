import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/downloads/application/download_settings.dart';
import 'package:mirushin/features/downloads/application/downloads_provider.dart';
import 'package:mirushin/features/downloads/data/downloaded_chapter.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/downloads/presentation/offline_title_page.dart';
import 'package:mirushin/features/library/application/episode_progress_provider.dart';
import 'package:mirushin/features/library/application/local_library_provider.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/application/player_host.dart';
import 'package:mirushin/features/player/data/pip_controller.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/reader/reader_document.dart';
import 'package:mirushin/features/reader/reader_page.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
import 'package:mirushin/features/reader/reader_resources.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/shared/models/library_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/small_player.dart';

const _media = MediaItem(
  id: 'anilist:123',
  title: 'Offline test',
  originalTitle: '',
  overview: '',
  type: MediaType.anime,
  year: 2026,
  posterUrl: '',
  backdropUrl: '',
  rating: 0,
  genres: [],
  sourceProvider: 'AniList',
  statusLabel: 'FINISHED',
  externalIds: {'anilist': '123'},
  episodeCount: 3,
);

class _Downloads extends DownloadController {
  @override
  String get rootPath => '/downloads';

  @override
  List<DownloadedEpisode> build() => [
    for (var number = 1; number <= 3; number++)
      DownloadedEpisode(
        id: 'download-$number',
        mediaId: _media.id,
        media: _media,
        addonId: 'fixture',
        addonName: 'Source',
        episodeHref: '/episodes/$number',
        episodeNumber: number.toDouble(),
        seasonNumber: 1,
        episodeTitle: 'Offline part $number',
        episodeImage: '',
        qualityLabel: '720p',
        kind: DownloadKind.mp4,
        relDir: 'episode-$number',
        videoFileName: 'video.mp4',
        status: DownloadStatus.completed,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      ),
  ];

  @override
  Future<bool> verifyForPlayback(DownloadedEpisode episode) async => true;

  @override
  Future<void> delete(String id) async {
    state = state.where((episode) => episode.id != id).toList();
  }
}

class _Chapter extends DownloadedChapter {
  _Chapter([int pages = 1]) : super('', List.filled(pages, 1), false);
  @override
  Future<Uint8List> readPage(int index) async => base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPgqmgHAAGZAQqWcLk1AAAAAElFTkSuQmCC',
  );
}

final _manga = MediaItem.fromJson({
  ..._media.toJson(),
  'type': MediaType.manga.name,
  'externalIds': {'anilist': '123', 'anilist_type': 'MANGA'},
});

enum _Gap { none, missing, otherEdition, numbering, legacyTracker, duplicate }

class _Books extends _Downloads {
  _Books(this.gap);
  final _Gap gap;
  bool damaged = true;
  @override
  List<DownloadedEpisode> build() => [
    for (final item in super.build())
      if (gap != _Gap.missing || item.episodeNumber != 2)
        item.copyWith(
          kind: DownloadKind.manga,
          media: _manga,
          episodeData: {
            'networkType': 'manga',
            'networkTitle': gap == _Gap.otherEdition && item.episodeNumber == 2
                ? 'b'
                : 'a',
            if (gap == _Gap.legacyTracker)
              'trackerChapter': item.episodeNumber == 1
                  ? 1
                  : item.episodeNumber.toInt() + 1
            else
              'networkNumber': switch (gap) {
                _Gap.duplicate when item.episodeNumber == 3 => 2,
                _Gap.numbering when item.episodeNumber > 1 =>
                  item.episodeNumber + 1,
                _ => item.episodeNumber,
              },
          },
        ),
  ];
  @override
  Future<DownloadedChapter?> chapterForReading(
    DownloadedEpisode episode,
  ) async => episode.episodeNumber == 2 && damaged ? null : _Chapter();
}

class _Edition extends _Downloads {
  @override
  List<DownloadedEpisode> build() => [
    for (var i = 1; i <= 2; i++)
      DownloadedEpisode.fromJson({
        'id': 'copy-$i',
        'mediaId': _manga.id,
        'media': _manga.toJson(),
        'kind': 'manga',
        'addonId': 'network:books',
        'episodeNumber': i,
        'episodeTitle': 'Part $i',
        'episodeData': {
          'networkType': 'manga',
          'networkTitle': 'moon',
          'networkChapter': 'ch$i',
          'networkNumber': i,
        },
        'status': 'completed',
        'totalSegments': 20,
      }),
  ];

  @override
  Future<DownloadedChapter?> chapterForReading(
    DownloadedEpisode episode,
  ) async => _Chapter(20);
}

class _Playback extends PlaybackController {
  final finalCheckpoint = Completer<void>();

  @override
  PlaybackState build() => const PlaybackState();

  @override
  Future<void> waitForFinalProgressSave() => finalCheckpoint.future;
}

class _Library extends LocalLibraryController {
  final saved = <double, EpisodeProgress>{};

  @override
  List<LibraryItem> build() => [];

  @override
  Future<EpisodeProgress?> loadEpisodeProgress(
    String mediaId,
    int season,
    double episode,
  ) async => mediaId == _media.id && season == 1 ? saved[episode] : null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));

  testWidgets(
    'Continue reading opens page 12 of the second downloaded chapter',
    (t) async {
      SharedPreferences.setMockInitialValues({
        'downloads.reader.v1.copy-2': 11,
      });
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            downloadsProvider.overrideWith(_Edition.new),
            localLibraryProvider.overrideWith(_Library.new),
            readerRepositoryProvider.overrideWithValue(null),
            mediaDetailsProvider.overrideWith((ref, id) async => _manga),
            mediaEpisodeProgressProvider.overrideWith(
              (ref, id) => Stream.value({}),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: const [AppLocalizations.delegate],
            theme: EditorialTheme.fromLegacy(AppTheme.light()),
            home: Scaffold(body: OfflineTitlePage(mediaId: _manga.id)),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Continue reading'), findsOneWidget);
      await t.tap(find.text('Continue reading'));
      await t.pumpAndSettle();
      final reader = t.widget<AddonPageReader>(find.byType(AddonPageReader));
      expect(reader.title, 'Part 2');
      expect(reader.initialPage, 11);
      expect(
        reader.source!.book,
        readerId(['extended', 'books', 'manga', 'moon']),
      );
      expect(reader.source!.chapter.id, readerId('ch2'));
      expect(reader.source!.offline, isTrue);
      for (var i = 0; i < ReadingMode.spread.index; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.keyM);
        await t.pumpAndSettle();
      }
      Iterable<int> shown() => t
          .widgetList<ReaderImage>(find.byType(ReaderImage))
          .map((p) => p.index);
      expect(shown(), [11, 12]);
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await t.pumpAndSettle();
      expect(shown(), [13, 14]);
      await t.sendKeyEvent(LogicalKeyboardKey.equal);
      await t.pumpAndSettle();
      expect(shown(), [13, 14]);
      await t.pumpWidget(const SizedBox());
    },
  );

  for (final gap in _Gap.values) {
    testWidgets(
      'offline chapter end respects missing and damaged downloads, gap=$gap',
      (t) async {
        SharedPreferences.setMockInitialValues({});
        final downloads = _Books(gap);
        await t.pumpWidget(
          ProviderScope(
            overrides: [
              downloadsProvider.overrideWith(() => downloads),
              localLibraryProvider.overrideWith(_Library.new),
              readerRepositoryProvider.overrideWithValue(null),
              mediaDetailsProvider.overrideWith((ref, id) async => _manga),
              mediaEpisodeProgressProvider.overrideWith(
                (ref, id) => Stream.value({}),
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: const [AppLocalizations.delegate],
              theme: EditorialTheme.fromLegacy(AppTheme.light()),
              home: Scaffold(body: OfflineTitlePage(mediaId: _media.id)),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Chapter 1'));
        final next = find.byKey(const ValueKey('reader-next-chapter'));
        Future<void> waitForImage() async {
          for (var n = 0; n < 60; n++) {
            await t.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await t.pump(const Duration(milliseconds: 30));
            if (next.evaluate().isNotEmpty || (gap != _Gap.none && n >= 4)) {
              break;
            }
          }
        }

        await waitForImage();
        final reader = find.byType(AddonPageReader);
        expect(t.widget<AddonPageReader>(reader).source!.offline, isTrue);
        if (gap == _Gap.otherEdition) {
          expect(
            t.widget<AddonPageReader>(reader).source!.chapters,
            hasLength(2),
          );
        }
        if (gap != _Gap.none) {
          expect(next, findsNothing);
          expect(t.widget<AddonPageReader>(reader).nextChapter, isNull);
        } else {
          await t.tap(next);
          await t.pump(const Duration(milliseconds: 400));
          expect(find.textContaining('Download is incomplete'), findsOneWidget);
          expect(t.widget<AddonPageReader>(reader).title, 'Offline part 1');
          downloads.damaged = false;
          await t.pumpAndSettle();
          await t.pump(const Duration(seconds: 5));
          await t.pumpAndSettle();
          await t.tap(next.hitTestable());
          await t.pump();
          await t.pump();
          expect(t.widget<AddonPageReader>(reader).title, 'Offline part 2');
        }
        await t.pumpWidget(const SizedBox());
      },
    );
  }

  for (final (enabled, next, watched) in [
    (true, false, true),
    (true, true, true),
    (true, false, false),
    (false, false, true),
  ]) {
    testWidgets(
      'manually played download: auto-delete=$enabled next=$next watched=$watched',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          DownloadSettingsController.autoDeleteWatchedEpisodesKey: enabled,
        });
        tester.view.physicalSize = const Size(1280, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final library = _Library();
        final playback = _Playback();
        final container = ProviderContainer(
          overrides: [
            downloadsProvider.overrideWith(_Downloads.new),
            localLibraryProvider.overrideWith(() => library),
            playbackControllerProvider.overrideWith(() => playback),
            mediaDetailsProvider.overrideWith((ref, id) async => _media),
            // The reactive SQLite query still shows the earlier checkpoint.
            mediaEpisodeProgressProvider.overrideWith(
              (ref, id) => Stream.value({
                (1, 1.0): EpisodeProgress(
                  updatedAt: DateTime.utc(2026),
                  positionSeconds: 30,
                  durationSeconds: 100,
                ),
              }),
            ),
          ],
        );
        addTearDown(container.dispose);
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) =>
                  Scaffold(body: OfflineTitlePage(mediaId: _media.id)),
            ),
            GoRoute(
              path: AppRoutes.watchPlay,
              builder: (context, state) {
                final item = (state.extra! as DirectPlayerRouteArgs).item;
                return Scaffold(
                  body: TextButton(
                    onPressed: () => context.pop(
                      next && item.episodeNumber == 1
                          ? const PlayerNextEpisodeResult()
                          : null,
                    ),
                    child: Text('Close player ${item.episodeNumber.round()}'),
                  ),
                );
              },
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              routerConfig: router,
              localizationsDelegates: const [AppLocalizations.delegate],
              theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Episode 1'));
        await tester.pumpAndSettle();
        expect(find.text('Close player 1'), findsOneWidget);

        await tester.tap(find.text('Close player 1'));
        await tester.pumpAndSettle();
        expect(container.read(downloadsProvider), hasLength(3));
        if (next) expect(find.text('Close player 2'), findsNothing);

        library.saved[1] = EpisodeProgress(
          updatedAt: DateTime.utc(2026, 2),
          positionSeconds: watched ? 0 : 55,
          durationSeconds: 100,
          completed: watched,
        );
        playback.finalCheckpoint.complete();
        await tester.pumpAndSettle();
        expect(
          container.read(downloadsProvider).map((episode) => episode.id),
          orderedEquals([
            if (!enabled || !watched) 'download-1',
            'download-2',
            'download-3',
          ]),
        );

        if (next) {
          expect(find.text('Close player 2'), findsOneWidget);
          library.saved[2] = EpisodeProgress(
            updatedAt: DateTime.utc(2026, 2),
            positionSeconds: 0,
            completed: true,
          );
          await tester.tap(find.text('Close player 2'));
          await tester.pumpAndSettle();
          expect(container.read(downloadsProvider).single.id, 'download-3');
        }
      },
    );
  }

  for (final leaves in [false, true]) {
    testWidgets(
      'downloads go on in the small player and are deleted: page closed=$leaves',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          DownloadSettingsController.autoDeleteWatchedEpisodesKey: true,
        });
        tester.view.physicalSize = const Size(1280, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final library = _Library();
        final playback = FakePlayback();
        final container = ProviderContainer(
          overrides: [
            downloadsProvider.overrideWith(_Downloads.new),
            localLibraryProvider.overrideWith(() => library),
            playbackControllerProvider.overrideWith(() => playback),
            watchPartyProvider.overrideWith(IdleWatchParty.new),
            pipControllerProvider.overrideWithValue(
              const UnsupportedPipController(),
            ),
            mediaDetailsProvider.overrideWith((ref, id) async => _media),
            mediaEpisodeProgressProvider.overrideWith(
              (ref, id) => Stream.value(const {}),
            ),
          ],
        );
        addTearDown(container.dispose);
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) =>
                  Scaffold(body: OfflineTitlePage(mediaId: _media.id)),
            ),
            GoRoute(
              path: '/other',
              builder: (_, _) => const Scaffold(body: Text('Other page')),
            ),
            playerRoute(),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              routerConfig: router,
              localizationsDelegates: const [AppLocalizations.delegate],
              theme: EditorialTheme.fromLegacy(AppTheme.dark()),
              builder: playerLayer(router),
            ),
          ),
        );
        Future<void> wait() async {
          for (var frame = 0; frame < 20; frame++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
        }

        await wait();
        await tester.tap(find.text('Episode 1'));
        await wait();
        expect(playback.loaded.single.episodeNumber, 1);
        await tester.binding.handlePopRoute();
        await wait();
        expect(container.read(playerHostProvider).small, isTrue);
        if (leaves) {
          router.go('/other');
          await wait();
          expect(find.byType(OfflineTitlePage), findsNothing);
        }

        for (final number in [1, 2, 3]) {
          expect(playback.loaded.last.episodeNumber, number);
          library.saved[number.toDouble()] = EpisodeProgress(
            updatedAt: DateTime.utc(2026, 2),
            positionSeconds: 0,
            completed: true,
          );
          playback.end();
          await wait();
          await tester.pump(const Duration(seconds: 5));
          await wait();
          expect(container.read(playerHostProvider).small, number < 3);
          expect(container.read(downloadsProvider), hasLength(3 - number));
        }
        expect(container.read(playerHostProvider).active, isFalse);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 10));
      },
    );
  }
}
