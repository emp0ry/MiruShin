@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/persistence/indexed_preferences_web.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/core/security/id_session_store_web.dart';
import 'package:mirushin/core/security/platform_credentials_web.dart';
import 'package:mirushin/features/mirushin_id/data/legacy_js_pairing_web.dart';
import 'package:mirushin/features/watch_party/application/watch_party_connection_settings.dart';
import 'package:web/web.dart' as web;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final local = web.window.localStorage;
  const filler = 'test.storage.filler';

  void fillStorage() {
    addTearDown(() => local.removeItem(filler));
    var size = 0;
    for (var step = 512 * 1024; step >= 1; step >>= 1) {
      for (var i = 0; i < 32; i++) {
        try {
          local.setItem(filler, 'x' * (size + step));
          size += step;
        } on Object {
          break;
        }
      }
    }
    expect(() => local.setItem('test.full', '0' * 256), throwsA(anything));
  }

  test(
    'migrates typed preferences once and isolates cache, other apps and corrupt values',
    () async {
      const name = 'mirushin.test.preferences';
      const data = <String, Object>{
        'flutter.settings.flag': true,
        'flutter.settings.count': 7,
        'flutter.metadata.cache.example': 'cached',
        'flutter.example.list': ['a', 'б', '新'],
      };
      for (final entry in data.entries) {
        local.setItem(entry.key, jsonEncode(entry.value));
      }
      local.setItem('flutter.bad', '{');
      local.setItem('other.origin.key', 'unchanged');
      addTearDown(() {
        local.removeItem('flutter.bad');
        local.removeItem('other.origin.key');
        web.window.indexedDB.deleteDatabase(name);
      });
      final first = IndexedPreferences(name: name);
      expect(
        await first.getAll(),
        containsPair('flutter.example.list', data['flutter.example.list']),
      );
      for (final entry in data.entries) {
        expect((await first.getAll())[entry.key], entry.value);
        expect(local.getItem(entry.key), isNull);
      }
      expect(local.getItem('flutter.bad'), '{');
      fillStorage();
      expect(
        await first.setValue('String', 'flutter.settings.large', 'a' * 2048),
        isTrue,
      );
      final reopened = IndexedPreferences(name: name);
      expect((await reopened.getAll())['flutter.settings.large'], 'a' * 2048);
      await reopened.clearWithPrefix('flutter.metadata.cache.');
      expect(
        await first.getAll(),
        isNot(contains('flutter.metadata.cache.example')),
      );
      expect((await first.getAll())['flutter.settings.count'], 7);
      await first.remove('flutter.settings.count');
      expect(
        await reopened.getAll(),
        isNot(contains('flutter.settings.count')),
      );
      expect(local.getItem('other.origin.key'), 'unchanged');
    },
  );

  test(
    'token migration, renewal and sign-out work with localStorage full',
    () async {
      const key = 'mirushin-test-token';
      const legacy = FlutterSecureStorage();
      FlutterSecureStorage.setMockInitialValues({key: 'old'});
      addTearDown(() => writeCredential(legacy, key, null));
      fillStorage();
      expect(await readCredential(legacy, key), 'old');
      expect(await legacy.read(key: key), isNull);
      await writeCredential(legacy, key, 'renewed');
      expect(await readCredential(legacy, key), 'renewed');
      await writeCredential(legacy, key, null);
      expect(await readCredential(legacy, key), isNull);
    },
  );

  test(
    'Legacy JS migrates host grants separately from ID export and Watch with Friends',
    () async {
      const slot = LegacyJsNames.connectionSlot;
      const party = PartyPairingStore();
      const store = IdSessionStore();
      final data = {
        'origin': 'https://worker.demo.workers.dev',
        'key': 'ab' * 32,
        'hosts': ['example.org'],
        'direct': [
          {'host': 'example.org', 'id': 'module', 'code': 'cd' * 32},
        ],
      };
      await store.write(slot, null);
      local.setItem(slot, jsonEncode(data));
      addTearDown(() async {
        await party.write(null);
        await store.write(slot, null);
        local.removeItem(slot);
        globalContext.delete('miruLegacyJs'.toJS);
      });
      fillStorage();
      await party.write('separate-pairing');
      JSFunction? read, write;
      globalContext['miruLegacyJs'] = JSObject()
        ..['initialize'] = ((JSFunction r, JSFunction w) {
          read = r;
          write = w;
          return Future<JSAny?>.value().toJS;
        }).toJS;
      await initializeLegacyJsPairing();
      Future<String?> readRecord() async {
        final raw =
            await (read!.callAsFunction(null) as JSPromise<JSString?>).toDart;
        return raw?.toDart;
      }

      expect(jsonDecode((await readRecord())!), data);
      expect(local.getItem(slot), isNull);
      expect(await readLegacyJsPairing(), {
        'origin': data['origin'],
        'key': data['key'],
      });
      fillStorage();
      await (write!.callAsFunction(
                null,
                jsonEncode({...data, 'direct': []}).toJS,
              )
              as JSPromise<JSAny?>)
          .toDart;
      expect(jsonDecode((await readRecord())!)['direct'], isEmpty);
      await (write!.callAsFunction(null, null) as JSPromise<JSAny?>).toDart;
      expect(await readLegacyJsPairing(), isNull);
      expect(await party.read(), 'separate-pairing');
    },
  );
}
