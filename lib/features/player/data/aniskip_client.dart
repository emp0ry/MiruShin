import 'package:dio/dio.dart';

import '../domain/player_models.dart';
import '../domain/video_segments.dart';

class AniSkipClient {
  AniSkipClient({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: 'https://api.aniskip.com',
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 15),
              headers: const <String, String>{'Accept': 'application/json'},
            ),
          );

  final Dio _dio;
  final Map<String, _CacheEntry> _cache = <String, _CacheEntry>{};

  static const Duration _cacheTtl = Duration(hours: 2);
  static const int _maxCacheSize = 600;

  Future<SkipMarkers> getSkipMarkers({
    required int malId,
    required int episode,
    required Duration episodeLength,
  }) async {
    if (malId <= 0 || episode <= 0 || episodeLength <= Duration.zero) {
      return const SkipMarkers();
    }
    final String measured = (episodeLength.inMilliseconds / 1000)
        .toStringAsFixed(3);
    final String key = '$malId/$episode/$measured';
    final SkipMarkers? cached = _fromCache(key);
    if (cached != null) return cached;

    try {
      final Response<dynamic> response = await _dio.get<dynamic>(
        '/v2/skip-times/$malId/$episode'
        '?types=op&types=ed&types=mixed-op&types=mixed-ed&episodeLength=$measured',
      );
      final SkipMarkers markers = _parseMarkers(response.data, episodeLength);
      _toCache(key, markers);
      return markers;
    } on DioException {
      return const SkipMarkers();
    }
  }

  SkipMarkers _parseMarkers(Object? data, Duration measured) {
    final Map<String, dynamic> root = _asMap(data);
    final Object? results = root['results'];
    if (results is! List<dynamic>) return const SkipMarkers();
    const SegmentResolver resolver = SegmentResolver();
    final List<VideoSegment> candidates = [];
    for (final Object? item in results) {
      final Map<String, dynamic> json = _asMap(item);
      final Duration? duration = _seconds(json['episodeLength']);
      if (duration == null || !resolver.sameDuration(duration, measured)) {
        continue;
      }
      final String? type = switch (json['skipType']) {
        'op' || 'mixed-op' => 'opening',
        'ed' || 'mixed-ed' => 'ending',
        _ => null,
      };
      final Map<String, dynamic> interval = _asMap(json['interval']);
      final Duration? start = _seconds(interval['startTime']);
      final Duration? end = _seconds(interval['endTime']);
      if (start != null && end != null && type != null) {
        candidates.add(VideoSegment(type, start, end));
      }
    }
    return SkipMarkers.fromSegments(
      resolver.resolve(duration: measured, sources: [candidates]),
    );
  }

  SkipMarkers? _fromCache(String key) {
    final _CacheEntry? entry = _cache[key];
    if (entry == null) return null;
    if (entry.expiry.isBefore(DateTime.now())) {
      _cache.remove(key);
      return null;
    }
    return entry.markers;
  }

  void _toCache(String key, SkipMarkers markers) {
    if (_cache.length >= _maxCacheSize) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = _CacheEntry(
      markers: markers,
      expiry: DateTime.now().add(_cacheTtl),
    );
  }

  Map<String, dynamic> _asMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      return value.map(
        (Object? key, Object? mapValue) =>
            MapEntry<String, dynamic>(key.toString(), mapValue),
      );
    }
    return const <String, dynamic>{};
  }

  Duration? _seconds(Object? value) {
    final double? seconds = value is num
        ? value.toDouble()
        : double.tryParse('$value');
    if (seconds == null ||
        !seconds.isFinite ||
        seconds < 0 ||
        seconds > 172800) {
      return null;
    }
    return Duration(milliseconds: (seconds * 1000).round());
  }
}

class _CacheEntry {
  const _CacheEntry({required this.markers, required this.expiry});

  final SkipMarkers markers;
  final DateTime expiry;
}
