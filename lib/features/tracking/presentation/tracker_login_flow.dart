import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation/app_page_transition.dart';
import '../../../core/constants/app_constants.dart';
import '../../settings/application/settings_state.dart';
import '../application/tracker_library_provider.dart';
import '../data/browser_oauth_handoff.dart';
import '../data/mal_api_client.dart';
import '../data/mal_oauth_service.dart';
import '../data/oauth_code_listener.dart';
import '../data/oauth_token_bundle.dart';
import '../data/shikimori_api_client.dart';
import '../data/shikimori_oauth_service.dart';
import '../domain/tracker_models.dart';
import 'oauth_code_webview_page.dart';

bool get _isMobile =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Launches the MyAnimeList OAuth2 (authorization code + PKCE) flow and, on
/// success, stores the tokens and refreshes the tracker library.
Future<void> loginMal(BuildContext context, WidgetRef ref) async {
  if (kIsWeb) return;
  final SettingsController controller = ref.read(settingsProvider.notifier);
  final SettingsState settings = ref.read(settingsProvider);
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  final String clientId = settings.effectiveMalClientId(isMobile: _isMobile);
  final String canceledMessage = context.t('Login canceled or failed.');

  if (settings.malUseCustomCredentials && clientId.isEmpty) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(context.t('Configure a MyAnimeList client ID first.')),
      ),
    );
    return;
  }

  final String verifier = MalOAuthService.generateCodeVerifier();
  final String redirectUri = _isMobile
      ? AppConstants.trackerMobileRedirectUri
      : AppConstants.malDesktopRedirectUri;
  final String oauthState = _newOAuthState('mal');
  final MalOAuthService service = MalOAuthService();
  final Uri authUri = service.buildAuthorizeUri(
    clientId: clientId,
    codeChallenge: verifier,
    redirectUri: redirectUri,
    state: oauthState,
  );

  try {
    final OAuthCodeResult? result = await _obtainAuthCode(
      context: context,
      authUri: authUri,
      redirectUri: redirectUri,
      desktopPort: AppConstants.malDesktopCallbackPort,
      title: context.t('MyAnimeList Login'),
      expectedState: oauthState,
    );
    if (result == null) {
      messenger.showSnackBar(SnackBar(content: Text(canceledMessage)));
      return;
    }
    final OAuthTokenBundle tokens = await service.exchangeCode(
      clientId: clientId,
      code: result.code,
      codeVerifier: verifier,
      redirectUri: redirectUri,
    );
    final TrackerViewer viewer = await MalApiClient(
      accessToken: tokens.accessToken,
    ).fetchViewer();
    await controller.connectMal(tokens: tokens, viewer: viewer);
    ref.invalidate(trackerAnimeListProvider);
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          context.tf('MyAnimeList connected · {name}', <String, Object?>{
            'name': viewer.name,
          }),
        ),
      ),
    );
  } catch (error) {
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          context.tf('MyAnimeList login failed: {error}', <String, Object?>{
            'error': error,
          }),
        ),
      ),
    );
  }
}

/// Launches the Shikimori OAuth2 authorization code flow.
Future<void> loginShikimori(BuildContext context, WidgetRef ref) async {
  final SettingsController controller = ref.read(settingsProvider.notifier);
  final SettingsState settings = ref.read(settingsProvider);
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  final String clientId = settings.effectiveShikimoriClientId;
  final String clientSecret = settings.effectiveShikimoriClientSecret;
  final String canceledMessage = context.t('Login canceled or failed.');

  if (!settings.shikimoriConfigured) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(context.t('Configure Shikimori credentials first.')),
      ),
    );
    return;
  }

  final bool customCredentials = settings.shikimoriUseCustomCredentials;
  final String redirectUri = customCredentials
      ? AppConstants.shikimoriOobRedirectUri
      : AppConstants.shikimoriCallbackUrl;
  final String oauthState = _newOAuthState('shikimori');
  final ShikimoriOAuthService service = ShikimoriOAuthService();
  final Uri authUri = service.buildAuthorizeUri(
    clientId: clientId,
    redirectUri: redirectUri,
    state: oauthState,
  );

  var failureMessage = 'Could not authorize Shikimori in the browser.';
  try {
    final OAuthTokenBundle tokens;
    if (kIsWeb) {
      final result = await showDialog<OAuthTokenBundle>(
        context: context,
        builder: (_) => const _ShikimoriBrowserLoginDialog(),
      );
      if (result == null || !context.mounted) return;
      tokens = result;
    } else {
      final OAuthCodeResult? result = await _obtainAuthCode(
        context: context,
        authUri: authUri,
        redirectUri: redirectUri,
        desktopPort: AppConstants.shikimoriDesktopCallbackPort,
        title: context.t('Shikimori Login'),
        expectedState: oauthState,
        manualCodeEntry: customCredentials && !_isMobile,
        oobCodePathPrefix: customCredentials
            ? AppConstants.shikimoriOobCodePathPrefix
            : null,
        allowMissingState: customCredentials,
      );
      if (result == null) {
        messenger.showSnackBar(SnackBar(content: Text(canceledMessage)));
        return;
      }
      failureMessage = 'Could not exchange the Shikimori sign-in code.';
      tokens = await service.exchangeCode(
        clientId: clientId,
        clientSecret: clientSecret,
        code: result.code,
        redirectUri: redirectUri,
      );
    }
    failureMessage = 'Could not load your Shikimori profile.';
    final TrackerViewer viewer = await ShikimoriApiClient(
      accessToken: tokens.accessToken,
      userId: 0,
    ).fetchViewer();
    failureMessage = 'Could not save the Shikimori connection.';
    await controller.connectShikimori(tokens: tokens, viewer: viewer);
    ref.invalidate(trackerAnimeListProvider);
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          context.tf('Shikimori connected · {name}', <String, Object?>{
            'name': viewer.name,
          }),
        ),
      ),
    );
  } catch (error) {
    if (!context.mounted) return;
    final response = error is DioException ? error.response : null;
    final data = response?.data;
    final code = data is Map ? data['error'] : null;
    final providerStatus = data is Map ? data['provider_status'] : null;
    final status =
        providerStatus is int && providerStatus >= 400 && providerStatus <= 599
        ? providerStatus
        : response?.statusCode;
    if (code == 'missing_shikimori_client_id' ||
        code == 'missing_shikimori_client_secret' ||
        code == 'missing_shikimori_redirect_uri' ||
        code == 'invalid_client') {
      failureMessage = 'Shikimori OAuth is misconfigured.';
    } else if (code == 'invalid_grant') {
      failureMessage = 'Shikimori rejected the sign-in code. Start again.';
    }
    if (error is DioException) {
      final uri = error.requestOptions.uri;
      final candidate =
          response?.headers.value('x-request-id') ??
          response?.headers.value('cf-ray');
      final requestId =
          candidate != null &&
              RegExp(r'^[A-Za-z0-9-]{1,80}$').hasMatch(candidate)
          ? ' request=$candidate'
          : '';
      debugPrint(
        'Shikimori sign-in ${uri.host}${uri.path} '
        'HTTP ${response?.statusCode ?? 'unavailable'}$requestId',
      );
    }
    final message = context.t(failureMessage);
    messenger.showSnackBar(
      SnackBar(
        content: Text(status == null ? message : '$message (HTTP $status)'),
      ),
    );
  }
}

class _ShikimoriBrowserLoginDialog extends StatefulWidget {
  const _ShikimoriBrowserLoginDialog();

  @override
  State<_ShikimoriBrowserLoginDialog> createState() =>
      _ShikimoriBrowserLoginDialogState();
}

class _ShikimoriBrowserLoginDialogState
    extends State<_ShikimoriBrowserLoginDialog> {
  CancelToken? _request;
  String? _error;

  Future<void> _openBrowser() async {
    final handoff = BrowserOAuthHandoff(
      authorizeUrl: Uri.parse(AppConstants.shikimoriAuthorizeProxyUrl),
      tokenUrl: Uri.parse(AppConstants.shikimoriTokenProxyUrl),
      tokenFields: const {'provider': 'shikimori', 'action': 'browser_login'},
      statePrefix: 'shikimori_web_',
    );
    final request = CancelToken();
    setState(() {
      _request = request;
      _error = null;
    });
    try {
      final launched = await launchUrl(
        handoff.authorizeUri,
        mode: LaunchMode.externalApplication,
        webOnlyWindowName: '_blank',
      );
      if (!launched) {
        if (mounted) setState(() => _error = 'Could not open the browser.');
        return;
      }
      final tokens = OAuthTokenBundle.fromTokenResponse(
        await handoff.waitForToken(request),
      );
      if (tokens.accessToken.isEmpty) {
        throw const BrowserOAuthHandoffException();
      }
      if (mounted) Navigator.of(context).pop(tokens);
    } on BrowserOAuthHandoffException catch (error) {
      if (!mounted) return;
      setState(
        () => _error = switch (error) {
          BrowserOAuthHandoffException(denied: true) =>
            'Shikimori sign-in was declined.',
          BrowserOAuthHandoffException(expired: true) =>
            'Shikimori sign-in expired. Open the browser again.',
          BrowserOAuthHandoffException(unavailable: true) =>
            'Shikimori browser sign-in is unavailable.',
          _ => 'Could not connect your Shikimori account.',
        },
      );
    } on Object {
      if (mounted) {
        setState(() => _error = 'Could not connect your Shikimori account.');
      }
    } finally {
      if (mounted) setState(() => _request = null);
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final waiting = _request != null;
    return AlertDialog(
      title: Text(context.t('Shikimori Login')),
      content: Text(
        context.t(
          _error ??
              (waiting
                  ? 'Waiting for Shikimori. Return to MiruShin after approving access.'
                  : 'Open Shikimori in your browser to connect your account.'),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.t('Cancel')),
        ),
        FilledButton.icon(
          onPressed: waiting ? null : _openBrowser,
          icon: const Icon(Icons.open_in_new_rounded),
          label: Text(context.t('Open login page')),
        ),
      ],
    );
  }
}

/// Obtains an authorization `code` using the platform-appropriate flow.
///
/// - Mobile: in-app WebView (intercepts the redirect, or the OOB code page when
///   [oobCodePathPrefix] is set).
/// - Desktop (MAL, Shikimori): localhost callback server on [desktopPort]. For
///   Shikimori the Worker callback page forwards the code to that listener.
/// - Web: manual URL/code paste.
Future<OAuthCodeResult?> _obtainAuthCode({
  required BuildContext context,
  required Uri authUri,
  required String redirectUri,
  required String title,
  required String expectedState,
  int? desktopPort,
  bool manualCodeEntry = false,
  String? oobCodePathPrefix,
  bool allowMissingState = false,
}) async {
  final bool oob = oobCodePathPrefix != null;
  OAuthCodeResult? result;
  if (kIsWeb || manualCodeEntry || (oob && !_isMobile)) {
    result = await _pasteCodeOnWeb(
      context,
      authUri,
      title,
      expectedState: expectedState,
    );
  } else if (_isMobile) {
    result = await Navigator.of(context).push<OAuthCodeResult>(
      appPageRoute<OAuthCodeResult>(
        (BuildContext ctx) => OAuthCodeWebViewPage(
          authUrl: authUri.toString(),
          redirectUri: redirectUri,
          title: title,
          oobCodePathPrefix: oobCodePathPrefix,
        ),
      ),
    );
  } else {
    // Desktop with a real redirect: start the localhost listener, then open the
    // system browser.
    final OAuthCodeListener listener = await startOAuthCodeListener(
      port: desktopPort!,
    );
    try {
      final bool launched = await launchUrl(
        authUri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) return null;
      result = await listener.wait();
    } finally {
      await listener.cancel();
    }
  }

  if (result == null) return null;
  if (result.state != expectedState &&
      !(allowMissingState && result.state == null)) {
    throw StateError('OAuth state verification failed.');
  }
  return result;
}

Future<OAuthCodeResult?> _pasteCodeOnWeb(
  BuildContext context,
  Uri authUri,
  String title, {
  required String expectedState,
}) async {
  String rawInput = '';
  return showDialog<OAuthCodeResult>(
    context: context,
    builder: (BuildContext dialogContext) {
      return AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                dialogContext.t(
                  'Open the login page, approve access, then paste the redirected URL (or the code) here.',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                minLines: 1,
                maxLines: 3,
                onChanged: (String value) => rawInput = value,
                decoration: InputDecoration(
                  labelText: dialogContext.t('Authorization code'),
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(dialogContext.t('Cancel')),
          ),
          OutlinedButton.icon(
            onPressed: () =>
                launchUrl(authUri, mode: LaunchMode.externalApplication),
            icon: const Icon(Icons.open_in_new_rounded),
            label: Text(dialogContext.t('Open login page')),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(
              dialogContext,
            ).pop(_parseCode(rawInput, fallbackState: expectedState)),
            icon: const Icon(Icons.check_rounded),
            label: Text(dialogContext.t('Connect account')),
          ),
        ],
      );
    },
  );
}

OAuthCodeResult? _parseCode(String rawInput, {required String fallbackState}) {
  final String raw = rawInput.trim();
  if (raw.isEmpty) return null;
  final Uri? uri = Uri.tryParse(raw);
  if (uri != null) {
    final String? queryCode = uri.queryParameters['code'];
    if (queryCode != null && queryCode.isNotEmpty) {
      return OAuthCodeResult(
        code: queryCode,
        state: uri.queryParameters['state'],
      );
    }
    // Shikimori OOB shows the code at .../oauth/authorize/<code>.
    final int idx = uri.path.indexOf(AppConstants.shikimoriOobCodePathPrefix);
    if (idx >= 0) {
      final String tail = uri.path.substring(
        idx + AppConstants.shikimoriOobCodePathPrefix.length,
      );
      if (tail.isNotEmpty && !tail.contains('/')) {
        return OAuthCodeResult(code: tail, state: fallbackState);
      }
    }
  }
  return OAuthCodeResult(code: raw, state: fallbackState);
}

String _newOAuthState(String provider) {
  final Random random = Random.secure();
  final String nonce = List<int>.generate(
    24,
    (_) => random.nextInt(256),
  ).map((int byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '$provider-$nonce';
}
