import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../core/utils/serial_async_executor.dart';
import 'discord_activity.dart';
import 'discord_rpc_models.dart';

/// Tokens returned by Discord. They stay on the device.
class DiscordTokens {
  const DiscordTokens({
    required this.access,
    required this.refresh,
    required this.expiresAt,
  });

  final String access;
  final String refresh;
  final DateTime expiresAt;
}

/// Discord refused the saved sign-in. Other errors can be retried.
class DiscordSignInRejected implements Exception {
  const DiscordSignInRejected();
}

/// The user closed the Discord sign-in page.
class DiscordSignInCancelled implements Exception {
  const DiscordSignInCancelled();
}

/// Rich Presence on phones and tablets through the official Discord Social
/// SDK. The app talks to Discord directly, without a MiruShin server.
///
/// Android can use the installed Discord app without a sign-in. iOS always
/// needs one. See docs/discord-mobile.md for the build setup.
class DiscordMobilePresence {
  DiscordMobilePresence._();

  static const bool _compiled = bool.fromEnvironment('MIRUSHIN_DISCORD_SDK');
  static const MethodChannel channel = MethodChannel('mirushin/discord');

  /// Discord accepts five updates in 20 seconds.
  static const Duration _interval = Duration(seconds: 4);
  // The SDK can lose its connection without telling the app. Send an unchanged
  // activity again from time to time to restore it.
  static const Duration _repeatAfter = Duration(minutes: 1);
  static const Duration _retryAfterFailure = Duration(seconds: 30);

  @visibleForTesting
  static bool? debugSupported;

  static bool get isSupported =>
      debugSupported ??
      (_compiled &&
          !kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS));

  static bool get needsSignIn => defaultTargetPlatform == TargetPlatform.iOS;

  static SerialAsyncExecutor _operations = SerialAsyncExecutor();
  static Future<String?> Function()? _accessToken;
  static bool _enabled = false;
  static DiscordRpcPresence? _pending;
  static Map<String, Object?>? _shown;
  static DateTime? _shownAt;
  static DateTime? _nextAttempt;
  static Timer? _timer;

  static void attach({
    required Future<String?> Function() accessToken,
    required void Function(String name) onUser,
    required void Function() onRejected,
  }) {
    _accessToken = accessToken;
    channel.setMethodCallHandler((MethodCall call) async {
      switch (call.method) {
        case 'user':
          onUser(call.arguments as String);
        case 'rejected':
          _shown = null;
          onRejected();
      }
    });
  }

  static Future<DiscordTokens> signIn() => _tokens('signIn');

  static Future<DiscordTokens> refresh(String token) =>
      _tokens('refresh', token);

  static Future<DiscordTokens> _tokens(String method, [String? token]) async {
    try {
      final result = (await channel.invokeMapMethod<String, Object?>(
        method,
        token,
      ))!;
      return DiscordTokens(
        access: result['access']! as String,
        refresh: result['refresh']! as String,
        expiresAt: DateTime.now().toUtc().add(
          Duration(seconds: result['expiresIn']! as int),
        ),
      );
    } on PlatformException catch (error) {
      switch (error.code) {
        case 'cancelled':
          throw const DiscordSignInCancelled();
        case 'rejected':
          throw const DiscordSignInRejected();
      }
      rethrow;
    }
  }

  static Future<void> configure({required bool enabled}) async {
    _enabled = enabled;
    if (!enabled) await clear();
  }

  static Future<void> update(DiscordRpcPresence presence) async {
    if (!isSupported || !_enabled) return;
    _pending = presence;
    if (_timer?.isActive ?? false) return;
    final Duration wait =
        _nextAttempt?.difference(DateTime.now()) ?? Duration.zero;
    if (wait > Duration.zero) {
      _timer = Timer(wait, () => unawaited(_operations.run(_send)));
      return;
    }
    await _operations.run(_send);
  }

  static Future<void> _send() async {
    final DiscordRpcPresence? presence = _pending;
    if (presence == null || !_enabled) return;
    final Map<String, Object?> activity = DiscordActivity.of(presence).toJson();
    final DateTime? shownAt = _shownAt;
    if (shownAt != null &&
        DateTime.now().difference(shownAt) < _repeatAfter &&
        _same(activity, _shown)) {
      return;
    }
    _nextAttempt = DateTime.now().add(_interval);
    try {
      final String? token = await _accessToken?.call();
      if (token == null && needsSignIn) return;
      // A new chapter or another activity can replace this one during refresh.
      if (!identical(_pending, presence) || !_enabled) return;
      await channel.invokeMethod<void>('show', <String, Object?>{
        'token': token,
        'activity': activity,
      });
      _shown = activity;
      _shownAt = DateTime.now();
    } on Object {
      _nextAttempt = DateTime.now().add(_retryAfterFailure);
    }
  }

  static Future<void> clear() {
    _pending = null;
    _timer?.cancel();
    return _operations.run(() async {
      if (_shown == null) return;
      _shown = null;
      try {
        await channel.invokeMethod<void>('clear');
      } on Object {
        // Discord drops the activity when the connection closes.
      }
    });
  }

  // The start time is derived from the playback position, so it moves by a
  // second between updates of the same playback.
  static bool _same(Map<String, Object?> a, Map<String, Object?>? b) {
    if (b == null) return false;
    final Map<Object?, Object?>? x = a['timestamps'] as Map<Object?, Object?>?;
    final Map<Object?, Object?>? y = b['timestamps'] as Map<Object?, Object?>?;
    if ((x == null) != (y == null)) return false;
    if (x != null && y != null) {
      if (((x['start']! as int) - (y['start']! as int)).abs() > 2) return false;
      if ((x['end'] == null) != (y['end'] == null)) return false;
      if (x['end'] != null &&
          ((x['end']! as int) - (y['end']! as int)).abs() > 2) {
        return false;
      }
    }
    return '${<String, Object?>{...a, 'timestamps': null}}' ==
        '${<String, Object?>{...b, 'timestamps': null}}';
  }

  @visibleForTesting
  static void reset() {
    // Each widget test runs its timers and microtasks in a separate zone.
    _operations = SerialAsyncExecutor();
    _timer?.cancel();
    _timer = null;
    _accessToken = null;
    _enabled = false;
    _pending = null;
    _shown = null;
    _shownAt = null;
    _nextAttempt = null;
    debugSupported = null;
  }
}
