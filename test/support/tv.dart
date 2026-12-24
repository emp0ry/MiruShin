import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:mirushin/features/player/data/tv/tv_backend.dart';
import 'package:mirushin/features/player/domain/remote_playback.dart';
import 'package:mirushin/features/player/domain/tv_device.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/player/engine/remote_player_engine.dart';

const kFakeTv = TvDevice(
  id: 'living',
  name: 'Living room',
  model: 'Chromecast Ultra',
  kind: TvKind.chromecast,
);

/// TVs that exist only in a test.
class FakeTvBackend implements TvBackend {
  final found = StreamController<List<TvDevice>>.broadcast();
  final routes = StreamController<TvConnection?>.broadcast();
  final connections = <FakeTvConnection>[];

  RemoteFailure? connectFailure;
  RemoteFailure? refuses;
  Completer<void>? gate;
  PlayerSource? menuSource;
  TvDevice? kept;

  @override
  bool chromecast = true;
  @override
  bool airPlay = true;
  @override
  bool airPlayOwnedBySystem = true;

  @override
  Stream<List<TvDevice>> search() => found.stream;

  @override
  Future<TvConnection> connect(TvDevice device) async {
    await gate?.future;
    if (connectFailure case final failure?) throw failure;
    connections.add(FakeTvConnection(device, refuses: refuses));
    return connections.last;
  }

  @override
  Future<void> openAirPlayMenu(PlayerSource? source) async =>
      menuSource = source;

  @override
  Stream<TvConnection?> get airPlayRoute => routes.stream;

  @override
  Future<void> keepAlive(
    TvDevice? device, {
    String title = '',
    String text = '',
    String channel = '',
  }) async => kept = device;
}

class FakeTvConnection implements TvConnection, RemoteTarget {
  FakeTvConnection(this.device, {this.refuses});

  final RemoteFailure? refuses;
  final _done = Completer<void>();
  bool closed = false;

  @override
  TvDevice device;
  @override
  final ValueNotifier<bool> busy = ValueNotifier(false);
  @override
  RemoteTarget get target => this;
  @override
  String get name => device.name;
  @override
  Future<void> get done => _done.future;
  @override
  bool get isEnded => _done.isCompleted;

  @override
  Future<void> close() async {
    closed = true;
    if (!_done.isCompleted) _done.complete();
  }

  @override
  RemotePlayerEngine createEngine(RemoteMediaDetails details) {
    busy.value = true;
    return FakeTvEngine(this, details);
  }
}

mixin _FakeState on PlayerEngine {
  final _state = ValueNotifier(const PlayerEngineState());
  PlayerSource? source;
  Duration? openedAt;
  bool disposed = false;

  void set(PlayerEngineState value) {
    if (!disposed) _state.value = value;
  }

  void at(Duration position) => set(value.copyWith(position: position));

  void opened(PlayerSource from, Duration? startAt) {
    source = from;
    openedAt = startAt;
    set(
      value.copyWith(
        position: startAt,
        duration: const Duration(minutes: 24),
        isInitialized: true,
        hasVideoSurface: true,
      ),
    );
  }

  @override
  ValueListenable<PlayerEngineState> get state => _state;
  @override
  void addListener(VoidCallback listener) => _state.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => _state.removeListener(listener);
  @override
  Widget buildVideoSurface(BuildContext context) => const SizedBox.expand();
  @override
  Future<void> play() async => set(value.copyWith(isPlaying: true));
  @override
  Future<void> pause() async => set(value.copyWith(isPlaying: false));
  @override
  Future<void> seekTo(Duration position) async => at(position);
  @override
  Future<void> setPlaybackSpeed(double speed) async =>
      set(value.copyWith(playbackSpeed: speed));
  @override
  Future<void> setVolume(double volume) async =>
      set(value.copyWith(volume: volume));
  @override
  Future<void> dispose() async => disposed = true;
}

/// A player on this device.
class FakeLocalEngine extends PlayerEngine with _FakeState {
  /// Whether new videos start at all.
  static bool opens = true;

  @override
  bool get managesInitialPosition => true;

  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = false,
  }) async {
    if (opens) return opened(source, startAt);
    openedAt = startAt;
  }
}

class FakeTvEngine extends RemotePlayerEngine with _FakeState {
  FakeTvEngine(this.connection, this.details);

  final FakeTvConnection connection;
  final RemoteMediaDetails details;
  RemoteSubtitles? subtitles;

  @override
  RemoteFailure? failure;
  @override
  String get deviceName => connection.name;
  @override
  double get audibleVolume => .5;

  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = false,
  }) async {
    if (connection.refuses case final refusal?) throw refusal;
    opened(source, startAt);
  }

  void remote({required bool playing}) =>
      set(value.copyWith(isPlaying: playing));

  void fail(RemoteFailure reason) {
    failure = reason;
    set(value.copyWith(hasError: true, isPlaying: false));
  }

  @override
  Future<void> showSubtitles(RemoteSubtitles? subtitles) async =>
      this.subtitles = subtitles;

  @override
  Future<void> dispose() async {
    await super.dispose();
    connection.busy.value = false;
  }
}
