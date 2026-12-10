import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../../core/network/auth_worker_proof.dart';

class BrowserOAuthHandoff {
  BrowserOAuthHandoff({
    required Uri authorizeUrl,
    required Uri tokenUrl,
    Map<String, String> tokenFields = const {},
    String statePrefix = '',
    Dio? dio,
  }) : _dio =
           dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 8))),
       _authorizeUrl = authorizeUrl,
       _tokenUrl = tokenUrl,
       _tokenFields = Map.unmodifiable(tokenFields),
       _state = statePrefix + _randomUrlValue(),
       _verifier = _randomUrlValue();

  final Uri _authorizeUrl;
  final Uri _tokenUrl;
  final Map<String, String> _tokenFields;
  static const Duration _sessionLifetime = Duration(minutes: 5);
  final Dio _dio;
  final String _state;
  final String _verifier;

  Uri get authorizeUri {
    final challenge = _encode(sha256.convert(utf8.encode(_verifier)).bytes);
    return _authorizeUrl.replace(
      queryParameters: {
        'state': _state,
        'challenge': challenge,
        ...AuthWorkerProof.queryParameters(),
      },
    );
  }

  Future<bool> checkAvailability(CancelToken cancelToken) async {
    try {
      final response = await _dio.postUri<dynamic>(
        _tokenUrl,
        data: const {'action': 'availability'},
        options: Options(
          headers: AuthWorkerProof.headers(),
          sendTimeout: const Duration(seconds: 4),
          receiveTimeout: const Duration(seconds: 4),
        ),
        cancelToken: cancelToken,
      );
      return response.statusCode == 204;
    } on DioException {
      return false;
    }
  }

  Future<Map<String, dynamic>> waitForToken(
    CancelToken cancelToken, {
    Future<void> Function(Duration) delay = Future<void>.delayed,
  }) async {
    final DateTime deadline = DateTime.now().add(_sessionLifetime);
    while (DateTime.now().isBefore(deadline)) {
      await Future.any([
        delay(const Duration(seconds: 2)),
        cancelToken.whenCancel.then((error) => throw error),
      ]);
      final response = await _dio.postUri<dynamic>(
        _tokenUrl,
        data: {..._tokenFields, 'state': _state, 'verifier': _verifier},
        options: Options(
          headers: AuthWorkerProof.headers(),
          sendTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 15),
          validateStatus: (status) => status != null,
        ),
        cancelToken: cancelToken,
      );
      final data = response.data is Map<String, dynamic>
          ? response.data as Map<String, dynamic>
          : null;
      if (response.statusCode == 428 &&
          data?['error'] == 'authorization_pending') {
        continue;
      }
      if (response.statusCode == 200 && data != null) return data;
      throw BrowserOAuthHandoffException(
        unavailable:
            response.statusCode == 404 ||
            response.statusCode == 503 ||
            (response.statusCode == 403 && data == null),
        expired: response.statusCode == 410,
        denied: data?['error'] == 'access_denied',
      );
    }
    throw const BrowserOAuthHandoffException(expired: true);
  }

  static String _randomUrlValue() {
    final random = Random.secure();
    return _encode(List.generate(32, (_) => random.nextInt(256)));
  }

  static String _encode(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
}

class BrowserOAuthHandoffException implements Exception {
  const BrowserOAuthHandoffException({
    this.unavailable = false,
    this.expired = false,
    this.denied = false,
  });

  final bool unavailable;
  final bool expired;
  final bool denied;
}
