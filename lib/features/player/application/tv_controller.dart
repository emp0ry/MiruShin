import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/platform/tv_platform.dart';
import '../../settings/application/settings_state.dart';
import '../data/tv/tv_backend.dart';
import '../domain/remote_playback.dart';
import '../domain/tv_device.dart';
import '../engine/remote_player_engine.dart';
import 'playback_controller.dart';

@immutable
class TvState {
  const TvState({
    this.devices = const <TvDevice>[],
    this.searching = false,
    this.device,
    this.connected = false,
    this.failure,
  });

  final List<TvDevice> devices;

  /// The first seconds of a search. Devices may still be added later.
  final bool searching;

  /// The TV in use, or on its way.
  final TvDevice? device;
  final bool connected;

  /// Why the last TV did not work out.
  final RemoteFailure? failure;

  bool get connecting => device != null && !connected;

  TvState copyWith({List<TvDevice>? devices, bool? searching}) => TvState(
    devices: devices ?? this.devices,
    searching: searching ?? this.searching,
    device: device,
    connected: connected,
    failure: failure,
  );
}

final tvBackendProvider = Provider<TvBackend>((_) => createTvBackend());

final tvControllerProvider = NotifierProvider<TvController, TvState>(
  TvController.new,
);

/// Finds TVs and keeps the one the user has chosen.
class TvController extends Notifier<TvState> {
  static const Duration _searchTime = Duration(seconds: 6);
  // Long enough for the next episode to open on the same TV.
  static const Duration _idleTime = Duration(seconds: 60);
  static const Duration _choiceTime = Duration(minutes: 2);

  StreamSubscription<List<TvDevice>>? _search;
  Timer? _searchTimer;
  Timer? _idle;
  TvConnection? _connection;
  int _attempt = 0;
  DateTime? _menuOpened;

  TvBackend get _backend => ref.read(tvBackendProvider);
  PlaybackController get _playback =>
      ref.read(playbackControllerProvider.notifier);

  bool get isSupported =>
      !ref.read(isAndroidTvProvider) &&
      (_backend.chromecast || _backend.airPlay);
  bool get hasChromecast => _backend.chromecast;
  bool get hasAirPlay => _backend.airPlay;

  /// iOS alone decides when AirPlay ends, so its menu has to open for that.
  bool get leavesInMenu =>
      state.device?.kind == TvKind.airPlay && _backend.airPlayOwnedBySystem;

  @override
  TvState build() {
    _playback.setTvFailureHandler(_failed);
    final StreamSubscription<TvConnection?>? routes = _backend.airPlay
        ? _backend.airPlayRoute.listen(_routed, onError: (Object _) {})
        : null;
    final TvBackend backend = _backend;
    ref.onDispose(() {
      unawaited(routes?.cancel());
      stopSearch();
      _idle?.cancel();
      final TvConnection? connection = _connection;
      _connection = null;
      connection?.busy.removeListener(_busyChanged);
      unawaited(connection?.close());
      unawaited(backend.keepAlive(null));
    });
    return const TvState();
  }

  TvState _current([RemoteFailure? failure]) => TvState(
    devices: state.devices,
    searching: state.searching,
    device: _connection?.device,
    connected: _connection != null,
    failure: failure,
  );

  void search() {
    if (_search != null || !_backend.chromecast) return;
    state = state.copyWith(searching: true);
    _search = _backend.search().listen(
      (List<TvDevice> found) =>
          state = state.copyWith(devices: _keepOrder(state.devices, found)),
      onError: (Object error) => debugPrint('TV search failed: $error'),
    );
    _searchTimer = Timer(
      _searchTime,
      () => state = state.copyWith(searching: false),
    );
  }

  /// New devices go to the end, so that nothing moves under a finger.
  static List<TvDevice> _keepOrder(List<TvDevice> shown, List<TvDevice> found) {
    final Map<String, TvDevice> left = <String, TvDevice>{
      for (final TvDevice device in found) device.id: device,
    };
    return <TvDevice>[
      for (final TvDevice device in shown) ?left.remove(device.id),
      ...left.values,
    ];
  }

  void stopSearch() {
    _searchTimer?.cancel();
    unawaited(_search?.cancel());
    _search = null;
  }

  Future<void> connect(TvDevice device) async {
    if (state.device == device) return;
    final int attempt = ++_attempt;
    state = TvState(
      devices: state.devices,
      searching: state.searching,
      device: device,
    );
    final TvConnection connection;
    try {
      connection = await _backend.connect(device);
    } on Object catch (error) {
      debugPrint('TV connection failed: $error');
      if (attempt != _attempt || !ref.mounted) return;
      state = _current(
        error is RemoteFailure ? error : RemoteFailure.unreachable,
      );
      return;
    }
    if (attempt != _attempt || !ref.mounted) return connection.close();
    await _use(connection);
  }

  /// Opens the menu of the system with AirPlay devices.
  Future<void> openAirPlayMenu() async {
    _attempt++;
    _menuOpened = DateTime.now();
    state = _current();
    try {
      await _backend.openAirPlayMenu(
        _connection == null ? _playback.currentSource : null,
      );
    } on Object catch (error) {
      debugPrint('AirPlay menu failed: $error');
      if (!ref.mounted) return;
      state = _current(error is RemoteFailure ? error : RemoteFailure.source);
    }
  }

  void _routed(TvConnection? next) {
    // The sound of the whole device can move from the menus of the system at
    // any time. Only a choice made in the player sends the video.
    final DateTime? opened = _menuOpened;
    final bool chosen =
        opened != null && DateTime.now().difference(opened) < _choiceTime;
    final bool here = _connection?.device.kind == TvKind.airPlay;
    if (next == null) {
      // Without a choice the TV was lost, and nobody expects a phone to go on
      // aloud by itself.
      if (here) unawaited(disconnect(resume: chosen));
      return;
    }
    if (here) {
      if (next.device != _connection!.device) {
        _connection!.device = next.device;
        state = _current();
      }
      return;
    }
    if (!chosen) return;
    _menuOpened = null;
    _attempt++;
    unawaited(_use(next));
  }

  Future<void> _use(TvConnection next) async {
    final TvConnection? old = _release();
    _connection = next;
    state = _current();
    next.busy.addListener(_busyChanged);
    unawaited(next.done.then((_) => _ended(next)));
    await _playback.playOn(next.target);
    await old?.close();
    if (identical(_connection, next)) _busyChanged();
  }

  /// Goes on with the video on this device.
  Future<void> disconnect({bool resume = true}) async {
    _attempt++;
    final TvConnection? old = _release();
    state = _current();
    if (old == null) return;
    await _playback.playOn(null, resume: resume);
    await old.close();
  }

  TvConnection? _release() {
    _idle?.cancel();
    final TvConnection? old = _connection;
    if (old == null) return null;
    _connection = null;
    old.busy.removeListener(_busyChanged);
    unawaited(_backend.keepAlive(null));
    return old;
  }

  /// The player has already gone back to this device.
  void _failed(RemoteTarget target, RemoteFailure failure) {
    if (!identical(_connection?.target, target)) return;
    unawaited(_release()?.close());
    state = _current(failure);
  }

  /// The TV left while nothing was playing on it.
  void _ended(TvConnection connection) {
    if (!identical(_connection, connection) || connection.busy.value) return;
    unawaited(disconnect(resume: false));
  }

  void _busyChanged() {
    final TvConnection? connection = _connection;
    if (connection == null) return;
    _idle?.cancel();
    if (connection.busy.value) {
      unawaited(_keepAlive(connection));
      return;
    }
    if (connection.isEnded) return _ended(connection);
    if (connection.device.kind == TvKind.airPlay &&
        _backend.airPlayOwnedBySystem) {
      return;
    }
    _idle = Timer(_idleTime, () => unawaited(disconnect()));
  }

  Future<void> _keepAlive(TvConnection connection) async {
    final AppLocalizations l10n = await AppLocalizations.load(
      ref.read(settingsProvider).appLocale ??
          PlatformDispatcher.instance.locale,
    );
    if (!ref.mounted || !identical(_connection, connection)) return;
    await _backend.keepAlive(
      connection.device,
      title: ref.read(playbackControllerProvider).item?.title ?? '',
      text: l10n.tf('Playing on {device}', <String, Object>{
        'device': connection.device.name,
      }),
      channel: l10n.t('Playing on a TV'),
    );
  }

  void clearFailure() {
    if (state.failure != null) state = _current();
  }
}
