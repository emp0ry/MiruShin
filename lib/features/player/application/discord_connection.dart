import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/security/app_secure_storage.dart';
import '../../settings/application/settings_state.dart';
import '../data/discord_mobile_presence.dart';

class DiscordSession {
  const DiscordSession({
    required this.access,
    required this.refresh,
    required this.expiresAt,
    this.name = '',
  });

  factory DiscordSession.fromJson(Map<String, dynamic> json) {
    final session = DiscordSession(
      access: json['access'] as String,
      refresh: json['refresh'] as String,
      expiresAt: DateTime.parse(json['expiresAt'] as String).toUtc(),
      name: json['name'] as String? ?? '',
    );
    if (session.access.isEmpty || session.refresh.isEmpty) {
      throw const FormatException();
    }
    return session;
  }

  final String access;
  final String refresh;
  final DateTime expiresAt;
  final String name;

  Map<String, dynamic> toJson() => {
    'access': access,
    'refresh': refresh,
    'expiresAt': expiresAt.toUtc().toIso8601String(),
    'name': name,
  };
}

class DiscordConnection {
  const DiscordConnection({
    this.session,
    this.busy = false,
    this.failed = false,
    this.rejected = false,
  });

  final DiscordSession? session;
  final bool busy;
  final bool failed;

  /// Discord no longer accepts this sign-in. It stays stored so that MiruShin
  /// ID can replace it with a newer one from another device.
  final bool rejected;
}

final discordConnectionProvider =
    NotifierProvider<DiscordConnectionController, DiscordConnection>(
      DiscordConnectionController.new,
    );

class DiscordConnectionController extends Notifier<DiscordConnection> {
  static const _refreshBefore = Duration(days: 1);

  final AppSecureStorage _storage = const AppSecureStorage();
  late Future<void> ready;
  Future<String?>? _refreshing;

  @override
  DiscordConnection build() {
    if (!DiscordMobilePresence.isSupported) {
      ready = Future<void>.value();
      return const DiscordConnection();
    }
    DiscordMobilePresence.attach(
      accessToken: accessToken,
      onUser: (name) {
        final session = state.session;
        if (session == null || session.name == name) return;
        unawaited(
          _save(
            DiscordSession(
              access: session.access,
              refresh: session.refresh,
              expiresAt: session.expiresAt,
              name: name,
            ),
          ),
        );
      },
      onRejected: _reject,
    );
    ready = Future<void>.microtask(_load);
    return const DiscordConnection();
  }

  Future<void> _load() async {
    try {
      final raw = await _storage.readDiscordSession();
      if (!ref.mounted || raw == null) return;
      state = DiscordConnection(
        session: DiscordSession.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        ),
      );
    } on Object {
      if (ref.mounted) state = const DiscordConnection(failed: true);
    }
  }

  Future<void> _save(DiscordSession? session) async {
    await _storage.writeDiscordSession(
      session == null ? '' : jsonEncode(session.toJson()),
    );
    if (ref.mounted) state = DiscordConnection(session: session);
  }

  void _reject() {
    if (ref.mounted && state.session != null) {
      state = DiscordConnection(session: state.session, rejected: true);
    }
  }

  Future<void> signIn() async {
    await ready;
    if (state.busy) return;
    final previous = state;
    state = DiscordConnection(session: previous.session, busy: true);
    try {
      final tokens = await DiscordMobilePresence.signIn();
      await _save(_session(tokens));
      if (ref.mounted) {
        ref.read(settingsProvider.notifier).setDiscordRpcEnabled(true);
      }
    } on DiscordSignInCancelled {
      if (ref.mounted) state = previous;
    } on Object {
      if (ref.mounted) {
        state = DiscordConnection(
          session: previous.session,
          rejected: previous.rejected,
          failed: true,
        );
      }
    }
  }

  Future<void> signOut() async {
    await ready;
    await DiscordMobilePresence.clear();
    await _save(null);
  }

  /// Saves a sign-in from another device.
  Future<void> restore(DiscordSession session) async {
    await ready;
    await DiscordMobilePresence.clear();
    await _save(session);
  }

  /// A token that Discord still accepts, or null without a usable sign-in.
  Future<String?> accessToken() async {
    await ready;
    final session = state.session;
    if (session == null || state.rejected) return null;
    final now = DateTime.now().toUtc();
    if (session.expiresAt.isAfter(now.add(_refreshBefore))) {
      return session.access;
    }
    return _refreshing ??= _refresh(
      session,
      now,
    ).whenComplete(() => _refreshing = null);
  }

  Future<String?> _refresh(DiscordSession session, DateTime now) async {
    try {
      final tokens = await DiscordMobilePresence.refresh(session.refresh);
      if (!ref.mounted) return null;
      // A sign-out or a restored sign-in wins over this refresh.
      if (state.session?.refresh != session.refresh) {
        return state.session?.access;
      }
      await _save(_session(tokens, name: session.name));
      return tokens.access;
    } on DiscordSignInRejected {
      if (ref.mounted && state.session?.refresh == session.refresh) _reject();
      return null;
    } on Object {
      return session.expiresAt.isAfter(now) ? session.access : null;
    }
  }

  static DiscordSession _session(DiscordTokens tokens, {String name = ''}) =>
      DiscordSession(
        access: tokens.access,
        refresh: tokens.refresh,
        expiresAt: tokens.expiresAt,
        name: name,
      );
}
