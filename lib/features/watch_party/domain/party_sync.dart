import '../../player/engine/player_engine.dart';

/// One host-owned wait per active stall. A manual bypass lasts until that
/// participant reports ready, so duplicate snapshots cannot re-pause playback.
class PartyWaitGroup {
  final _stalled = <String>{};
  final _bypassed = <String>{};
  bool get waiting => _stalled.difference(_bypassed).isNotEmpty;

  void report(String id, bool stalled) {
    if (stalled) {
      _stalled.add(id);
    } else {
      _stalled.remove(id);
      _bypassed.remove(id);
    }
  }

  void retain(Set<String> connected) {
    _stalled.retainAll(connected);
    _bypassed.retainAll(connected);
  }

  void bypass() => _bypassed.addAll(_stalled);
  void clear() => retain({});
}

class PartyBufferMonitor {
  Duration? _since;
  Duration? _lastPosition;
  bool stalled = false;
  void reset() {
    _since = null;
    _lastPosition = null;
    stalled = false;
  }

  /// Pausing HTML video can clear isBuffering before more bytes arrive.
  /// Wait for actual data at the playhead, not just the pause event.
  bool sample(
    Duration now,
    PlayerEngineState? engine, {
    required bool pending,
    required bool playing,
    required bool seeking,
  }) {
    final moved =
        engine != null &&
        _lastPosition != null &&
        engine.position != _lastPosition;
    _lastPosition = engine?.position;
    final ready =
        engine != null &&
        engine.isInitialized &&
        !engine.hasError &&
        !engine.isBuffering &&
        (engine.isPlaying ||
            engine.isCompleted ||
            engine.buffered.any(
              (r) =>
                  r.start <= engine.position &&
                  (r.end >=
                          engine.position + const Duration(milliseconds: 500) ||
                      (engine.duration > Duration.zero &&
                          r.end >= engine.duration)),
            ));
    if (stalled && !pending && ready) reset();
    if (stalled) return true;
    final blocked =
        pending ||
        (playing &&
            !seeking &&
            !moved &&
            engine?.isBuffering == true &&
            engine?.isCompleted != true);
    if (!blocked) {
      _since = null;
      return false;
    }
    _since ??= now;
    stalled = now - _since! >= const Duration(milliseconds: 1500);
    return stalled;
  }
}

enum PartyCorrection { none, faster, slower, seek }

PartyCorrection partyCorrection(Duration delta) {
  if (delta.abs() > const Duration(seconds: 3)) return PartyCorrection.seek;
  if (delta.abs() < const Duration(seconds: 1)) return PartyCorrection.none;
  return delta.isNegative ? PartyCorrection.slower : PartyCorrection.faster;
}
