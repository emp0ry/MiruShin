class VideoSegment {
  const VideoSegment(this.type, this.start, this.end);

  final String type;
  final Duration start;
  final Duration end;

  static VideoSegment? fromJson(Map<String, Object?> value) {
    final Object? type = value['type'];
    final Object? start = value['startMs'];
    final Object? end = value['endMs'];
    if (type is! String ||
        !RegExp(r'^[a-z][a-z0-9_-]{0,39}$').hasMatch(type) ||
        start is! int ||
        end is! int ||
        start < 0 ||
        end <= start ||
        end > const Duration(hours: 48).inMilliseconds) {
      return null;
    }
    return VideoSegment(
      type,
      Duration(milliseconds: start),
      Duration(milliseconds: end),
    );
  }

  Map<String, Object> toJson() => {
    'type': type,
    'startMs': start.inMilliseconds,
    'endMs': end.inMilliseconds,
  };

  @override
  bool operator ==(Object other) =>
      other is VideoSegment &&
      type == other.type &&
      start == other.start &&
      end == other.end;

  @override
  int get hashCode => Object.hash(type, start, end);
}

class StreamTiming {
  const StreamTiming({
    required this.videoId,
    required this.mediaType,
    required this.releaseId,
    this.duration,
    this.segments = const [],
  });

  final String videoId;
  final String mediaType;
  final String releaseId;
  final Duration? duration;
  final List<VideoSegment> segments;
}

class SegmentResolver {
  const SegmentResolver();

  List<VideoSegment> resolve({
    required Duration duration,
    required Iterable<Iterable<VideoSegment>> sources,
  }) {
    if (duration <= Duration.zero) return const [];
    final Map<String, VideoSegment> selected = {};
    for (final Iterable<VideoSegment> source in sources) {
      final Map<String, Set<VideoSegment>> groups = {};
      for (final VideoSegment segment in source) {
        if (segment.start < Duration.zero ||
            segment.end > duration ||
            segment.end <= segment.start) {
          continue;
        }
        (groups[segment.type] ??= {}).add(segment);
      }
      // Conflicting entries of the same type from one source are ambiguous.
      for (final MapEntry<String, Set<VideoSegment>> group in groups.entries) {
        if (selected.containsKey(group.key) || group.value.length != 1) {
          continue;
        }
        final VideoSegment candidate = group.value.single;
        if (selected.values.any(
          (entry) => candidate.start < entry.end && candidate.end > entry.start,
        )) {
          continue;
        }
        selected[group.key] = candidate;
      }
    }
    return selected.values.toList()..sort((a, b) => a.start.compareTo(b.start));
  }

  bool sameDuration(Duration reported, Duration measured) =>
      reported > Duration.zero &&
      measured > Duration.zero &&
      (reported - measured).abs() <= const Duration(seconds: 2);
}
