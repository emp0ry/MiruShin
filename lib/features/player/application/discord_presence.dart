import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../settings/application/settings_state.dart';
import '../data/discord_rpc_service.dart';
import 'discord_connection.dart';
import 'player_settings.dart';

final discordPresenceProvider = Provider<DiscordPresence>((ref) {
  final presence = DiscordPresence._(ref);
  ref.onDispose(() => DiscordRpcService.dispose().ignore());
  return presence;
});

/// Discord has one activity per app. A foreground reader owns that slot even
/// when its title is private. The mini player can keep updating underneath.
class DiscordPresence {
  DiscordPresence._(this._ref);

  final Ref _ref;
  DiscordRpcPresence? _playback;
  Object? _reader;
  int _revision = 0;

  void playback(DiscordRpcPresence? activity) {
    _playback = activity;
    if (_reader == null) _publish(activity).ignore();
  }

  void reading(Object owner, DiscordRpcPresence? activity) {
    _reader = owner;
    _publish(activity).ignore();
  }

  void closeReader(Object owner) {
    if (!identical(owner, _reader)) return;
    _reader = null;
    _publish(_playback).ignore();
  }

  Future<void> _publish(DiscordRpcPresence? activity) async {
    final revision = ++_revision;
    if (!_ref.mounted) return;
    if (activity == null) {
      await DiscordRpcService.clearActivity();
      return;
    }
    final enabled = _ref.read(settingsProvider).discordRpcEnabled;
    final settings = _ref.read(playerSettingsProvider).value;
    final share = _reader == null
        ? settings?.discordRpcEnabled ?? true
        : settings?.readerDiscordRpcEnabled ?? false;
    await DiscordRpcService.configure(
      appEnabled: enabled,
      playerEnabled: share,
    );
    if (!enabled || !share || !_ref.mounted || revision != _revision) return;
    _ref.read(discordConnectionProvider);
    await DiscordRpcService.updatePresence(activity);
  }
}
