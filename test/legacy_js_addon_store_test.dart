import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/features/addons/data/legacy_js_addon_clipboard.dart';
import 'package:mirushin/features/addons/data/legacy_js_addon_store.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';

void main() {
  test('copied release registry uses its own files after relocation', () async {
    final directory = await Directory.systemTemp.createTemp('legacy_js_copy_');
    addTearDown(() => directory.delete(recursive: true));
    final original = await Directory('${directory.path}/original').create();
    final backup = await Directory('${directory.path}/backup').create();
    final dio = Dio()
      ..httpClientAdapter = _FakeAdapter({
        'https://example.com/addon.json': _manifest(version: '1.0.0'),
        'https://example.com/module.js': 'const origin = "release";',
      });
    final release = LegacyJsAddonStore(
      dio: dio,
      supportDirectoryProvider: () async => original,
    );
    final addon = await release.installFromPreview(
      await release.previewFromUrl('https://example.com/addon.json'),
    );
    final sourceRegistry = File(
      '${original.path}/${LegacyJsNames.addonFolder}/registry.json',
    );
    final savedRegistry = await sourceRegistry.readAsString();
    final target = Directory(
      '${backup.path}/${LegacyJsNames.addonFolder}/${addon.id}',
    );
    await target.create(recursive: true);
    final targetRegistry = File('${target.parent.path}/registry.json');
    await sourceRegistry.copy(targetRegistry.path);
    await File(addon.manifestPath).copy('${target.path}/manifest.json');
    await File(
      '${target.path}/module.js',
    ).writeAsString('const origin = "copy";');

    final copy = LegacyJsAddonStore(
      dio: dio,
      supportDirectoryProvider: () async => backup,
    );
    final restored = (await copy.loadInstalled()).single;
    expect(restored.id, addon.id);
    expect(restored.enabled, addon.enabled);
    expect(restored.order, addon.order);
    expect(await copy.readScript(restored), contains('copy'));
    expect(await targetRegistry.readAsString(), savedRegistry);
    await File(restored.scriptPath).delete();
    await expectLater(
      copy.readScript(restored),
      throwsA(isA<LegacyJsAddonException>()),
    );

    await targetRegistry.writeAsString('{"addons": [');
    await expectLater(
      copy.setEnabled(addon.id, false),
      throwsA(isA<LegacyJsAddonException>()),
    );
    expect(await targetRegistry.readAsString(), '{"addons": [');
    expect(await sourceRegistry.readAsString(), savedRegistry);
    expect(await File(addon.scriptPath).readAsString(), contains('release'));
  });

  test(
    'store installs, updates, removes, and preserves old copy on failure',
    () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'legacy_js_store_',
      );
      addTearDown(() => temp.delete(recursive: true));

      final _FakeAdapter adapter = _FakeAdapter(<String, String>{
        'https://example.com/addon.json': _manifest(version: '1.0.0'),
        'https://example.com/module.js':
            'async function searchResults() { return "[]"; }',
      });
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final LegacyJsAddonStore store = LegacyJsAddonStore(
        dio: dio,
        supportDirectoryProvider: () async => temp,
      );

      final LegacyJsAddonPreview preview = await store.previewFromUrl(
        'https://example.com/addon.json',
      );
      expect(preview.manifest.scriptUrl, './module.js');

      final LegacyJsInstalledAddon installed = await store.installFromPreview(
        preview,
      );
      final String remoteExport = await store.exportInstalledJson();
      final Map<String, dynamic> remoteDocument = Map<String, dynamic>.from(
        jsonDecode(remoteExport) as Map,
      );
      final Map<String, dynamic> exportedAddon = Map<String, dynamic>.from(
        (remoteDocument['addons'] as List<dynamic>).single as Map,
      );
      expect(exportedAddon['manifestUrl'], 'https://example.com/addon.json');
      expect(exportedAddon.containsKey('localFiles'), isFalse);
      expect(exportedAddon.containsKey('manifestPath'), isFalse);
      expect(exportedAddon.containsKey('scriptPath'), isFalse);
      expect(
        await File(installed.scriptPath).readAsString(),
        contains('searchResults'),
      );
      expect(await store.loadInstalled(), hasLength(1));

      adapter.responses['https://example.com/addon.json'] = _manifest(
        version: '2.0.0',
      );
      adapter.responses['https://example.com/module.js'] =
          'async function searchResults() { return JSON.stringify([{title:"New",href:"/new"}]); }';

      final LegacyJsInstalledAddon updated = await store.update(installed);
      expect(updated.manifest.version, '2.0.0');
      expect(updated.lastError, isNull);
      expect(await File(updated.scriptPath).readAsString(), contains('/new'));

      adapter.failUrls.add('https://example.com/addon.json');
      final LegacyJsInstalledAddon failed = await store.update(updated);
      expect(failed.manifest.version, '2.0.0');
      expect(failed.lastError, isNotNull);
      expect(await File(failed.scriptPath).readAsString(), contains('/new'));

      await store.remove(failed.id);
      expect(await store.loadInstalled(), isEmpty);
    },
  );

  test(
    'local clipboard files install the copied script without network access',
    () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'legacy_js_local_store_',
      );
      addTearDown(() => temp.delete(recursive: true));

      final _FakeAdapter adapter = _FakeAdapter(<String, String>{});
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final LegacyJsAddonStore store = LegacyJsAddonStore(
        dio: dio,
        supportDirectoryProvider: () async => temp,
      );
      const String script = '''
async function searchResults() { return "[]"; }
async function extractDetails() { return "{}"; }
async function extractEpisodes() { return "[]"; }
async function extractStreamUrl() { return "{}"; }
''';
      final LegacyJsLocalAddonFiles files =
          LegacyJsLocalAddonFiles.fromFiles(<LegacyJsAddonClipboardFile>[
            LegacyJsAddonClipboardFile(
              name: 'sampleanime.json',
              bytes: Uint8List.fromList(utf8.encode(_sampleAnimeManifest)),
            ),
            LegacyJsAddonClipboardFile(
              name: 'sampleanime.js',
              bytes: Uint8List.fromList(utf8.encode(script)),
            ),
          ]);

      final LegacyJsAddonPreview preview = await store.previewFromLocalFiles(
        files,
      );

      expect(preview.manifest.sourceName, 'SampleAnime');
      expect(
        preview.manifest.scriptUrl,
        'https://code.example.invalid/sources/raw/branch/main/'
        'sampleanime/sampleanime.js',
      );
      expect(preview.scriptUrl, 'sampleanime.js');
      expect(adapter.requestedUrls, isEmpty);

      final LegacyJsInstalledAddon installed = await store.installFromPreview(
        preview,
      );

      expect(installed.isLocal, isTrue);
      expect(
        await File(installed.manifestPath).readAsString(),
        _sampleAnimeManifest,
      );
      expect(await File(installed.scriptPath).readAsString(), script);
      expect(await store.readScript(installed), script);
      expect(adapter.requestedUrls, isEmpty);

      final LegacyJsInstalledAddon updated = await store.update(installed);
      expect(updated, same(installed));
      expect(adapter.requestedUrls, isEmpty);

      await store.setEnabled(installed.id, false);
      final String localExport = await store.exportInstalledJson();
      final Map<String, dynamic> localDocument = Map<String, dynamic>.from(
        jsonDecode(localExport) as Map,
      );
      final Map<String, dynamic> exportedAddon = Map<String, dynamic>.from(
        (localDocument['addons'] as List<dynamic>).single as Map,
      );
      final Map<String, dynamic> exportedFiles = Map<String, dynamic>.from(
        exportedAddon['localFiles'] as Map,
      );
      final Map<String, dynamic> exportedManifest = Map<String, dynamic>.from(
        exportedFiles['manifest'] as Map,
      );
      final Map<String, dynamic> exportedScript = Map<String, dynamic>.from(
        exportedFiles['script'] as Map,
      );
      expect(exportedAddon['enabled'], isFalse);
      expect(exportedAddon.containsKey('manifestPath'), isFalse);
      expect(exportedAddon.containsKey('scriptPath'), isFalse);
      expect(exportedManifest['name'], 'SampleAnime.json');
      expect(exportedManifest['content'], _sampleAnimeManifest);
      expect(exportedScript['name'], 'SampleAnime.js');
      expect(exportedScript['content'], script);
      expect(localDocument['remoteModules'], isEmpty);

      final Directory restoredTemp = await Directory.systemTemp.createTemp(
        'legacy_js_local_export_restore_',
      );
      addTearDown(() => restoredTemp.delete(recursive: true));
      final _FakeAdapter restoredAdapter = _FakeAdapter(<String, String>{});
      final LegacyJsAddonStore restoredStore = LegacyJsAddonStore(
        dio: Dio()..httpClientAdapter = restoredAdapter,
        supportDirectoryProvider: () async => restoredTemp,
      );
      final LegacyJsAddonImportResult importResult = await restoredStore
          .importInstalledJson(localExport);
      expect(importResult.installed, 1);
      expect(importResult.failed, 0);
      final LegacyJsInstalledAddon restored =
          (await restoredStore.loadInstalled()).single;
      expect(restored.isLocal, isTrue);
      expect(restored.enabled, isFalse);
      expect(await restoredStore.readScript(restored), script);
      expect(restoredAdapter.requestedUrls, isEmpty);
    },
  );
}

const String _sampleAnimeManifest = '''{
  "sourceName": "SampleAnime",
  "iconUrl": "https://static.example.invalid/icon-192.png",
  "author": {
    "name": "emp0ry",
    "icon": "https://avatars.githubusercontent.com/u/64217088"
  },
  "version": "1.0.4",
  "language": "Russian",
  "streamType": "HLS",
  "quality": "1080p",
  "baseUrl": "https://api.example.invalid",
  "searchBaseUrl": "https://api.example.invalid/search?limit=30&q=%s",
  "scriptUrl": "https://code.example.invalid/sources/raw/branch/main/sampleanime/sampleanime.js",
  "asyncJS": true,
  "streamAsyncJS": true,
  "softsub": false,
  "type": "anime",
  "downloadSupport": false,
  "supportsMojuru": true,
  "supportsDartotsu": true,
  "supportsSora": true,
  "supportsLuna": true
}
''';

String _manifest({required String version}) {
  return '''
{
  "sourceName": "Demo Legacy JS",
  "iconUrl": "https://example.com/icon.png",
  "author": {"name": "Tester", "icon": "https://example.com/author.png"},
  "version": "$version",
  "language": "en",
  "streamType": "HLS",
  "quality": "1080p",
  "baseUrl": "https://example.com",
  "searchBaseUrl": "https://example.com/search",
  "scriptURL": "./module.js",
  "type": "anime",
  "downloadSupport": false
}
''';
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.responses);

  final Map<String, String> responses;
  final Set<String> failUrls = <String>{};
  final List<String> requestedUrls = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final String url = options.uri.toString();
    requestedUrls.add(url);
    if (failUrls.contains(url)) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        error: 'network down',
      );
    }
    final String? body = responses[url];
    if (body == null) {
      return ResponseBody.fromString('missing', 404);
    }
    return ResponseBody.fromString(
      body,
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
