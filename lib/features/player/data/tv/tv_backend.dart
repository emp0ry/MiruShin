import 'package:flutter/foundation.dart';

import '../../domain/tv_device.dart';
import '../../engine/player_engine.dart';
import '../../engine/remote_player_engine.dart';
import 'tv_backend_stub.dart' if (dart.library.io) 'tv_backend_io.dart' as impl;

/// What this platform can do with TVs.
abstract class TvBackend {
  bool get chromecast;
  bool get airPlay;

  /// The devices around, for as long as someone listens.
  Stream<List<TvDevice>> search();

  Future<TvConnection> connect(TvDevice device);

  /// Whether the whole device uses AirPlay and only the system can end it.
  bool get airPlayOwnedBySystem;

  /// Lets the user choose an AirPlay device in the menu of the system.
  /// [source] is the video that plays now.
  Future<void> openAirPlayMenu(PlayerSource? source);

  /// The AirPlay device the user has chosen, or null after they left it.
  Stream<TvConnection?> get airPlayRoute;

  /// Keeps this app running behind a locked screen while it feeds the TV, or
  /// stops doing so with null. Android shows [text] in a notification.
  Future<void> keepAlive(
    TvDevice? device, {
    String title = '',
    String text = '',
    String channel = '',
  });
}

abstract class TvConnection {
  abstract TvDevice device;
  RemoteTarget get target;

  /// Whether a video is open on the TV.
  ValueListenable<bool> get busy;

  /// Completes when the TV has left by itself.
  Future<void> get done;
  bool get isEnded;

  Future<void> close();
}

TvBackend createTvBackend() => impl.createTvBackend();
