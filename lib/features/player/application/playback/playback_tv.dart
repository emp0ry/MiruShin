part of '../playback_controller.dart';

/// Sends the current video to a TV and brings it back.
extension _TvPlayback on PlaybackController {
  /// Opens the current video again, on [_tv] or on this device.
  Future<void> _moveTo(
    RemoteTarget? target, {
    required Duration position,
    required bool autoplay,
  }) async {
    _tv = target;
    final MediaPlaybackItem? item = _state.item;
    final MediaServer? server = _state.server;
    final StreamQuality? quality = _state.quality;
    if (item == null || server == null || quality == null) return;
    await _open(
      item: item,
      server: server,
      quality: quality,
      position: position,
      autoplay: autoplay,
      voiceover: _state.voiceover,
      subtitle: _state.subtitle,
      preserveAspectRatio: _state.engine?.state.value.aspectRatio,
    );
  }

  /// Goes on here after the TV has failed.
  void _leaveTv(
    RemoteTarget target,
    Object error, {
    required Duration position,
    required bool autoplay,
  }) {
    final RemoteFailure failure = error is RemoteFailure
        ? error
        : RemoteFailure.source;
    debugPrint('TV playback failed: ${failure.name} ($error)');
    _tvFailed?.call(target, failure);
    unawaited(
      _moveTo(
        null,
        position: position,
        // Nobody expects a phone to start talking when the TV goes off.
        autoplay: autoplay && failure != RemoteFailure.lost,
      ),
    );
  }

  /// The TV has a remote of its own. Its pause and play count like ours.
  void _followTv(RemotePlayerEngine engine, int generation) {
    bool playing = engine.state.value.isPlaying;
    engine.addListener(() {
      final PlayerEngineState value = engine.state.value;
      if (value.isPlaying == playing) return;
      playing = value.isPlaying;
      if (!_ref.mounted ||
          generation != _playbackGeneration ||
          !identical(_state.engine, engine) ||
          value.isCompleted ||
          value.hasError ||
          _playPauseOperationActive ||
          _state.resumeStabilizing ||
          _state.desiredPlaying == playing) {
        return;
      }
      _state = _state.copyWith(desiredPlaying: playing);
      _updateMediaSession();
      _broadcastPlayState();
    });
  }

  RemoteMediaDetails _tvDetails(MediaPlaybackItem item, MediaServer server) {
    final PlayerSettings settings =
        _ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    return RemoteMediaDetails(
      title: _nowPlayingTitle(item),
      subtitle: item.subtitle,
      artworkUrl: item.posterUrl,
      subtitles: server.subtitles,
      style: RemoteSubtitleStyle(
        textColor: settings.subtitleTextColor,
        backgroundOpacity: settings.subtitleBackgroundOpacity,
        scale: (settings.subtitleFontSize / 22).clamp(.6, 2),
      ),
    );
  }

  /// The TV draws the subtitles itself.
  void _showTvSubtitles([PlayerEngine? on]) {
    final PlayerEngine? engine = on ?? _state.engine;
    if (engine is! RemotePlayerEngine) return;
    final PlayerSettings settings =
        _ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    final SubtitleTrack? track = _state.subtitle;
    unawaited(
      _ignorePlaybackTeardownErrors(
        engine.showSubtitles(
          track == null || !settings.subtitlesEnabled
              ? null
              : RemoteSubtitles(
                  track: track,
                  cues: _state.subtitleCues,
                  delay: settings.subtitleDelay,
                ),
        ),
      ),
    );
  }
}
