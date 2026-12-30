import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:supabase/supabase.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../../core/content/distribution_profile.dart';
import '../../../core/platform/private_qa.dart';
import 'auth_attempt.dart';
import 'id_session_store.dart'
    if (dart.library.js_interop) 'id_session_store_web.dart';
import 'mirushin_id_captcha_browser.dart';
import 'mirushin_id_captcha_token.dart';

class MirushinIdConfig {
  const MirushinIdConfig({
    required this.url,
    required this.publishableKey,
    this.environment = 'development',
    this.googleEnabled = false,
    this.registrationEnabled = false,
    this.captchaPage = '',
  });

  static const current = MirushinIdConfig(
    url: String.fromEnvironment('MIRUSHIN_ID_URL'),
    publishableKey: String.fromEnvironment('MIRUSHIN_ID_PUBLISHABLE_KEY'),
    environment: String.fromEnvironment(
      'MIRUSHIN_ID_ENVIRONMENT',
      defaultValue: 'production',
    ),
    registrationEnabled: bool.fromEnvironment('MIRUSHIN_ID_REGISTRATION'),
    googleEnabled: bool.fromEnvironment('MIRUSHIN_ID_GOOGLE'),
    captchaPage: String.fromEnvironment('MIRUSHIN_ID_CAPTCHA_URL'),
  );

  final String url;
  String get _project => sha256.convert(utf8.encode(url)).toString();
  final String publishableKey;
  final String environment;
  final bool googleEnabled;
  final bool registrationEnabled;
  static const codeLength = 8;
  static const resendInterval = Duration(seconds: 300);
  final String captchaPage;

  bool get isConfigured {
    if (PrivateQa.isolated && environment != 'staging') return false;
    final uri = _endpoint(url);
    if (uri == null ||
        uri.hasQuery ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      return false;
    }
    if (!RegExp(r'^sb_publishable_[A-Za-z0-9_-]+$').hasMatch(publishableKey)) {
      return false;
    }
    final challenge = _endpoint(captchaPage);
    final validChallenge =
        challenge != null &&
        challenge.scheme == 'https' &&
        !challenge.hasQuery &&
        challenge.pathSegments.isNotEmpty;
    if (environment == 'development' && !kReleaseMode) {
      final localHttp =
          uri.scheme == 'http' &&
          const {'127.0.0.1', 'localhost', '::1'}.contains(uri.host);
      return (uri.scheme == 'https' || localHttp) &&
          (captchaPage.isEmpty || validChallenge);
    }
    return (environment == 'production' || environment == 'staging') &&
        _isPublicHttps(uri) &&
        validChallenge &&
        _isPublicHttps(challenge);
  }

  static Uri? _endpoint(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty &&
            !uri.hasFragment
        ? uri
        : null;
  }

  static bool _isPublicHttps(Uri uri) =>
      uri.scheme == 'https' &&
      RegExp(
        r'^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*$',
      ).hasMatch(uri.host) &&
      !const [
        '.localhost',
        '.local',
        '.test',
        '.invalid',
        '.example',
        '.internal',
      ].any(uri.host.endsWith);

  // Never infer an authorized return address from an arbitrary hosting origin.
  Uri? webReturnFor(Uri page) {
    final target = switch (environment) {
      'production' => MirushinIdClient.webCallback,
      'staging' => Uri.parse('http://127.0.0.1:7357/app/id-callback.html'),
      _ => null,
    };
    if (target == null ||
        page.userInfo.isNotEmpty ||
        page.scheme != target.scheme ||
        page.host != target.host ||
        page.port != target.port ||
        !page.path.startsWith('/app/')) {
      return null;
    }
    return target;
  }

  bool get supportsGoogle =>
      PrivateQa.allowAccountCallback &&
      googleEnabled &&
      isConfigured &&
      (!kIsWeb || webReturnFor(Uri.base) != null) &&
      DistributionProfile.current != DistributionProfile.appleAppStore;
}

/// Only codes and locally defined messages may reach the form. Never surface
/// a provider's untrusted error description, callback URL or email address.
enum ReturnIssue {
  challenge,
  malformed,
  inactive,
  route,
  authority,
  missingAttempt,
  repeatedAttempt,
  wrongAttempt,
  fragment,
  mixedResult,
  duplicateCode,
  missingCode,
  unexpectedField,
  codeFormat,
  signupClosed,
  providerRejected,
  expired,
  nativeRoute,
  nativeAuthority,
  nativeAttempt,
  nativeDuplicate,
  nativeMissing,
  launch,
}

class AccountReturnError extends StateError {
  AccountReturnError([this.issue = ReturnIssue.challenge])
    : super('Browser return rejected (${issue.name})');
  final ReturnIssue issue;
}

class AccountDeadline extends AuthCancelled {
  const AccountDeadline();
}

class MirushinIdClient {
  MirushinIdClient(MirushinIdConfig config, {http.Client? transport})
    : this._(config, AccountHttpClient(transport ?? http.Client()));

  MirushinIdClient._(this.config, this._http)
    : _project = config._project,
      _supabase = SupabaseClient(
        config.url.replaceFirst(RegExp(r'/$'), ''),
        config.publishableKey,
        httpClient: _http,
        authOptions: AuthClientOptions(
          authFlowType: AuthFlowType.pkce,
          pkceAsyncStorage: _PkceStorage(),
        ),
      ) {
    auth.stopAutoRefresh();
  }

  /// Resolve local ownership without starting sync or renewing credentials
  /// from a second engine. An unverified session must not become a guest.
  static Future<String?> savedOwner(MirushinIdConfig config) async {
    if (!config.isConfigured) return null;
    final raw = await const IdSessionStore().read(config._project);
    if (raw == null) return null;
    final session = Session.fromJson(jsonDecode(raw));
    if (session == null || session.isExpired || session.user.id.isEmpty) {
      throw StateError('Account needs to be restored in the app');
    }
    return session.user.id;
  }

  static final webCallback = Uri.parse(
    'https://mirushin.emp0ry.com/app/id-callback.html',
  );
  static final callback = Uri.parse('mirushin://id-auth/callback');
  static final captchaCallback = Uri.parse('mirushin://id-auth/challenge');
  static const _captchaSession = MethodChannel('mirushin/id_challenge');
  static const requestTimeout = Duration(seconds: 12);
  @visibleForTesting
  Duration googleTimeout = const Duration(minutes: 5);

  final MirushinIdConfig config;
  final String _project;
  final SupabaseClient _supabase;
  final _storage = const IdSessionStore();
  Future<void> _saveTail = Future.value();
  Future<void>? _pendingDeletion;
  final AccountHttpClient _http;
  AuthAttempt? _challenge;
  Completer<String>? _oauth;
  String? _oauthState;
  DateTime? _googleDeadline;

  static bool get _usesGoogleSession =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  void cancelBrowser({bool expired = false}) {
    final state = _captchaState ?? _oauthState;
    _challenge?.cancel();
    _challenge = null;
    _captchaState = null;
    _captcha = null;
    if (state != null &&
        _usesGoogleSession &&
        (_oauthState != null ||
            defaultTargetPlatform == TargetPlatform.macOS)) {
      unawaited(
        _captchaSession
            .invokeMethod<void>('cancel', state)
            .catchError((Object _) {}),
      );
    }
    _oauthState = null;
    _googleDeadline = null;
    final oauth = _oauth;
    _oauth = null;
    if (oauth != null && !oauth.isCompleted) {
      oauth.completeError(
        expired ? const AccountDeadline() : const AuthCancelled(),
      );
    }
  }

  bool _disposed = false;
  String? _captchaState;
  Completer<String>? _captcha;

  GoTrueClient get auth => _supabase.auth;
  User? get user => _disposed ? null : auth.currentUser;

  // A Supabase session ID survives token refresh. A new sign-in must never
  // inherit consent from an earlier session, even after a failed local erase.
  String? get connectionBinding {
    final session = auth.currentSession;
    if (_disposed || session == null) return null;
    try {
      final body = session.accessToken.split('.')[1];
      final claims =
          jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(body))))
              as Map;
      final id = claims['session_id'];
      if (id is! String || id.isEmpty) return null;
      return sha256
          .convert(utf8.encode('$_project/${session.user.id}/$id'))
          .toString();
    } on Object {
      return null;
    }
  }

  // macOS can queue storage operations behind a Keychain approval prompt.
  // A request deadline would discard the reply without cancelling the work.
  static bool get _usesMacKeychain =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  Future<T> _storageRequest<T>(Future<T> operation) =>
      _usesMacKeychain ? operation : operation.timeout(requestTimeout);

  // Dedicated secure records, never included in backups or app preferences.
  Future<String?> readConnectionRecord(String slot) =>
      _storageRequest(_storage.read('auto.v1.$slot'));
  Future<void> writeConnectionRecord(String slot, String? value) =>
      _storageRequest(_storage.write('auto.v1.$slot', value));

  Future<void> restore() async {
    // A null session can also mean the user signed out during the prompt.
    var signedOut = false;
    final changes = _usesMacKeychain
        ? auth.onAuthStateChange.listen((state) {
            if (state.event == AuthChangeEvent.signedOut) signedOut = true;
          }, onError: (Object _) {})
        : null;
    final String? stored;
    try {
      stored = await _storageRequest(_storage.read(_project));
    } finally {
      unawaited(changes?.cancel());
    }
    if (signedOut) return;
    if (!_disposed && stored != null && auth.currentSession == null) {
      // A normal page load must not broadcast a stale token to other tabs
      // or rewrite it after another tab has signed out. Expired sessions
      // still go through the SDK's refresh and revocation handling.
      if (kIsWeb && Session.fromJson(jsonDecode(stored))?.isExpired == false) {
        await auth.setInitialSession(stored);
      } else {
        await auth.recoverSession(stored);
      }
    }
  }

  Future<void> saveSession() {
    final session = auth.currentSession;
    // The auth event and the explicit sign-out action can arrive in either order.
    if (session == null && _pendingDeletion != null) return _pendingDeletion!;
    final json = session?.toJson()
      ?..remove('provider_token')
      ..remove('provider_refresh_token');
    final write = _saveTail.catchError((Object _) {}).then((_) {
      return _storage.write(_project, json == null ? null : jsonEncode(json));
    });
    _pendingDeletion = session == null ? write : null;
    _saveTail = write.whenComplete(() {
      if (identical(_pendingDeletion, write)) _pendingDeletion = null;
    });
    return _saveTail;
  }

  /// A before-user-created invitation cannot override the hosted Auth
  /// service's global switch. Do this only on native registration submit.
  /// Web needs the user's click in the same event turn to open its popup.
  Future<void> checkRegistration() async {
    if (!config.registrationEnabled) {
      throw const AuthException(
        'Registration unavailable',
        code: 'signup_disabled',
      );
    }
    if (kIsWeb || config.environment == 'development') return;
    if (!config.isConfigured || _disposed) {
      throw StateError('Account unavailable');
    }
    final request =
        http.Request('GET', Uri.parse(config.url).resolve('/auth/v1/settings'))
          ..followRedirects = false
          ..headers['apikey'] = config.publishableKey;
    final response = await _http
        .send(request)
        .then(http.Response.fromStream)
        .timeout(requestTimeout);
    if (response.statusCode != 200) {
      throw StateError('Could not check registration');
    }
    final body = jsonDecode(response.body);
    if (body is! Map || body['disable_signup'] is! bool) {
      throw StateError('Unrecognized registration settings');
    }
    if (body['disable_signup'] == true ||
        (body['external'] is Map && body['external']['email'] == false)) {
      throw const AuthException(
        'Registration unavailable',
        code: 'signup_disabled',
      );
    }
  }

  Future<String?> getCaptchaToken() async {
    if (!PrivateQa.allowAccountCallback) {
      throw StateError(
        'Use the isolated macOS or Web build for account verification.',
      );
    }
    if (config.captchaPage.isEmpty &&
        config.environment == 'development' &&
        !kReleaseMode) {
      return null;
    }
    final page = Uri.tryParse(config.captchaPage);
    if (page == null ||
        page.scheme != 'https' ||
        page.host.isEmpty ||
        page.userInfo.isNotEmpty ||
        page.hasFragment ||
        page.hasQuery) {
      throw StateError('Browser verification is unavailable');
    }
    if (_disposed || _challenge != null || _oauth != null) {
      throw StateError('Browser verification unavailable');
    }
    final state = const Uuid().v4();
    final attempt = _challenge = AuthAttempt();
    _captchaState = state;
    final challenge = page.replace(fragment: state);
    try {
      return await attempt
          .run(() async {
            if (kIsWeb) {
              return openCaptchaWindow(page, state, attempt.cancelled);
            }
            if (defaultTargetPlatform == TargetPlatform.macOS) {
              final response = await _captchaSession.invokeMethod<String>(
                'open',
                challenge.toString(),
              );
              final uri = response == null ? null : Uri.tryParse(response);
              final token = uri == null
                  ? null
                  : _readCaptchaCallback(uri, state);
              if (token == null) throw AccountReturnError();
              return token;
            }
            final result = _captcha = Completer<String>();
            if (!await launchUrl(
              challenge,
              mode: LaunchMode.externalApplication,
            )) {
              throw StateError('Could not open browser verification');
            }
            return result.future;
          })
          .timeout(
            const Duration(minutes: 4),
            onTimeout: () {
              if (identical(attempt, _challenge)) cancelBrowser();
              throw TimeoutException('Verification expired');
            },
          );
    } finally {
      if (identical(_challenge, attempt)) {
        _challenge = null;
        _captchaState = null;
        _captcha = null;
      }
    }
  }

  Future<void> handleLink(Uri uri) async {
    if (_isCaptchaCallback(uri)) {
      final pending = _captcha;
      final state = _captchaState;
      if (pending != null && !pending.isCompleted && state != null) {
        final token = _readCaptchaCallback(uri, state);
        if (token != null) pending.complete(token);
      }
      return;
    }
    await completeGoogle(uri);
  }

  static bool _isCaptchaCallback(Uri uri) =>
      uri.scheme == captchaCallback.scheme &&
      uri.host == captchaCallback.host &&
      uri.path == captchaCallback.path &&
      !uri.hasPort &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment;

  static String? _readCaptchaCallback(Uri uri, String expectedState) {
    if (!_isCaptchaCallback(uri)) return null;
    final fields = uri.queryParametersAll;
    final state = fields['state'];
    final token = fields['token'];
    if (fields.length != 2 ||
        state?.length != 1 ||
        state!.single != expectedState ||
        token?.length != 1 ||
        !isMirushinCaptchaToken(token!.single)) {
      return null;
    }
    return token.single;
  }

  Future<void> register(String email, String password, {String? captchaToken}) {
    if (!config.registrationEnabled) {
      throw const AuthException(
        'Registration unavailable',
        code: 'signup_disabled',
      );
    }
    return auth
        .signUp(email: email, password: password, captchaToken: captchaToken)
        .then((_) {});
  }

  Future<void> resendConfirmation(String email, {String? captchaToken}) => auth
      .resend(email: email, type: OtpType.signup, captchaToken: captchaToken)
      .then((_) {});

  Future<void> verifyCode(String email, String code, {required bool recovery}) {
    return auth
        .verifyOTP(
          email: email,
          token: code,
          type: recovery ? OtpType.recovery : OtpType.signup,
        )
        .then((_) {});
  }

  Future<void> startGoogle() async {
    if (!config.supportsGoogle ||
        _disposed ||
        _oauth != null ||
        _challenge != null ||
        user != null) {
      throw StateError('Google sign-in unavailable');
    }
    final state = _oauthState = const Uuid().v4();
    final result = _oauth = Completer<String>();
    // Cancellation may precede the launcher's return.
    result.future.ignore();
    _googleDeadline = DateTime.now().add(googleTimeout);
    final expiry = Timer(googleTimeout, () {
      if (identical(_oauth, result)) cancelBrowser(expired: true);
    });
    try {
      final redirect = (kIsWeb ? config.webReturnFor(Uri.base)! : callback)
          .replace(queryParameters: {'attempt': state});
      final response = await auth
          .getOAuthSignInUrl(
            provider: OAuthProvider.google,
            redirectTo: redirect.toString(),
            scopes: 'openid email',
            queryParams: {'prompt': 'select_account'},
          )
          .timeout(requestTimeout);
      if (_oauth != result) {
        if (result.isCompleted) await result.future;
        throw const AuthCancelled();
      }
      final authorization = Uri.parse(response.url);
      if (authorization.origin != Uri.parse(config.url).origin ||
          authorization.path != '/auth/v1/authorize' ||
          authorization.userInfo.isNotEmpty ||
          authorization.hasFragment ||
          authorization.queryParameters['redirect_to'] != redirect.toString() ||
          authorization.queryParameters['provider'] != 'google' ||
          authorization.queryParameters['scopes'] != 'openid email' ||
          authorization.queryParameters['code_challenge_method'] != 's256' ||
          authorization.queryParameters['code_challenge']?.isNotEmpty != true) {
        throw StateError('Google sign-in unavailable');
      }
      final String code;
      if (kIsWeb) {
        code = await openGoogleWindow(authorization, redirect, result.future);
      } else if (_usesGoogleSession) {
        // Bind the response to the initiating app even if another build is
        // registered for the same scheme. Never accept a generic app link.
        String? response;
        try {
          response = await Future.any([
            _captchaSession.invokeMethod<String>(
              'google',
              authorization.toString(),
            ),
            result.future,
          ]).timeout(const Duration(minutes: 5));
        } on PlatformException catch (error) {
          if (error.code == 'challenge_canceled') throw const AuthCancelled();
          rethrow;
        }
        if (_oauth != result) {
          if (result.isCompleted) await result.future;
          throw const AuthCancelled();
        }
        final uri = response == null ? null : Uri.tryParse(response);
        if (uri == null) throw AccountReturnError(ReturnIssue.malformed);
        // Only the scoped system session can normalize a bare trailing #.
        final issue = _acceptGoogle(
          uri.fragment.isEmpty ? uri.removeFragment() : uri,
        );
        if (issue != null) throw AccountReturnError(issue);
        code = await result.future;
      } else {
        if (!await launchUrl(
          authorization,
          mode: LaunchMode.externalApplication,
        ).timeout(requestTimeout)) {
          throw StateError('Could not open the browser');
        }
        code = await result.future.timeout(const Duration(minutes: 5));
      }
      if (_oauth != result ||
          user != null ||
          _disposed ||
          !DateTime.now().isBefore(_googleDeadline!)) {
        throw const AuthCancelled();
      }
      expiry.cancel();
      await auth.exchangeCodeForSession(code).timeout(requestTimeout);
    } finally {
      expiry.cancel();
      if (identical(_oauth, result)) {
        _oauth = null;
        _oauthState = null;
        _googleDeadline = null;
      }
    }
  }

  static String? codeFromCallback(Uri uri) {
    if (uri.scheme != callback.scheme ||
        uri.host != callback.host ||
        uri.path != callback.path ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return null;
    }
    final parameters = uri.queryParametersAll;
    if (parameters.length != 1 || parameters['code']?.length != 1) return null;
    final code = parameters['code']!.single;
    return RegExp(r'^[A-Za-z0-9_-]{8,256}$').hasMatch(code) ? code : null;
  }

  Future<void> completeGoogle(Uri uri) async {
    if (kIsWeb || _usesGoogleSession) return;
    _acceptGoogle(uri);
  }

  ReturnIssue? _acceptGoogle(Uri uri) {
    final deadline = _googleDeadline;
    final pending = _oauth;
    if (deadline == null ||
        pending == null ||
        pending.isCompleted ||
        _disposed) {
      return ReturnIssue.inactive;
    }
    if (!DateTime.now().isBefore(deadline)) return ReturnIssue.expired;
    if (uri.scheme != callback.scheme ||
        uri.host != callback.host ||
        uri.path != callback.path) {
      return ReturnIssue.route;
    }
    if (uri.hasPort || uri.userInfo.isNotEmpty) return ReturnIssue.authority;
    final Map<String, List<String>> fields;
    try {
      fields = uri.queryParametersAll;
    } on FormatException {
      return ReturnIssue.malformed;
    }
    final attempts = fields['attempt'];
    if (attempts == null) return ReturnIssue.missingAttempt;
    if (attempts.length != 1) return ReturnIssue.repeatedAttempt;
    if (attempts.single != _oauthState) return ReturnIssue.wrongAttempt;

    // Supabase can mirror upstream *failures* into a fragment. Classify
    // only known negative results. A fragment can never authorize exchange.
    if (uri.hasFragment && fields.containsKey('code')) {
      return ReturnIssue.fragment;
    }
    if (fields.containsKey('error') ||
        fields.containsKey('error_code') ||
        uri.hasFragment) {
      if (fields.containsKey('code')) return ReturnIssue.mixedResult;
      const allowed = {'error', 'error_code', 'error_description', 'error_uri'};
      final Map<String, List<String>> fragment;
      try {
        fragment = uri.hasFragment
            ? Uri(query: uri.fragment).queryParametersAll
            : const {};
      } on FormatException {
        return ReturnIssue.fragment;
      }
      // Supabase Auth redirectErrors adds an empty sb marker to the
      // mirrored error fragment. Never accept a code or token here.
      if (fragment.containsKey('sb')) {
        final markers = fragment['sb']!;
        if (markers.length != 1 ||
            markers.single.isNotEmpty ||
            (!fragment.containsKey('error') &&
                !fragment.containsKey('error_code'))) {
          return ReturnIssue.fragment;
        }
      }
      for (final entry in [...fields.entries, ...fragment.entries]) {
        if (entry.key == 'sb' && !fields.containsKey('sb')) continue;
        if (entry.key == 'attempt' && !fragment.containsKey('attempt')) {
          continue;
        }
        if (!allowed.contains(entry.key) || entry.value.length != 1) {
          return uri.hasFragment
              ? ReturnIssue.fragment
              : ReturnIssue.unexpectedField;
        }
      }
      for (final key in allowed) {
        if (fields.containsKey(key) &&
            fragment.containsKey(key) &&
            fields[key]!.single != fragment[key]!.single) {
          return ReturnIssue.mixedResult;
        }
      }
      final cause = (fields['error_code'] ?? fragment['error_code'])?.single;
      final error = (fields['error'] ?? fragment['error'])?.single;
      if (cause == 'signup_disabled' || error == 'signup_disabled') {
        return ReturnIssue.signupClosed;
      }
      if (cause == 'bad_oauth_state' || cause == 'flow_state_expired') {
        return ReturnIssue.expired;
      }
      if (error == 'access_denied' &&
          (cause == null || cause == 'access_denied')) {
        pending.completeError(const AuthCancelled());
        return null;
      }
      return cause == null && error == null
          ? ReturnIssue.fragment
          : ReturnIssue.providerRejected;
    }
    if (!fields.containsKey('code')) return ReturnIssue.missingCode;
    if (fields['code']!.length != 1) return ReturnIssue.duplicateCode;
    if (fields.length != 2) return ReturnIssue.unexpectedField;
    final code = codeFromCallback(
      uri.replace(queryParameters: {'code': fields['code']!.single}),
    );
    if (code == null) return ReturnIssue.codeFormat;
    pending.complete(code);
    return null;
  }

  Future<Map<String, dynamic>> account() => _object('mirushin_account_v1');

  Future<Map<String, dynamic>> connections(
    String owner, {
    int? expected,
    String? sealed,
    bool erase = false,
  }) => _object('mirushin_connections_v1', {
    'subject': owner,
    'expected': ?expected,
    'sealed': ?sealed,
    if (erase) 'erase': true,
  });

  Future<Map<String, dynamic>> partyConnections(
    String owner, {
    int? expected,
    String? sealed,
    bool erase = false,
  }) => _object('mirushin_party_connections_v1', {
    'subject': owner,
    'expected': ?expected,
    'sealed': ?sealed,
    if (erase) 'erase': true,
  });

  Future<Map<String, dynamic>> webPushConnections(
    String owner, {
    int? expected,
    String? sealed,
    bool erase = false,
  }) => _object('mirushin_web_push_connections_v1', {
    'subject': owner,
    'expected': ?expected,
    'sealed': ?sealed,
    if (erase) 'erase': true,
  });

  Future<Map<String, dynamic>> discordConnections(
    String owner, {
    int? expected,
    String? sealed,
    bool erase = false,
  }) => _object('mirushin_discord_connections_v1', {
    'subject': owner,
    'expected': ?expected,
    'sealed': ?sealed,
    if (erase) 'erase': true,
  });

  Future<Map<String, dynamic>> updateSettings(
    String owner,
    int revision,
    Map<String, Object?> delta,
  ) => _object('mirushin_update_settings_v1', {
    'subject': owner,
    'expected': revision,
    'changes': delta,
  });

  Future<Map<String, dynamic>> reader(
    String owner, {
    String? book,
    int? expected,
    Map<String, dynamic>? data,
    bool erase = false,
  }) => _object('mirushin_reader_v1', {
    'subject': owner,
    'book_key': ?book,
    'expected': ?expected,
    'changes': ?data,
    if (erase) 'erase': true,
  });

  Future<Map<String, dynamic>> portable(
    String owner, {
    int? expected,
    Map<String, Object?>? changes,
    List<String>? activity,
    bool extended = false,
    bool choices = false,
  }) => _object(
    choices
        ? 'mirushin_portable_v4'
        : extended
        ? 'mirushin_portable_v3'
        : activity == null
        ? 'mirushin_portable_v1'
        : 'mirushin_portable_v2',
    {
      'subject': owner,
      'expected': ?expected,
      'changes': ?changes,
      'activity': ?activity,
    },
  );

  Future<void> username(String? value) =>
      _request('mirushin_update_username_v1', {'value': value}).then((_) {});

  Future<void> age(bool adult) =>
      _request('mirushin_record_age_v1', {'adult': adult}).then((_) {});

  Future<Map<String, dynamic>> export() => _object('mirushin_export_v1');

  Future<void> deleteAccount() => _request('mirushin_delete_v1').then((_) {});

  Future<Map<String, dynamic>> _object(
    String name, [
    Map<String, dynamic>? parameters,
  ]) async =>
      Map<String, dynamic>.from(await _request(name, parameters) as Map);

  Future<Object?> _request(String name, [Map<String, dynamic>? parameters]) =>
      _supabase.rpc(name, params: parameters).timeout(requestTimeout);

  Future<void> dispose() {
    auth.stopAutoRefresh();
    _disposed = true;
    cancelBrowser();
    _http.close();
    return _supabase.dispose();
  }
}

class _PkceStorage extends GotrueAsyncStorage {
  final _values = <String, String>{};

  @override
  Future<String?> getItem({required String key}) async => _values[key];

  @override
  Future<void> setItem({required String key, required String value}) async {
    _values[key] = value;
  }

  @override
  Future<void> removeItem({required String key}) async {
    _values.remove(key);
  }
}
