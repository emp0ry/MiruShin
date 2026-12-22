import 'dart:async';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/features/mirushin_id/application/automatic_connections.dart';
import 'package:mirushin/features/mirushin_id/application/connection_transfer.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';
import 'package:mirushin/features/mirushin_id/data/sealed_connections.dart';
import 'package:mirushin/features/mirushin_id/presentation/connection_sync.dart';
import 'package:supabase/supabase.dart';

import 'support/library_test_labels.dart';

const fan = ConnectionGroup.fanart, tmdb = ConnectionGroup.tmdb;
const first = {'key': 'first'}, second = {'key': 'second'};

class _Cloud {
  int reads = 0, revision = 0;
  String? sealed;
  Completer<void>? block;
  bool rejectWrite = false, rejectRead = false;
  Future<ConnectionSet> open(String key) =>
      SealedConnections.open(key, 'owner', revision, sealed!);
}

class _Client implements MirushinIdClient {
  _Client(this.cloud, {_Cloud? push}) : push = push ?? _Cloud();
  final _Cloud cloud;
  final _Cloud party = _Cloud();
  final _Cloud push;
  @override
  Future<ConnectionData> webPushConnections(
    String owner, {
    int? expected,
    String? sealed,
    bool erase = false,
  }) => _Client(
    push,
  ).connections(owner, expected: expected, sealed: sealed, erase: erase);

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
      if (cloud.rejectRead) throw StateError('Unavailable');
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

  group('Encrypted connections', () {
    // Widget tests use a fake clock that cannot advance WebCrypto promises.
    // encrypted_connections_test.dart exercises the browser provider directly.
    if (kIsWeb) {
      setUpAll(() => Cryptography.instance = DartCryptography.defaultInstance);
      tearDownAll(() => Cryptography.instance = Cryptography.defaultInstance);
    }
    late AutomaticConnections party, push;
    const webPush = ConnectionGroup.webPush;
    const pushPair = {
      'origin': 'https://push.test.workers.dev',
      'key': 'push-test-only',
    };
    const pair = ConnectionGroup.watchParty;
    const pairing = {'relayUrl': 'https://relay.example', 'key': 'test-only'};
    setUp(() async {
      party = AutomaticConnections(a, local, kind: ConnectionScope.party);
      await party.bind();
      push = AutomaticConnections(a, local, kind: ConnectionScope.webPush);
      if (kIsWeb) await push.bind();
      local.values[pair] = pairing;
    });
    tearDown(() => party.dispose());
    tearDown(() => push.dispose());

    Future<void> tap(WidgetTester tester, String label) async {
      final button = find.text(label).last;
      await tester.ensureVisible(button);
      await tester.pump();
      await tester.tap(button);
      // The underlying progress bar runs while the confirmation is open.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      if (find.byType(Dialog).evaluate().isEmpty) {
        await tester.pumpAndSettle();
      }
    }

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              LibraryTestLabels(),
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: Scaffold(
              body: SingleChildScrollView(
                key: const PageStorageKey('settings-connections'),
                child: ConnectionSync(
                  client: a,
                  owner: 'owner',
                  automatic: one,
                  partyAutomatic: party,
                  pushAutomatic: push,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(tester, 'Encrypted connections');
      expect(find.byType(ExpansionTile), findsOneWidget);
    }

    Future<void> enter(WidgetTester tester, String key, {int field = 0}) async {
      await tester.enterText(find.byType(TextField).at(field), key);
      await tester.pumpAndSettle();
    }

    testWidgets(
      'select all toggles only available groups and confirms one save for all copies',
      (tester) async {
        await open(tester);
        expect(find.text('Watch with Friends'), findsOneWidget);
        expect(find.text('Legacy Web'), kIsWeb ? findsOneWidget : findsNothing);
        expect(find.text('Web Push'), kIsWeb ? findsOneWidget : findsNothing);
        expect(one.accepts(webPush), isFalse);
        expect(party.accepts(webPush), isFalse);
        expect(push.accepts(webPush), kIsWeb);
        local.values[webPush] = pushPair;
        const legacyJs = {
          'origin': 'https://legacy.example',
          'key': 'dummy-legacy',
        };
        local.values[ConnectionGroup.legacyWeb] = legacyJs;
        final generated = tester
            .widget<TextField>(find.byType(TextField))
            .controller!
            .text;
        await tap(tester, 'Select all');
        expect(
          tester
              .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
              .where((w) => w.value == true)
              .length,
          kIsWeb ? 8 : 6,
        );
        expect(cloud.sealed, isNull);
        expect(a.party.sealed, isNull);
        await tap(tester, 'Deselect all');
        expect(
          tester
              .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
              .every((w) => w.value == false),
          isTrue,
        );
        await tap(tester, 'I saved the key outside MiruShin.');
        await tap(tester, 'Select all');
        await tap(tester, 'Save encrypted copy');
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(cloud.sealed, isNull);
        await tap(tester, 'Save encrypted copy');
        expect(await cloud.open(generated), {
          fan: first,
          tmdb: local.values[tmdb],
          if (kIsWeb) ConnectionGroup.legacyWeb: legacyJs,
        });
        expect(
          await SealedConnections.open(
            generated,
            party.scope('owner'),
            1,
            a.party.sealed!,
          ),
          {pair: pairing},
        );
        if (kIsWeb) {
          expect(await push.openCopy(generated, 'owner', 1, a.push.sealed!), {
            webPush: pushPair,
          });
          expect(a.push.sealed, isNot(contains('push-test-only')));
        } else {
          expect(a.push.sealed, isNull);
          expect(a.push.reads, 0);
        }
        expect(a.storage, isEmpty);
        local.values.clear();
        await enter(tester, generated);
        await tap(tester, 'Select all');
        await tap(tester, 'Restore selected');
        expect(find.textContaining('https://relay.example'), findsOneWidget);
        expect(find.textContaining('test-only'), findsNothing);
        expect(
          find.textContaining('https://push.test.workers.dev'),
          kIsWeb ? findsOneWidget : findsNothing,
        );
        await tap(tester, 'Restore selected');
        expect(local.values[pair], pairing);
        expect(
          local.values[ConnectionGroup.legacyWeb],
          kIsWeb ? legacyJs : null,
        );
        expect(local.values[webPush], kIsWeb ? pushPair : null);
        expect(local.values[fan], first);
      },
    );

    if (kIsWeb) {
      testWidgets(
        'different keys for three copies are checked before applying any group',
        (tester) async {
          final partyKey = SealedConnections.generateKey();
          final pushKey = SealedConnections.generateKey();
          cloud.revision = a.party.revision = a.push.revision = 1;
          cloud.sealed = await SealedConnections.seal(key, 'owner', 1, {
            fan: first,
          });
          a.party.sealed = await SealedConnections.seal(
            partyKey,
            party.scope('owner'),
            1,
            {pair: pairing},
          );
          a.push.sealed = await SealedConnections.seal(
            pushKey,
            push.scope('owner'),
            1,
            {webPush: pushPair},
          );
          local.values.clear();
          await open(tester);
          await enter(tester, key);
          await tap(tester, 'Select all');
          await enter(tester, partyKey, field: 1);
          await tap(tester, 'Restore selected');
          expect(local.values, isEmpty);
          expect(find.byType(AlertDialog), findsNothing);
          await enter(tester, pushKey, field: 2);
          await tap(tester, 'Restore selected');
          expect(find.textContaining('push-test-only'), findsNothing);
          await tap(tester, 'Restore selected');
          expect(local.values, {fan: first, pair: pairing, webPush: pushPair});
        },
      );

      test(
        'Web Push enrollment and disconnect are independent of the other copies',
        () async {
          local.values[webPush] = pushPair;
          await push.enable(key, {webPush}, 0);
          expect(a.push.revision, 1);
          expect(cloud.revision, 0);
          expect(a.party.revision, 0);
          expect(a.storage.containsKey('owner.session.webPush'), true);
          expect(await push.openCopy(key, 'owner', 1, a.push.sealed!), {
            webPush: pushPair,
          });
          final device = AutomaticConnections(
            _Client(cloud, push: a.push),
            other,
            kind: ConnectionScope.webPush,
          );
          addTearDown(device.dispose);
          await device.bind();
          expect(device.enabled, isFalse);
          expect(other.values, isEmpty);
          await device.enable(key, {webPush}, 1);
          expect(other.values[webPush], pushPair);
          other.values.clear();
          await device.sync();
          expect(device.issues[webPush], ConnectionIssue.disconnected);
          expect(other.values, isEmpty);
          await a.webPushConnections('owner', expected: 1, erase: true);
          await device.sync();
          expect(device.enabled, isFalse);
          expect(a.push.sealed, isNull);
          expect(local.values[webPush], pushPair);
        },
      );
    }

    testWidgets(
      'two old keys work and an incorrect second key cannot partially restore',
      (tester) async {
        final oldParty = SealedConnections.generateKey();
        cloud.revision = a.party.revision = 1;
        cloud.sealed = await SealedConnections.seal(key, 'owner', 1, {
          fan: first,
        });
        a.party.sealed = await SealedConnections.seal(
          oldParty,
          party.scope('owner'),
          1,
          {pair: pairing},
        );
        local.values.clear();
        await open(tester);
        await enter(tester, key);
        await tap(tester, 'Select all');
        await tap(tester, 'Restore selected');
        expect(local.values, isEmpty);
        expect(find.byType(AlertDialog), findsNothing);
        await enter(tester, oldParty, field: 1);
        await tap(tester, 'Restore selected');
        expect(find.byType(AlertDialog), findsOneWidget);
        a.party.revision++;
        await tap(tester, 'Restore selected');
        expect(
          local.values,
          isEmpty,
          reason: 'Second copy changed during confirmation',
        );
        a.party.revision--;
        await tap(tester, 'Restore selected');
        await tap(tester, 'Restore selected');
        expect(local.values, {fan: first, pair: pairing});
      },
    );

    testWidgets(
      'one consent enrolls both, changing groups preserves the other enrollment',
      (tester) async {
        await open(tester);
        await tap(tester, 'I saved the key outside MiruShin.');
        await tap(tester, 'Select all');
        await tap(tester, 'Sync connections automatically');
        expect(one.enabled || party.enabled, isFalse);
        await tap(tester, 'Enable automatic sync');
        expect(one.enabled && party.enabled, isTrue);
        expect(push.enabled, kIsWeb);
        expect(await one.savedKey(), await party.savedKey());
        expect(one.groups.contains(pair), isFalse);
        expect(party.groups, {pair});
        final enrollment = a.storage['owner.session'];
        await tap(tester, 'Watch with Friends');
        await tap(tester, 'Update automatic sync groups');
        await tap(tester, 'Enable automatic sync');
        expect(party.enabled, isFalse);
        expect(a.storage['owner.session'], enrollment);
        expect(push.enabled, kIsWeb);
        expect(a.party.sealed, isNotNull);
        await tap(tester, 'Sync connections automatically');
        expect(one.enabled, isFalse);
        expect(a.storage, isEmpty);
      },
    );

    testWidgets(
      'deleting a pairing copy preserves other connections and local credentials',
      (tester) async {
        cloud.revision = a.party.revision = 1;
        cloud.sealed = await SealedConnections.seal(key, 'owner', 1, {
          fan: first,
        });
        a.party.sealed = await SealedConnections.seal(
          key,
          party.scope('owner'),
          1,
          {pair: pairing},
        );
        await open(tester);
        await tap(tester, 'Delete cloud copy');
        await tap(tester, 'Watch with Friends');
        expect(a.party.sealed, isNotNull);
        await tap(tester, 'Delete cloud copy');
        expect(a.party.sealed, isNull);
        expect(await cloud.open(key), {fan: first});
        expect(local.values[pair], pairing);
      },
    );

    testWidgets('account changes during confirmation cancel both uploads', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, 'I saved the key outside MiruShin.');
      await tap(tester, 'Select all');
      await tap(tester, 'Save encrypted copy');
      a.connectionBinding = 'owner.newSession';
      await tap(tester, 'Save encrypted copy');
      expect(cloud.revision, 0);
      expect(a.party.revision, 0);
    });

    testWidgets(
      'missing party endpoint does not break manual sync or imply an empty copy',
      (tester) async {
        a.party.rejectRead = true;
        await open(tester);
        expect(
          find.textContaining('Could not load this cloud copy.'),
          findsOneWidget,
        );
        expect(find.text('Watch with Friends'), findsNothing);
        await tap(tester, 'I saved the key outside MiruShin.');
        await tap(tester, 'Select all');
        await tap(tester, 'Save encrypted copy');
        await tap(tester, 'Save encrypted copy');
        expect(cloud.revision, 1);
        expect(a.party.revision, 0);
        a.party.rejectRead = false;
        await tap(tester, 'Retry');
        expect(find.text('Watch with Friends'), findsOneWidget);
      },
    );
  });

  test(
    'pairing uses independent storage, revision, key scope and automatic enrollment',
    () async {
      final party = AutomaticConnections(a, local, kind: ConnectionScope.party);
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
      final secondDevice = AutomaticConnections(
        a,
        other,
        kind: ConnectionScope.party,
      );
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
