import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../../core/platform/retired_drive_sync.dart';
import '../../player/data/discord_mobile_presence.dart';
import '../data/mirushin_id_client.dart';
import '../data/sealed_connections.dart';
import 'connection_transfer.dart';

enum ConnectionIssue { conflict, disconnected, unavailable }

// A stable digest detects local changes even across restarts. Keep separate
// local and remote baselines: a restore can merge trackers or renew tokens.
String? _digest(ConnectionData? data) {
  if (data == null) return null;
  Object? sorted(Object? value) {
    if (value is List) return value.map(sorted).toList();
    if (value is Map<String, dynamic>) {
      return {
        for (final key in value.keys.toList()..sort()) key: sorted(value[key]),
      };
    }
    return value;
  }

  return sha256.convert(utf8.encode(jsonEncode(sorted(data)))).toString();
}

// Each new group unknown to older clients has its own cloud record, key
// context and consent. Keep the original main and party identifiers stable.
enum ConnectionScope { main, party, webPush, discord }

class AutomaticConnections extends ChangeNotifier {
  AutomaticConnections(
    this.client,
    this.transfer, {
    this.kind = ConnectionScope.main,
  });

  final ConnectionScope kind;
  String? get _session {
    final value = client.connectionBinding;
    return value == null || kind == ConnectionScope.main
        ? value
        : '$value.${kind.name}';
  }

  String scope(String owner) => switch (kind) {
    ConnectionScope.main => owner,
    ConnectionScope.party => 'watch-party/$owner',
    ConnectionScope.webPush => 'web-push/$owner',
    ConnectionScope.discord => 'discord/$owner',
  };

  bool owns(ConnectionGroup group) =>
      kind ==
      switch (group) {
        ConnectionGroup.watchParty => ConnectionScope.party,
        ConnectionGroup.webPush => ConnectionScope.webPush,
        ConnectionGroup.discord => ConnectionScope.discord,
        _ => ConnectionScope.main,
      };

  bool accepts(ConnectionGroup group) =>
      owns(group) &&
      switch (group) {
        ConnectionGroup.legacyWeb || ConnectionGroup.webPush => kIsWeb,
        // Computers reach Discord through its desktop app, without a sign-in.
        ConnectionGroup.discord => DiscordMobilePresence.isSupported,
        _ => true,
      };

  Future<Map<String, dynamic>> snapshotFor(
    String owner, {
    int? expected,
    String? sealed,
    bool erase = false,
  }) {
    final request = switch (kind) {
      ConnectionScope.main => client.connections,
      ConnectionScope.party => client.partyConnections,
      ConnectionScope.webPush => client.webPushConnections,
      ConnectionScope.discord => client.discordConnections,
    };
    return request(owner, expected: expected, sealed: sealed, erase: erase);
  }

  Future<ConnectionSet> openCopy(
    String key,
    String owner,
    int revision,
    String sealed,
  ) async {
    final data = await SealedConnections.open(
      key,
      scope(owner),
      revision,
      sealed,
    );
    if (!data.keys.every(owns)) {
      throw const FormatException('Invalid connection scope');
    }
    return data;
  }

  final MirushinIdClient client;
  final ConnectionTransfer transfer;
  String? _owner, _binding, _lease;
  // Other tabs share storage but can have older in-memory credentials. Compare
  // against the last state this tab actually applied, not another tab's writes.
  String? _localBaseline;
  int _epoch = 0;
  Timer? _poll, _debounce;
  bool _disposed = false, _foreground = true, _running = false;
  bool get running => _running;
  bool get enabled => _lease != null && _current;
  bool get _current =>
      !_disposed &&
      _owner != null &&
      _binding != null &&
      _session == _binding &&
      client.user?.id == _owner;
  Set<ConnectionGroup> _groups = const {};
  Set<ConnectionGroup> get groups => _groups;
  final issues = <ConnectionGroup, ConnectionIssue>{};
  bool failed = false;
  bool needsKey = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _reset() {
    _epoch++;
    _poll?.cancel();
    _debounce?.cancel();
    _lease = null;
    _localBaseline = null;
    _groups = const {};
    _running = false;
    failed = needsKey = false;
    issues.clear();
  }

  // Bind once per sign-in, not per access-token refresh or widget rebuild.
  Future<void> bind() async {
    final binding = _session;
    if (_disposed || _binding == binding) return;
    final previous = _binding;
    _reset();
    _owner = client.user?.id;
    _binding = binding;
    final epoch = _epoch;
    _notify();
    try {
      if (previous != null) await _forget(previous);
      if (binding == null || epoch != _epoch || !_current) return;
      final raw = await client.readConnectionRecord(binding);
      if (epoch != _epoch || !_current || raw == null) return;
      final record = jsonDecode(raw) as ConnectionData;
      if (_groupsOf(record).isEmpty) {
        // Only the removed Google Drive group was selected.
        await _forget(binding);
        return;
      }
      _activate(record);
      await sync();
    } on Object {
      if (epoch == _epoch) {
        failed = true;
        _notify();
      }
    }
  }

  static Set<ConnectionGroup> _groupsOf(ConnectionData record) =>
      (record['groups'] as List)
          .cast<String>()
          .where((name) => name != RetiredDriveSync.connectionGroup)
          .map(ConnectionGroup.fromStoredName)
          .toSet();

  void _activate(ConnectionData record) {
    final groups = _groupsOf(record);
    if (groups.isEmpty || !groups.every(accepts)) {
      throw const FormatException();
    }
    _groups = Set.unmodifiable(groups);
    _lease = record['lease'] as String;
    _schedule();
    _notify();
  }

  void _schedule() {
    _poll?.cancel();
    if (_foreground && enabled) {
      _poll = Timer.periodic(
        const Duration(minutes: 2),
        (_) => unawaited(sync()),
      );
    }
  }

  void pause() {
    _foreground = false;
    _poll?.cancel();
    _debounce?.cancel();
  }

  void resume() {
    _foreground = true;
    _schedule();
    changed();
  }

  void changed() {
    if (!enabled || !_foreground) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 5), () => unawaited(sync()));
  }

  // Call only after the user confirms this exact selection and snapshot.
  Future<void> enable(
    String key,
    Set<ConnectionGroup> groups,
    int revision,
  ) async {
    if (!_current || groups.isEmpty || _running || !groups.every(accepts)) {
      throw StateError('Unavailable');
    }
    final epoch = _epoch, binding = _binding!, owner = _owner!;
    final snapshot = await snapshotFor(owner);
    if (snapshot['revision'] != revision) throw StateError('Snapshot changed');
    final sealed = snapshot['sealed'] as String?;
    if (sealed != null) {
      await openCopy(key, owner, revision, sealed);
    } else {
      SealedConnections.validateKey(key);
    }
    if (!_current || epoch != _epoch || _running) {
      throw StateError('Account changed');
    }
    final previous = _lease;
    final record = <String, dynamic>{
      'lease': const Uuid().v4(),
      'key': key,
      'groups': groups.map((g) => g.storedName).toList(),
      // An empty copy can be created only at the revision explicitly seen.
      if (sealed == null) 'createAt': revision,
    };
    final stored = await client.readConnectionRecord(binding);
    if (!_current ||
        epoch != _epoch ||
        _running ||
        (stored == null ? null : jsonDecode(stored)['lease']) != previous) {
      throw StateError('Consent changed');
    }
    await client.writeConnectionRecord(binding, jsonEncode(record));
    if (!_current || epoch != _epoch) {
      if (!_disposed) await _forget(binding, only: record['lease'] as String);
      return;
    }
    _reset();
    _activate(record);
    if (previous != null) await _discardBaseline(binding, previous);
    await sync();
  }

  Future<void> _discardBaseline(String binding, String lease) async {
    try {
      await client.writeConnectionRecord('$binding.$lease', null);
    } on Object {
      // This separate record contains only hashes. It cannot re-enable sync.
    }
  }

  Future<void> _forget(String binding, {String? only}) async {
    final raw = await client.readConnectionRecord(binding);
    if (raw == null) return;
    final lease = jsonDecode(raw)['lease'] as String;
    if (only != null && only != lease) return;
    await client.writeConnectionRecord(binding, null);
    await _discardBaseline(binding, lease);
  }

  Future<void> disable() async {
    final binding = _binding;
    _reset();
    _notify();
    if (binding != null) {
      try {
        await _forget(binding);
      } on Object {
        // An unreadable encrypted record must still be removable.
        await client.writeConnectionRecord(binding, null);
      }
    }
  }

  Future<ConnectionData> _consent() async {
    if (!enabled) throw StateError('Disabled');
    final epoch = _epoch;
    final raw = await client.readConnectionRecord(_binding!);
    if (epoch != _epoch || !enabled) throw StateError('Disabled');
    final record = raw == null ? null : jsonDecode(raw) as ConnectionData;
    if (record == null || record['lease'] != _lease) {
      _reset();
      _notify();
      throw StateError('Consent changed');
    }
    return record;
  }

  Future<String> savedKey() async => (await _consent())['key'] as String;

  Future<void> sync() async {
    if (_running || !enabled || !_foreground) return;
    final epoch = _epoch;
    _running = true;
    _notify();
    try {
      await _sync(epoch);
      if (epoch == _epoch) failed = false;
    } on Object {
      // Leave the previous baseline intact for offline retries and HTTP 409.
      if (_epoch == epoch) failed = true;
    } finally {
      if (_epoch == epoch) {
        _running = false;
        _notify();
      }
    }
  }

  Future<void> _sync(int epoch) async {
    bool current() => _epoch == epoch && enabled && _foreground;
    final owner = _owner!, slot = '$_binding.$_lease';
    final consent = await _consent();
    final key = consent['key'] as String;
    final previous = _localBaseline ?? await client.readConnectionRecord(slot);
    final base = previous == null
        ? <String, dynamic>{}
        : jsonDecode(previous) as ConnectionData;
    if (!current()) return;
    final snapshot = await snapshotFor(owner);
    if (!current()) return;
    final revision = snapshot['revision'] as int;
    final sealed = snapshot['sealed'] as String?;
    if (sealed == null && consent['createAt'] != revision) {
      // Another device explicitly erased the cloud copy. Never repopulate it.
      await disable();
      return;
    }
    final ConnectionSet data;
    try {
      data = sealed == null ? {} : await openCopy(key, owner, revision, sealed);
    } on Object {
      if (current()) {
        await disable();
        needsKey = true;
        _notify();
      }
      return;
    }
    if (!current()) return;
    final next = {...base};
    final pending = <ConnectionGroup, ConnectionIssue>{};
    var upload = false;
    for (final group in _groups) {
      if (!current()) return;
      try {
        final local = await transfer.capture(group);
        if (!current()) return;
        final cloud = data[group];
        var l = _digest(local), r = _digest(cloud);
        final old = base[group.storedName] as Map?;
        final edited = old != null && old['local'] != l;
        final incoming = old == null || old['cloud'] != r;
        if (l != r && (edited || incoming)) {
          if (local == null && old?['local'] != null) {
            // A disconnect on this device must not silently log it back in.
            pending[group] = ConnectionIssue.disconnected;
            continue;
          }
          if (edited && incoming) {
            pending[group] = ConnectionIssue.conflict;
            continue;
          }
          if (incoming && cloud != null) {
            await _consent();
            if (!current()) return;
            if (_digest(await transfer.capture(group)) != l) {
              pending[group] = ConnectionIssue.conflict;
              continue;
            }
            if (!current()) return;
            await transfer.restore(group, cloud, current);
            if (!current()) return;
            l = _digest(await transfer.capture(group));
          } else if (local != null) {
            data[group] = local;
            r = l;
            upload = true;
          }
        }
        next[group.storedName] = {'local': l, 'cloud': r};
      } on Object {
        pending[group] = ConnectionIssue.unavailable;
      }
    }
    if (!current()) return;
    if (upload) {
      final encrypted = await SealedConnections.seal(
        key,
        scope(owner),
        revision + 1,
        data,
      );
      if (!current()) return;
      await _consent();
      if (!current()) return;
      await snapshotFor(owner, expected: revision, sealed: encrypted);
    }
    if (!current()) return;
    final encoded = jsonEncode(next);
    if (encoded != previous) {
      // Delayed work can only update this enrollment's hashes, never its key.
      await client.writeConnectionRecord(slot, encoded);
    }
    if (current()) {
      _localBaseline = encoded;
      issues
        ..clear()
        ..addAll(pending);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _reset();
    super.dispose();
  }
}
