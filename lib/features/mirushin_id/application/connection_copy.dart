import '../data/sealed_connections.dart';
import 'automatic_connections.dart';

/// One revision in one authenticated scope. The UI can select groups from
/// several copies without exposing new groups to older clients.
class ConnectionCopy {
  ConnectionCopy._(this.sync, this.owner, ConnectionData snapshot)
    : revision = snapshot['revision'] as int,
      _sealed = snapshot['sealed'] as String?;

  final AutomaticConnections sync;
  final String owner;
  final int revision;
  final String? _sealed;
  bool get exists => _sealed != null;

  static Future<ConnectionCopy> read(
    AutomaticConnections sync,
    String owner,
  ) async => ConnectionCopy._(sync, owner, await sync.snapshotFor(owner));

  Future<ConnectionSet> open(String key) async {
    if (!exists) {
      SealedConnections.validateKey(key);
      return {};
    }
    return sync.openCopy(key, owner, revision, _sealed!);
  }

  Future<void> checkCurrent() async {
    final latest = await sync.snapshotFor(owner);
    if (latest['revision'] != revision || latest['sealed'] != _sealed) {
      throw StateError('Snapshot changed');
    }
  }

  Future<ConnectionCopy> save(String sealed) async => ConnectionCopy._(
    sync,
    owner,
    await sync.snapshotFor(owner, expected: revision, sealed: sealed),
  );

  Future<void> erase() =>
      sync.snapshotFor(owner, expected: revision, erase: true);
}

/// Short-lived, never persisted. Open every selected copy before asking for
/// consent so a wrong legacy recovery key cannot cause a partial restore.
class OpenConnectionCopy {
  OpenConnectionCopy(this.copy, this.groups, this.key, this.data);

  final ConnectionCopy copy;
  final Set<ConnectionGroup> groups;
  final String key;
  final ConnectionSet data;

  Future<String> seal() => SealedConnections.seal(
    key,
    copy.sync.scope(copy.owner),
    copy.revision + 1,
    data,
  );
}
