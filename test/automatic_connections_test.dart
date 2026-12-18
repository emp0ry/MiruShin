import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/mirushin_id/application/automatic_connections.dart';
import 'package:mirushin/features/mirushin_id/application/connection_transfer.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';
import 'package:mirushin/features/mirushin_id/data/sealed_connections.dart';
import 'package:supabase/supabase.dart';

const fan = ConnectionGroup.fanart, tmdb = ConnectionGroup.tmdb;
const first = {'key': 'first'}, second = {'key': 'second'};

class _Cloud {
  int reads = 0, revision = 0;
  String? sealed;
  Completer<void>? block;
  bool rejectWrite = false;
  Future<ConnectionSet> open(String key) =>
      SealedConnections.open(key, 'owner', revision, sealed!);
}

class _Client implements MirushinIdClient {
  _Client(this.cloud);
  final _Cloud cloud;
  final _Cloud party = _Cloud();
  @override
  Future<ConnectionData> partyConnections(
    String owner, {
    int? expected,
    String? sealed,
    bool erase = false,
  }) => _Client(
    party,
  ).connections(owner, expected: expected, sealed: sealed, erase: erase);
  final storage = <String, String>{};
  @override
  String? connectionBinding = 'owner.session';
  @override
  User? get user => connectionBinding == null
      ? null
      : const User(
          id: 'owner',
          appMetadata: {},
          userMetadata: {},
          aud: 'authenticated',
          createdAt: '',
        );
  @override
  Future<String?> readConnectionRecord(String slot) async => storage[slot];
  @override
  Future<void> writeConnectionRecord(String slot, String? value) async {
    if (value == null) {
      storage.remove(slot);
    } else {
      storage[slot] = value;
    }
  }

  @override
  Future<ConnectionData> connections(
    String owner, {
    int? expected,
    String? sealed,
    bool erase = false,
  }) async {
    if (expected != null) {
      if (expected != cloud.revision || cloud.rejectWrite) {
        throw StateError('409');
      }
      cloud.revision++;
      cloud.sealed = sealed;
    } else {
      cloud.reads++;
      await cloud.block?.future;
    }
    return {'revision': cloud.revision, 'sealed': cloud.sealed};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Local implements ConnectionTransfer {
  final values = <ConnectionGroup, ConnectionData>{};
  @override
  Future<ConnectionData?> capture(ConnectionGroup group) async => values[group];
  @override
  Future<void> restore(
    ConnectionGroup group,
    ConnectionData data,
    bool Function() current,
  ) async {
    expect(current(), isTrue);
    values[group] = data;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Cloud cloud;
  late _Client a, b;
  late _Local local, other;
  late String key;
  late AutomaticConnections one, two;
  setUp(() async {
    cloud = _Cloud();
    a = _Client(cloud);
    b = _Client(cloud);
    local = _Local();
    other = _Local();
    local.values[fan] = first;
    local.values[tmdb] = {'token': 'excluded'};
    key = SealedConnections.generateKey();
    one = AutomaticConnections(a, local);
    two = AutomaticConnections(b, other);
    await one.bind();
    await two.bind();
  });
  tearDown(() {
    one.dispose();
    two.dispose();
  });

  test(
    'pairing uses independent storage, revision, key scope and automatic enrollment',
    () async {
      final party = AutomaticConnections(a, local, partyOnly: true);
      addTearDown(party.dispose);
      await party.bind();
      local.values[ConnectionGroup.watchParty] = {
        'key': 'pairing-value',
        'relayUrl': 'https://worker.example',
        'mode': 'selfHostedRelay',
      };
      await one.enable(key, {fan}, 0);
      await party.enable(key, {ConnectionGroup.watchParty}, 0);
      expect(one.enabled, isTrue);
      expect(party.enabled, isTrue);
      expect(await cloud.open(key), {fan: first});
      expect(a.party.sealed, isNot(contains('pairing-value')));
      await expectLater(a.party.open(key), throwsA(anything));
      expect(
        (await SealedConnections.open(
          key,
          party.scope('owner'),
          1,
          a.party.sealed!,
        )).keys,
        [ConnectionGroup.watchParty],
      );
      final secondDevice = AutomaticConnections(a, other, partyOnly: true);
      addTearDown(secondDevice.dispose);
      await secondDevice.bind();
      await secondDevice.enable(key, {ConnectionGroup.watchParty}, 1);
      expect(
        other.values[ConnectionGroup.watchParty],
        local.values[ConnectionGroup.watchParty],
      );
      await secondDevice.disable();
      await one.sync();
      expect(one.enabled, isTrue);
      expect(cloud.revision, 1);
    },
  );
  test(
    'no enrollment, no requests; restart follows opt-in and eligible groups only',
    () async {
      await one.sync();
      expect(cloud.reads, 0);
      await one.enable(key, {fan}, 0);
      expect(await cloud.open(key), {fan: first});
      expect(cloud.sealed, isNot(contains(key)));
      one.dispose();
      local.values[fan] = second;
      one = AutomaticConnections(a, local);
      await one.bind();
      expect(one.enabled, isTrue);
      expect(await cloud.open(key), {fan: second});
      await one.sync();
      expect(cloud.revision, 2);
      await one.disable();
      expect(a.storage, isEmpty);
      local.values[fan] = first;
      await one.sync();
      expect(cloud.revision, 2);
    },
  );
  test(
    'wrong key never persists; device B restores and pushes without erasing other groups',
    () async {
      await one.enable(key, {fan, tmdb}, 0);
      await expectLater(
        two.enable(SealedConnections.generateKey(), {fan}, 1),
        throwsA(anything),
      );
      expect(b.storage, isEmpty);
      await two.enable(key, {fan}, 1);
      expect(other.values, {fan: first});
      other.values[fan] = second;
      await two.sync();
      expect((await cloud.open(key))[tmdb], local.values[tmdb]);
      await one.sync();
      expect(local.values[fan], second);
      expect(cloud.revision, 2);
    },
  );
  test(
    'a stale write retries without hiding conflicts; disconnect remains local',
    () async {
      await one.enable(key, {fan}, 0);
      await two.enable(key, {fan}, 1);
      local.values[fan] = second;
      cloud.rejectWrite = true;
      await one.sync();
      expect(one.failed, isTrue);
      cloud.rejectWrite = false;
      await one.sync();
      expect(one.failed, isFalse);
      other.values[fan] = {'key': 'third'};
      await two.sync();
      expect(two.issues[fan], ConnectionIssue.conflict);
      expect((await cloud.open(key))[fan], second);
      other.values.remove(fan);
      await two.sync();
      expect(two.issues[fan], ConnectionIssue.disconnected);
      expect(other.values, isEmpty);
    },
  );
  test('erased copy is not recreated on another device', () async {
    await one.enable(key, {fan}, 0);
    await two.enable(key, {fan}, 1);
    await a.connections('owner', expected: 1, erase: true);
    other.values[fan] = second;
    await two.sync();
    expect(cloud.sealed, isNull);
    expect(two.enabled, isFalse);
    expect(b.storage, isEmpty);
  });
  test('sign-out cancels in-flight sync and forgets this device', () async {
    await one.enable(key, {fan}, 0);
    local.values[fan] = second;
    cloud.block = Completer();
    final running = one.sync();
    await Future<void>.delayed(Duration.zero);
    a.connectionBinding = null;
    await one.bind();
    cloud.block!.complete();
    await running;
    expect(cloud.revision, 1);
    expect(a.storage, isEmpty);
    expect(one.enabled, isFalse);
  });
  test(
    'hidden devices pause; another tab disabling revokes consent before write',
    () async {
      await one.enable(key, {fan}, 0);
      one.pause();
      final reads = cloud.reads;
      local.values[fan] = second;
      await one.sync();
      expect(cloud.reads, reads);
      one.resume();
      cloud.block = Completer();
      final running = one.sync();
      await Future<void>.delayed(Duration.zero);
      a.storage.clear();
      cloud.block!.complete();
      await running;
      expect(one.enabled, isFalse);
      expect(cloud.revision, 1);
    },
  );
}
