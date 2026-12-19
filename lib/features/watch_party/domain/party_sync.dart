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
  Duration? _lastMovement;
  Duration? _silentSince;
  bool _silentStall = false;
  bool _awaitingData = false;

  bool advancing(Duration now) =>
      _lastMovement != null &&
      now - _lastMovement! < const Duration(milliseconds: 1500);
  bool get needsProbe => _silentSince != null || stalled;
  bool stalled = false;
  void reset() {
    _since = null;
    _lastPosition = null;
    _lastMovement = null;
    _silentSince = null;
    _silentStall = false;
    _awaitingData = false;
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
    PausedMediaReadiness? pausedReadiness,
  }) {
    final previous = _lastPosition;
    final moved =
        engine != null &&
        previous != null &&
        engine.position > previous &&
        !seeking;
    _lastPosition = engine?.position;
    if (moved && engine.isPlaying) _lastMovement = now;
    final silent =
        playing &&
        !pending &&
        !seeking &&
        !moved &&
        engine != null &&
        engine.isInitialized &&
        !engine.isCompleted &&
        !engine.isBuffering;
    if (silent) {
      _silentSince ??= now;
    } else {
      _silentSince = null;
    }
    final buffered =
        engine != null &&
        engine.buffered.any(
          (r) =>
              r.start <= engine.position &&
              (r.end >= engine.position + const Duration(milliseconds: 500) ||
                  (engine.duration > Duration.zero &&
                      r.end >= engine.duration)),
        );
    // Chromium can keep the plugin's buffering flag until play() even after
    // canplay. WebKit can keep the pre-seek ranges until playback resumes.
    final playable = switch (pausedReadiness) {
      PausedMediaReadiness.waiting => false,
      PausedMediaReadiness.canPlay => buffered,
      PausedMediaReadiness.canPlayThrough => true,
      null => buffered && !engine.isBuffering,
    };
    final ready =
        engine != null &&
        engine.isInitialized &&
        !engine.hasError &&
        (playable ||
            (!engine.isBuffering && (engine.isPlaying || engine.isCompleted)));
    // A full buffer alone is no evidence of recovery from a frozen clock.
    if (stalled && !buffered) _awaitingData = true;
    if (stalled &&
        !pending &&
        ready &&
        (!_silentStall ||
            // Pausing can publish an older timestamp or the last decoded
            // frame. Neither proves that the playhead has started again.
            (moved && playing && engine.isPlaying) ||
            engine.isCompleted ||
            (_awaitingData && playable))) {
      reset();
    }
    if (!stalled &&
        _silentSince != null &&
        now - _silentSince! >= const Duration(seconds: 3)) {
      _silentStall = stalled = true;
      _awaitingData = !buffered;
    }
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

/// Some engines have to stop and refill their render pipelines to change
/// speed. On those engines only seek for sustained drift in one direction.
/// Repeated local ticks extrapolating one host message are not confirmation.
class PartyDriftMonitor {
  static const maxAnchorAge = Duration(seconds: 15);
  static const _seekThreshold = Duration(milliseconds: 1500);
  static const _confirmationTime = Duration(seconds: 1);

  ({Duration since, int sentAt, bool negative})? _candidate;

  void reset() => _candidate = null;

  PartyCorrection sample(
    Duration delta, {
    required Duration now,
    required int sentAt,
    required bool supportsSeamlessRateChanges,
  }) {
    if (supportsSeamlessRateChanges &&
        delta.abs() <= const Duration(seconds: 3)) {
      reset();
      return partyCorrection(delta);
    }
    if (delta.abs() < _seekThreshold) {
      reset();
      return PartyCorrection.none;
    }
    final first = _candidate;
    if (first == null ||
        first.negative != delta.isNegative ||
        now - first.since > maxAnchorAge) {
      _candidate = (since: now, sentAt: sentAt, negative: delta.isNegative);
      return PartyCorrection.none;
    }
    if (sentAt <= first.sentAt || now - first.since < _confirmationTime) {
      return PartyCorrection.none;
    }
    reset();
    return PartyCorrection.seek;
  }
}

/// An ordered host stream is per room. Private snapshot replies repeat the
/// current broadcast number so that they don't create gaps for other guests.
class PartyMessageOrder {
  final _last = <String, ({String epoch, int sequence})>{};
  void clear() => _last.clear();
  void retain(Set<String> ids) => _last.removeWhere((k, _) => !ids.contains(k));

  bool accept(
    String peer,
    String? epoch,
    int? sequence, {
    bool refresh = false,
  }) {
    final last = _last[peer];
    if (epoch == null || sequence == null) {
      return last == null && epoch == null && sequence == null;
    }
    if (sequence < 0 || epoch.length < 16 || epoch.length > 64) return false;
    if (last != null) {
      if (last.epoch != epoch) return false;
      if (sequence < last.sequence || (!refresh && sequence == last.sequence)) {
        return false;
      }
    }
    _last[peer] = (epoch: epoch, sequence: sequence);
    return true;
  }

  bool gap(String peer, int? sequence) {
    final last = _last[peer];
    return last != null && sequence != null && sequence > last.sequence + 1;
  }
}

/// A fresh timestamp can describe a frozen decoder. Compare actual media
/// distance with time on the sender clock, without comparing device clocks.
class PartyProgress {
  ({int at, Duration position, double speed})? _last;
  bool get hasSample => _last != null;
  void reset() => _last = null;
  bool observe(int at, Duration position, double speed) {
    final previous = _last;
    _last = (at: at, position: position, speed: speed);
    if (previous == null || previous.speed != speed) return true;
    final elapsed = at - previous.at;
    final distance = (position - previous.position).inMilliseconds;
    final expected = elapsed * speed;
    return elapsed > 0 &&
        elapsed <= PartyDriftMonitor.maxAnchorAge.inMilliseconds &&
        distance > 0 &&
        distance >= expected * .5 &&
        distance <= expected * 1.5 + 500;
  }
}
