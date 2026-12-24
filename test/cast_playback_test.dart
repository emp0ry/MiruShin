import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/player/data/cast/cast_session.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/domain/remote_playback.dart';
import 'package:mirushin/features/player/engine/cast_player_engine.dart';
import 'package:mirushin/features/player/engine/media_relay.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';

import 'support/cast_receiver.dart';

void main() {
  late FakeCastReceiver tv;
  late FakeVideoSite site;

  setUp(() async {
    tv = await FakeCastReceiver.start();
    site = await FakeVideoSite.start();
  });
  tearDown(() async {
    await tv.stop();
    await site.stop();
  });

  final russian = SubtitleTrack(
    id: 'ru',
    label: 'Русские',
    url: '',
    language: 'ru',
    readText: () async => 'WEBVTT\n\n00:01.000 --> 00:02.000\nПривет\n',
  );

  Future<CastSession> connect() async {
    final session = await CastSession.start(
      tv.device,
      connect: FakeCastReceiver.connect,
    );
    addTearDown(session.stop);
    return session;
  }

  Future<CastPlayerEngine> play(
    CastSession session, {
    String path = 'video.m3u8',
    StreamType type = StreamType.hls,
  }) async {
    final engine = CastPlayerEngine(
      session,
      RemoteMediaDetails(
        title: 'Black Clover',
        subtitle: 'Episode 7',
        subtitles: [russian],
      ),
    );
    addTearDown(engine.dispose);
    await engine.setPlaybackSpeed(1.5);
    await engine.open(
      PlayerSource(
        url: site.url(path),
        headers: FakeVideoSite.headers,
        streamType: type,
      ),
      startAt: const Duration(seconds: 6),
    );
    return engine;
  }

  Future<void> until(bool Function() done) async {
    final waited = Stopwatch()..start();
    while (!done()) {
      if (waited.elapsed > const Duration(seconds: 5)) fail('Nothing happened');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('a stream opens where it was, at the same speed', () async {
    final engine = await play(await connect());
    // The TV has really read the video through this device.
    expect(tv.videoType, 'video/mp2t');
    expect(tv.video.first, 0x47);

    final load = tv.sent('LOAD').single;
    expect(load['currentTime'], 6);
    expect(load['playbackRate'], 1.5);
    expect(load['autoplay'], false);
    final media = load['media']! as Map<String, Object?>;
    expect(media['contentType'], 'application/x-mpegURL');
    expect(media['duration'], 15.5);
    expect(media['hlsVideoSegmentFormat'], 'mpeg2_ts');
    expect(media['metadata'], containsPair('title', 'Black Clover'));
    expect(
      (media['tracks']! as List).single,
      allOf(containsPair('name', 'Русские'), containsPair('language', 'ru')),
    );

    final state = engine.value;
    expect(state.isInitialized, isTrue);
    expect(state.isPlaying, isFalse);
    expect(state.position, const Duration(seconds: 6));
    expect(state.duration, const Duration(milliseconds: 15500));
    expect(state.videoSize.height, 1080);
    expect(engine.deviceName, 'Fake TV');
  });

  test('the TV reads from the address of this device, not its own', () async {
    final InternetAddress? home = await homeNetworkAddress();
    if (home == null) return markTestSkipped('This computer has no network.');
    await tv.stop();
    tv = await FakeCastReceiver.start(home);
    final session = await connect();
    expect(session.localAddress, InternetAddress.loopbackIPv4);
    await play(session);
    final media = tv.sent('LOAD').single['media']! as Map<String, Object?>;
    expect(Uri.parse('${media['contentUrl']}').host, '127.0.0.1');
    expect(tv.video.first, 0x47);
  });

  test('commands reach the TV and its remote reaches the app', () async {
    final engine = await play(
      await connect(),
      path: 'video.mp4',
      type: StreamType.mp4,
    );
    expect(tv.videoType, 'video/mp4');
    await engine.play();
    expect(engine.value.isPlaying, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(engine.value.position, greaterThan(const Duration(seconds: 6)));

    await engine.seekTo(const Duration(seconds: 90));
    expect(tv.sent('SEEK').single['currentTime'], 90);
    expect(engine.value.position.inSeconds, 90);
    await engine.setPlaybackSpeed(3);
    expect(tv.sent('SET_PLAYBACK_RATE').last['playbackRate'], 2);
    expect(engine.value.playbackSpeed, 2);

    await engine.setVolume(.7);
    expect(engine.value.volume, .7);
    await engine.setVolume(0);
    expect(engine.value.volume, 0);
    expect(engine.audibleVolume, .7);

    tv.remote('PAUSED', position: 95);
    await until(() => !engine.value.isPlaying);
    expect(engine.value.position, const Duration(seconds: 95));
    tv.remote('PLAYING');
    await until(() => engine.value.isPlaying);
    await engine.pause();
    expect(tv.sent('PAUSE'), hasLength(1));
  });

  test('subtitles switch at once and load again for another delay', () async {
    final engine = await play(await connect());
    const cues = [
      SubtitleCue(
        start: Duration(seconds: 1),
        end: Duration(seconds: 2),
        text: 'Привет',
      ),
    ];
    await engine.showSubtitles(RemoteSubtitles(track: russian, cues: cues));
    expect(tv.sent('EDIT_TRACKS_INFO').last['activeTrackIds'], [1]);
    await engine.showSubtitles(null);
    expect(tv.sent('EDIT_TRACKS_INFO').last['activeTrackIds'], isEmpty);

    await engine.showSubtitles(
      RemoteSubtitles(
        track: russian,
        cues: cues,
        delay: const Duration(milliseconds: 500),
      ),
    );
    await until(() => tv.sent('LOAD').length == 2);
    await until(() => !engine.value.isBuffering);
    expect(tv.sent('LOAD').last['activeTrackIds'], [1]);
    expect(tv.sent('LOAD').last['currentTime'], 6);
  });

  test('the time stands still while the TV reads on', () async {
    final engine = await play(await connect());
    await until(() => tv.sent('SET_PLAYBACK_RATE').isNotEmpty);
    expect(tv.sent('SET_PLAYBACK_RATE').single['playbackRate'], 1.5);
    await engine.play();
    tv.remote('PLAYING', position: 9, rate: 0);
    await until(() => engine.value.position.inSeconds == 9);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(engine.value.position, const Duration(seconds: 9));
    expect(engine.value.playbackSpeed, 1.5);
    expect(engine.value.isPlaying, isTrue);
    tv.remote('PLAYING', rate: 1.5);
    await until(
      () => engine.value.position > const Duration(milliseconds: 9300),
    );
  });

  test('a finished video can play once more', () async {
    final engine = await play(await connect());
    await engine.play();
    tv.finishVideo();
    await until(() => engine.value.isCompleted);
    expect(engine.value.isPlaying, isFalse);
    expect(engine.value.position, engine.value.duration);
    expect(engine.failure, isNull);

    await engine.play();
    expect(engine.value.isCompleted, isFalse);
    expect(tv.sent('LOAD').last['currentTime'], 0);
  });

  test('a short break of the Wi-Fi does not end playback', () async {
    final session = await connect();
    final engine = await play(session);
    await engine.play();
    tv.drop();
    await until(() => session.returning.value);
    expect(engine.value.isBuffering, isTrue);
    // The command waits for the connection.
    await engine.seekTo(const Duration(seconds: 12));
    expect(tv.sent('SEEK').single['currentTime'], 12);
    expect(session.returning.value, isFalse);
    expect(engine.failure, isNull);
    expect(tv.sent('LOAD'), hasLength(1));
  });

  test('another app on the TV ends playback', () async {
    final session = await connect();
    final engine = await play(session);
    tv.quit();
    await session.done;
    await until(() => engine.value.hasError);
    expect(engine.failure, RemoteFailure.lost);
  });

  test('every refusal has its own reason', () async {
    Future<Matcher> reason(RemoteFailure failure) async =>
        throwsA(same(failure));
    final session = await connect();

    tv.playsVideo = false;
    await expectLater(play(session), await reason(RemoteFailure.format));
    // The TV never asked for the video, so something is between them.
    tv.readsVideo = false;
    await expectLater(play(session), await reason(RemoteFailure.blocked));

    tv.opensPlayer = false;
    await expectLater(connect(), await reason(RemoteFailure.refused));
    await tv.stop();
    await expectLater(connect(), await reason(RemoteFailure.unreachable));
  });

  test('stopping closes the player on the TV', () async {
    final session = await connect();
    final closed = <int>[];
    final target = CastTarget(session, onClosed: () => closed.add(1));
    final engine = target.createEngine(const RemoteMediaDetails());
    await engine.open(
      PlayerSource(
        url: site.url('video.m3u8'),
        headers: FakeVideoSite.headers,
        streamType: StreamType.hls,
      ),
    );
    await engine.dispose();
    expect(closed, [1]);
    // The next video finds the player still open.
    expect(session.isEnded, isFalse);
    expect(tv.sent('STOP').single['mediaSessionId'], 1);
    await session.stop();
    expect(session.isEnded, isTrue);
    expect(tv.sent('STOP').last['sessionId'], 'session');
  });
}
