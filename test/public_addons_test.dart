import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:mirushin/features/mirushin_id/application/portable_journal.dart';
import 'package:mirushin/features/mirushin_id/application/public_addon.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  PublicAddon? candidate(
    String url, {
    bool configured = false,
    bool local = false,
  }) => PublicAddon.candidate(
    url: url,
    installationKey: 'f' * 64,
    extended: true,
    local: local,
    configurable: configured,
    rank: 4,
    enabled: true,
  );
  const url = 'https://example.org/manifest.json';
  test('Only exact root manifests are eligible to offer for consent', () {
    for (final value in [
      'http://example.org/manifest.json',
      'https://example.org/abc/manifest.json',
      'https://example.org/%2e/manifest.json',
      'https://u@example.org/manifest.json',
      'https://test.example.org/manifest.json',
      'https://127.0.0.1/manifest.json',
      'https://example.local/manifest.json',
      'https://example.org:443/manifest.json',
      'https://xn--test.net/manifest.json',
      '$url?query',
      '$url#fragment',
    ]) {
      expect(candidate(value), isNull);
    }
    expect(candidate(url, configured: true), isNull);
    expect(candidate(url, local: true), isNull);
    expect(PublicAddon.decode(candidate(url)!.key, 'example.org/101'), isNull);
  });
  test(
    'Approved reference restores rank and protocol on a second journal and can be removed',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final first = PortableJournal(prefs, 'alpha')..useServerVersion(2);
      await first.persist();
      final item = candidate(url)!;
      expect(first.pending, isEmpty);
      await first.savePublicAddon(item, remove: false);
      final doc = first.changes({}, 0);
      expect(doc, {item.key: 'example.org/9'});
      final target = PortableJournal(prefs, 'second-device')
        ..useServerVersion(2);
      await target.persist();
      await target.accept(doc, 1, {}, {}, recent: []);
      final restored = target.publicAddons.single;
      expect(restored.protocol, 'MiruShin Extended');
      expect(restored.rank, 4);
      expect(restored.enabled, isTrue);
      expect(restored.url, url);
      expect(
        (PortableJournal(prefs, 'unrelated')..restore()).publicAddons,
        isEmpty,
      );
      await target.savePublicAddon(restored, remove: true);
      expect(target.changes(doc, 1), {item.key: null});
      expect(target.publicAddons, isEmpty);
    },
  );

  test(
    'Concurrent additions preserve existing cloud entries without blocking unrelated writes',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final j = PortableJournal(prefs, 'owner')..useServerVersion(2);
      await j.persist();
      await j.savePublicAddon(candidate(url)!, remove: false);
      j.capture({'language': 'ru'});
      final doc = {
        for (int i = 0; i < 24; i++)
          'p.s.${i.toString().padLeft(32, '0')}': 'example.org/0',
      };
      expect(j.changes(doc, 1), {'language': 'ru'});
      expect(j.conflict, isTrue);
    },
  );

  test(
    'Reviewed restore rejects changes, cancellation and duplicates, preserving local configuration',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final registry = c.read(universalAddonsProvider.notifier);
      await c.read(universalAddonsProvider.future);
      NetworkAddon addon(String key, String link) => NetworkAddon(
        key: key * 64,
        url: Uri.parse(link),
        allowLocal: false,
        rawCapabilities: null,
        rawManifest: {
          'id': key,
          'name': 'Example',
          'version': '1.2.3',
          'types': ['movie'],
          'catalogs': [],
          'resources': ['stream'],
        },
      );
      final original = addon('a', 'https://example.net/secret/manifest.json');
      await registry.install(original);
      final reviewed = addon('b', url);
      final item = reviewed.withEnabled(false).publicCandidate(0)!;
      for (final changed in [
        addon('c', url),
        addon('b', 'https://example.net/manifest.json'),
      ]) {
        await expectLater(
          registry.restorePublic(changed, item, () => true),
          throwsA(isA<AddonException>()),
        );
      }
      await expectLater(
        registry.restorePublic(reviewed, item, () => false),
        throwsA(isA<AddonException>()),
      );
      await registry.restorePublic(reviewed, item, () => true);
      await expectLater(
        registry.restorePublic(reviewed, item, () => true),
        throwsA(isA<AddonException>()),
      );
      final restart = ProviderContainer();
      addTearDown(restart.dispose);
      final actual = await restart.read(universalAddonsProvider.future);
      expect(actual.map((e) => e.url), [reviewed.url, original.url]);
      expect(actual.first.enabled, isFalse);
    },
  );

  test(
    'Match an unexported HTTPS path with local consent, never by URL syntax alone',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      const custom =
          'https://eu-west.forest.example.community/catalogue/v2026.12/main/manifest.json';
      expect(canMatchAddonAddress(custom), isTrue);
      for (final path in [
        'https://127.0.0.1/manifest.json',
        'https://home.local/manifest.json',
        'https://example.com/../manifest.json',
        'https://user@example.com/manifest.json',
        'https://[::1]/manifest.json',
        'https://example.com:8443/manifest.json',
        'https://example.com/%2F/manifest.json',
        '$custom?key=abc',
        '$custom#fragment',
      ]) {
        expect(canMatchAddonAddress(path), isFalse, reason: path);
      }
      final doc = addonFingerprints(
        '{"version":1,"addons":[{"url":"$custom","manifest":{"id":"public.catalog"},"enabled":false}]}',
      );
      expect(doc.toString(), isNot(contains('forest')));
      final prefs = await SharedPreferences.getInstance();
      final journal = PortableJournal(prefs, 'second')..useServerVersion(3);
      await journal.persist();
      await journal.accept(doc, 1, {}, {}, recent: []);
      final hint = journal.unmatchedHints.single;
      expect(hint.enabled, isFalse);
      expect(decodeAddonHint(hint.key, 24), isNull);
      expect(decodeAddonHint(hint.key, -1), isNull);
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final registry = c.read(universalAddonsProvider.notifier);
      await c.read(universalAddonsProvider.future);
      NetworkAddon make({String id = 'public.catalog', bool config = false}) =>
          NetworkAddon(
            key: 'c' * 64,
            url: Uri.parse(custom),
            allowLocal: false,
            rawCapabilities: null,
            rawManifest: {
              'id': id,
              'name': 'Forest',
              'version': '1.2.3',
              'types': ['movie'],
              'catalogs': [],
              'resources': ['stream'],
              if (config) 'config': true,
            },
          );
      final addon = make();
      expect(addon.publicCandidate(0, paths: true), isNull);
      expect(addon.matchesHint(hint), isTrue);
      expect(make(config: true).matchesHint(hint), isFalse);
      expect(make(id: 'different').matchesHint(hint), isFalse);
      expect(addon.copyAccess(allowLocal: true).matchesHint(hint), isFalse);
      await expectLater(
        registry.restoreMatched(addon, hint, () => false),
        throwsA(isA<AddonException>()),
      );
      await registry.restoreMatched(addon, hint, () => true);
      await expectLater(
        registry.restoreMatched(addon, hint, () => true),
        throwsA(isA<AddonException>()),
      );
      final restart = ProviderContainer();
      addTearDown(restart.dispose);
      final actual = (await restart.read(
        universalAddonsProvider.future,
      )).single;
      expect(actual.url.toString(), custom);
      expect(actual.allowLocal, isFalse);
      expect(actual.enabled, isFalse);
    },
  );
}
