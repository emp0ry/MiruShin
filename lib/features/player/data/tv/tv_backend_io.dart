import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../domain/remote_playback.dart';
import '../../domain/tv_device.dart';
import '../../engine/air_play_engine.dart';
import '../../engine/cast_player_engine.dart';
import '../../engine/media_relay.dart';
import '../../engine/player_engine.dart';
import '../../engine/remote_player_engine.dart';
import '../cast/cast_channel.dart';
import '../cast/cast_device.dart';
import '../cast/cast_discovery.dart';
import '../cast/cast_session.dart';
import 'tv_backend.dart';

TvBackend createTvBackend() => IoTvBackend();

class IoTvBackend implements TvBackend {
  IoTvBackend({
    this.find = findCastDevices,
    this.connector = connectCastSocket,
    AirPlay? airPlayer,
  }) : _airPlay = airPlayer ?? AirPlay.instance;

  static const MethodChannel _channel = MethodChannel('mirushin/tv');

  final Stream<List<CastDevice>> Function() find;
  final CastConnector connector;
  final AirPlay _airPlay;
  final Map<String, CastDevice> _found = <String, CastDevice>{};
  MediaRelay? _offer;

  static bool get _apple =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;

  @override
  bool get chromecast => true;
  @override
  bool get airPlay => _apple;

  @override
  Stream<List<TvDevice>> search() => find().map((List<CastDevice> devices) {
    final List<TvDevice> shown = <TvDevice>[];
    for (final CastDevice device in devices) {
      _found[device.id] = device;
      if (!device.hasVideo) continue;
      shown.add(
        TvDevice(
          id: device.id,
          name: device.name,
          model: device.model,
          kind: TvKind.chromecast,
        ),
      );
    }
    return shown;
  });

  @override
  Future<TvConnection> connect(TvDevice device) async {
    final CastDevice? cast = _found[device.id];
    if (cast == null) throw RemoteFailure.unreachable;
    return _CastConnection(
      device,
      await CastSession.start(cast, connect: connector),
    );
  }

  @override
  bool get airPlayOwnedBySystem => defaultTargetPlatform == TargetPlatform.iOS;

  @override
  Future<void> openAirPlayMenu(PlayerSource? source) async {
    if (airPlayOwnedBySystem || source == null) return _airPlay.pick(null);
    // A Mac only offers TVs to a player that has a video. This one stays
    // paused until the user has chosen, then the real one takes over.
    await _closeOffer();
    final address = await homeNetworkAddress();
    if (address == null) throw RemoteFailure.noNetwork;
    final MediaRelay relay = await MediaRelay.open(
      address: address,
      source: source,
    );
    _offer = relay;
    await _airPlay.pick(relay.media.url);
  }

  Future<void> _closeOffer() async {
    final MediaRelay? offer = _offer;
    _offer = null;
    await offer?.close();
  }

  @override
  Stream<TvConnection?> get airPlayRoute => _apple
      ? _airPlay.routes.map(
          (String? name) => name == null
              ? null
              : _AirPlayConnection(_airPlay, name, onClose: _closeOffer),
        )
      : const Stream<TvConnection?>.empty();

  @override
  Future<void> keepAlive(
    TvDevice? device, {
    String title = '',
    String text = '',
    String channel = '',
  }) async {
    if (!_apple && defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>(
        device == null ? 'release' : 'hold',
        <String, Object?>{
          'title': title,
          'text': text,
          'channel': channel,
          // AirPlay plays through this device and keeps it awake by itself.
          'awake':
              device?.kind == TvKind.chromecast ||
              defaultTargetPlatform == TargetPlatform.macOS,
        },
      );
    } on Object catch (error) {
      debugPrint('TV keep-alive failed: $error');
    }
  }
}

class _CastConnection implements TvConnection {
  _CastConnection(this.device, this._session) {
    target = CastTarget(
      _session,
      onOpened: () => _count(1),
      onClosed: () => _count(-1),
    );
  }

  @override
  TvDevice device;
  final CastSession _session;
  final ValueNotifier<bool> _busy = ValueNotifier<bool>(false);
  int _engines = 0;

  @override
  late final RemoteTarget target;

  void _count(int change) => _busy.value = (_engines += change) > 0;

  @override
  ValueListenable<bool> get busy => _busy;
  @override
  Future<void> get done => _session.done;
  @override
  bool get isEnded => _session.isEnded;
  @override
  Future<void> close() => _session.stop();
}

class _AirPlayConnection implements TvConnection {
  _AirPlayConnection(this._airPlay, String name, {required this.onClose})
    : device = TvDevice(
        id: 'airplay',
        name: name.isEmpty ? 'AirPlay' : name,
        kind: TvKind.airPlay,
      ) {
    target = AirPlayTarget(
      _airPlay,
      device.name,
      onOpened: () => _busy.value = true,
      onClosed: () => _busy.value = false,
    );
  }

  final AirPlay _airPlay;
  final Future<void> Function() onClose;
  @override
  TvDevice device;
  @override
  late final RemoteTarget target;
  final ValueNotifier<bool> _busy = ValueNotifier<bool>(false);
  final Completer<void> _done = Completer<void>();

  @override
  ValueListenable<bool> get busy => _busy;
  @override
  Future<void> get done => _done.future;
  @override
  bool get isEnded => _done.isCompleted;

  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
    await onClose();
    await _airPlay.leave();
  }
}
