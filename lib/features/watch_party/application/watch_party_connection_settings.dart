import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../mirushin_id/data/id_session_store.dart'
    if (dart.library.js_interop) '../../mirushin_id/data/id_session_store_web.dart';
import '../../settings/data/workspace_preferences_store.dart';
import '../data/relay_api.dart';
import '../domain/relay_url.dart';
import '../domain/watch_party_models.dart';

export '../domain/relay_url.dart';

final watchPartyConnectionSettingsProvider =
    AsyncNotifierProvider<
      WatchPartyConnectionSettingsController,
      WatchPartyConnectionSettings
    >(WatchPartyConnectionSettingsController.new);

class WatchPartyConnectionSettings {
  const WatchPartyConnectionSettings({
    this.mode = WatchPartyConnectionMode.defaultConnection,
    this.relayUrl,
    this.paired = false,
  });

  final WatchPartyConnectionMode mode;
  final String? relayUrl;
  final bool paired;

  Map<String, Object?> toJson() => <String, Object?>{
    'mode': mode.name,
    if (relayUrl != null) 'relayUrl': relayUrl,
  };

  factory WatchPartyConnectionSettings.fromJson(Map<String, Object?> json) {
    final String? rawUrl = json['relayUrl'] as String?;
    String? normalizedUrl;
    if (rawUrl != null && rawUrl.isNotEmpty) {
      try {
        normalizedUrl = WatchPartyRelayUrl.parse(rawUrl).toString();
      } on FormatException {
        normalizedUrl = null;
      }
    }
    return WatchPartyConnectionSettings(
      mode:
          json['mode'] == WatchPartyConnectionMode.selfHostedRelay.name &&
              normalizedUrl != null
          ? WatchPartyConnectionMode.selfHostedRelay
          : WatchPartyConnectionMode.defaultConnection,
      relayUrl: normalizedUrl,
    );
  }
}

// A single protected record binds the key to the exact endpoint and mode.
// Invites, Drive restores and backups must never supply a signing destination.
class PartyPairingStore {
  static const _slot = 'watch-party.owner.v1';
  const PartyPairingStore();
  Future<String?> read() => const IdSessionStore().read(_slot);
  Future<void> write(String? value) =>
      const IdSessionStore().write(_slot, value);
}

final partyPairingStoreProvider = Provider((_) => const PartyPairingStore());
final partyRelayApiProvider = Provider((_) => WatchPartyRelayApi());

class WatchPartyConnectionSettingsController
    extends AsyncNotifier<WatchPartyConnectionSettings> {
  static const String _key = 'mirushin.watch_party.connection.v1';

  Future<Map<String, dynamic>?> capture() async {
    final raw = await ref.read(partyPairingStoreProvider).read();
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final relay = WatchPartyRelayUrl.parse(data['relayUrl'] as String);
    WatchPartyRelayApi.validatePairing(relay, data['key'] as String);
    return {
      'relayUrl': relay.toString(),
      'mode': WatchPartyConnectionSettings.fromJson(data).mode.name,
      'key': data['key'],
    };
  }

  @override
  Future<WatchPartyConnectionSettings> build() async {
    try {
      final saved = await capture();
      if (saved != null) return _public(saved);
    } on Object {
      // An unavailable secure store must not enable an unpaired Worker.
    }
    final prefs = await SharedPreferences.getInstance();
    try {
      final raw = prefs.getString(_key);
      if (raw != null) {
        final previous = WatchPartyConnectionSettings.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
        return WatchPartyConnectionSettings(relayUrl: previous.relayUrl);
      }
    } on Object {
      /* Ignore broken legacy preferences. */
    }
    return const WatchPartyConnectionSettings();
  }

  WatchPartyConnectionSettings _public(Map<String, dynamic> data) {
    final item = WatchPartyConnectionSettings.fromJson(data);
    return WatchPartyConnectionSettings(
      mode: item.mode,
      relayUrl: item.relayUrl,
      paired: true,
    );
  }

  Future<String> keyFor(Uri relay) async {
    final saved = await capture();
    if (saved == null || saved['relayUrl'] != relay.toString()) {
      throw const FormatException(
        'Enter the 64-character pairing key from your Worker.',
      );
    }
    return saved['key'] as String;
  }

  Future<void> saveRelay(
    String rawUrl,
    String pairingKey, {
    WatchPartyConnectionMode mode = WatchPartyConnectionMode.selfHostedRelay,
    bool Function()? current,
  }) async {
    final relay = WatchPartyRelayUrl.parse(rawUrl);
    final before = await capture();
    final key = pairingKey.trim().isEmpty && current == null
        ? await keyFor(relay)
        : pairingKey.trim();
    await ref.read(partyRelayApiProvider).testConnection(relay.toString(), key);
    final latest = await capture();
    if (!ref.mounted ||
        current?.call() == false ||
        jsonEncode(latest) != jsonEncode(before)) {
      throw StateError('Connection changed');
    }
    await _save({'relayUrl': relay.toString(), 'mode': mode.name, 'key': key});
  }

  Future<void> resetToDefault() => _save(null);
  // Switching transport never replaces the verified endpoint or forgets its key.
  Future<void> setMode(WatchPartyConnectionMode mode) async {
    final saved = await capture();
    if (saved == null) {
      if (mode == WatchPartyConnectionMode.selfHostedRelay) {
        throw StateError('Pair the Worker first');
      }
      return;
    }
    if (saved['mode'] != mode.name) await _save({...saved, 'mode': mode.name});
  }

  Future<void> _save(Map<String, dynamic>? data) async {
    await ref
        .read(partyPairingStoreProvider)
        .write(data == null ? null : jsonEncode(data));
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(_key)) await prefs.remove(_key);
    if (!ref.mounted) return;
    state = AsyncData(
      data == null ? const WatchPartyConnectionSettings() : _public(data),
    );
    ref.read(drivePreferencesRevisionProvider.notifier).changed();
  }
}
