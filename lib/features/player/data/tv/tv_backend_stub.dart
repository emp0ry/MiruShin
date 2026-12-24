import '../../domain/remote_playback.dart';
import '../../domain/tv_device.dart';
import '../../engine/player_engine.dart';
import 'tv_backend.dart';

TvBackend createTvBackend() => const _NoTvBackend();

/// Browsers bring their own way to reach a TV.
class _NoTvBackend implements TvBackend {
  const _NoTvBackend();

  @override
  bool get chromecast => false;
  @override
  bool get airPlay => false;
  @override
  Stream<List<TvDevice>> search() => const Stream<List<TvDevice>>.empty();
  @override
  Future<TvConnection> connect(TvDevice device) =>
      throw RemoteFailure.unreachable;
  @override
  bool get airPlayOwnedBySystem => false;
  @override
  Future<void> openAirPlayMenu(PlayerSource? source) async {}
  @override
  Stream<TvConnection?> get airPlayRoute => const Stream<TvConnection?>.empty();
  @override
  Future<void> keepAlive(
    TvDevice? device, {
    String title = '',
    String text = '',
    String channel = '',
  }) async {}
}
