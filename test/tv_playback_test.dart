import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/platform/tv_platform.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/application/tv_controller.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/domain/remote_playback.dart';
import 'package:mirushin/features/player/domain/tv_device.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/tv.dart';

MediaServer _server(String id) => MediaServer(
  id: id,
  name: id,
  sourceName: 'Test',
  url: 'https://example.invalid/$id.m3u8',
  streamType: StreamType.hls,
);

final _item = MediaPlaybackItem(
  id: 'anilist:10',
  title: 'Black Clover',
  mediaType: MediaType.anime,
  startPosition: const Duration(minutes: 5),
  servers: [_server('one'), _server('two')],
).withIgnoreProgress(true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer c;
  late FakeTvBackend backend;
  late List<FakeLocalEngine> local;

  PlaybackController playback() => c.read(playbackControllerProvider.notifier);
  PlaybackState state() => c.read(playbackControllerProvider);
  TvController tv() => c.read(tvControllerProvider.notifier);
  TvState tvState() => c.read(tvControllerProvider);
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 60));

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'mirushin.player.settings': '{"seekPreviewsEnabled":false}',
    });
    backend = FakeTvBackend();
    local = [];
    final database = CanonicalLibraryDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [
        canonicalLibraryDatabaseProvider.overrideWithValue(database),
        isAndroidTvProvider.overrideWithValue(false),
        tvBackendProvider.overrideWithValue(backend),
        playerEngineBuilderProvider.overrideWithValue(({
          double? initialAspectRatio,
          required PlayerBackend backend,
          required bool youtubeEmbed,
        }) {
          local.add(FakeLocalEngine());
          return local.last;
        }),
      ],
    );
    addTearDown(() async {
      await playback().stop();
      c.dispose();
      await database.close();
    });
    c.listen(tvControllerProvider, (_, _) {});
    await playback().load(_item);
    await settle();
  });

  FakeTvEngine onTv() => state().engine! as FakeTvEngine;

  test('the video moves to the TV and back where it was', () async {
    expect(local.single.openedAt, const Duration(minutes: 5));
    local.single.at(const Duration(minutes: 8));
    await tv().connect(kFakeTv);
    await settle();
    expect(tvState().connected, isTrue);
    expect(onTv().openedAt, const Duration(minutes: 8));
    expect(onTv().source!.url, _item.servers.first.url);
    expect(onTv().details.title, 'Black Clover');
    expect(onTv().value.isPlaying, isTrue);
    expect(local.single.disposed, isTrue);
    expect(backend.kept, kFakeTv);

    onTv().at(const Duration(minutes: 9));
    final connection = backend.connections.single;
    await tv().disconnect();
    await settle();
    expect(connection.closed, isTrue);
    expect(backend.kept, isNull);
    expect(tvState().device, isNull);
    expect(local.last.openedAt, const Duration(minutes: 9));
    expect(local.last.value.isPlaying, isTrue);
  });

  test('another stream stays on the TV', () async {
    await tv().connect(kFakeTv);
    await settle();
    onTv().at(const Duration(minutes: 7));
    final first = onTv();
    await playback().switchServer(_item.servers.last);
    await settle();
    expect(first.disposed, isTrue);
    expect(onTv().source!.url, _item.servers.last.url);
    expect(onTv().openedAt, const Duration(minutes: 7));
    expect(tvState().connected, isTrue);
    expect(local, hasLength(1));
  });

  test('the remote of the TV counts like the buttons here', () async {
    await tv().connect(kFakeTv);
    await settle();
    // The controller watches a fresh start for a moment before it trusts it.
    onTv().at(const Duration(minutes: 5, seconds: 2));
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    onTv().at(const Duration(minutes: 5, seconds: 4));
    await settle();
    onTv().remote(playing: false);
    expect(state().desiredPlaying, isFalse);
    onTv().remote(playing: true);
    expect(state().desiredPlaying, isTrue);
    await playback().togglePlay();
    expect(onTv().value.isPlaying, isFalse);
  });

  test('a refused video goes on here and says why', () async {
    local.single.at(const Duration(minutes: 8));
    backend.refuses = RemoteFailure.format;
    await tv().connect(kFakeTv);
    await settle();
    expect(tvState().failure, RemoteFailure.format);
    expect(tvState().device, isNull);
    expect(backend.connections.single.closed, isTrue);
    expect(state().engine, same(local.last));
    expect(local.last.openedAt, const Duration(minutes: 8));
    expect(local.last.value.isPlaying, isTrue);
  });

  test('a TV that goes off does not make this device loud', () async {
    await tv().connect(kFakeTv);
    await settle();
    onTv()
      ..at(const Duration(minutes: 11))
      ..fail(RemoteFailure.lost);
    await settle();
    expect(tvState().failure, RemoteFailure.lost);
    expect(local.last.openedAt, const Duration(minutes: 11));
    expect(local.last.value.isPlaying, isFalse);
    expect(state().desiredPlaying, isFalse);
  });

  test('a stream that never started keeps its place', () async {
    local.single.at(const Duration(minutes: 8));
    FakeLocalEngine.opens = false;
    addTearDown(() => FakeLocalEngine.opens = true);
    await playback().switchServer(_item.servers.last);
    FakeLocalEngine.opens = true;
    await playback().switchServer(_item.servers.first);
    await settle();
    expect(local.last.openedAt, const Duration(minutes: 8));
  });

  test('a TV that does not answer leaves the video alone', () async {
    backend.connectFailure = RemoteFailure.unreachable;
    await tv().connect(kFakeTv);
    expect(tvState().failure, RemoteFailure.unreachable);
    expect(tvState().device, isNull);
    expect(state().engine, same(local.single));
    expect(local.single.disposed, isFalse);
    tv().clearFailure();
    expect(tvState().failure, isNull);
  });

  test('only the last choice counts', () async {
    backend.gate = Completer<void>();
    final first = tv().connect(kFakeTv);
    expect(tvState().connecting, isTrue);
    final second = tv().connect(
      const TvDevice(id: 'b', name: 'Bedroom', kind: TvKind.chromecast),
    );
    backend.gate!.complete();
    await Future.wait([first, second]);
    await settle();
    expect(tvState().device!.name, 'Bedroom');
    expect(backend.connections.map((connection) => connection.closed), [
      true,
      false,
    ]);
  });

  test('found devices keep their places', () async {
    const a = TvDevice(id: 'a', name: 'A', kind: TvKind.chromecast);
    const b = TvDevice(id: 'b', name: 'B', kind: TvKind.chromecast);
    const c = TvDevice(id: 'c', name: 'C', kind: TvKind.chromecast);
    tv().search();
    expect(tvState().searching, isTrue);
    backend.found.add([b]);
    await settle();
    backend.found.add([a, b, c]);
    await settle();
    expect(tvState().devices, [b, a, c]);
    backend.found.add([a, c]);
    await settle();
    expect(tvState().devices, [a, c]);
    tv().stopSearch();
    await settle();
    expect(backend.found.hasListener, isFalse);
  });

  group('AirPlay', () {
    const apple = TvDevice(
      id: 'airplay',
      name: 'Apple TV',
      kind: TvKind.airPlay,
    );

    test('takes the video only after a choice in the player', () async {
      // Music sent from the menus of the system is not a choice.
      backend.routes.add(FakeTvConnection(apple));
      await settle();
      expect(tvState().device, isNull);

      await tv().openAirPlayMenu();
      expect(backend.menuSource!.url, _item.servers.first.url);
      backend.routes.add(FakeTvConnection(apple));
      await settle();
      expect(tvState().device, apple);
      expect(state().engine, isA<FakeTvEngine>());
    });

    test('goes on here only when the user wanted it', () async {
      await tv().openAirPlayMenu();
      backend.routes.add(FakeTvConnection(apple));
      await settle();
      backend.routes.add(null);
      await settle();
      expect(tvState().device, isNull);
      expect(local.last.value.isPlaying, isFalse);

      await playback().togglePlay();
      await tv().openAirPlayMenu();
      backend.routes.add(FakeTvConnection(apple));
      await settle();
      await tv().openAirPlayMenu();
      backend.routes.add(null);
      await settle();
      expect(local.last.value.isPlaying, isTrue);
    });
  });
}
