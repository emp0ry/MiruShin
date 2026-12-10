import 'package:dio/dio.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../shared/models/anilist_models.dart';
import 'anilist_oauth_listener.dart';
import 'browser_oauth_handoff.dart';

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
    : _handoff = BrowserOAuthHandoff(
        authorizeUrl: Uri.https('auth.emp0ry.com', '/anilist/authorize'),
        tokenUrl: Uri.https('auth.emp0ry.com', '/anilist/token'),
        dio: dio,
      );

  final BrowserOAuthHandoff _handoff;

  Uri get authorizeUri => _handoff.authorizeUri;

  Future<bool> checkAvailability(CancelToken cancelToken) =>
      _handoff.checkAvailability(cancelToken);

  Future<AniListOAuthResult> waitForLogin(
    CancelToken cancelToken, {
    Future<void> Function(Duration) delay = Future<void>.delayed,
  }) async {
    final data = await _handoff.waitForToken(cancelToken, delay: delay);
    final token = data['access_token'];
    final expiresIn = data['expires_in'];
    if (token is! String ||
        token.trim().isEmpty ||
        expiresIn is! num ||
        !expiresIn.isFinite ||
        expiresIn < 1) {
      throw const AniListBrowserLoginException();
    }
    return AniListOAuthResult(
      accessToken: token.trim(),
      expiresAt: DateTime.now().add(Duration(seconds: expiresIn.toInt())),
    );
  }
}

typedef AniListBrowserLoginException = BrowserOAuthHandoffException;
