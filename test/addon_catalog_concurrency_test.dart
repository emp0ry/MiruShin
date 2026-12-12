import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/presentation/addon_catalog_shelf.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'catalog results arrive independently and retain addon priority',
    () async {
      final pending = Completer<AddonPayload>();
      AddonPayload result(String id, String title) => AddonPayload(
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'metas': [
                {
                  'type': 'movie',
                  'id': id,
                  'name': title,
                  'classification': 'general',
                },
              ],
            }),
          ),
        ),
      );
      final transport = AddonTransport(
        fetch:
            (
              uri, {
              required allowLocal,
              required cancellation,
              required maxBytes,
              required accept,
            }) async => uri.host == 'slow.invalid'
            ? pending.future
            : result('fast:title', 'Fast catalog result'),
      );
      final container = ProviderContainer(
        overrides: [
          addonProtocolProvider.overrideWithValue(AddonProtocol(transport)),
          universalAddonsProvider.overrideWith(_FixtureAddons.new),
        ],
      );
      addTearDown(container.dispose);
      final loaded = await container.read(universalAddonsProvider.future);
      expect(
        loaded.map(
          (addon) => addon.manifest.catalogs.single.extras.keys.single,
        ),
        ['search', 'search'],
      );
      final provider = addonCatalogResultsProvider((
        query: 'fixture',
        comicsOnly: false,
      ));
      final first = Completer<List<AddonCatalogResult>>();
      final second = Completer<List<AddonCatalogResult>>();
      final subscription = container.listen(provider, (_, next) {
        if (next.hasError && !first.isCompleted) {
          first.completeError(next.error!, next.stackTrace);
          return;
        }
        final results = next.value;
        if (results == null || results.isEmpty) return;
        if (!first.isCompleted) first.complete(results);
        if (results.length == 2 && !second.isCompleted) {
          second.complete(results);
        }
      });
      addTearDown(subscription.close);
      expect(
        (await first.future.timeout(
          const Duration(seconds: 3),
        )).map((entry) => entry.media.title),
        ['Fast catalog result'],
      );
      expect(pending.isCompleted, isFalse);
      pending.complete(result('slow:title', 'Higher priority catalog result'));
      expect(
        (await second.future.timeout(
          const Duration(seconds: 3),
        )).map((entry) => entry.media.title),
        ['Higher priority catalog result', 'Fast catalog result'],
      );
    },
  );
}

class _FixtureAddons extends UniversalAddons {
  @override
  Future<List<NetworkAddon>> build() async => [
    for (final name in ['slow', 'fast'])
      NetworkAddon(
        key: name,
        url: Uri.parse('https://$name.invalid/manifest.json'),
        rawManifest: {
          'id': 'fixture.$name',
          'name': name,
          'version': '1.0.0',
          'resources': ['catalog'],
          'types': ['movie'],
          'catalogs': [
            {
              'type': 'movie',
              'id': name,
              'name': name,
              'extra': [
                {'name': 'search'},
              ],
            },
          ],
        },
        rawCapabilities: null,
        allowLocal: false,
      ),
  ];
}
