import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/diagnostics/player_diagnostics.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/application/local_library_provider.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/mirushin_id/application/mirushin_id_controller.dart';
import 'package:mirushin/features/mirushin_id/application/portable_choice.dart';
import 'package:mirushin/features/mirushin_id/application/portable_journal.dart';
import 'package:mirushin/features/player/application/playback_activity.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/application/player_settings.dart';
import 'package:mirushin/features/player/domain/playback_end_decision.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/tracking/application/tracker_sync_coordinator.dart';
import 'package:mirushin/features/tracking/domain/tracker_models.dart';
import 'package:mirushin/features/tracking/domain/tracking_sync_models.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/library_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart' show User;

void main() {
  test('transport refusal does not consume another decoder attempt', () {
    for (final cause in [
      'HTTP 401',
      'status code: 404',
      'signature expired',
      'Failed host lookup',
      'HTTP 429',
    ]) {
      expect(sourceUnavailableBeforeDecode(cause), isTrue);
    }
    for (final cause in [
      'HEVC unsupported',
      'first frame timeout',
      'hardware decoder failed',
    ]) {
      expect(sourceUnavailableBeforeDecode(cause), isFalse);
    }
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('stopping while an item is waiting never starts its decoder', () async {
    var builds = 0;
    final c = ProviderContainer(
      overrides: [
        playerEngineBuilderProvider.overrideWithValue(({
          double? initialAspectRatio,
          required PlayerBackend backend,
          required bool youtubeEmbed,
        }) {
          builds++;
          throw StateError('stale item');
        }),
      ],
    );
    addTearDown(c.dispose);
    final controller = c.read(playbackControllerProvider.notifier);
    final open = controller.load(
      _testPlaybackItem('anilist:10').withIgnoreProgress(true),
    );
    await controller.stop();
    await open;
    expect(c.read(playbackControllerProvider).item, isNull);
    expect(builds, 0);
  });

  test(
    'failed source refresh is private and alternate source retains pause and position',
    () async {
      SharedPreferences.setMockInitialValues({
        'mirushin.player.settings': '{"seekPreviewsEnabled":false}',
      });
      final database = CanonicalLibraryDatabase(NativeDatabase.memory());
      final oldEngine = _LifecyclePlayerEngine(
        initialState: const PlayerEngineState(position: Duration(seconds: 82)),
      );
      final replacement = _LifecyclePlayerEngine();
      final c = ProviderContainer(
        overrides: [
          canonicalLibraryDatabaseProvider.overrideWithValue(database),
          playerEngineBuilderProvider.overrideWithValue(
            ({
              double? initialAspectRatio,
              required PlayerBackend backend,
              required bool youtubeEmbed,
            }) => replacement,
          ),
        ],
      );
      final controller = c.read(playbackControllerProvider.notifier);
      addTearDown(() async {
        await controller.stop();
        c.dispose();
        await database.close();
        oldEngine.disposeNotifier();
        replacement.disposeNotifier();
      });
      final item = _testPlaybackItem('anilist:10')
          .withIgnoreProgress(true)
          .withStreams(
            _refreshFixtureBundle(
              'expired',
              refresh: (_) async {
                throw StateError(
                  'HTTP 403 Authorization private-header https://fixture.invalid/private-url',
                );
              },
            ),
          );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: oldEngine,
          server: item.servers.single,
          quality: StreamQuality.auto,
        ),
      );
      final pending = controller.retry();
      expect(
        c.read(playbackControllerProvider).phase,
        PlaybackPhase.recovering,
      );
      await pending;
      final error = c.read(playbackControllerProvider).error!;
      expect(error.message, PlaybackFailure.expired.message);
      expect(error.diagnostics, 'refresh / expired');
      expect(error.message, isNot(contains('private')));
      await controller.switchServer(
        const MediaServer(
          id: 'second',
          name: 'Second',
          sourceName: 'Alternate',
          url: 'https://example.invalid/alternate.mp4',
          streamType: StreamType.mp4,
        ),
      );
      expect(replacement.openedAt, const Duration(seconds: 82));
      expect(replacement.playCalls, 0);
      expect(c.read(playbackControllerProvider).desiredPlaying, isFalse);
    },
  );

  for (final cancel in [false, true]) {
    test(
      'stream retry refreshes URLs/headers and cancels safely ($cancel)',
      () async {
        SharedPreferences.setMockInitialValues({
          'mirushin.player.settings': '{"seekPreviewsEnabled":false}',
        });
        final database = CanonicalLibraryDatabase(NativeDatabase.memory());
        final oldEngine = _LifecyclePlayerEngine(
          initialState: const PlayerEngineState(
            position: Duration(seconds: 95),
          ),
        );
        final newEngine = _LifecyclePlayerEngine();
        final entered = Completer<void>();
        final response = Completer<NormalizedStreamBundle>();
        bool Function()? cancelled;
        var refreshes = 0;
        var builds = 0;
        final c = ProviderContainer(
          overrides: [
            canonicalLibraryDatabaseProvider.overrideWithValue(database),
            playerEngineBuilderProvider.overrideWithValue(({
              double? initialAspectRatio,
              required PlayerBackend backend,
              required bool youtubeEmbed,
            }) {
              builds++;
              return newEngine;
            }),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await database.close();
          oldEngine.disposeNotifier();
          newEngine.disposeNotifier();
        });
        final bundle = _refreshFixtureBundle(
          'expired',
          refresh: (check) {
            refreshes++;
            cancelled = check;
            entered.complete();
            return response.future;
          },
        );
        final item = _testPlaybackItem('anilist:10').withStreams(bundle);
        final controller = c.read(playbackControllerProvider.notifier);
        controller.debugSetPlaybackState(
          PlaybackState(
            item: item,
            engine: oldEngine,
            server: item.servers.first,
            quality: const StreamQuality(
              id: '720p',
              label: '720p',
              url: 'https://example.invalid/expired',
            ),
            desiredPlaying: true,
          ),
        );
        final retry = controller.retry();
        expect(identical(retry, controller.retry()), isTrue);
        await entered.future;
        if (cancel) await controller.stop();
        response.complete(_refreshFixtureBundle('fresh'));
        await retry;
        expect(refreshes, 1);
        expect(oldEngine.disposeCalls, 1);
        if (cancel) {
          expect(cancelled!(), isTrue);
          expect(builds, 0);
        } else {
          expect(newEngine.openedSource!.url, 'https://example.invalid/fresh');
          expect(newEngine.openedSource!.headers['Authorization'], 'fresh');
          expect(newEngine.openedAt, const Duration(seconds: 95));
          expect(c.read(playbackControllerProvider).quality!.label, '720p');
        }
      },
    );
  }

  for (final scenario in [
    'no refresh',
    'fresh',
    'other stream',
    'during open',
  ]) {
    test(
      'denied HLS segments preserve position and never trigger auto-next ($scenario)',
      () async {
        SharedPreferences.setMockInitialValues({
          'mirushin.player.settings':
              '{"seekPreviewsEnabled":false,"autoplayNext":true}',
        });
        final database = CanonicalLibraryDatabase(NativeDatabase.memory());
        final engines = <_LifecyclePlayerEngine>[];
        final c = ProviderContainer(
          overrides: [
            canonicalLibraryDatabaseProvider.overrideWithValue(database),
            playerEngineBuilderProvider.overrideWithValue(({
              double? initialAspectRatio,
              required PlayerBackend backend,
              required bool youtubeEmbed,
            }) {
              final engine = scenario == 'during open'
                  ? _DeniedDuringOpenEngine()
                  : _LifecyclePlayerEngine();
              engines.add(engine);
              return engine;
            }),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await database.close();
          for (final engine in engines) {
            engine.disposeNotifier();
          }
        });
        final controller = c.read(playbackControllerProvider.notifier);
        var refreshes = 0;
        final refresh = scenario == 'fresh' || scenario == 'other stream';
        final item = _testPlaybackItem('anilist:10').withStreams(
          _refreshFixtureBundle(
            'video.m3u8',
            refresh: refresh
                ? (_) async {
                    refreshes++;
                    return _refreshFixtureBundle(
                      'fresh.m3u8',
                      title: scenario == 'fresh' ? 'Server' : 'Another studio',
                    );
                  }
                : null,
          ),
        );
        await controller.load(item);
        final engine = engines.single;
        if (scenario != 'during open') {
          const playing = PlayerEngineState(
            isInitialized: true,
            isPlaying: true,
            hasVideoSurface: true,
            duration: Duration(seconds: 1437),
            position: Duration(seconds: 95),
          );
          engine.setState(playing);
          engine.setState(playing.withSegmentAccessDenied());
          expect(engine.value.isCompleted, isFalse);
          expect(engine.value.position, const Duration(seconds: 95));
          engine.setState(
            playing.copyWith(isCompleted: true, position: playing.duration),
          );
        }
        await Future.doWhile(() async {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          final current = c.read(playbackControllerProvider);
          return current.loading && current.error == null;
        }).timeout(const Duration(seconds: 5));
        final state = c.read(playbackControllerProvider);
        expect(refreshes, refresh ? 1 : 0);
        if (scenario == 'fresh') {
          expect(state.error, isNull);
          expect(engines, hasLength(2));
          expect(engines.last.openedAt, const Duration(seconds: 95));
          expect(engines.last.openedSource!.url, endsWith('/fresh.m3u8'));
        } else {
          expect(state.error?.message, PlaybackFailure.expired.message);
          expect(engines, hasLength(1));
        }
        expect(state.autoNextVisible, isFalse);
        expect(state.confirmedEnded, isFalse);
        await controller.stop();
      },
    );
  }

  test(
    'a failed refreshed URL does not trigger another automatic source refresh',
    () async {
      SharedPreferences.setMockInitialValues({
        'mirushin.player.settings': '{"seekPreviewsEnabled":false}',
      });
      final database = CanonicalLibraryDatabase(NativeDatabase.memory());
      final engines = <_FailedLinkEngine>[];
      final entered = Completer<void>();
      final response = Completer<NormalizedStreamBundle>();
      var refreshes = 0;
      final c = ProviderContainer(
        overrides: [
          canonicalLibraryDatabaseProvider.overrideWithValue(database),
          playerEngineBuilderProvider.overrideWithValue(({
            double? initialAspectRatio,
            required PlayerBackend backend,
            required bool youtubeEmbed,
          }) {
            final engine = _FailedLinkEngine();
            engines.add(engine);
            return engine;
          }),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await database.close();
        for (final engine in engines) {
          engine.disposeNotifier();
        }
      });
      final item = _testPlaybackItem('anilist:10')
          .withIgnoreProgress(true)
          .withStreams(
            _refreshFixtureBundle(
              'expired',
              refresh: (_) {
                refreshes++;
                entered.complete();
                return response.future;
              },
            ),
          );
      final controller = c.read(playbackControllerProvider.notifier);
      await controller.load(item);
      await entered.future;
      final pending = controller.retry();
      response.complete(_refreshFixtureBundle('fresh'));
      await pending;
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return c.read(playbackControllerProvider).error == null;
      }).timeout(const Duration(seconds: 5));
      expect(refreshes, 1);
      expect(engines.first.openedSource!.url, contains('expired'));
      final freshRoutes = engines
          .skip(1)
          .map((engine) => engine.openedSource!.disableProxy);
      expect(freshRoutes, isNotEmpty);
      expect(freshRoutes.toSet(), hasLength(freshRoutes.length));
      expect(
        engines
            .skip(1)
            .every((engine) => engine.openedSource!.url.contains('fresh')),
        isTrue,
      );
      expect(isRecoverableStreamFailure('unsupported decoder codec'), isFalse);
    },
  );

  test('a browser that wants a tap leaves the episode ready to play', () async {
    SharedPreferences.setMockInitialValues({
      'mirushin.player.settings': '{"seekPreviewsEnabled":false}',
    });
    final database = CanonicalLibraryDatabase(NativeDatabase.memory());
    final engines = <_NeedsTapEngine>[];
    final c = ProviderContainer(
      overrides: [
        canonicalLibraryDatabaseProvider.overrideWithValue(database),
        playerEngineBuilderProvider.overrideWithValue(({
          double? initialAspectRatio,
          required PlayerBackend backend,
          required bool youtubeEmbed,
        }) {
          final engine = _NeedsTapEngine();
          engines.add(engine);
          return engine;
        }),
      ],
    );
    final controller = c.read(playbackControllerProvider.notifier);
    addTearDown(() async {
      await controller.stop();
      c.dispose();
      await database.close();
      for (final engine in engines) {
        engine.disposeNotifier();
      }
    });
    PlaybackState state() => c.read(playbackControllerProvider);

    await controller.load(
      _testPlaybackItem('anilist:10').withIgnoreProgress(true),
    );
    expect(engines, hasLength(1));
    expect(state().engine, engines.single);
    expect(state().error, isNull);
    expect(state().loading, isFalse);
    expect(state().desiredPlaying, isFalse);

    // Playing without a tap is refused again, still without an error.
    await controller.togglePlay();
    expect(state().desiredPlaying, isFalse);
    expect(state().resumeStabilizing, isFalse);
    expect(state().playPauseOperationInFlight, isFalse);

    engines.single.tapped = true;
    await controller.togglePlay();
    expect(state().desiredPlaying, isTrue);
    expect(engines.single.state.value.isPlaying, isTrue);
    expect(state().error, isNull);
    expect(engines, hasLength(1));
  });

  for (final stallOnPlay in [true, false]) {
    test(
      'startup retains fallback routes (stalled play: $stallOnPlay)',
      () async {
        SharedPreferences.setMockInitialValues({
          'mirushin.player.settings': '{"seekPreviewsEnabled":false}',
        });
        final database = CanonicalLibraryDatabase(NativeDatabase.memory());
        final blocked = Completer<void>();
        final ready = _LifecyclePlayerEngine(
          initialState: const PlayerEngineState(
            isInitialized: true,
            hasVideoSurface: true,
          ),
        );
        final failures = _FailedLinkEngine();
        var engines = 0;
        var refreshes = 0;
        final container = ProviderContainer(
          overrides: [
            canonicalLibraryDatabaseProvider.overrideWithValue(database),
            playerEngineBuilderProvider.overrideWithValue(({
              double? initialAspectRatio,
              required PlayerBackend backend,
              required bool youtubeEmbed,
            }) {
              if (++engines != 1) return ready;
              if (!stallOnPlay) return failures;
              return _FakePlayerEngine(
                const PlayerEngineState(isInitialized: true),
                onPlay: () => blocked.future,
              );
            }),
          ],
        );
        final controller = container.read(playbackControllerProvider.notifier);
        addTearDown(() async {
          await controller.stop();
          container.dispose();
          await database.close();
          failures.disposeNotifier();
          ready.disposeNotifier();
        });
        final item = _testPlaybackItem('startup-fallback')
            .withIgnoreProgress(true)
            .withStreams(
              _refreshFixtureBundle(
                'initial',
                refresh: (_) async {
                  refreshes++;
                  throw StateError('Fixture refresh service is unavailable.');
                },
              ),
            );
        await controller.load(item).timeout(const Duration(seconds: 8));
        await Future.doWhile(() async {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return !identical(
            container.read(playbackControllerProvider).engine,
            ready,
          );
        }).timeout(const Duration(seconds: 3));

        expect(engines, 2);
        expect(refreshes, stallOnPlay ? 0 : 1);
        expect(container.read(playbackControllerProvider).error, isNull);
      },
    );
  }

  ProviderContainer container({
    _PlayerAccount? account,
    PlayerEngine? engine,
    PlayerEngine Function()? newEngine,
    LocalLibraryController? library,
  }) {
    final CanonicalLibraryDatabase database = CanonicalLibraryDatabase(
      NativeDatabase.memory(),
    );
    final ProviderContainer container = ProviderContainer(
      overrides: [
        canonicalLibraryDatabaseProvider.overrideWithValue(database),
        if (account != null) mirushinIdProvider.overrideWithValue(account),
        if (library != null) localLibraryProvider.overrideWith(() => library),
        if (engine != null || newEngine != null)
          playerEngineBuilderProvider.overrideWithValue(
            ({
              double? initialAspectRatio,
              required PlayerBackend backend,
              required bool youtubeEmbed,
            }) => engine ?? newEngine!(),
          ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await database.close();
    });
    return container;
  }

  group('MiruShin ID player checkpoints', () {
    late _PlayerAccount account;
    late _FakePlayerEngine engine;
    late _DelayedProgressLibrary library;
    late PlaybackController controller;
    late ProviderContainer c;
    final item = _testPlaybackItem('mal:42', externalIds: const {'mal': '42'});

    Future<void> setupCheckpoints({
      bool delayLibrary = false,
      Duration initialDuration = const Duration(minutes: 20),
    }) async {
      account = _PlayerAccount();
      library = _DelayedProgressLibrary();
      c = container(
        account: account,
        library: delayLibrary ? library : null,
        newEngine: () => engine = _FakePlayerEngine(
          PlayerEngineState(
            isInitialized: true,
            position: const Duration(seconds: 120),
            duration: initialDuration,
          ),
        ),
      );
      await c.read(playerSettingsProvider.future);
      await c.read(playerSettingsProvider.notifier).setAutoAnilistSync(false);
      controller = c.read(playbackControllerProvider.notifier);
      await controller.load(item);
      await controller.pause();
    }

    Future<void> pauseAt(int seconds) async {
      if (!controller.wantsPlayback) await controller.togglePlay();
      engine.setPosition(Duration(seconds: seconds));
      await controller.pause();
    }

    test(
      'paused shutdown does not roll back a newer remote position',
      () async {
        await setupCheckpoints();
        account.offset = 480;
        await controller.prepareForExit();
        expect(account.offset, 480);
        expect(account.writes, 0);
        final local = await c
            .read(localLibraryProvider.notifier)
            .loadEpisodeProgress(item.id, 1, 1);
        expect(local, isNull);
      },
    );

    test('an intentional rewind is sent before shutdown finishes', () async {
      await setupCheckpoints();
      account.offset = 480;
      await controller.seekTo(const Duration(seconds: 110));
      await controller.prepareForExit();
      expect(account.offset, 110);
      expect(account.flushed, 110);
    });

    test(
      'duration confirmed while paused persists newly watched progress',
      () async {
        await setupCheckpoints(
          delayLibrary: true,
          initialDuration: Duration.zero,
        );
        await pauseAt(900);
        final before = await library.loadEpisodeProgress(item.id, 1, 1);
        expect(before?.completed, isFalse);
        expect(account.writes, 1);

        await c.read(playerSettingsProvider.notifier).setAutoAnilistSync(true);
        engine.setState(
          engine.state.value.copyWith(duration: const Duration(seconds: 1000)),
        );
        engine.setState(engine.state.value.copyWith(volume: 0.9));
        await controller.prepareForExit();

        final after = await library.loadEpisodeProgress(item.id, 1, 1);
        expect(after?.completed, isTrue);
        expect(after?.positionSeconds, 900);
        expect(after?.durationSeconds, 1000);
        expect(account.writes, 1);
        final tracked = await c.read(trackingSyncStoreProvider).loadStates();
        expect(tracked.single.progress, 1);
      },
    );

    for (final sameTitle in [true, false]) {
      test(
        'slow pause save does not undo next playback, sameTitle=$sameTitle',
        () async {
          await setupCheckpoints(delayLibrary: true);
          library.blockNextSave = true;
          await pauseAt(180);
          await library.saveStarted.future;
          try {
            await controller.stop();
            await controller.waitForFinalProgressSave();
            final next = sameTitle
                ? _testPlaybackItem(
                    'mal:42',
                    externalIds: const {'mal': '42'},
                    episodeNumber: 2,
                  )
                : _testPlaybackItem('mal:43', externalIds: const {'mal': '43'});
            await controller.load(next);
            await pauseAt(240);
          } finally {
            library.releaseSave.complete();
            await controller.prepareForExit();
          }
          expect(account.offset, sameTitle ? 240 : 180);
          expect(
            account.resumePoint(
              sameTitle ? 'r.mal.anime.42' : 'r.mal.anime.43',
            ),
            (season: 1, part: sameTitle ? 2.0 : 1.0, offset: 240),
          );
        },
      );
    }

    test(
      'a delayed local save cannot undo a subsequent cloud position',
      () async {
        await setupCheckpoints(delayLibrary: true);
        library.blockNextSave = true;
        await pauseAt(180);
        await library.saveStarted.future;
        account.offset = 480;
        library.releaseSave.complete();
        await controller.prepareForExit();
        expect(account.offset, 480);
        expect(account.flushed, 480);
      },
    );

    test(
      'a delayed native checkpoint cannot undo a later inline seek',
      () async {
        await setupCheckpoints(delayLibrary: true);
        library.blockNextSave = true;
        final native = controller.saveNativeProgress(
          positionMs: 360000,
          durationMs: 1200000,
        );
        await library.saveStarted.future;
        try {
          await controller.seekTo(const Duration(seconds: 110));
          await controller.stop();
        } finally {
          library.releaseSave.complete();
          await native;
        }
        expect(account.offset, 110);
      },
    );

    test('a local retry preserves the newer cloud position', () async {
      await setupCheckpoints(delayLibrary: true);
      library.blockNextSave = true;
      library.failBlockedSave = true;
      await pauseAt(180);
      await library.saveStarted.future;
      account.offset = 480;
      library.releaseSave.complete();
      await Future<void>.delayed(Duration.zero);
      await controller.prepareForExit();
      expect(account.writes, 1);
      expect(account.offset, 480);
      final local = await library.loadEpisodeProgress(item.id, 1, 1);
      expect(local?.positionSeconds, 180);
    });

    test(
      'changing owner cannot send an in-flight pause to the new account',
      () async {
        await setupCheckpoints(delayLibrary: true);
        library.blockNextSave = true;
        await pauseAt(180);
        await library.saveStarted.future;
        account.user = _PlayerAccount.fixtureUser('new-owner');
        account.offset = 480;
        library.releaseSave.complete();
        await controller.prepareForExit();
        expect(account.owners, ['fixture']);
        expect(account.offset, 480);
      },
    );

    for (final finished in [false, true]) {
      test('native PiP survives inline shutdown, finished=$finished', () async {
        await setupCheckpoints();
        await controller.saveNativeProgress(
          positionMs: finished ? 1200000 : 360000,
          durationMs: 1200000,
          completed: finished,
        );
        await controller.prepareForExit();
        expect(account.offset, finished ? null : 360);
        expect(account.writes, 1);
        expect(account.fraction, finished ? 1.0 : .3);
        final saved = await c
            .read(localLibraryProvider.notifier)
            .loadEpisodeProgress(item.id, 1, 1);
        expect(saved?.positionSeconds, finished ? 0 : 360);
      });
    }
  });

  group('PlaybackController play/pause intent', () {
    test('room rates and holds leave the personal speed intact', () async {
      final c = container();
      await c.read(playerSettingsProvider.future);
      final controller = c.read(playbackControllerProvider.notifier);
      final engine = _FakePlayerEngine(
        const PlayerEngineState(isInitialized: true),
      );
      controller.debugSetPlaybackState(PlaybackState(engine: engine));
      await controller.setSpeed(1.75);
      controller.setGuestLocked(true);
      await controller.applyRemoteSpeed(1.25);
      expect(controller.currentPlaybackSpeed, 1.25);
      controller.setGuestPermissions(
        canControlPlayback: true,
        canSeek: true,
        canChangeSpeed: true,
        canChangeStream: true,
      );
      await controller.beginTemporarySpeed();
      expect(controller.currentPlaybackSpeed, 2.25);
      await controller.endTemporarySpeed();
      expect(controller.currentPlaybackSpeed, 1.25);
      await controller.setSpeed(1.5);
      expect(controller.currentPlaybackSpeed, 1.5);
      await controller.applyRemoteSpeed(2.5, temporary: true);
      controller.setPlaybackSyncSink(null);
      controller.setGuestLocked(false);
      expect(controller.currentPlaybackSpeed, 1.75);
      c.invalidate(playerSettingsProvider);
      expect((await c.read(playerSettingsProvider.future)).playbackSpeed, 1.75);
    });
    test(
      'diagnostics identify command causes without extra playback commands',
      () async {
        final c = container();
        await c.read(playerSettingsProvider.future);
        final controller = c.read(playbackControllerProvider.notifier);
        final engine = _FakePlayerEngine(
          const PlayerEngineState(
            isInitialized: true,
            isPlaying: true,
            position: Duration(seconds: 60),
            duration: Duration(minutes: 24),
          ),
        );
        controller.debugSetPlaybackState(
          PlaybackState(engine: engine, desiredPlaying: true),
        );
        await c
            .read(playerSettingsProvider.notifier)
            .setDiagnosticsEnabled(true);
        addTearDown(() => PlayerDiagnostics.instance.setEnabled(false));

        await controller.pause();
        await controller.setSpeed(1.25);
        await controller.applyRemoteSpeed(1.5, temporary: true);
        PlayerDiagnostics.instance.markMicroPause();

        final events =
            jsonDecode(PlayerDiagnostics.instance.report())['events'] as List;
        final causes = events
            .where((event) => event['type'] == 'controller.command')
            .map((event) => event['data']['reason'])
            .toList();
        expect(
          causes,
          containsAll([
            'playPauseIntent',
            'user.speedSetting',
            'watchParty.temporary',
          ]),
        );
        expect(engine.pauseCalls, 1);
        expect(engine.playCalls, 0);
        expect(engine.seekCalls, 0);

        await c
            .read(playerSettingsProvider.notifier)
            .setDiagnosticsEnabled(false);
        final report = PlayerDiagnostics.instance.report();
        await controller.applyRemoteSpeed(1.0, temporary: true);
        expect(PlayerDiagnostics.instance.report(), report);
      },
    );

    for (final bool native in [false, true]) {
      test(
        'Auto Progress off preserves library state (${native ? 'native' : 'engine'})',
        () async {
          final c = container();
          await c.read(playerSettingsProvider.future);
          await c
              .read(playerSettingsProvider.notifier)
              .setAutoAnilistSync(false);
          final controller = c.read(playbackControllerProvider.notifier);
          final item = _testPlaybackItem(
            'anilist:10',
            episodeCount: 1,
            mediaStatusLabel: 'FINISHED',
            externalIds: const {'anilist': '10'},
          );
          final engine = _FakePlayerEngine(
            const PlayerEngineState(
              isInitialized: true,
              position: Duration(seconds: 1440),
              duration: Duration(seconds: 1440),
              isCompleted: true,
            ),
          );
          controller.debugSetPlaybackState(
            PlaybackState(item: item, engine: engine),
          );
          if (native) {
            await controller.saveNativeProgress(
              positionMs: 1440000,
              durationMs: 1440000,
              completed: true,
            );
          } else {
            controller.debugEvaluatePlaybackProgress(engine);
          }
          await controller.prepareForExit();
          final checkpoint = await c
              .read(localLibraryProvider.notifier)
              .loadEpisodeProgress(item.id, 1, 1);
          expect(checkpoint?.completed, isTrue);
          final states = await c.read(trackingSyncStoreProvider).loadStates();
          expect(
            states,
            isEmpty,
            reason:
                'Playback checkpoints must not add/complete a library entry',
          );
          final deliveries = await c
              .read(canonicalLibraryDatabaseProvider)
              .select(
                c.read(canonicalLibraryDatabaseProvider).outboxDeliveryRecords,
              )
              .get();
          expect(deliveries, isEmpty);
        },
      );
      test(
        'Auto Progress off leaves an existing Watching entry unchanged (${native ? 'native' : 'engine'})',
        () async {
          final c = container();
          await c.read(playerSettingsProvider.future);
          await c
              .read(playerSettingsProvider.notifier)
              .setAutoAnilistSync(false);
          final repository = c.read(canonicalLibraryRepositoryProvider);
          final media = MediaItem(
            id: 'anilist:10',
            title: 'Existing anime',
            originalTitle: '',
            overview: '',
            type: MediaType.anime,
            year: 2026,
            posterUrl: '',
            backdropUrl: '',
            rating: 0,
            genres: const [],
            sourceProvider: 'AniList',
            externalIds: const {'anilist': '10'},
            episodeCount: 1,
            statusLabel: 'FINISHED',
          );
          await repository.upsertLocalState(
            UserMediaState(
              identity: MediaIdentity.fromExternalIds(
                media.externalIds,
                mediaId: media.id,
              ),
              mediaItem: media,
              status: AniListListStatus.current,
              progress: 0,
              source: TrackerSource.anilist,
              createdAt: DateTime.now(),
              updatedAt: DateTime.now(),
            ),
          );
          final controller = c.read(playbackControllerProvider.notifier);
          final item = _testPlaybackItem(
            media.id,
            episodeCount: 1,
            mediaStatusLabel: 'FINISHED',
            externalIds: media.externalIds,
          );
          final engine = _FakePlayerEngine(
            const PlayerEngineState(
              isInitialized: true,
              position: Duration(seconds: 1230),
              duration: Duration(seconds: 1440),
            ),
          );
          controller.debugSetPlaybackState(
            PlaybackState(item: item, engine: engine),
          );
          if (native) {
            await controller.saveNativeProgress(
              positionMs: 1230000,
              durationMs: 1440000,
            );
            await controller.saveNativeProgress(
              positionMs: 1440000,
              durationMs: 1440000,
              completed: true,
            );
          } else {
            controller.debugEvaluatePlaybackProgress(engine);
            engine.setState(
              engine.value.copyWith(
                position: const Duration(seconds: 1440),
                isCompleted: true,
              ),
            );
            controller.debugEvaluatePlaybackProgress(engine);
          }
          await controller.prepareForExit();
          final entry = (await repository.loadTrackingStates()).single;
          expect(entry.status, AniListListStatus.current);
          expect(entry.progress, 0);
          expect(entry.completedAt, isNull);
          expect(
            (await repository.loadEpisodeProgress(
              mediaId: media.id,
              season: 1,
              episode: 1,
            ))?.completed,
            isTrue,
          );
        },
      );
    }

    test('canonical zero checkpoint wins over an old UI resume position', () {
      final controller = container().read(playbackControllerProvider.notifier);
      expect(
        controller.debugSafeResumePosition(
          _testPlaybackItem(
            'anilist:10',
            startPosition: const Duration(seconds: 300),
          ),
          EpisodeProgress(positionSeconds: 0, updatedAt: DateTime.now()),
        ),
        Duration.zero,
      );
    });

    for (final scenario in ['shared', 'reset', 'legacy', 'provider-reset']) {
      test(
        'another source resumes the shared anime checkpoint ($scenario)',
        () async {
          SharedPreferences.setMockInitialValues({
            'mirushin.player.settings': '{"seekPreviewsEnabled":false}',
          });
          final database = CanonicalLibraryDatabase(NativeDatabase.memory());
          final engine = _LifecyclePlayerEngine();
          final c = ProviderContainer(
            overrides: [
              canonicalLibraryDatabaseProvider.overrideWithValue(database),
              playerEngineBuilderProvider.overrideWithValue(
                ({
                  double? initialAspectRatio,
                  required PlayerBackend backend,
                  required bool youtubeEmbed,
                }) => engine,
              ),
            ],
          );
          addTearDown(() async {
            c.dispose();
            await database.close();
            engine.disposeNotifier();
          });
          final library = c.read(localLibraryProvider.notifier);
          if (scenario != 'legacy') {
            await library.saveEpisodeProgress(
              mediaId: 'anilist:10',
              season: 1,
              episode: 1,
              positionSeconds: scenario.contains('reset') ? 0 : 95,
            );
          }
          final sourceId = legacyJsEpisodeProgressMediaId(
            addonId: 'other',
            episodeHref: '/episode/1',
          )!;
          await library.saveEpisodeProgress(
            mediaId: sourceId,
            season: 1,
            episode: 1,
            positionSeconds: scenario == 'legacy' ? 95 : 700,
            persistCanonical: false,
          );
          await c
              .read(playbackControllerProvider.notifier)
              .load(
                _testPlaybackItem(
                  scenario == 'provider-reset'
                      ? 'alternate-route-id'
                      : 'anilist:10',
                  externalIds: const {
                    'anilist': '10',
                    LegacyJsNames.addonId: 'other',
                    LegacyJsNames.episodeHref: '/episode/1',
                  },
                ),
              );
          expect(
            engine.openedAt,
            scenario.contains('reset')
                ? Duration.zero
                : const Duration(seconds: 95),
          );
          expect(
            (await library.loadEpisodeProgress(
              scenario == 'provider-reset'
                  ? 'alternate-route-id'
                  : 'anilist:10',
              1,
              1,
            ))?.positionSeconds,
            scenario.contains('reset') ? 0 : 95,
          );
        },
      );
    }

    test(
      'playback writes one shared checkpoint, not new source aliases',
      () async {
        final c = container();
        await c.read(playerSettingsProvider.future);
        await c.read(playerSettingsProvider.notifier).setAutoAnilistSync(false);
        final controller = c.read(playbackControllerProvider.notifier);
        controller.debugSetPlaybackState(
          PlaybackState(
            item: _testPlaybackItem(
              'anilist:10',
              externalIds: const {
                'anilist': '10',
                LegacyJsNames.addonId: 'source-A',
                LegacyJsNames.episodeHref: '/episode/1',
              },
            ),
          ),
        );
        await controller.saveNativeProgress(
          positionMs: 95000,
          durationMs: 1440000,
        );
        final repo = c.read(canonicalLibraryRepositoryProvider);
        expect((await repo.loadLocalEpisodeProgress()).keys, [
          'anilist:10|S1E1.0',
        ]);
        expect(
          await repo.database.select(repo.database.episodeStateRecords).get(),
          hasLength(1),
        );
        expect(
          (await repo.loadEpisodeProgress(
            mediaId: 'anilist:10',
            season: 1,
            episode: 1,
          ))?.positionSeconds,
          95,
        );
      },
    );

    test(
      'exit waits for the final SQLite checkpoint without abandoning it',
      () async {
        final c = container();
        final database = c.read(canonicalLibraryDatabaseProvider);
        final controller = c.read(playbackControllerProvider.notifier);
        final item = _testPlaybackItem('shutdown-checkpoint');
        await c.read(playerSettingsProvider.future);
        await c
            .read(localLibraryProvider.notifier)
            .loadEpisodeProgress(item.id, 1, 1);
        final engine = _FakePlayerEngine(
          const PlayerEngineState(
            isInitialized: true,
            position: Duration(minutes: 3),
            duration: Duration(minutes: 24),
          ),
        );
        controller.debugSetPlaybackState(
          PlaybackState(item: item, engine: engine),
        );
        final entered = Completer<void>();
        final release = Completer<void>();
        final writer = database.transaction(() async {
          await database.customSelect('SELECT 1').get();
          entered.complete();
          await release.future;
        });
        await entered.future;
        bool finished = false;
        final exiting = controller.prepareForExit().then(
          (_) => finished = true,
        );
        try {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(engine.disposeCalls, 1);
          expect(finished, isFalse);
        } finally {
          release.complete();
          await writer;
          await exiting;
        }
        final checkpoint = await c
            .read(localLibraryProvider.notifier)
            .loadEpisodeProgress(item.id, 1, 1);
        expect(checkpoint?.positionSeconds, 180);
        expect(finished, isTrue);
      },
    );

    test(
      'exit releases a stalled decoder after committing playback progress',
      () async {
        final c = container();
        final controller = c.read(playbackControllerProvider.notifier);
        final library = c.read(localLibraryProvider.notifier);
        final item = _testPlaybackItem('shutdown-stalled-decoder');
        final release = Completer<void>();
        final engine = _StalledDisposalEngine(
          const PlayerEngineState(
            isInitialized: true,
            position: Duration(minutes: 4),
            duration: Duration(minutes: 24),
          ),
          release,
        );
        await c.read(playerSettingsProvider.future);
        await library.loadEpisodeProgress(item.id, 1, 1);
        controller.debugSetPlaybackState(
          PlaybackState(item: item, engine: engine),
        );
        try {
          await controller.prepareForExit().timeout(const Duration(seconds: 2));
          expect(engine.disposeCalls, 1);
          expect(
            (await library.loadEpisodeProgress(item.id, 1, 1))?.positionSeconds,
            240,
          );
        } finally {
          release.complete();
        }
      },
    );

    test(
      'next-episode route is used first and proven only after video plays',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'mirushin.player.settings': '{"seekPreviewsEnabled":false}',
        });
        final _LifecyclePlayerEngine engine = _LifecyclePlayerEngine();
        addTearDown(engine.disposeNotifier);
        final List<PlayerBackend> selectedBackends = <PlayerBackend>[];
        final CanonicalLibraryDatabase database = CanonicalLibraryDatabase(
          NativeDatabase.memory(),
        );
        final ProviderContainer c = ProviderContainer(
          overrides: [
            canonicalLibraryDatabaseProvider.overrideWithValue(database),
            playerEngineBuilderProvider.overrideWithValue(({
              double? initialAspectRatio,
              required PlayerBackend backend,
              required bool youtubeEmbed,
            }) {
              selectedBackends.add(backend);
              return engine;
            }),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await database.close();
        });
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );

        await controller.load(
          _testPlaybackItem('next-route-proof'),
          preferredPlaybackRoute: const PlaybackRouteHint(
            backend: PlayerBackend.fvp,
            direct: true,
          ),
        );
        expect(selectedBackends.single, PlayerBackend.fvp);
        expect(engine.openedSource?.disableProxy, isTrue);
        expect(controller.provenPlaybackRoute, isNull);

        engine.setState(
          engine.value.copyWith(
            position: const Duration(seconds: 2),
            hasVideoSurface: true,
            isBuffering: false,
          ),
        );
        expect(controller.provenPlaybackRoute?.backend, PlayerBackend.fvp);
        expect(controller.provenPlaybackRoute?.direct, isTrue);
      },
    );

    test(
      'watch-party guest saves automatic progress without auto-next',
      () async {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final MediaPlaybackItem item = _testPlaybackItem(
          'party-guest-progress',
          episodeCount: 1,
          mediaStatusLabel: 'FINISHED',
          externalIds: const <String, String>{'anilist': '10'},
        ).withIgnoreProgress(true);
        final _FakePlayerEngine engine = _FakePlayerEngine(
          const PlayerEngineState(
            isInitialized: true,
            position: Duration(seconds: 1224),
            duration: Duration(seconds: 1440),
          ),
        );
        controller.debugSetPlaybackState(
          PlaybackState(item: item, engine: engine, server: item.servers.first),
        );

        controller.setGuestLocked(true);
        controller.setCurrentItemProgressIgnored(false);
        controller.debugEvaluatePlaybackProgress(engine);
        controller.debugEvaluatePlaybackProgress(engine);
        await Future<void>.delayed(const Duration(milliseconds: 100));

        PlaybackState state = c.read(playbackControllerProvider);
        expect(state.item?.ignoreProgress, isFalse);
        expect(state.confirmedEnded, isFalse);
        expect(state.autoNextVisible, isFalse);
        expect(controller.allowsEpisodeNavigation, isFalse);
        expect(
          (await c
                  .read(localLibraryProvider.notifier)
                  .loadEpisodeProgress(item.id, 1, 1))
              ?.completed,
          isTrue,
        );
        final states = await c.read(trackingSyncStoreProvider).loadStates();
        expect(states.single.progress, 1);
        expect(states.single.status, AniListListStatus.completed);
        expect(states.single.completedAt, isNotNull);

        engine.setState(
          engine.value.copyWith(position: const Duration(seconds: 1436)),
        );
        controller.debugEvaluatePlaybackProgress(engine);
        controller.debugEvaluatePlaybackProgress(engine);

        state = c.read(playbackControllerProvider);
        expect(state.confirmedEnded, isTrue);
        expect(state.autoNextVisible, isFalse);
      },
    );

    test(
      'rapid play then pause applies only the latest desired state',
      () async {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final Completer<void> playGate = Completer<void>();
        final _FakePlayerEngine engine = _FakePlayerEngine(
          PlayerEngineState(
            isInitialized: true,
            position: const Duration(seconds: 10),
            duration: const Duration(minutes: 24),
          ),
          onPlay: () => playGate.future,
        );
        controller.debugSetPlaybackState(
          PlaybackState(engine: engine, desiredPlaying: false),
        );

        final Future<void> play = controller.togglePlay();
        await Future<void>.delayed(Duration.zero);
        expect(c.read(playbackControllerProvider).desiredPlaying, isTrue);

        final Future<void> pause = controller.pause();
        await Future<void>.delayed(Duration.zero);
        expect(c.read(playbackControllerProvider).desiredPlaying, isFalse);

        playGate.complete();
        await Future.wait(<Future<void>>[play, pause]);

        expect(engine.playCalls, 1);
        expect(engine.pauseCalls, 1);
        expect(engine.value.isPlaying, isFalse);
        expect(c.read(playbackControllerProvider).desiredPlaying, isFalse);
        expect(
          c.read(playbackControllerProvider).playPauseOperationInFlight,
          isFalse,
        );
        expect(c.read(playbackControllerProvider).resumeStabilizing, isFalse);
      },
    );

    test(
      'stable resume clears resumeStabilizing without another play',
      () async {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final _FakePlayerEngine engine = _FakePlayerEngine(
          PlayerEngineState(
            isInitialized: true,
            position: const Duration(seconds: 10),
            duration: const Duration(minutes: 24),
          ),
        );
        controller.debugSetPlaybackState(
          PlaybackState(engine: engine, desiredPlaying: false),
        );

        await controller.togglePlay();
        await controller.applyRemotePlay();
        expect(engine.playCalls, 1);
        expect(c.read(playbackControllerProvider).resumeStabilizing, isTrue);

        engine.setPosition(const Duration(milliseconds: 10300));
        await Future<void>.delayed(const Duration(milliseconds: 400));

        expect(c.read(playbackControllerProvider).desiredPlaying, isTrue);
        expect(c.read(playbackControllerProvider).resumeStabilizing, isFalse);
        expect(engine.playCalls, 1);
      },
    );

    test(
      'a locked browser guest can fulfil only the host play gesture',
      () async {
        final c = container();
        final controller = c.read(playbackControllerProvider.notifier);
        final engine = _NeedsTapEngine();
        final sink = _FakePlaybackSyncSink();
        controller
          ..debugSetPlaybackState(PlaybackState(engine: engine))
          ..setPlaybackSyncSink(sink)
          ..setGuestLocked(true);
        await controller.applyRemotePlay();
        expect(controller.needsGuestTap, isTrue);
        await controller.applyRemotePause();
        await controller.togglePlay();
        expect(controller.needsGuestTap, isFalse);
        expect(engine.playCalls, 0);

        await controller.applyRemotePlay();
        engine.tapped = true;
        await controller.togglePlay();
        await controller.togglePlay();
        expect(controller.wantsPlayback, isTrue);
        expect(engine.playCalls, 1);
        expect(sink.playCalls, 0);
        expect(sink.pauseCalls, 0);
      },
    );

    test('a pause during startup survives opening the new decoder', () async {
      final gate = Completer<void>();
      final engine = _LifecyclePlayerEngine(openGate: gate);
      final c = ProviderContainer.test(
        overrides: [
          playerEngineBuilderProvider.overrideWithValue(
            ({
              double? initialAspectRatio,
              required PlayerBackend backend,
              required bool youtubeEmbed,
            }) => engine,
          ),
        ],
      );
      final controller = c.read(playbackControllerProvider.notifier);
      controller.setPlaybackSyncSink(_FakePlaybackSyncSink());
      final load = controller.load(
        _testPlaybackItem('opening').withIgnoreProgress(true),
      );
      await engine.openStarted.future;
      await controller.applyRemotePause();
      gate.complete();
      await load;
      expect(c.read(playbackControllerProvider).engine, same(engine));
      expect(controller.wantsPlayback, isFalse);
      expect(engine.playCalls, 0);
      await controller.stop();
    });

    test('a resume during the startup pause reaches the new decoder', () async {
      final engine = _SlowStart();
      final c = ProviderContainer.test(
        overrides: [
          playerEngineBuilderProvider.overrideWithValue(
            ({
              double? initialAspectRatio,
              required PlayerBackend backend,
              required bool youtubeEmbed,
            }) => engine,
          ),
        ],
      );
      final controller = c.read(playbackControllerProvider.notifier);
      controller.setPlaybackSyncSink(_FakePlaybackSyncSink());
      final load = controller.load(
        _testPlaybackItem('opening').withIgnoreProgress(true),
      );
      await engine.playStarted.future;
      await controller.applyRemotePause();
      engine.playGate.complete();
      await engine.pauseStarted.future;
      await controller.applyRemotePlay();
      expect(controller.wantsPlayback, isTrue);
      engine.pauseGate.complete();
      await load;
      expect(c.read(playbackControllerProvider).engine, same(engine));
      expect(controller.wantsPlayback, isTrue);
      expect(engine.state.value.isPlaying, isTrue);
      expect(engine.playCalls, 2);
      await controller.stop();
    });

    test('remote play does not rebroadcast to sync sink', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(isInitialized: true),
      );
      final _FakePlaybackSyncSink sink = _FakePlaybackSyncSink();
      controller
        ..debugSetPlaybackState(
          PlaybackState(engine: engine, desiredPlaying: false),
        )
        ..setPlaybackSyncSink(sink);

      await controller.applyRemotePlay();

      expect(engine.playCalls, 1);
      expect(sink.playCalls, 0);
      expect(sink.pauseCalls, 0);
    });

    test(
      'party drift is transient, respects nominal speed and clears on leave',
      () async {
        final c = container();
        final controller = c.read(playbackControllerProvider.notifier);
        final engine = _FakePlayerEngine(
          const PlayerEngineState(isInitialized: true, playbackSpeed: 1.5),
        );
        controller
          ..debugSetPlaybackState(PlaybackState(engine: engine))
          ..setPlaybackSyncSink(_FakePlaybackSyncSink())
          ..correctPartyDrift(1.05);
        expect(engine.lastSetSpeed, closeTo(1.575, .0001));
        expect(controller.currentPlaybackSpeed, 1.5);
        controller.correctPartyDrift(.95);
        expect(engine.lastSetSpeed, closeTo(1.425, .0001));
        controller.setPlaybackSyncSink(null);
        expect(engine.lastSetSpeed, 1.5);
      },
    );

    test('guest stream changes require the host permission', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      const VoiceOverTrack dub = VoiceOverTrack(id: 'dub', label: 'Dub');
      const MediaServer server = MediaServer(
        id: 'server',
        name: 'Server',
        sourceName: 'Test',
        url: 'https://example.invalid/video.m3u8',
        streamType: StreamType.hls,
        voiceovers: <VoiceOverTrack>[dub],
      );
      const MediaPlaybackItem item = MediaPlaybackItem(
        id: 'item',
        title: 'Item',
        mediaType: MediaType.anime,
        servers: <MediaServer>[server],
      );
      final _FakePlaybackSyncSink sink = _FakePlaybackSyncSink();
      controller
        ..debugSetPlaybackState(const PlaybackState(item: item, server: server))
        ..setPlaybackSyncSink(sink)
        ..setGuestLocked(true)
        ..setGuestPermissions(
          canControlPlayback: false,
          canSeek: false,
          canChangeSpeed: false,
          canChangeStream: false,
        );

      await controller.switchVoiceover(dub);
      expect(c.read(playbackControllerProvider).voiceover, isNull);
      expect(sink.sourceChangeCalls, 0);

      controller.setGuestPermissions(
        canControlPlayback: false,
        canSeek: false,
        canChangeSpeed: false,
        canChangeStream: true,
      );
      await controller.switchVoiceover(dub);

      expect(c.read(playbackControllerProvider).voiceover?.id, 'dub');
      expect(sink.sourceChangeCalls, 1);
      expect(sink.lastSourceChangeWasUserInitiated, isTrue);
    });

    test(
      'resume recovery retries seek and user pause cancels recovery',
      () async {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final _FakePlayerEngine engine = _FakePlayerEngine(
          PlayerEngineState(
            isInitialized: true,
            hasError: true,
            position: const Duration(seconds: 10),
            duration: const Duration(minutes: 24),
          ),
        );
        controller.debugSetPlaybackState(
          PlaybackState(engine: engine, desiredPlaying: false),
        );

        await controller.togglePlay();
        await Future<void>.delayed(const Duration(milliseconds: 450));

        expect(engine.seekCalls, 1);
        await controller.pause();
        await Future<void>.delayed(const Duration(milliseconds: 450));

        expect(c.read(playbackControllerProvider).desiredPlaying, isFalse);
        expect(c.read(playbackControllerProvider).resumeStabilizing, isFalse);
        expect(engine.playCalls, 1);
      },
    );

    test(
      'failed teardown ends the activity after the final local save',
      () async {
        final c = container();
        await c.read(playerSettingsProvider.future);
        await c.read(playerSettingsProvider.notifier).setAutoAnilistSync(false);
        final controller = c.read(playbackControllerProvider.notifier);
        final item = _testPlaybackItem('anilist:10');
        final engine = _FailingDisposalEngine(
          const PlayerEngineState(
            isInitialized: true,
            position: Duration(seconds: 95),
            duration: Duration(seconds: 1400),
          ),
        );
        controller.debugSetPlaybackState(
          PlaybackState(item: item, engine: engine),
        );
        c.read(playbackActivityProvider.notifier).setActive(true);
        // Existing teardown policy absorbs native errors; that policy is kept.
        await controller.stop();
        expect(engine.disposeCalls, 1);
        expect(c.read(playbackActivityProvider), isFalse);
        expect(
          (await c
                  .read(localLibraryProvider.notifier)
                  .loadEpisodeProgress(item.id, 1, 1))
              ?.positionSeconds,
          95,
        );
      },
    );

    test('stop tears down only the session it captured', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem oldItem = _testPlaybackItem('old');
      final MediaPlaybackItem newItem = _testPlaybackItem('new');
      final _FakePlayerEngine oldEngine = _FakePlayerEngine(
        PlayerEngineState(
          isInitialized: true,
          position: const Duration(minutes: 3),
          duration: const Duration(minutes: 24),
        ),
      );
      final _FakePlayerEngine newEngine = _FakePlayerEngine(
        PlayerEngineState(
          isInitialized: true,
          position: const Duration(seconds: 15),
          duration: const Duration(minutes: 24),
        ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(item: oldItem, engine: oldEngine, desiredPlaying: true),
      );

      final Future<void> stopFuture = controller.stop();
      controller.debugSetPlaybackState(
        PlaybackState(item: newItem, engine: newEngine, desiredPlaying: true),
      );
      await stopFuture;

      expect(oldEngine.disposeCalls, 1);
      expect(newEngine.pauseCalls, 0);
      expect(newEngine.disposeCalls, 0);
      expect(c.read(playbackControllerProvider).engine, same(newEngine));
    });

    test(
      'stop terminates the owned engine immediately and exactly once',
      () async {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final _LifecyclePlayerEngine engine = _LifecyclePlayerEngine(
          initialState: const PlayerEngineState(
            isInitialized: true,
            isPlaying: true,
          ),
        );
        addTearDown(engine.disposeNotifier);
        controller.debugSetPlaybackState(
          PlaybackState(engine: engine, desiredPlaying: true),
        );

        final Future<void> firstStop = controller.stop();
        final Future<void> duplicateStop = controller.stop();

        expect(engine.disposeCalls, 1);
        expect(engine.value.isPlaying, isFalse);
        expect(c.read(playbackControllerProvider).engine, isNull);
        await Future.wait(<Future<void>>[firstStop, duplicateStop]);
        expect(engine.disposeCalls, 1);
      },
    );

    test(
      'stop owns and disposes an engine while open is still pending',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'mirushin.player.settings':
              '{"playbackSpeed":1.75,"seekPreviewsEnabled":false}',
        });
        final Completer<void> openGate = Completer<void>();
        final _LifecyclePlayerEngine engine = _LifecyclePlayerEngine(
          openGate: openGate,
        );
        addTearDown(engine.disposeNotifier);
        final CanonicalLibraryDatabase database = CanonicalLibraryDatabase(
          NativeDatabase.memory(),
        );
        final ProviderContainer c = ProviderContainer(
          overrides: [
            canonicalLibraryDatabaseProvider.overrideWithValue(database),
            playerEngineBuilderProvider.overrideWithValue(
              ({
                double? initialAspectRatio,
                required PlayerBackend backend,
                required bool youtubeEmbed,
              }) => engine,
            ),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await database.close();
        });
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );

        final Future<void> load = controller.load(_testPlaybackItem('opening'));
        await engine.openStarted.future;
        final Future<void> stop = controller.stop();

        expect(engine.disposeCalls, 1);
        expect(c.read(playbackControllerProvider).engine, isNull);
        openGate.complete();
        await Future.wait(<Future<void>>[load, stop]);

        expect(engine.disposeCalls, 1);
        expect(engine.playCalls, 0);
        expect(c.read(playbackControllerProvider).item, isNull);
      },
    );

    test(
      'saved speed is staged for every engine while UI reports only applied speed',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'mirushin.player.settings':
              '{"playbackSpeed":1.75,"seekPreviewsEnabled":false}',
        });
        final _LifecyclePlayerEngine first = _LifecyclePlayerEngine();
        final _LifecyclePlayerEngine recovered = _LifecyclePlayerEngine();
        addTearDown(first.disposeNotifier);
        addTearDown(recovered.disposeNotifier);
        final List<_LifecyclePlayerEngine> engines = <_LifecyclePlayerEngine>[
          first,
          recovered,
        ];
        final CanonicalLibraryDatabase database = CanonicalLibraryDatabase(
          NativeDatabase.memory(),
        );
        final ProviderContainer c = ProviderContainer(
          overrides: [
            canonicalLibraryDatabaseProvider.overrideWithValue(database),
            playerEngineBuilderProvider.overrideWithValue(
              ({
                double? initialAspectRatio,
                required PlayerBackend backend,
                required bool youtubeEmbed,
              }) => engines.removeAt(0),
            ),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await database.close();
        });
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final MediaPlaybackItem item = _testPlaybackItem('speed-recovery');

        await controller.load(item);
        final PlayerSettings settings = c
            .read(playerSettingsProvider)
            .requireValue;
        expect(first.requestedSpeeds, <double>[1.75]);
        expect(controller.currentPlaybackSpeed, 1.0);
        expect(
          displayedPlaybackSpeed(c.read(playbackControllerProvider), settings),
          1.0,
        );

        first.acceptRequestedSpeed();
        expect(controller.currentPlaybackSpeed, 1.75);
        expect(
          displayedPlaybackSpeed(c.read(playbackControllerProvider), settings),
          1.75,
        );

        await controller.retry();
        expect(first.disposeCalls, 1);
        expect(recovered.requestedSpeeds, <double>[1.75]);
        expect(controller.currentPlaybackSpeed, 1.0);
        recovered.acceptRequestedSpeed();
        expect(controller.currentPlaybackSpeed, 1.75);
        await controller.stop();
      },
    );

    test('stop saves high-water position when engine snaps to zero', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('high-water');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          position: Duration.zero,
          duration: Duration(minutes: 24),
        ),
      );
      controller
        ..debugSetPlaybackState(PlaybackState(item: item, engine: engine))
        ..debugSetMaxObservedPosition(const Duration(minutes: 4, seconds: 12));

      await controller.stop();

      final progress = await c
          .read(localLibraryProvider.notifier)
          .loadEpisodeProgress(item.id, 1, 1.0);
      expect(progress?.positionSeconds, 252);
      expect(progress?.completed, isFalse);
    });

    test('skip is committed only after the native seek completes', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final Completer<void> seekGate = Completer<void>();
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 77),
          duration: Duration(minutes: 24),
        ),
        onSeek: (_) => seekGate.future,
      );
      controller.debugSetPlaybackState(
        PlaybackState(engine: engine, desiredPlaying: true),
      );

      final Future<bool> skip = controller.skipTo(const Duration(seconds: 166));
      await Future<void>.delayed(Duration.zero);

      expect(engine.seekCalls, 1);
      expect(c.read(playbackControllerProvider).lastSkippedFrom, isNull);
      expect(
        c.read(playbackControllerProvider).seekPreviewPosition,
        const Duration(seconds: 166),
      );

      seekGate.complete();
      expect(await skip, isTrue);
      expect(
        c.read(playbackControllerProvider).lastSkippedFrom,
        const Duration(seconds: 77),
      );
    });

    test('failed skip is not marked completed and clears preview', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 77),
          duration: Duration(minutes: 24),
        ),
        onSeek: (_) => Future<void>.error(StateError('native seek failed')),
      );
      controller.debugSetPlaybackState(
        PlaybackState(engine: engine, desiredPlaying: true),
      );

      expect(await controller.skipTo(const Duration(seconds: 166)), isFalse);
      expect(c.read(playbackControllerProvider).lastSkippedFrom, isNull);
      expect(c.read(playbackControllerProvider).seekPreviewPosition, isNull);
    });

    test(
      'natural premature EOF is bounded and never exposes auto-next',
      () async {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final MediaPlaybackItem item = _testPlaybackItem('premature-eof');
        final _FakePlayerEngine engine = _FakePlayerEngine(
          const PlayerEngineState(
            isInitialized: true,
            isPlaying: true,
            position: Duration(seconds: 1403),
            duration: Duration(seconds: 1434),
          ),
        );
        controller.debugSetPlaybackState(
          PlaybackState(
            item: item,
            engine: engine,
            server: item.servers.first,
            desiredPlaying: true,
          ),
        );
        controller.debugEvaluatePlaybackProgress(engine);
        controller.debugEvaluatePlaybackProgress(engine);
        engine.setState(engine.value.copyWith(isCompleted: true));
        controller.debugEvaluatePlaybackProgress(engine);

        await Future<void>.delayed(const Duration(milliseconds: 900));

        final PlaybackState state = c.read(playbackControllerProvider);
        expect(state.confirmedEnded, isFalse);
        expect(state.autoNextVisible, isFalse);
        expect(state.error, isNull);
        expect(engine.seekCalls, 1);
        expect(engine.disposeCalls, 0);
      },
    );

    test('manual seek keeps 1419 when backend END remains asserted', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('seek-1419');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 1300),
          duration: Duration(seconds: 1434),
        ),
        stateAfterSeek: (PlayerEngineState current, Duration position) =>
            current.copyWith(
              position: position,
              isCompleted: position == const Duration(seconds: 1419),
              hasError: false,
            ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: item.servers.first,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);

      await controller.seekTo(const Duration(seconds: 1419));
      await Future<void>.delayed(const Duration(milliseconds: 900));

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(engine.seekCalls, 1);
      expect(engine.value.position, const Duration(seconds: 1419));
      expect(engine.value.isCompleted, isTrue);
      expect(state.error, isNull);
      expect(state.confirmedEnded, isFalse);
      expect(state.autoNextVisible, isFalse);
      expect(
        engine.disposeCalls,
        0,
        reason: 'a seek must not reopen the source',
      );
    });

    test('seek to 24:00 of 24:34 never rolls back to old position', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('seek-1416');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(minutes: 10),
          duration: Duration(minutes: 24, seconds: 34),
        ),
        stateAfterSeek: (PlayerEngineState current, Duration position) =>
            current.copyWith(
              position: position,
              isCompleted: true,
              hasError: false,
            ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: item.servers.first,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);

      await controller.seekTo(const Duration(minutes: 24));
      await Future<void>.delayed(const Duration(milliseconds: 1600));
      controller.debugEvaluatePlaybackProgress(engine);

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(engine.seekCalls, 1);
      expect(engine.value.position, const Duration(minutes: 24));
      expect(state.error, isNull);
      expect(state.confirmedEnded, isFalse);
      expect(state.autoNextVisible, isFalse);
      expect(engine.disposeCalls, 0);
    });

    test('near-end seek that keeps playing needs no fallback', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('seek-playing');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 1300),
          duration: Duration(seconds: 1434),
        ),
        stateAfterSeek: (PlayerEngineState current, Duration position) =>
            current.copyWith(
              position: position,
              isCompleted: false,
              hasError: false,
            ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: item.servers.first,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);

      await controller.seekTo(const Duration(seconds: 1419));
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(engine.seekCalls, 1);
      expect(engine.value.position, const Duration(seconds: 1419));
      expect(c.read(playbackControllerProvider).error, isNull);
      expect(c.read(playbackControllerProvider).confirmedEnded, isFalse);
    });

    test('timeline seek from 10:00 to 18:00 remains authoritative', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('seek-10-to-18');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(minutes: 10),
          duration: Duration(minutes: 24, seconds: 34),
        ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: item.servers.first,
          desiredPlaying: true,
        ),
      );

      await controller.seekTo(const Duration(minutes: 18));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(engine.seekCalls, 1);
      expect(engine.value.position, const Duration(minutes: 18));
      expect(controller.currentEnginePosition, const Duration(minutes: 18));
      expect(c.read(playbackControllerProvider).confirmedEnded, isFalse);
    });

    test(
      'paused backward and repeated seeks preserve the latest target',
      () async {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final MediaPlaybackItem item = _testPlaybackItem('repeated-seeks');
        final _FakePlayerEngine engine = _FakePlayerEngine(
          const PlayerEngineState(
            isInitialized: true,
            isPlaying: false,
            position: Duration(minutes: 18),
            duration: Duration(minutes: 24),
          ),
        );
        controller.debugSetPlaybackState(
          PlaybackState(
            item: item,
            engine: engine,
            server: item.servers.first,
            desiredPlaying: false,
          ),
        );

        for (final Duration target in <Duration>[
          const Duration(minutes: 8),
          const Duration(minutes: 20),
          const Duration(minutes: 6),
          const Duration(minutes: 19),
        ]) {
          await controller.seekTo(target);
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        expect(engine.seekCalls, 4);
        expect(engine.value.position, const Duration(minutes: 19));
        expect(engine.playCalls, 0);
        expect(c.read(playbackControllerProvider).autoNextVisible, isFalse);
      },
    );

    test('seek to the actual final second may confirm real end', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('seek-real-end');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 1300),
          duration: Duration(seconds: 1434),
        ),
        stateAfterSeek: (PlayerEngineState current, Duration position) =>
            current.copyWith(position: position, isCompleted: true),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: item.servers.first,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);

      await controller.seekTo(const Duration(milliseconds: 1433500));
      controller.debugEvaluatePlaybackProgress(engine);
      expect(c.read(playbackControllerProvider).confirmedEnded, isFalse);
      expect(c.read(playbackControllerProvider).autoNextVisible, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      engine.setState(engine.value.copyWith(isCompleted: true));
      controller.debugEvaluatePlaybackProgress(engine);

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(engine.seekCalls, 1);
      expect(state.confirmedEnded, isTrue);
      expect(state.autoNextVisible, isTrue);
    });

    test(
      'confirmed end after near-end seek cannot remain quarantined',
      () async {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final MediaPlaybackItem item = _testPlaybackItem(
          'seek-quarantine-real-end',
        );
        final _FakePlayerEngine engine = _FakePlayerEngine(
          const PlayerEngineState(
            isInitialized: true,
            isPlaying: true,
            position: Duration(seconds: 1100),
            duration: Duration(seconds: 1249),
          ),
          stateAfterSeek: (PlayerEngineState current, Duration position) =>
              current.copyWith(position: position, isCompleted: true),
        );
        controller.debugSetPlaybackState(
          PlaybackState(
            item: item,
            engine: engine,
            server: item.servers.first,
            desiredPlaying: true,
          ),
        );
        controller.debugEvaluatePlaybackProgress(engine);
        controller.debugEvaluatePlaybackProgress(engine);

        await controller.seekTo(const Duration(seconds: 1247));
        await Future<void>.delayed(const Duration(milliseconds: 1700));

        final PlaybackState state = c.read(playbackControllerProvider);
        expect(controller.debugManualSeekOwnsBackendEof(engine), isFalse);
        expect(state.confirmedEnded, isTrue);
        expect(state.autoNextVisible, isTrue);
        expect(engine.seekCalls, 1);
        expect(engine.pauseCalls, 0);
        expect(engine.playCalls, 0);
      },
    );

    test(
      'offline near-end seek reaches true EOF without interaction',
      () async {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        const MediaServer offlineServer = MediaServer(
          id: 'offline',
          name: 'Downloaded',
          sourceName: 'Offline',
          url: 'file:///downloaded/episode.m3u8',
          streamType: StreamType.hls,
        );
        const MediaPlaybackItem item = MediaPlaybackItem(
          id: 'offline-seek-quarantine-real-end',
          title: 'Offline seek quarantine real end',
          mediaType: MediaType.anime,
          servers: <MediaServer>[offlineServer],
        );
        final _FakePlayerEngine engine = _FakePlayerEngine(
          const PlayerEngineState(
            isInitialized: true,
            isPlaying: true,
            position: Duration(seconds: 1100),
            duration: Duration(seconds: 1249),
          ),
          stateAfterSeek: (PlayerEngineState current, Duration position) =>
              current.copyWith(position: position, isCompleted: true),
        );
        controller.debugSetPlaybackState(
          PlaybackState(
            item: item,
            engine: engine,
            server: offlineServer,
            desiredPlaying: true,
          ),
        );
        controller.debugEvaluatePlaybackProgress(engine);

        await controller.seekTo(const Duration(seconds: 1247));
        await Future<void>.delayed(const Duration(milliseconds: 1700));

        final PlaybackState state = c.read(playbackControllerProvider);
        expect(controller.debugManualSeekOwnsBackendEof(engine), isFalse);
        expect(state.confirmedEnded, isTrue);
        expect(state.autoNextVisible, isTrue);
        expect(engine.seekCalls, 1);
        expect(engine.pauseCalls, 0);
        expect(engine.playCalls, 0);
      },
    );

    test('far-from-end seek quarantine expires without rollback', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem(
        'seek-quarantine-premature-end',
      );
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 1200),
          duration: Duration(seconds: 1477),
        ),
        stateAfterSeek: (PlayerEngineState current, Duration position) =>
            current.copyWith(position: position, isCompleted: true),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: item.servers.first,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);

      await controller.seekTo(const Duration(seconds: 1401));
      await Future<void>.delayed(const Duration(milliseconds: 1700));

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(controller.debugManualSeekOwnsBackendEof(engine), isFalse);
      expect(state.confirmedEnded, isFalse);
      expect(state.autoNextVisible, isFalse);
      expect(engine.value.position, const Duration(seconds: 1401));
      expect(engine.seekCalls, 1);
    });

    test('stale completed callback during seek is quarantined', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('stale-seek-eof');
      final Completer<void> seekGate = Completer<void>();
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 1300),
          duration: Duration(seconds: 1434),
        ),
        onSeek: (_) => seekGate.future,
        stateAfterSeek: (PlayerEngineState current, Duration position) =>
            current.copyWith(position: position, isCompleted: false),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: item.servers.first,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);

      await controller.seekTo(const Duration(seconds: 1419));
      await Future<void>.delayed(Duration.zero);
      engine.setState(engine.value.copyWith(isCompleted: true));
      controller.debugEvaluatePlaybackProgress(engine);
      expect(engine.seekCalls, 1);
      expect(c.read(playbackControllerProvider).error, isNull);

      seekGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(engine.seekCalls, 1);
      expect(c.read(playbackControllerProvider).confirmedEnded, isFalse);
      expect(c.read(playbackControllerProvider).autoNextVisible, isFalse);
    });

    test(
      'newest user seek wins while the previous native seek is pending',
      () async {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final MediaPlaybackItem item = _testPlaybackItem(
          'seek-cancels-fallback',
        );
        final Completer<void> firstSeekGate = Completer<void>();
        final _FakePlayerEngine engine = _FakePlayerEngine(
          const PlayerEngineState(
            isInitialized: true,
            isPlaying: true,
            position: Duration(seconds: 1300),
            duration: Duration(seconds: 1434),
          ),
          onSeek: (Duration position) {
            if (position == const Duration(seconds: 1419)) {
              return firstSeekGate.future;
            }
            return Future<void>.value();
          },
          stateAfterSeek: (PlayerEngineState current, Duration position) =>
              current.copyWith(
                position: position,
                isCompleted: position == const Duration(seconds: 1419),
              ),
        );
        controller.debugSetPlaybackState(
          PlaybackState(
            item: item,
            engine: engine,
            server: item.servers.first,
            desiredPlaying: true,
          ),
        );
        controller.debugEvaluatePlaybackProgress(engine);
        controller.debugEvaluatePlaybackProgress(engine);

        await controller.seekTo(const Duration(seconds: 1419));
        await Future<void>.delayed(Duration.zero);
        await controller.seekTo(const Duration(seconds: 1000));
        expect(engine.seekCalls, 1);
        firstSeekGate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 150));

        expect(engine.seekCalls, 2);
        expect(engine.value.position, const Duration(seconds: 1000));
        expect(engine.value.isCompleted, isFalse);
        expect(c.read(playbackControllerProvider).error, isNull);
        expect(c.read(playbackControllerProvider).confirmedEnded, isFalse);
      },
    );

    test('engine change rejects queued seeks from the old player', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem oldItem = _testPlaybackItem(
        'seek-fallback-old-source',
      );
      final MediaPlaybackItem newItem = _testPlaybackItem(
        'seek-fallback-new-source',
      );
      final Completer<void> oldSeekGate = Completer<void>();
      final _FakePlayerEngine oldEngine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 1300),
          duration: Duration(seconds: 1434),
        ),
        onSeek: (Duration position) {
          if (position == const Duration(seconds: 1419)) {
            return oldSeekGate.future;
          }
          return Future<void>.value();
        },
        stateAfterSeek: (PlayerEngineState current, Duration position) =>
            current.copyWith(position: position, isCompleted: true),
      );
      final _FakePlayerEngine newEngine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 20),
          duration: Duration(seconds: 1200),
        ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: oldItem,
          engine: oldEngine,
          server: oldItem.servers.first,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(oldEngine);
      controller.debugEvaluatePlaybackProgress(oldEngine);

      await controller.seekTo(const Duration(seconds: 1419));
      await Future<void>.delayed(Duration.zero);
      await controller.seekTo(const Duration(seconds: 1000));
      controller.debugSetPlaybackState(
        PlaybackState(
          item: newItem,
          engine: newEngine,
          server: newItem.servers.first,
          desiredPlaying: true,
        ),
      );
      oldSeekGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(state.item, same(newItem));
      expect(state.engine, same(newEngine));
      expect(state.error, isNull);
      expect(state.confirmedEnded, isFalse);
      expect(state.autoNextVisible, isFalse);
      expect(newEngine.seekCalls, 0);
      expect(newEngine.playCalls, 0);
      expect(newEngine.disposeCalls, 0);
    });

    test('offline seek-induced EOF cannot request continuation', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      const MediaServer offlineServer = MediaServer(
        id: 'offline',
        name: 'Downloaded',
        sourceName: 'Offline',
        url: 'file:///downloaded/episode.m3u8',
        streamType: StreamType.hls,
      );
      const MediaPlaybackItem item = MediaPlaybackItem(
        id: 'offline-seek-eof',
        title: 'Offline seek EOF',
        mediaType: MediaType.anime,
        servers: <MediaServer>[offlineServer],
      );
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 1300),
          duration: Duration(seconds: 1434),
        ),
        stateAfterSeek: (PlayerEngineState current, Duration position) =>
            current.copyWith(
              position: position,
              isCompleted: position == const Duration(seconds: 1419),
              hasError: false,
            ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: offlineServer,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);

      await controller.seekTo(const Duration(seconds: 1419));
      await Future<void>.delayed(const Duration(milliseconds: 900));

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(state.error, isNull);
      expect(state.confirmedEnded, isFalse);
      expect(state.autoNextVisible, isFalse);
      expect(engine.disposeCalls, 0);
    });

    test('natural premature EOF recovery can resume playback', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('natural-recovered');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 1300),
          duration: Duration(seconds: 1434),
        ),
        stateAfterSeek: (PlayerEngineState current, Duration position) =>
            current.copyWith(position: position, isCompleted: false),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: item.servers.first,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);
      engine.setState(engine.value.copyWith(isCompleted: true));
      controller.debugEvaluatePlaybackProgress(engine);

      await Future<void>.delayed(const Duration(milliseconds: 900));

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(engine.seekCalls, 1);
      expect(engine.value.position, const Duration(seconds: 1300));
      expect(engine.value.isCompleted, isFalse);
      expect(state.error, isNull);
      expect(state.confirmedEnded, isFalse);
      expect(state.autoNextVisible, isFalse);
    });

    test('user pause wins while premature EOF recovery is seeking', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('pause-during-eof');
      final Completer<void> seekGate = Completer<void>();
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 1300),
          duration: Duration(seconds: 1434),
        ),
        onSeek: (_) => seekGate.future,
        stateAfterSeek: (PlayerEngineState current, Duration position) =>
            current.copyWith(position: position, isCompleted: false),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: item.servers.first,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);
      engine.setState(engine.value.copyWith(isCompleted: true));
      controller.debugEvaluatePlaybackProgress(engine);
      await Future<void>.delayed(Duration.zero);

      expect(engine.seekCalls, 1);
      await controller.pause();
      expect(c.read(playbackControllerProvider).desiredPlaying, isFalse);

      seekGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(engine.playCalls, 0);
      expect(engine.value.isPlaying, isFalse);
      expect(c.read(playbackControllerProvider).desiredPlaying, isFalse);
    });

    test('false EOF recovery can later confirm exactly the real end', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('recovered-real-eof');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 1130),
          duration: Duration(seconds: 1200),
        ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: item.servers.first,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);
      engine.setState(engine.value.copyWith(isCompleted: true));
      controller.debugEvaluatePlaybackProgress(engine);
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(c.read(playbackControllerProvider).confirmedEnded, isFalse);

      engine.setState(
        engine.value.copyWith(
          position: const Duration(milliseconds: 1199500),
          isCompleted: true,
          hasError: false,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(state.confirmedEnded, isTrue);
      expect(state.autoNextVisible, isTrue);
    });

    test('failed near-end seek intent cannot authorize auto-next', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('failed-end-seek');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          isPlaying: true,
          position: Duration(seconds: 1403),
          duration: Duration(seconds: 1434),
        ),
        onSeek: (_) => Future<void>.error(StateError('seek rejected')),
      );
      controller.debugSetPlaybackState(
        PlaybackState(
          item: item,
          engine: engine,
          server: item.servers.first,
          desiredPlaying: true,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);

      await controller.seekTo(const Duration(seconds: 1433));
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(state.confirmedEnded, isFalse);
      expect(state.autoNextVisible, isFalse);
    });

    test('watched final stretch resumes there until real EOF', () {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('watched-resume');

      final Duration resume = controller.debugSafeResumePosition(
        item,
        EpisodeProgress(
          positionSeconds: 1418,
          durationSeconds: 1434,
          updatedAt: DateTime(2026),
          completed: true,
        ),
      );

      expect(resume, const Duration(seconds: 1418));
    });

    test(
      'playback start policy separates resume, beginning, and exact start',
      () {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final EpisodeProgress saved = EpisodeProgress(
          positionSeconds: 440,
          durationSeconds: 1200,
          updatedAt: DateTime(2026),
          completed: false,
        );

        expect(
          controller.debugSafeResumePosition(
            _testPlaybackItem(
              'resume-policy',
              startPosition: const Duration(seconds: 300),
            ),
            saved,
          ),
          const Duration(seconds: 440),
        );
        expect(
          controller.debugSafeResumePosition(
            _testPlaybackItem(
              'force-policy',
              startPosition: const Duration(seconds: 300),
              startPolicy: PlaybackStartPolicy.forceBeginning,
            ),
            saved,
          ),
          Duration.zero,
        );
        expect(
          controller.debugSafeResumePosition(
            _testPlaybackItem(
              'exact-policy',
              startPosition: const Duration(seconds: 125),
              startPolicy: PlaybackStartPolicy.explicitPosition,
            ),
            saved,
          ),
          const Duration(seconds: 125),
        );
      },
    );

    test(
      'guest starts at the host position even if the library is busy',
      () async {
        final library = _BusyLibrary();
        final engine = _LifecyclePlayerEngine();
        final database = CanonicalLibraryDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            canonicalLibraryDatabaseProvider.overrideWithValue(database),
            localLibraryProvider.overrideWith(() => library),
            playerEngineBuilderProvider.overrideWithValue(
              ({
                double? initialAspectRatio,
                required PlayerBackend backend,
                required bool youtubeEmbed,
              }) => engine,
            ),
          ],
        );
        final controller = c.read(playbackControllerProvider.notifier);
        addTearDown(() async {
          c.dispose();
          await database.close();
          engine.disposeNotifier();
        });
        controller.setGuestLocked(true);
        const position = Duration(seconds: 125);
        final opening = controller.load(
          _testPlaybackItem(
            'anilist:10',
            startPolicy: PlaybackStartPolicy.explicitPosition,
            startPosition: position,
          ),
        );
        await Future.any([opening, library.readStarted.future]);
        expect(library.readStarted.isCompleted, isFalse);
        expect(engine.openedAt, position);
        expect(c.read(playbackControllerProvider).engine, same(engine));
        engine.setState(
          const PlayerEngineState(
            isInitialized: true,
            position: Duration(seconds: 141),
            duration: Duration(seconds: 1200),
          ),
        );
        await controller.stop();
        expect(
          library.episodeProgress('anilist:10', 1, 1)?.positionSeconds,
          141,
        );
      },
    );

    test('forceBeginning playback still saves new progress normally', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem(
        'force-progress-save',
        startPolicy: PlaybackStartPolicy.forceBeginning,
      );
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          position: Duration(seconds: 120),
          duration: Duration(seconds: 1200),
        ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(item: item, engine: engine, server: item.servers.first),
      );

      await controller.stop();

      final EpisodeProgress? progress = await c
          .read(localLibraryProvider.notifier)
          .loadEpisodeProgress(item.id, 1, 1.0);
      expect(progress?.positionSeconds, 120);
      expect(progress?.completed, isFalse);
    });

    test(
      'forceBeginning selection does not delete prior saved progress',
      () async {
        final ProviderContainer c = container();
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final MediaPlaybackItem item = _testPlaybackItem(
          'force-keeps-history',
          startPolicy: PlaybackStartPolicy.forceBeginning,
        );
        await c
            .read(localLibraryProvider.notifier)
            .saveEpisodeProgress(
              mediaId: item.id,
              season: 1,
              episode: 1,
              positionSeconds: 440,
              durationSeconds: 1200,
              completed: false,
            );

        expect(
          controller.debugSafeResumePosition(
            item,
            EpisodeProgress(
              positionSeconds: 440,
              durationSeconds: 1200,
              updatedAt: DateTime(2026),
              completed: false,
            ),
          ),
          Duration.zero,
        );
        final EpisodeProgress? preserved = await c
            .read(localLibraryProvider.notifier)
            .loadEpisodeProgress(item.id, 1, 1.0);
        expect(preserved?.positionSeconds, 440);
        expect(preserved?.completed, isFalse);
      },
    );

    test('premature native completion saves resumable progress', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('native-premature');
      controller.debugSetPlaybackState(PlaybackState(item: item));

      await controller.saveNativeProgress(
        positionMs: 600000,
        durationMs: 1200000,
        completed: false,
      );

      final EpisodeProgress? progress = await c
          .read(localLibraryProvider.notifier)
          .loadEpisodeProgress(item.id, 1, 1.0);
      expect(progress?.positionSeconds, 600);
      expect(progress?.completed, isFalse);
      expect(c.read(playbackControllerProvider).confirmedEnded, isFalse);
    });

    test('genuine native completion saves strict completed state', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('native-genuine');
      controller.debugSetPlaybackState(PlaybackState(item: item));

      await controller.saveNativeProgress(
        positionMs: 1199000,
        durationMs: 1200000,
        completed: true,
      );

      final EpisodeProgress? progress = await c
          .read(localLibraryProvider.notifier)
          .loadEpisodeProgress(item.id, 1, 1.0);
      expect(progress?.positionSeconds, 0);
      expect(progress?.completed, isTrue);
      expect(c.read(playbackControllerProvider).confirmedEnded, isTrue);
    });

    test('native completion uses the same strict end decision', () {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );

      expect(
        controller
            .evaluateNativePlaybackEnd(
              positionMs: 1403000,
              durationMs: 1434000,
              backendCompleted: true,
            )
            .confirmedEnded,
        isFalse,
      );
      expect(
        controller
            .evaluateNativePlaybackEnd(
              positionMs: 1433000,
              durationMs: 1434000,
              backendCompleted: true,
            )
            .confirmedEnded,
        isTrue,
      );

      controller.debugSetMaxObservedPosition(const Duration(seconds: 1433));
      expect(
        controller
            .evaluateNativePlaybackEnd(
              positionMs: 0,
              durationMs: 1434000,
              backendCompleted: true,
            )
            .confirmedEnded,
        isTrue,
        reason: 'genuine native EOF may snap the current position to zero',
      );

      controller.debugSetMaxObservedPosition(const Duration(seconds: 1403));
      expect(
        controller
            .evaluateNativePlaybackEnd(
              positionMs: 0,
              durationMs: 1434000,
              backendCompleted: true,
            )
            .decision,
        PlaybackEndDecision.prematureBackendEof,
        reason: 'a premature native snap must remain rejected',
      );
    });

    test('real segmented end confirms and exposes auto-next', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('real-end');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          position: Duration(seconds: 1430),
          duration: Duration(seconds: 1434),
        ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(item: item, engine: engine, server: item.servers.first),
      );

      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(state.confirmedEnded, isTrue);
      expect(state.autoNextVisible, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });

    test('85 percent prepares next once without confirming the end', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      int prepareCalls = 0;
      controller.setPrepareNextEpisodeHandler(() => prepareCalls++);
      final MediaPlaybackItem item = _testPlaybackItem('watched-not-ended');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          position: Duration(seconds: 1224),
          duration: Duration(seconds: 1440),
        ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(item: item, engine: engine, server: item.servers.first),
      );

      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(prepareCalls, 1);
      expect(state.confirmedEnded, isFalse);
      expect(state.autoNextVisible, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });

    test('duration growth invalidates a previously confirmed end', () async {
      final ProviderContainer c = container();
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final MediaPlaybackItem item = _testPlaybackItem('duration-growth');
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(
          isInitialized: true,
          position: Duration(seconds: 1430),
          duration: Duration(seconds: 1434),
        ),
      );
      controller.debugSetPlaybackState(
        PlaybackState(item: item, engine: engine, server: item.servers.first),
      );
      controller.debugEvaluatePlaybackProgress(engine);
      controller.debugEvaluatePlaybackProgress(engine);
      expect(c.read(playbackControllerProvider).confirmedEnded, isTrue);

      engine.setState(
        engine.value.copyWith(
          position: const Duration(seconds: 1430),
          duration: const Duration(seconds: 1450),
          isCompleted: false,
        ),
      );
      controller.debugEvaluatePlaybackProgress(engine);

      final PlaybackState state = c.read(playbackControllerProvider);
      expect(state.confirmedEnded, isFalse);
      expect(state.autoNextVisible, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });

    test('mobile playback controller keeps app-side volume at 100%', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final ProviderContainer c = container();
      await c.read(playerSettingsProvider.future);
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(isInitialized: true, volume: 0.25),
      );
      controller.debugSetPlaybackState(PlaybackState(engine: engine));

      await controller.setVolume(0.2);

      expect(engine.lastSetVolume, 1);
      expect(c.read(playerSettingsProvider).value?.volume, 1);
    });

    test('unmute restores the last audible volume', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final ProviderContainer c = container();
      await c.read(playerSettingsProvider.future);
      final PlaybackController controller = c.read(
        playbackControllerProvider.notifier,
      );
      final _FakePlayerEngine engine = _FakePlayerEngine(
        const PlayerEngineState(isInitialized: true, volume: 0.37),
      );
      controller.debugSetPlaybackState(PlaybackState(engine: engine));
      await controller.setVolume(0.37);

      await controller.toggleMute();

      expect(engine.lastSetVolume, 0);
      expect(c.read(playerSettingsProvider).value?.volume, 0);
      expect(c.read(playerSettingsProvider).value?.lastAudibleVolume, 0.37);

      await controller.toggleMute();

      expect(engine.lastSetVolume, 0.37);
      expect(c.read(playerSettingsProvider).value?.volume, 0.37);
      expect(c.read(playerSettingsProvider).value?.lastAudibleVolume, 0.37);
    });

    for (final double speed in <double>[2.25, 2.75]) {
      test('$speed speed persists exactly and reaches the engine', () async {
        final ProviderContainer c = container();
        await c.read(playerSettingsProvider.future);
        final PlaybackController controller = c.read(
          playbackControllerProvider.notifier,
        );
        final _FakePlayerEngine engine = _FakePlayerEngine(
          const PlayerEngineState(isInitialized: true),
        );
        controller.debugSetPlaybackState(PlaybackState(engine: engine));

        await controller.setSpeed(speed);

        expect(engine.lastSetSpeed, speed);
        expect(c.read(playerSettingsProvider).value?.playbackSpeed, speed);
        final PlayerSettings restored = PlayerSettings.fromJson(
          c.read(playerSettingsProvider).requireValue.toJson(),
        );
        expect(restored.playbackSpeed, speed);
      });
    }
  });
}

MediaPlaybackItem _testPlaybackItem(
  String id, {
  PlaybackStartPolicy startPolicy = PlaybackStartPolicy.resumeSaved,
  Duration startPosition = Duration.zero,
  double episodeNumber = 1,
  int? episodeCount,
  String mediaStatusLabel = '',
  Map<String, String> externalIds = const <String, String>{},
}) {
  return MediaPlaybackItem(
    id: id,
    title: 'Test $id',
    mediaType: MediaType.anime,
    startPolicy: startPolicy,
    startPosition: startPosition,
    episodeNumber: episodeNumber,
    episodeCount: episodeCount,
    mediaStatusLabel: mediaStatusLabel,
    externalIds: externalIds,
    servers: const <MediaServer>[
      MediaServer(
        id: 'server',
        name: 'Server',
        sourceName: 'Test',
        url: 'https://example.invalid/video.m3u8',
        streamType: StreamType.hls,
      ),
    ],
  );
}

class _PlayerAccount extends Fake implements MirushinIdController {
  @override
  User? user = fixtureUser('fixture');
  static User fixtureUser(String id) => User(
    id: id,
    appMetadata: {},
    userMetadata: {},
    aud: 'authenticated',
    createdAt: '2026-01-01',
  );
  @override
  bool get portableEnabled => true;

  final _points = <String, ResumePoint>{
    'r.mal.anime.42': (season: 1, part: 1, offset: 120),
  };
  int? get offset => resumePoint('r.mal.anime.42')?.offset;
  set offset(int? offset) {
    if (offset == null) {
      _points.remove('r.mal.anime.42');
    } else {
      _points['r.mal.anime.42'] = (season: 1, part: 1, offset: offset);
    }
  }

  int? flushed;
  int writes = 0;
  final owners = <String>[];
  double? fraction;

  @override
  ResumePoint? resumePoint(String? key) => _points[key];

  @override
  Future<void> recordPoint(
    String? key,
    ResumePoint? point, {
    String? sourceHint,
    PortablePlace? place,
  }) async {
    expect(key, isNotNull);
    writes++;
    owners.add(user!.id);
    if (point == null) {
      _points.remove(key);
    } else {
      _points[key!] = point;
    }
    fraction = place?.progress;
  }

  @override
  Future<void> flushPending() async {
    flushed = offset;
  }
}

class _DelayedProgressLibrary extends LocalLibraryController {
  bool blockNextSave = false;
  bool failBlockedSave = false;
  final saveStarted = Completer<void>();
  final releaseSave = Completer<void>();
  final _progress = <(String, int, double), EpisodeProgress>{};

  @override
  List<LibraryItem> build() => const [];

  @override
  Future<EpisodeProgress?> loadEpisodeProgress(
    String mediaId,
    int season,
    double episode,
  ) async => _progress[(mediaId, season, episode)];

  @override
  Future<void> saveEpisodeProgress({
    required String mediaId,
    required int season,
    required double episode,
    required int positionSeconds,
    int? durationSeconds,
    bool completed = false,
    MediaItem? mediaItem,
    bool persistCanonical = true,
    DateTime? copiedFrom,
  }) async {
    if (blockNextSave) {
      blockNextSave = false;
      saveStarted.complete();
      await releaseSave.future;
      if (failBlockedSave) throw StateError('Fixture library save failed.');
    }
    _progress[(mediaId, season, episode)] = EpisodeProgress(
      positionSeconds: positionSeconds,
      durationSeconds: durationSeconds,
      completed: completed,
      updatedAt: DateTime.now(),
    );
  }
}

class _BusyLibrary extends LocalLibraryController {
  final readStarted = Completer<void>();

  @override
  Future<EpisodeProgress?> loadEpisodeProgress(
    String mediaId,
    int season,
    double episode,
  ) {
    readStarted.complete();
    return Completer<EpisodeProgress?>().future;
  }
}

class _FakePlayerEngine extends PlayerEngine {
  _FakePlayerEngine(
    this.initialState, {
    this.onPlay,
    this.onSeek,
    this.stateAfterSeek,
  }) : _state = ValueNotifier<PlayerEngineState>(initialState);

  final PlayerEngineState initialState;
  final Future<void> Function()? onPlay;
  final Future<void> Function(Duration position)? onSeek;
  final PlayerEngineState Function(
    PlayerEngineState current,
    Duration position,
  )?
  stateAfterSeek;
  final ValueNotifier<PlayerEngineState> _state;
  int playCalls = 0;
  int pauseCalls = 0;
  int seekCalls = 0;
  int disposeCalls = 0;
  double? lastSetVolume;
  double? lastSetSpeed;

  @override
  ValueListenable<PlayerEngineState> get state => _state;

  @override
  void addListener(VoidCallback listener) => _state.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _state.removeListener(listener);

  @override
  Widget buildVideoSurface(BuildContext context) => const SizedBox.shrink();

  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = false,
  }) async {}

  @override
  Future<void> play() async {
    playCalls += 1;
    await onPlay?.call();
    _state.value = _state.value.copyWith(isPlaying: true);
  }

  @override
  Future<void> pause() async {
    pauseCalls += 1;
    _state.value = _state.value.copyWith(isPlaying: false, isBuffering: false);
  }

  @override
  Future<void> seekTo(Duration position) async {
    seekCalls += 1;
    await onSeek?.call(position);
    _state.value =
        stateAfterSeek?.call(_state.value, position) ??
        _state.value.copyWith(position: position);
  }

  void setPosition(Duration position) {
    _state.value = _state.value.copyWith(position: position);
  }

  void setState(PlayerEngineState value) {
    _state.value = value;
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    lastSetSpeed = speed;
    _state.value = _state.value.copyWith(playbackSpeed: speed);
  }

  @override
  Future<void> setVolume(double volume) async {
    lastSetVolume = volume;
    _state.value = _state.value.copyWith(volume: volume);
  }

  @override
  Future<void> dispose() async {
    disposeCalls += 1;
    _state.dispose();
  }
}

class _StalledDisposalEngine extends _FakePlayerEngine {
  _StalledDisposalEngine(super.initialState, this.release);

  final Completer<void> release;

  @override
  Future<void> dispose() async {
    await super.dispose();
    await release.future;
  }
}

class _FailingDisposalEngine extends _FakePlayerEngine {
  _FailingDisposalEngine(super.initialState);

  @override
  Future<void> dispose() async {
    await super.dispose();
    throw StateError('fixture native teardown failure');
  }
}

class _LifecyclePlayerEngine extends PlayerEngine {
  _LifecyclePlayerEngine({
    this.openGate,
    PlayerEngineState initialState = const PlayerEngineState(),
  }) : _state = ValueNotifier<PlayerEngineState>(initialState);

  final Completer<void>? openGate;
  final Completer<void> openStarted = Completer<void>();
  final ValueNotifier<PlayerEngineState> _state;
  final List<double> requestedSpeeds = <double>[];
  int playCalls = 0;
  int disposeCalls = 0;
  bool disposed = false;
  PlayerSource? openedSource;
  Duration? openedAt;

  @override
  bool get managesStartupPlaybackSpeed => true;

  @override
  ValueListenable<PlayerEngineState> get state => _state;

  @override
  void addListener(VoidCallback listener) => _state.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _state.removeListener(listener);

  @override
  Widget buildVideoSurface(BuildContext context) => const SizedBox.shrink();

  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = false,
  }) async {
    openedSource = source;
    openedAt = startAt;
    if (!openStarted.isCompleted) openStarted.complete();
    await openGate?.future;
    if (disposed) return;
    _state.value = _state.value.copyWith(isInitialized: true);
  }

  void setState(PlayerEngineState value) {
    _state.value = value;
  }

  @override
  Future<void> play() async {
    if (disposed) return;
    playCalls += 1;
    _state.value = _state.value.copyWith(isPlaying: true);
  }

  @override
  Future<void> pause() async {
    if (disposed) return;
    _state.value = _state.value.copyWith(isPlaying: false);
  }

  @override
  Future<void> seekTo(Duration position) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    if (disposed) return;
    requestedSpeeds.add(speed);
  }

  void acceptRequestedSpeed() {
    if (disposed || requestedSpeeds.isEmpty) return;
    _state.value = _state.value.copyWith(playbackSpeed: requestedSpeeds.last);
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    disposeCalls += 1;
    _state.value = _state.value.copyWith(isPlaying: false);
  }

  void disposeNotifier() => _state.dispose();
}

class _SlowStart extends _LifecyclePlayerEngine {
  final playStarted = Completer<void>(), pauseStarted = Completer<void>();
  final playGate = Completer<void>(), pauseGate = Completer<void>();
  @override
  Future<void> play() async {
    if (!playStarted.isCompleted) playStarted.complete();
    await playGate.future;
    await super.play();
  }

  @override
  Future<void> pause() async {
    if (!pauseStarted.isCompleted) pauseStarted.complete();
    await pauseGate.future;
    await super.pause();
  }
}

class _NeedsTapEngine extends _LifecyclePlayerEngine {
  _NeedsTapEngine()
    : super(
        initialState: const PlayerEngineState(
          isInitialized: true,
          hasVideoSurface: true,
          duration: Duration(minutes: 24),
        ),
      );

  bool tapped = false;

  @override
  Future<void> play() =>
      tapped ? super.play() : Future.error(const PlaybackNeedsTap());
}

class _FakePlaybackSyncSink implements PlaybackSyncSink {
  int playCalls = 0;
  int pauseCalls = 0;
  int sourceChangeCalls = 0;
  bool? lastSourceChangeWasUserInitiated;

  @override
  void onHostPause(Duration position, double speed) {
    pauseCalls += 1;
  }

  @override
  void onHostPlay(Duration position, double speed) {
    playCalls += 1;
  }

  @override
  void onHostSeek(Duration position, double speed, bool playing) {}

  @override
  void onHostSourceChanged({required bool userInitiated}) {
    sourceChangeCalls += 1;
    lastSourceChangeWasUserInitiated = userInitiated;
  }

  @override
  void onHostSpeed(
    double speed,
    Duration position,
    bool playing, {
    bool temporary = false,
  }) {}
}

NormalizedStreamBundle _refreshFixtureBundle(
  String version, {
  String title = 'Server',
  Future<NormalizedStreamBundle> Function(bool Function())? refresh,
}) {
  final server = NormalizedServer(
    id: 'server',
    title: title,
    streamUrl: 'https://example.invalid/$version',
    headers: {'Authorization': version},
    qualities: [
      NormalizedQuality(
        label: '720p',
        streamUrl: 'https://example.invalid/$version',
        headers: {'Authorization': version},
      ),
    ],
  );
  return NormalizedStreamBundle(
    addonId: 'test',
    episode: const LegacyJsEpisode(
      number: 1,
      href: '/1',
      title: '',
      image: '',
      description: '',
      duration: '',
    ),
    selectedServer: server,
    availableServers: [server],
    streamType: 'HLS',
    refreshCancellable: refresh,
  );
}

class _DeniedDuringOpenEngine extends _LifecyclePlayerEngine {
  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = false,
  }) async {
    setState(value.withSegmentAccessDenied());
    throw StateError('Decoder failed after denied segments');
  }
}

class _FailedLinkEngine extends _LifecyclePlayerEngine {
  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = false,
  }) async {
    openedSource = source;
    throw StateError('HTTP 403 expired link');
  }
}
