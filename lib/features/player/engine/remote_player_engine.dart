import '../domain/remote_playback.dart';
import 'player_engine.dart';

/// Plays on a TV. This device only controls it.
abstract class RemotePlayerEngine extends PlayerEngine {
  /// The TV as its owner named it.
  String get deviceName;

  /// Why playback ended, once the state reports an error.
  RemoteFailure? get failure;

  /// Whether this device can set the volume of the TV.
  bool get hasVolume => true;

  /// The volume to go back to after the sound was off.
  double get audibleVolume;

  /// Shows these subtitles on the TV, or none.
  Future<void> showSubtitles(RemoteSubtitles? subtitles);

  // The TV starts at the right place and speed by itself.
  @override
  bool get managesInitialPosition => true;
  @override
  bool get managesStartupPlaybackSpeed => true;
  @override
  bool get supportsSeamlessRateChanges => false;
  @override
  double get maxPlaybackSpeed => 2;
}

/// A TV that is connected and ready to take videos.
abstract interface class RemoteTarget {
  String get name;
  RemotePlayerEngine createEngine(RemoteMediaDetails details);
}
