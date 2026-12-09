import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/network/auth_worker_proof.dart';
import '../../../shared/models/anilist_models.dart';
import 'anilist_oauth_listener.dart';

class AniListOAuthService {
  const AniListOAuthService();

  Uri buildImplicitAuthUri({required String clientId}) {
    return Uri.https('anilist.co', '/api/v2/oauth/authorize', <String, String>{
      'client_id': clientId.trim(),
      'response_type': 'token',
    });
  }

  Future<AniListOAuthResult?> loginWithDesktopBrowser({
    required String clientId,
    required int port,
  }) async {
    final AniListOAuthListener listener = await startAniListOAuthListener(
      port: port,
    );
    try {
      final Uri uri = buildImplicitAuthUri(clientId: clientId);
      final bool launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        await listener.cancel();
        return null;
      }
      return await listener.wait();
    } catch (_) {
      await listener.cancel();
      rethrow;
    } finally {
      await listener.cancel();
    }
  }
}

class AniListBrowserLogin {
  AniListBrowserLogin({Dio? dio})
    : _dio =
          dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 8))),
      _state = _randomUrlValue(),
      _verifier = _randomUrlValue();

  static final Uri _worker = Uri.https('auth.emp0ry.com', '/anilist/');
  static const Duration _sessionLifetime = Duration(minutes: 5);
  final Dio _dio;
  final String _state;
  final String _verifier;

  Uri get authorizeUri {
    final challenge = _encode(sha256.convert(utf8.encode(_verifier)).bytes);
    return _worker
        .resolve('authorize')
        .replace(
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
        _worker.resolve('token'),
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

  Future<AniListOAuthResult> waitForLogin(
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
        _worker.resolve('token'),
        data: {'state': _state, 'verifier': _verifier},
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
      if (response.statusCode == 200) {
        final token = data?['access_token'];
        final expiresIn = data?['expires_in'];
        if (token is String &&
            token.trim().isNotEmpty &&
            expiresIn is num &&
            expiresIn.isFinite &&
            expiresIn >= 1) {
          return AniListOAuthResult(
            accessToken: token.trim(),
            expiresAt: DateTime.now().add(Duration(seconds: expiresIn.toInt())),
          );
        }
      }
      throw AniListBrowserLoginException(
        unavailable:
            response.statusCode == 404 ||
            response.statusCode == 503 ||
            (response.statusCode == 403 && data == null),
        expired: response.statusCode == 410,
        denied: data?['error'] == 'access_denied',
      );
    }
    throw const AniListBrowserLoginException(expired: true);
  }

  static String _randomUrlValue() {
    final random = Random.secure();
    return _encode(List.generate(32, (_) => random.nextInt(256)));
  }

  static String _encode(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
}

class AniListBrowserLoginException implements Exception {
  const AniListBrowserLoginException({
    this.unavailable = false,
    this.expired = false,
    this.denied = false,
  });

  final bool unavailable;
  final bool expired;
  final bool denied;
}
