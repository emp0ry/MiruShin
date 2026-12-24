import 'player_models.dart';

/// Why a video does not play on the TV. [message] is a localization key.
enum RemoteFailure implements Exception {
  /// The device does not answer.
  unreachable('The TV does not answer. Check that it is on and try again.'),

  /// The device refused to open its player.
  refused('The TV could not open the player. Try again.'),

  /// The device never asked this app for the video.
  blocked(
    'The TV cannot reach this device. Check that both are on the same Wi-Fi and that a firewall or VPN does not block MiruShin.',
  ),

  /// The device got the video and could not play it.
  format('The TV cannot play this video. Choose another quality or stream.'),

  /// The site of the video did not give it out.
  source('The stream does not answer. Choose another quality or stream.'),

  /// Playback has started and the device went away.
  lost('The TV has disconnected.'),

  /// A speaker was chosen, or the device only takes sound.
  noVideo('This device can only play sound.'),

  /// There is no home network to share the video on.
  noNetwork('Connect to the same Wi-Fi network as the TV.');

  const RemoteFailure(this.message);

  final String message;

  @override
  String toString() => 'Remote playback failed: $name';
}

/// What the TV shows beside the video.
class RemoteMediaDetails {
  const RemoteMediaDetails({
    this.title = '',
    this.subtitle = '',
    this.artworkUrl = '',
    this.subtitles = const <SubtitleTrack>[],
    this.style = const RemoteSubtitleStyle(),
  });

  final String title;
  final String subtitle;
  final String artworkUrl;

  /// Everything the user can switch to without loading the video again.
  final List<SubtitleTrack> subtitles;
  final RemoteSubtitleStyle style;
}

class RemoteSubtitleStyle {
  const RemoteSubtitleStyle({
    this.textColor = 0xffffffff,
    this.backgroundOpacity = 0,
    this.scale = 1,
  });

  final int textColor;
  final double backgroundOpacity;
  final double scale;
}

/// The subtitles on screen now, already read and ready to be shown.
class RemoteSubtitles {
  const RemoteSubtitles({
    required this.track,
    required this.cues,
    this.delay = Duration.zero,
  });

  final SubtitleTrack track;
  final List<SubtitleCue> cues;
  final Duration delay;

  bool sameTrack(SubtitleTrack other) =>
      track.id == other.id && track.url == other.url;
}

/// Cues as WebVTT, the only subtitle format TVs accept beside a video.
///
/// [mpegTs] is the timestamp of the first frame when the subtitles are part of
/// an HLS presentation made of MPEG-TS segments.
String webVttFromCues(
  Iterable<SubtitleCue> cues, {
  Duration delay = Duration.zero,
  int? mpegTs,
}) {
  final StringBuffer out = StringBuffer('WEBVTT\n');
  if (mpegTs != null) {
    out.writeln('X-TIMESTAMP-MAP=MPEGTS:$mpegTs,LOCAL:00:00:00.000');
  }
  out.writeln();
  for (final SubtitleCue cue in cues) {
    final Duration start = cue.start - delay;
    final Duration end = cue.end - delay;
    if (end <= Duration.zero || end <= start) continue;
    final String text = cue.text
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .split('\n')
        .where((String line) => line.trim().isNotEmpty)
        .join('\n');
    if (text.isEmpty) continue;
    out
      ..writeln(
        '${_vttTime(start < Duration.zero ? Duration.zero : start)}'
        ' --> ${_vttTime(end)}',
      )
      ..writeln(text)
      ..writeln();
  }
  return out.toString();
}

String _vttTime(Duration value) {
  String pad(int number, int width) => number.toString().padLeft(width, '0');
  return '${pad(value.inHours, 2)}:${pad(value.inMinutes % 60, 2)}:'
      '${pad(value.inSeconds % 60, 2)}.${pad(value.inMilliseconds % 1000, 3)}';
}
