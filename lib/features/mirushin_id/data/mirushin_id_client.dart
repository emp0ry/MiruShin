import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase/supabase.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../../core/content/distribution_profile.dart';
import '../../../core/security/app_secure_storage.dart';
import 'mirushin_id_captcha_browser.dart';
import 'mirushin_id_captcha_token.dart';

class MirushinIdConfig {
  const MirushinIdConfig({
    required this.url,
    required this.publishableKey,
    this.environment = 'development',
    this.googleEnabled = false,
    this.captchaPage = '',
  });

  static const current = MirushinIdConfig(
    url: String.fromEnvironment('MIRUSHIN_ID_URL'),
    publishableKey: String.fromEnvironment('MIRUSHIN_ID_PUBLISHABLE_KEY'),
    environment: String.fromEnvironment(
      'MIRUSHIN_ID_ENVIRONMENT',
      defaultValue: 'production',
    ),
    googleEnabled: bool.fromEnvironment('MIRUSHIN_ID_GOOGLE'),
    captchaPage: String.fromEnvironment('MIRUSHIN_ID_CAPTCHA_URL'),
  );

  final String url;
  final String publishableKey;
  final String environment;
  final bool googleEnabled;
  final String captchaPage;

  bool get isConfigured {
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

  bool get supportsGoogle =>
      googleEnabled &&
      !kIsWeb &&
      DistributionProfile.current != DistributionProfile.appleAppStore;
}

class MirushinIdClient {
  MirushinIdClient(this.config)
    : _project = sha256.convert(utf8.encode(config.url)).toString(),
      _supabase = SupabaseClient(
        config.url.replaceFirst(RegExp(r'/$'), ''),
        config.publishableKey,
        authOptions: AuthClientOptions(
          authFlowType: AuthFlowType.pkce,
          pkceAsyncStorage: _PkceStorage(),
        ),
      ) {
    auth.stopAutoRefresh();
  }

  static final callback = Uri.parse('mirushin://id-auth/callback');
  static final captchaCallback = Uri.parse('mirushin://id-auth/challenge');
  static const requestTimeout = Duration(seconds: 12);

  final MirushinIdConfig config;
  final String _project;
  final SupabaseClient _supabase;
  final _storage = const AppSecureStorage();
  Future<void> _saveTail = Future.value();
  DateTime? _googleDeadline;
  bool _callbackInFlight = false;
  bool _disposed = false;
  String? _captchaState;
  Completer<String>? _captcha;

  GoTrueClient get auth => _supabase.auth;
  User? get user => _disposed ? null : auth.currentUser;

  Future<void> restore() async {
    if (kIsWeb) return;
    final stored = await _storage.readMirushinIdSession(_project);
    if (!_disposed && stored != null && auth.currentSession == null) {
      await auth.recoverSession(stored);
    }
  }

  Future<void> saveSession() {
    if (kIsWeb) return Future.value();
    final session = auth.currentSession;
    final json = session?.toJson()
      ?..remove('provider_token')
      ..remove('provider_refresh_token');
    _saveTail = _saveTail.catchError((Object _) {}).then((_) {
      return _storage.writeMirushinIdSession(
        _project,
        json == null ? null : jsonEncode(json),
      );
    });
    return _saveTail;
  }

  Future<String?> getCaptchaToken() async {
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
    if (kIsWeb) return openCaptchaWindow(page, const Uuid().v4());
    if (_captcha != null) {
      throw StateError('Browser verification is already open');
    }
    final result = Completer<String>();
    _captcha = result;
    _captchaState = const Uuid().v4();
    try {
      if (!await launchUrl(
        page.replace(fragment: _captchaState),
        mode: LaunchMode.externalApplication,
      )) {
        throw StateError('Could not open browser verification');
      }
      return await result.future.timeout(const Duration(minutes: 4));
    } finally {
      _captchaState = null;
      _captcha = null;
    }
  }

  Future<void> handleLink(Uri uri) async {
    if (uri.scheme == captchaCallback.scheme &&
        uri.host == captchaCallback.host &&
        uri.path == captchaCallback.path &&
        !uri.hasPort &&
        uri.userInfo.isEmpty &&
        !uri.hasFragment) {
      final fields = uri.queryParametersAll;
      final state = fields['state'];
      final tokens = fields['token'];
      final pending = _captcha;
      if (fields.length == 2 &&
          state?.length == 1 &&
          state!.single == _captchaState &&
          tokens?.length == 1 &&
          pending != null &&
          !pending.isCompleted &&
          isMirushinCaptchaToken(tokens!.single)) {
        pending.complete(tokens.single);
      }
      return;
    }
    await completeGoogle(uri);
  }

  Future<void> register(String email, String password, {String? captchaToken}) {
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
    final pending = _googleDeadline;
    if (!config.supportsGoogle ||
        (pending != null && pending.isAfter(DateTime.now())) ||
        _callbackInFlight) {
      throw StateError('Google sign-in unavailable');
    }
    _googleDeadline = null;
    _callbackInFlight = true;
    try {
      final response = await auth.getOAuthSignInUrl(
        provider: OAuthProvider.google,
        redirectTo: callback.toString(),
        scopes: 'openid email',
        queryParams: {'prompt': 'select_account'},
      );
      final authorization = Uri.parse(response.url);
      if (authorization.origin != Uri.parse(config.url).origin ||
          authorization.path != '/auth/v1/authorize' ||
          authorization.userInfo.isNotEmpty ||
          authorization.hasFragment) {
        throw StateError('Google sign-in unavailable');
      }
      _googleDeadline = DateTime.now().add(const Duration(minutes: 5));
      _callbackInFlight = false;
      if (!await launchUrl(
        authorization,
        mode: LaunchMode.externalApplication,
      )) {
        throw StateError('Could not open the browser');
      }
    } on Object {
      _googleDeadline = null;
      _callbackInFlight = false;
      rethrow;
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
    final deadline = _googleDeadline;
    if (deadline == null || DateTime.now().isAfter(deadline)) return;
    final code = codeFromCallback(uri);
    if (code == null || _callbackInFlight || _disposed) return;
    _googleDeadline = null;
    _callbackInFlight = true;
    try {
      await auth.exchangeCodeForSession(code);
    } finally {
      _callbackInFlight = false;
    }
  }

  Future<Map<String, dynamic>> account() => _object('mirushin_account_v1');

  Future<Map<String, dynamic>> updateSettings(
    String owner,
    int revision,
    Map<String, Object?> delta,
  ) => _object('mirushin_update_settings_v1', {
    'subject': owner,
    'expected': revision,
    'changes': delta,
  });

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
    _googleDeadline = null;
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
