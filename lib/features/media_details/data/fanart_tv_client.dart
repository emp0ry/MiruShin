import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../domain/fanart_gallery.dart';

class FanartTvClient {
  FanartTvClient({
    required String projectKey,
    String personalKey = '',
    Dio? dio,
  }) : _projectKey = projectKey.trim(),
       _personalKey = personalKey.trim(),
       _dio =
           dio ??
           Dio(
             BaseOptions(
               baseUrl: 'https://webservice.fanart.tv/v3.2',
               connectTimeout: const Duration(seconds: 10),
               receiveTimeout: const Duration(seconds: 15),
               headers: const <String, String>{'Accept': 'application/json'},
             ),
           );

  final String _projectKey;
  final String _personalKey;
  final Dio _dio;
  DateTime? _retryAfter;

  Future<FanartGallery> fetchGallery(FanartIdentity identity) async {
    if (_projectKey.isEmpty && _personalKey.isEmpty) {
      return FanartGallery.empty;
    }
    final DateTime? retryAfter = _retryAfter;
    if (retryAfter != null && retryAfter.isAfter(DateTime.now())) {
      throw FanartTvRateLimitedException(retryAfter);
    }

    final String path = switch (identity.kind) {
      FanartMediaKind.movie => '/movies/${identity.id}',
      FanartMediaKind.tv => '/tv/${identity.id}',
    };
    final List<String> responseKeys = switch (identity.kind) {
      FanartMediaKind.movie => const <String>[
        'movie4kbackground',
        'moviebackground',
      ],
      FanartMediaKind.tv => const <String>[
        'show4kbackground',
        'showbackground',
      ],
    };

    try {
      final Response<dynamic> response = await _getWithOptionalPersonalKey(
        path,
      );
      return FanartGallery.fromBackgrounds(
        _parseBackgrounds(response.data, responseKeys),
      );
    } on DioException catch (error) {
      final int? status = error.response?.statusCode;
      if (status == 404 || status == 401 || status == 403) {
        return FanartGallery.empty;
      }
      if (status == 429) {
        final DateTime retryAt = _retryAt(error.response);
        _retryAfter = retryAt;
        throw FanartTvRateLimitedException(retryAt);
      }
      rethrow;
    }
  }

  Future<Response<dynamic>> _getWithOptionalPersonalKey(String path) async {
    try {
      return await _get(path, personalKey: _personalKey);
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      if (_personalKey.isEmpty || (status != 401 && status != 403)) rethrow;
      // A stale optional personal key must not disable the project key.
      // Older builds accepted a project key in the same input.
      return _get(
        path,
        projectKey: _projectKey.isEmpty ? _personalKey : _projectKey,
        personalKey: '',
      );
    }
  }

  Future<Response<dynamic>> _get(
    String path, {
    String? projectKey,
    required String personalKey,
  }) {
    final project = projectKey ?? _projectKey;
    // Fanart.tv rejects the custom-header browser preflight. Its documented
    // query parameters work as a simple, direct HTTPS request.
    return _dio.get<dynamic>(
      path,
      queryParameters: kIsWeb
          ? {
              if (project.isNotEmpty) 'api_key': project,
              if (personalKey.isNotEmpty) 'client_key': personalKey,
            }
          : null,
      options: Options(
        followRedirects: false,
        headers: kIsWeb
            ? null
            : {
                if (project.isNotEmpty) 'api-key': project,
                if (personalKey.isNotEmpty) 'client-key': personalKey,
              },
      ),
    );
  }

  static List<FanartBackground> _parseBackgrounds(
    Object? response,
    Iterable<String> keys,
  ) {
    if (response is! Map) return const <FanartBackground>[];
    return keys
        .expand<Map>((String key) {
          final Object? raw = response[key];
          return raw is List ? raw.whereType<Map>() : const <Map>[];
        })
        .map(
          (Map<dynamic, dynamic> json) => FanartBackground.fromJson(
            json.map(
              (dynamic key, dynamic value) =>
                  MapEntry<String, dynamic>(key.toString(), value),
            ),
          ),
        )
        .toList(growable: false);
  }

  static DateTime _retryAt(Response<dynamic>? response) {
    final String? raw = response?.headers.value('retry-after')?.trim();
    final int? seconds = int.tryParse(raw ?? '');
    if (seconds != null && seconds > 0) {
      return DateTime.now().add(Duration(seconds: seconds));
    }
    final DateTime? date = raw == null ? null : DateTime.tryParse(raw);
    if (date != null && date.isAfter(DateTime.now())) return date;
    return DateTime.now().add(const Duration(minutes: 5));
  }
}

class FanartTvRateLimitedException implements Exception {
  const FanartTvRateLimitedException(this.retryAfter);

  final DateTime retryAfter;
}
