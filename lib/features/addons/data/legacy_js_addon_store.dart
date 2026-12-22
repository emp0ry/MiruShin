import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/env/env.dart';
import '../../../core/platform/io_compat.dart' if (dart.library.io) 'dart:io';
import '../../../core/platform/legacy_js_files_stub.dart'
    if (dart.library.js_interop) '../../../core/platform/legacy_js_files_web.dart'
    as web_files;
import '../../../core/platform/legacy_js_names.dart';
import '../domain/addon_source_models.dart';
import '../domain/legacy_js_models.dart';
import 'legacy_js_addon_clipboard.dart';
import 'legacy_js_bridge.dart';

class LegacyJsAddonImportResult {
  const LegacyJsAddonImportResult({
    required this.installed,
    required this.failed,
    required this.failures,
    this.addonIds = const [],
    this.failureHint,
  });

  final int installed;
  final int failed;
  final List<String> failures;
  final List<String> addonIds;
  // A translation key safe to display. Failures can contain private URLs.
  final String? failureHint;

  bool get hasFailures => failed > 0;
}

class _LegacyJsAddonImportCandidate {
  const _LegacyJsAddonImportCandidate({
    required this.manifestUrl,
    required this.enabled,
    required this.order,
    this.localFiles,
  });

  final String manifestUrl;
  final bool enabled;
  final int order;
  final LegacyJsLocalAddonFiles? localFiles;
}

class LegacyJsAddonStore {
  LegacyJsAddonStore({
    Dio? dio,
    Future<dynamic> Function()? supportDirectoryProvider,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 14),
               receiveTimeout: const Duration(seconds: 22),
               followRedirects: true,
               headers: <String, String>{
                 if (!kIsWeb) 'User-Agent': _defaultUserAgent,
                 'Accept': 'application/json,text/plain,*/*',
               },
             ),
           ),
       _supportDirectoryProvider = supportDirectoryProvider;

  static const String _defaultUserAgent =
      'MiruShin/1.0 LegacyJsAddonRuntime (+https://github.com/emp0ry)';

  /// Public addon catalog, keyed by short ids (e.g. "Ag9V"). Used to
  /// resolve an addon id typed in the Add Addon dialog to its manifest URL.
  /// The endpoint is XOR-obfuscated via envied so it is not a plain string in
  /// the source or the compiled binary.
  static String get moduleLibraryUrl => Env.moduleLibraryUrl;

  final Dio _dio;
  final Future<dynamic> Function()? _supportDirectoryProvider;

  Future<List<LegacyJsInstalledAddon>> loadInstalled() async {
    final File registry = await _registryFile();
    final String? raw;
    if (kIsWeb) {
      raw = await web_files.read('registry.json');
    } else {
      raw = await registry.exists() ? await registry.readAsString() : null;
    }
    if (raw == null) return <LegacyJsInstalledAddon>[];
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> || decoded['addons'] is! List) {
        throw const FormatException();
      }
      final List<dynamic> addons = decoded['addons'] as List<dynamic>;
      if (addons.any(
        (value) =>
            value is! Map<String, dynamic> ||
            value['id'] is! String ||
            (value['id'] as String).trim().isEmpty,
      )) {
        throw const FormatException();
      }
      List<LegacyJsInstalledAddon> installed = addons
          .whereType<Map<String, dynamic>>()
          .map(LegacyJsInstalledAddon.fromJson)
          .map((addon) => _useCurrentSupportDirectory(registry.parent, addon))
          .toList();
      // Migrate: if all orders are 0, assign based on alphabetical position.
      final bool needsMigration =
          installed.length > 1 &&
          installed.every((LegacyJsInstalledAddon a) => a.order == 0);
      if (needsMigration) {
        installed.sort(
          (LegacyJsInstalledAddon a, LegacyJsInstalledAddon b) =>
              a.manifest.sourceName.compareTo(b.manifest.sourceName),
        );
        installed = <LegacyJsInstalledAddon>[
          for (int i = 0; i < installed.length; i++)
            installed[i].copyWith(order: i),
        ];
      } else {
        installed.sort(
          (LegacyJsInstalledAddon a, LegacyJsInstalledAddon b) =>
              a.order.compareTo(b.order),
        );
      }
      return installed;
    } on Object {
      throw const LegacyJsAddonException(
        'The Legacy addon registry could not be read. Recover it from your backup before changing addons.',
      );
    }
  }

  LegacyJsInstalledAddon _useCurrentSupportDirectory(
    Directory root,
    LegacyJsInstalledAddon addon,
  ) {
    if (!RegExp(r'^[a-z0-9-]+$').hasMatch(addon.id)) return addon;
    final String suffix = '/${LegacyJsNames.addonFolder}/${addon.id}/';
    String managedPath(String stored, String name) {
      return stored.replaceAll('\\', '/').endsWith('$suffix$name')
          ? '${root.path}/${addon.id}/$name'
          : stored;
    }

    return addon.copyWith(
      manifestPath: managedPath(addon.manifestPath, 'manifest.json'),
      scriptPath: managedPath(addon.scriptPath, 'module.js'),
    );
  }

  Future<LegacyJsAddonPreview> previewFromUrl(String url) async {
    final Uri manifestUri = await _resolveManifestUri(url);
    final Map<String, dynamic> manifestJson = await _fetchJson(manifestUri);
    final Map<String, dynamic> normalizedManifestJson =
        Map<String, dynamic>.from(manifestJson);
    if (_firstString(normalizedManifestJson, const <String>[
      'sourceName',
      'name',
      'title',
    ]).isEmpty) {
      normalizedManifestJson['sourceName'] = _sourceNameFromUrl(manifestUri);
    }
    if (_firstString(normalizedManifestJson, const <String>[
      'scriptUrl',
      'scriptURL',
      'script',
      'src',
    ]).isEmpty) {
      normalizedManifestJson['scriptUrl'] = _inferScriptUrl(manifestUri);
    }
    final LegacyJsAddonManifest manifest = LegacyJsAddonManifest.fromJson(
      normalizedManifestJson,
    );
    manifest.validate();
    final Uri scriptUri = manifest.scriptUri(manifestUri);
    final String scriptCode = await _fetchText(scriptUri, referer: manifestUri);
    if (scriptCode.trim().isEmpty) {
      throw const LegacyJsAddonException('Addon script is empty.');
    }
    return LegacyJsAddonPreview(
      manifestUrl: manifestUri.toString(),
      manifest: manifest,
      manifestJson: normalizedManifestJson,
      scriptCode: scriptCode,
      scriptUrl: scriptUri.toString(),
    );
  }

  Future<LegacyJsAddonPreview> previewFromLocalFiles(
    LegacyJsLocalAddonFiles files,
  ) async {
    final String manifestCode = _decodeUtf8(
      files.manifest.bytes,
      label: 'Addon manifest',
    );
    final Object? decoded;
    try {
      decoded = jsonDecode(manifestCode);
    } on FormatException catch (error) {
      throw LegacyJsAddonException(
        'Manifest is not valid JSON: ${error.message}.',
      );
    }
    if (decoded is! Map) {
      throw const LegacyJsAddonException('Manifest JSON must be an object.');
    }
    final Map<String, dynamic> manifestJson = decoded.map(
      (Object? key, Object? value) =>
          MapEntry<String, dynamic>(key.toString(), value),
    );
    final Map<String, dynamic> normalizedManifestJson =
        Map<String, dynamic>.from(manifestJson);
    if (_firstString(normalizedManifestJson, const <String>[
      'sourceName',
      'name',
      'title',
    ]).isEmpty) {
      normalizedManifestJson['sourceName'] = _sourceNameFromFileName(
        files.manifest.name,
      );
    }
    final LegacyJsAddonManifest manifest = LegacyJsAddonManifest.fromJson(
      normalizedManifestJson,
    );
    manifest.validate();
    final String scriptCode = _decodeUtf8(
      files.script.bytes,
      label: 'Addon script',
    );
    if (scriptCode.trim().isEmpty) {
      throw const LegacyJsAddonException('Addon script is empty.');
    }
    final String manifestUrl = _localManifestUrl(manifest);
    return LegacyJsAddonPreview(
      manifestUrl: manifestUrl,
      manifest: manifest,
      manifestJson: normalizedManifestJson,
      scriptCode: scriptCode,
      scriptUrl: files.script.name,
      localManifestCode: manifestCode,
    );
  }

  /// Fetches and parses a module catalog (an array of module entries) from a
  /// user-added source URL. Reuses the shared Dio/proxy/error handling.
  Future<List<AddonCatalogEntry>> fetchCatalog(String url) async {
    final Uri uri = _parseUri(
      url,
      'Enter a valid catalog URL (e.g. https://example.com/modules.json).',
    );
    final String text = await _fetchText(uri);
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw LegacyJsAddonException(
        'Catalog is not valid JSON: ${error.message}.',
      );
    }
    // Accept a bare array, or an object wrapping the array under a common key.
    final List<dynamic>? entries = decoded is List<dynamic>
        ? decoded
        : decoded is Map
        ? _firstList(
            decoded.map(
              (Object? key, Object? value) =>
                  MapEntry<String, dynamic>(key.toString(), value),
            ),
            const <String>['modules', 'sources', 'items', 'addons', 'data'],
          )
        : null;
    if (entries == null) {
      throw const LegacyJsAddonException(
        'Catalog must be a JSON array of modules.',
      );
    }
    final List<AddonCatalogEntry> parsed = <AddonCatalogEntry>[
      for (final Object? entry in entries)
        if (AddonCatalogEntry.fromJson(entry) case final AddonCatalogEntry e) e,
    ];
    parsed.sort(
      (AddonCatalogEntry a, AddonCatalogEntry b) =>
          a.sourceName.toLowerCase().compareTo(b.sourceName.toLowerCase()),
    );
    return parsed;
  }

  List<dynamic>? _firstList(Map<String, dynamic> map, List<String> keys) {
    for (final String key in keys) {
      final Object? value = map[key];
      if (value is List<dynamic>) {
        return value;
      }
    }
    return null;
  }

  Future<LegacyJsInstalledAddon> installFromPreview(
    LegacyJsAddonPreview preview, {
    bool? enabled,
  }) async {
    if (kIsWeb &&
        (preview.scriptCode.length > 512 * 1024 ||
            jsonEncode(preview.manifestJson).length > 128 * 1024)) {
      throw const LegacyJsAddonException(
        'Legacy JS module exceeds the Web size limit.',
      );
    }
    final List<LegacyJsInstalledAddon> installed = await loadInstalled();
    var id = _addonId(preview.manifestUrl, preview.manifest);
    // Keep prior web installations, their consent and their reading position.
    if (kIsWeb) {
      for (final old in installed) {
        final sameLocal =
            preview.localManifestCode != null &&
            old.isLocal &&
            old.manifest.sourceName.toLowerCase() ==
                preview.manifest.sourceName.toLowerCase() &&
            old.manifest.author.name.toLowerCase() ==
                preview.manifest.author.name.toLowerCase();
        if (sameLocal ||
            (preview.localManifestCode == null &&
                old.manifestUrl == preview.manifestUrl &&
                old.manifest.sourceName == preview.manifest.sourceName)) {
          id = old.id;
          break;
        }
      }
    }
    final DateTime now = DateTime.now();
    final LegacyJsInstalledAddon? previous = _find(installed, id);
    final Directory addonDirectory = await _addonDirectory(id);
    await addonDirectory.create(recursive: true);
    final File manifestFile = File('${addonDirectory.path}/manifest.json');
    final File scriptFile = File('${addonDirectory.path}/module.js');
    final LegacyJsInstalledAddon addon = LegacyJsInstalledAddon(
      id: id,
      manifestUrl: preview.manifestUrl,
      manifest: preview.manifest,
      manifestPath: manifestFile.path,
      scriptPath: scriptFile.path,
      enabled: enabled ?? previous?.enabled ?? true,
      order: previous?.order ?? installed.length,
      installedAt: previous?.installedAt ?? now,
      updatedAt: now,
      lastCheckedAt: now,
      lastError: null,
    );
    await _replace(addon, preview: preview);
    return addon;
  }

  Future<LegacyJsInstalledAddon> setEnabled(String id, bool enabled) async {
    final LegacyJsInstalledAddon addon = await _require(id);
    final LegacyJsInstalledAddon updated = addon.copyWith(enabled: enabled);
    await _replace(updated);
    return updated;
  }

  Future<LegacyJsInstalledAddon> update(LegacyJsInstalledAddon addon) async {
    if (addon.isLocal) {
      return addon;
    }
    final DateTime checkedAt = DateTime.now();
    try {
      final LegacyJsAddonPreview preview = await previewFromUrl(
        addon.manifestUrl,
      );
      final Directory addonDirectory = await _addonDirectory(addon.id);
      await addonDirectory.create(recursive: true);
      final File manifestFile = File('${addonDirectory.path}/manifest.json');
      final File scriptFile = File('${addonDirectory.path}/module.js');
      final LegacyJsInstalledAddon updated = addon.copyWith(
        manifest: preview.manifest,
        manifestPath: manifestFile.path,
        scriptPath: scriptFile.path,
        updatedAt: checkedAt,
        lastCheckedAt: checkedAt,
        clearLastError: true,
      );
      await _replace(updated, preview: preview);
      return updated;
    } on Object catch (error) {
      final LegacyJsInstalledAddon failed = addon.copyWith(
        lastCheckedAt: checkedAt,
        lastError: _friendlyError(error),
      );
      await _replace(failed);
      return failed;
    }
  }

  Future<List<LegacyJsInstalledAddon>> updateAll({
    bool onlyStale = false,
    bool enabledOnly = false,
    Duration staleAfter = const Duration(hours: 24),
  }) async {
    final List<LegacyJsInstalledAddon> addons = await loadInstalled();
    final DateTime now = DateTime.now();
    final List<LegacyJsInstalledAddon> updated = <LegacyJsInstalledAddon>[];
    for (final LegacyJsInstalledAddon addon in addons) {
      final DateTime? checkedAt = addon.lastCheckedAt;
      final bool stale =
          checkedAt == null || now.difference(checkedAt) >= staleAfter;
      updated.add(
        (enabledOnly && !addon.enabled) || (onlyStale && !stale)
            ? addon
            : await update(addon),
      );
    }
    return updated;
  }

  Future<void> remove(String id) async {
    final List<LegacyJsInstalledAddon> addons = await loadInstalled();
    final List<LegacyJsInstalledAddon> remaining = addons
        .where((LegacyJsInstalledAddon addon) => addon.id != id)
        .toList(growable: false);
    await _saveRegistry(remaining, removeAddon: id);
    if (kIsWeb) return;
    final Directory directory = await _addonDirectory(id);
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  Future<String?> _readAsset(
    LegacyJsInstalledAddon addon, {
    required bool script,
  }) async {
    if (kIsWeb) {
      return web_files.read(
        '${addon.id}/${script ? "module.js" : "manifest.json"}',
      );
    }
    final file = File(script ? addon.scriptPath : addon.manifestPath);
    return await file.exists() ? await file.readAsString() : null;
  }

  Future<String> readScript(LegacyJsInstalledAddon addon) async {
    final code = await _readAsset(addon, script: true);
    if (code == null) {
      throw LegacyJsAddonException(
        'The local script for ${addon.manifest.sourceName} is missing.',
      );
    }
    return code;
  }

  Future<String> exportInstalledJson() async {
    final List<LegacyJsInstalledAddon> installed = await loadInstalled();
    final List<LegacyJsInstalledAddon> ordered =
        <LegacyJsInstalledAddon>[...installed]..sort(
          (LegacyJsInstalledAddon a, LegacyJsInstalledAddon b) =>
              a.order.compareTo(b.order),
        );
    final List<LegacyJsInstalledAddon> normalized = <LegacyJsInstalledAddon>[
      for (int index = 0; index < ordered.length; index++)
        ordered[index].copyWith(order: index),
    ];
    final List<LegacyJsInstalledAddon> remote = normalized
        .where((LegacyJsInstalledAddon addon) => !addon.isLocal)
        .toList(growable: false);
    final List<Map<String, Object?>> exportedAddons = <Map<String, Object?>>[];
    final Set<String> usedFileStems = <String>{};
    for (final LegacyJsInstalledAddon addon in normalized) {
      final Map<String, Object?> exported = _portableExportJson(addon);
      if (addon.isLocal) {
        final String stem = _uniqueExportFileStem(addon, usedFileStems);
        final manifest = await _readAsset(addon, script: false);
        final script = await _readAsset(addon, script: true);
        if (manifest == null || script == null) {
          throw LegacyJsAddonException(
            'The local files for ${addon.manifest.sourceName} are missing.',
          );
        }
        exported['localFiles'] = <String, Object?>{
          'manifest': <String, Object?>{
            'name': '$stem.json',
            'content': manifest,
          },
          'script': <String, Object?>{'name': '$stem.js', 'content': script},
        };
      }
      exportedAddons.add(exported);
    }
    return const JsonEncoder.withIndent('  ').convert(<String, Object?>{
      'version': 1,
      'format': LegacyJsNames.exportFormat,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'addons': exportedAddons,
      // AnimeShin-compatible payload. AnimeShin ignores extra MiruShin keys.
      'remoteModules': remote
          .map(
            (LegacyJsInstalledAddon addon) => <String, Object?>{
              'id': addon.id,
              'jsonUrl': addon.manifestUrl,
              'enabled': addon.enabled,
              'updatedAt': addon.updatedAt.toUtc().toIso8601String(),
              'order': addon.order,
            },
          )
          .toList(growable: false),
      'disabledModuleIds': normalized
          .where((LegacyJsInstalledAddon addon) => !addon.enabled)
          .map((LegacyJsInstalledAddon addon) => addon.id)
          .toList(growable: false),
      'order': normalized
          .map((LegacyJsInstalledAddon addon) => addon.id)
          .toList(growable: false),
    });
  }

  Future<LegacyJsAddonImportResult> importInstalledJson(String raw) async {
    final List<_LegacyJsAddonImportCandidate> candidates =
        _importCandidatesFromJson(raw);
    if (candidates.isEmpty) {
      throw const LegacyJsAddonException(
        'Import file does not contain addons.',
      );
    }

    var installedCount = 0;
    final addonIds = <String>[];
    final List<String> failures = <String>[];
    String? hint;
    for (final _LegacyJsAddonImportCandidate candidate in candidates) {
      try {
        final LegacyJsAddonPreview preview;
        if (candidate.localFiles
            case final LegacyJsLocalAddonFiles localFiles) {
          preview = await previewFromLocalFiles(localFiles);
        } else {
          if (Uri.tryParse(candidate.manifestUrl)?.scheme ==
              'mirushin-local-addon') {
            throw const LegacyJsAddonException(
              'This local addon export does not contain its manifest and script.',
            );
          }
          preview = await previewFromUrl(candidate.manifestUrl);
        }
        final LegacyJsInstalledAddon addon = await installFromPreview(
          preview,
          enabled: candidate.enabled,
        );
        addonIds.add(addon.id);
        installedCount++;
      } on Object catch (error) {
        final reason = _friendlyError(error);
        failures.add('${candidate.manifestUrl}: $reason');
        final local =
            candidate.localFiles != null ||
            candidate.manifestUrl.startsWith('mirushin-local-addon:');
        hint ??=
            storageHint(error) ??
            switch (reason) {
              'Legacy JS module exceeds the Web size limit.' => reason,
              _ when local =>
                'Check the manifest and script in the addon file.',
              _ => 'Check the addon URL and connection.',
            };
      }
    }

    if (installedCount > 0) {
      await _applyImportedOrder(addonIds);
    }

    return LegacyJsAddonImportResult(
      installed: installedCount,
      failed: failures.length,
      failures: failures,
      addonIds: addonIds,
      failureHint: hint,
    );
  }

  /// Makes the installed registry match a portable MiruShin addon document.
  /// Missing addons are removed only after every desired addon was restored,
  /// so a temporary network failure can never turn into destructive deletion.
  Future<LegacyJsAddonImportResult> reconcileInstalledJson(String raw) async {
    final List<_LegacyJsAddonImportCandidate> candidates =
        _importCandidatesFromJson(raw);
    final Object? decoded = jsonDecode(raw);
    final bool explicitlyEmpty =
        decoded is Map &&
        decoded['addons'] is List &&
        (decoded['addons'] as List<dynamic>).isEmpty;
    if (candidates.isEmpty && !explicitlyEmpty) {
      throw const LegacyJsAddonException('Sync data does not contain addons.');
    }

    final LegacyJsAddonImportResult result = candidates.isEmpty
        ? const LegacyJsAddonImportResult(
            installed: 0,
            failed: 0,
            failures: <String>[],
          )
        : await importInstalledJson(raw);
    if (result.hasFailures) return result;

    // A portable document may have been exported by an older client that
    // generated different local identifiers. Keep the actual installed IDs.
    final desiredIds = result.addonIds.toSet();
    final List<LegacyJsInstalledAddon> current = await loadInstalled();
    for (final LegacyJsInstalledAddon addon in current) {
      if (!desiredIds.contains(addon.id)) {
        await remove(addon.id);
      }
    }
    return result;
  }

  Future<LegacyJsInstalledAddon> _require(String id) async {
    final LegacyJsInstalledAddon? addon = _find(await loadInstalled(), id);
    if (addon == null) {
      throw const LegacyJsAddonException('Addon is not installed.');
    }
    return addon;
  }

  Future<void> _replace(
    LegacyJsInstalledAddon addon, {
    LegacyJsAddonPreview? preview,
  }) async {
    final List<LegacyJsInstalledAddon> addons = await loadInstalled();
    final int index = addons.indexWhere(
      (LegacyJsInstalledAddon current) => current.id == addon.id,
    );
    if (index == -1) {
      addons.add(addon);
    } else {
      addons[index] = addon;
    }
    final assets = <String, String>{};
    if (preview != null) {
      final manifest =
          preview.localManifestCode ??
          const JsonEncoder.withIndent('  ').convert(preview.manifestJson);
      if (kIsWeb) {
        assets['${addon.id}/manifest.json'] = manifest;
        assets['${addon.id}/module.js'] = preview.scriptCode;
      } else {
        await File(addon.manifestPath).writeAsString(manifest);
        await File(addon.scriptPath).writeAsString(preview.scriptCode);
      }
    }
    await _saveRegistry(addons, assets: assets);
  }

  Future<void> reorder(int oldIndex, int newIndex) async {
    final List<LegacyJsInstalledAddon> addons = await loadInstalled();
    if (oldIndex < 0 ||
        oldIndex >= addons.length ||
        newIndex < 0 ||
        newIndex >= addons.length) {
      return;
    }
    final LegacyJsInstalledAddon moved = addons.removeAt(oldIndex);
    addons.insert(newIndex, moved);
    final List<LegacyJsInstalledAddon> reordered = <LegacyJsInstalledAddon>[
      for (int i = 0; i < addons.length; i++) addons[i].copyWith(order: i),
    ];
    await _saveRegistry(reordered);
  }

  Future<void> _applyImportedOrder(List<String> ids) async {
    final addons = await loadInstalled();
    final byId = {for (final addon in addons) addon.id: addon};
    final importedIds = ids.toSet();
    final imported = importedIds
        .map((id) => byId[id])
        .whereType<LegacyJsInstalledAddon>();
    final List<LegacyJsInstalledAddon> remaining = addons
        .where(
          (LegacyJsInstalledAddon addon) => !importedIds.contains(addon.id),
        )
        .toList(growable: false);
    final List<LegacyJsInstalledAddon> reordered = <LegacyJsInstalledAddon>[
      ...imported,
      ...remaining,
    ];
    await _saveRegistry(<LegacyJsInstalledAddon>[
      for (int i = 0; i < reordered.length; i++)
        reordered[i].copyWith(order: i),
    ]);
  }

  Future<void> _saveRegistry(
    List<LegacyJsInstalledAddon> addons, {
    Map<String, String> assets = const {},
    String? removeAddon,
  }) async {
    final File registry = await _registryFile();
    final String content = const JsonEncoder.withIndent('  ').convert({
      'version': 1,
      'addons': addons.map((addon) => addon.toJson()).toList(growable: false),
    });
    if (kIsWeb) {
      await web_files.commit({
        ...assets,
        'registry.json': content,
      }, removeAddon: removeAddon);
      return;
    }
    // Keep the previous registry readable until a complete write is ready.
    final Directory staging = await registry.parent.createTemp('registry-');
    try {
      final File staged = File('${staging.path}/registry.json');
      await staged.writeAsString(content, flush: true);
      await staged.rename(registry.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  List<_LegacyJsAddonImportCandidate> _importCandidatesFromJson(String raw) {
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (error) {
      throw LegacyJsAddonException(
        'Import file is not valid JSON: ${error.message}.',
      );
    }

    final List<_LegacyJsAddonImportCandidate> candidates =
        <_LegacyJsAddonImportCandidate>[];
    if (decoded is List<dynamic>) {
      for (int index = 0; index < decoded.length; index++) {
        final _LegacyJsAddonImportCandidate? candidate = _candidateFromValue(
          decoded[index],
          index,
          const <String>{},
        );
        if (candidate != null) candidates.add(candidate);
      }
    } else if (decoded is Map) {
      final Map<String, dynamic> map = decoded.map(
        (Object? key, Object? value) =>
            MapEntry<String, dynamic>(key.toString(), value),
      );
      final Set<String> disabledIds = _stringSet(
        map['disabledModuleIds'] ?? map['disabledModules'],
      );
      final Object? addonList =
          map['addons'] ??
          map['remoteModules'] ??
          map['modules'] ??
          map['sources'] ??
          map['items'];
      if (addonList is List<dynamic>) {
        for (int index = 0; index < addonList.length; index++) {
          final _LegacyJsAddonImportCandidate? candidate = _candidateFromValue(
            addonList[index],
            index,
            disabledIds,
          );
          if (candidate != null) candidates.add(candidate);
        }
      }
    }

    final Map<String, _LegacyJsAddonImportCandidate> byUrl =
        <String, _LegacyJsAddonImportCandidate>{};
    for (final _LegacyJsAddonImportCandidate candidate in candidates) {
      byUrl[candidate.manifestUrl.trim().toLowerCase()] = candidate;
    }
    return byUrl.values.toList(growable: false)..sort(
      (_LegacyJsAddonImportCandidate a, _LegacyJsAddonImportCandidate b) =>
          a.order.compareTo(b.order),
    );
  }

  _LegacyJsAddonImportCandidate? _candidateFromValue(
    Object? value,
    int index,
    Set<String> disabledIds,
  ) {
    if (value is String) {
      final String url = value.trim();
      if (url.isEmpty) return null;
      return _LegacyJsAddonImportCandidate(
        manifestUrl: url,
        enabled: true,
        order: index,
      );
    }
    if (value is! Map) return null;
    final Map<String, dynamic> map = value.map(
      (Object? key, Object? mapValue) =>
          MapEntry<String, dynamic>(key.toString(), mapValue),
    );
    final String url = _firstString(map, const <String>[
      'manifestUrl',
      'jsonUrl',
      'url',
      'sourceUrl',
      'moduleUrl',
      'href',
    ]);
    if (url.isEmpty) return null;
    final String id = _firstString(map, const <String>['id', 'sourceId']);
    final LegacyJsLocalAddonFiles? localFiles = _localFilesFromExport(
      map['localFiles'],
    );
    final bool enabled = _boolValue(
      map['enabled'],
      fallback: id.isEmpty || !disabledIds.contains(id),
    );
    final int order = int.tryParse(map['order']?.toString() ?? '') ?? index;
    return _LegacyJsAddonImportCandidate(
      manifestUrl: url,
      enabled: enabled,
      order: order,
      localFiles: localFiles,
    );
  }

  LegacyJsLocalAddonFiles? _localFilesFromExport(Object? value) {
    if (value == null) return null;
    if (value is! Map) {
      throw const LegacyJsAddonException(
        'Exported local addon files must be an object.',
      );
    }
    final Map<String, dynamic> files = value.map(
      (Object? key, Object? mapValue) =>
          MapEntry<String, dynamic>(key.toString(), mapValue),
    );
    LegacyJsAddonClipboardFile readFile(String key) {
      final Object? rawFile = files[key];
      if (rawFile is! Map) {
        throw LegacyJsAddonException('Exported local addon is missing $key.');
      }
      final Map<String, dynamic> file = rawFile.map(
        (Object? fileKey, Object? fileValue) =>
            MapEntry<String, dynamic>(fileKey.toString(), fileValue),
      );
      final Object? rawName = file['name'];
      final Object? rawContent = file['content'];
      if (rawName is! String ||
          rawName.trim().isEmpty ||
          rawContent is! String) {
        throw LegacyJsAddonException(
          'Exported local addon $key must contain a file name and text.',
        );
      }
      return LegacyJsAddonClipboardFile(
        name: rawName.trim(),
        bytes: Uint8List.fromList(utf8.encode(rawContent)),
      );
    }

    return LegacyJsLocalAddonFiles.fromFiles(<LegacyJsAddonClipboardFile>[
      readFile('manifest'),
      readFile('script'),
    ]);
  }

  String _firstString(Map<String, dynamic> map, List<String> keys) {
    for (final String key in keys) {
      final String value = map[key]?.toString().trim() ?? '';
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  bool _boolValue(Object? value, {required bool fallback}) {
    if (value is bool) return value;
    if (value is String) {
      final String normalized = value.trim().toLowerCase();
      if (normalized == 'true') return true;
      if (normalized == 'false') return false;
    }
    return fallback;
  }

  Set<String> _stringSet(Object? value) {
    if (value is! List) return const <String>{};
    return value
        .map((Object? item) => item?.toString().trim() ?? '')
        .where((String item) => item.isNotEmpty)
        .toSet();
  }

  Future<Map<String, dynamic>> _fetchJson(Uri uri) async {
    final String text = await _fetchText(uri);
    try {
      final Object? decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      if (decoded is Map) {
        return decoded.map(
          (Object? key, Object? value) =>
              MapEntry<String, dynamic>(key.toString(), value),
        );
      }
    } on FormatException catch (error) {
      throw LegacyJsAddonException(
        'Manifest is not valid JSON: ${error.message}.',
      );
    }
    throw const LegacyJsAddonException('Manifest JSON must be an object.');
  }

  Future<String> _fetchText(Uri uri, {Uri? referer}) async {
    if (kIsWeb) {
      return await legacyJsRequest('get', {'url': uri.toString()}) as String;
    }
    final Response<String> response;
    try {
      response = await _dio.getUri<String>(
        uri,
        options: Options(
          responseType: ResponseType.plain,
          headers: <String, String>{
            if (!kIsWeb && referer != null) 'Referer': referer.toString(),
            if (!kIsWeb) 'User-Agent': _defaultUserAgent,
            'Accept': 'application/json,text/plain,*/*',
          },
        ),
      );
    } on DioException catch (error) {
      throw LegacyJsAddonException(_friendlyError(error));
    }
    final int? statusCode = response.statusCode;
    if (statusCode != null && (statusCode < 200 || statusCode >= 300)) {
      throw LegacyJsAddonException('Request failed with HTTP $statusCode.');
    }
    return response.data ?? '';
  }

  Uri _parseUri(String value, String error) {
    final Uri? uri = Uri.tryParse(value.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw LegacyJsAddonException(error);
    }
    return uri;
  }

  /// Resolves the Add Addon input into a manifest URI. Accepts a full manifest
  /// URL or a short module library id (e.g. "Ag9V"), which is looked up in the
  /// public addon catalog and mapped to its manifest URL.
  Future<Uri> _resolveManifestUri(String input) async {
    final String trimmed = input.trim();
    final Uri? uri = Uri.tryParse(trimmed);
    if (kIsWeb &&
        uri?.host == 'github.com' &&
        uri?.scheme == 'https' &&
        uri!.pathSegments.length >= 5 &&
        uri.pathSegments[2] == 'blob' &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        !uri.hasPort) {
      return Uri(
        scheme: 'https',
        host: 'raw.githubusercontent.com',
        pathSegments: uri.pathSegments.toList()..removeAt(2),
      );
    }
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
      return uri;
    }
    if (_looksLikeModuleId(trimmed)) {
      return _resolveManifestUriFromId(trimmed);
    }
    throw const LegacyJsAddonException(
      'Enter a valid manifest URL or addon id (e.g. Ag9V).',
    );
  }

  // Library ids are short alphanumeric tokens such as "Ag9V" or "BdWxr".
  bool _looksLikeModuleId(String value) =>
      RegExp(r'^[A-Za-z0-9]{2,16}$').hasMatch(value);

  Future<Uri> _resolveManifestUriFromId(String id) async {
    final String text = await _fetchText(Uri.parse(moduleLibraryUrl));
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const LegacyJsAddonException('Could not read the addon library.');
    }
    if (decoded is! List) {
      throw const LegacyJsAddonException(
        'The addon library returned an unexpected format.',
      );
    }
    final String wanted = id.toLowerCase();
    for (final Object? entry in decoded) {
      if (entry is! Map) continue;
      final String entryId = entry['id']?.toString().trim() ?? '';
      if (entryId.toLowerCase() != wanted) continue;
      final String manifestUrl = entry['manifestUrl']?.toString().trim() ?? '';
      if (manifestUrl.isEmpty) {
        throw LegacyJsAddonException('Addon "$id" has no manifest URL.');
      }
      return _parseUri(manifestUrl, 'Addon "$id" has an invalid manifest URL.');
    }
    throw LegacyJsAddonException(
      'No addon found in the library with id "$id".',
    );
  }

  String _inferScriptUrl(Uri manifestUri) {
    final String path = manifestUri.path;
    if (path.endsWith('.json')) {
      return manifestUri
          .replace(path: '${path.substring(0, path.length - 5)}.js')
          .toString();
    }
    return manifestUri.replace(path: '$path.js').toString();
  }

  String _sourceNameFromUrl(Uri manifestUri) {
    final String segment = manifestUri.pathSegments.isEmpty
        ? manifestUri.host
        : manifestUri.pathSegments.last;
    final String base = segment.endsWith('.json')
        ? segment.substring(0, segment.length - 5)
        : segment;
    final String cleaned = base
        .replaceAll(RegExp(r'[_-]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? manifestUri.host : cleaned;
  }

  String _sourceNameFromFileName(String fileName) {
    final String base = fileName.toLowerCase().endsWith('.json')
        ? fileName.substring(0, fileName.length - 5)
        : fileName;
    final String cleaned = base
        .replaceAll(RegExp(r'[_-]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? 'Addon' : cleaned;
  }

  Map<String, Object?> _portableExportJson(LegacyJsInstalledAddon addon) {
    final Map<String, Object?> json = Map<String, Object?>.from(addon.toJson());
    json.remove('manifestPath');
    json.remove('scriptPath');
    return json;
  }

  String _uniqueExportFileStem(
    LegacyJsInstalledAddon addon,
    Set<String> usedFileStems,
  ) {
    String stem = addon.manifest.sourceName
        .trim()
        .replaceAll(RegExp(r'[<>:"/\\|?*\u0000-\u001f]'), '_')
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'[. ]+$'), '');
    if (stem.isEmpty || stem == '.' || stem == '..') {
      stem = addon.id;
    }
    if (stem.length > 80) stem = stem.substring(0, 80);
    final String initial = stem;
    var suffix = 2;
    while (!usedFileStems.add(stem.toLowerCase())) {
      stem = '${initial}_$suffix';
      suffix++;
    }
    return stem;
  }

  String _decodeUtf8(List<int> bytes, {required String label}) {
    try {
      final String decoded = utf8.decode(bytes, allowMalformed: false);
      return decoded.startsWith('\ufeff') ? decoded.substring(1) : decoded;
    } on FormatException {
      throw LegacyJsAddonException('$label is not valid UTF-8.');
    }
  }

  Future<File> _registryFile() async {
    final Directory root = await _rootDirectory();
    return File('${root.path}/registry.json');
  }

  Future<Directory> _addonDirectory(String id) async {
    final Directory root = await _rootDirectory();
    return Directory('${root.path}/$id');
  }

  Future<Directory> _rootDirectory() async {
    final Future<dynamic> Function()? provider = _supportDirectoryProvider;
    if (kIsWeb && provider == null) {
      final Directory root = Directory(
        'mirushin_web/${LegacyJsNames.addonFolder}',
      );
      await root.create(recursive: true);
      return root;
    }
    final dynamic base = provider == null
        ? await getApplicationSupportDirectory()
        : await provider();
    final Directory root = Directory(
      '${base.path}/${LegacyJsNames.addonFolder}',
    );
    await root.create(recursive: true);
    return root;
  }

  LegacyJsInstalledAddon? _find(
    List<LegacyJsInstalledAddon> addons,
    String id,
  ) {
    for (final LegacyJsInstalledAddon addon in addons) {
      if (addon.id == id) {
        return addon;
      }
    }
    return null;
  }

  // Web installations made before the JS precision fix retain their IDs for
  // consent and progress. Only accept the two IDs for this exact installation.
  static bool matchesInstallationId(LegacyJsInstalledAddon addon, String id) {
    if (addon.id == id) return true;
    if (addon.manifestUrl.isEmpty) return false;
    String derivedId(bool legacyWeb) => _addonId(
      addon.isLocal
          ? _localManifestUrl(addon.manifest, legacyWeb: legacyWeb)
          : addon.manifestUrl,
      addon.manifest,
      legacyWeb: legacyWeb,
    );
    final current = derivedId(false);
    if (addon.id != current && id != current) return false;
    final legacy = derivedId(true);
    return (addon.id == current && id == legacy) ||
        (addon.id == legacy && id == current);
  }

  static String _localManifestUrl(
    LegacyJsAddonManifest manifest, {
    bool legacyWeb = false,
  }) {
    final identity = '${manifest.sourceName}\n${manifest.author.name}'
        .trim()
        .toLowerCase();
    return 'mirushin-local-addon://clipboard/${_fnv1a(identity, legacyWeb: legacyWeb)}';
  }

  static String _addonId(
    String manifestUrl,
    LegacyJsAddonManifest manifest, {
    bool legacyWeb = false,
  }) {
    final String slug = manifest.sourceName
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return '${slug.isEmpty ? LegacyJsNames.addonSlug : slug}-${_fnv1a(manifestUrl, legacyWeb: legacyWeb)}';
  }

  static String _fnv1a(String value, {bool legacyWeb = false}) {
    int hash = 0x811c9dc5;
    for (final int codeUnit in value.codeUnits) {
      hash ^= codeUnit;
      // Reproduce the old JS double rounding only when comparing IDs.
      // New IDs split the FNV prime to keep JS products below 2^53.
      hash = legacyWeb
          ? (hash.toDouble() * 0x01000193).toInt() & 0xffffffff
          : (hash * 0x193 + ((hash & 0xff) << 24)) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  String _friendlyError(Object error) {
    if (error is LegacyJsAddonException) {
      return error.message;
    }
    if (error is DioException) {
      final int? statusCode = error.response?.statusCode;
      if (statusCode != null) {
        return 'HTTP $statusCode while fetching addon.';
      }
      if (kIsWeb && _looksLikeBrowserNetworkBlock(error)) {
        return 'Browser could not fetch this addon URL. This is usually CORS: configure Settings > API Connections > Addon web proxy URL, or host the addon with Access-Control-Allow-Origin enabled.';
      }
      return error.message ?? 'Network request failed.';
    }
    return error.toString();
  }

  static String? storageHint(Object? error) {
    if (!kIsWeb || error == null) return null;
    final text = error.toString();
    if (RegExp(
      r'QuotaExceeded|SecurityError|IndexedDB|Browser addon storage',
      caseSensitive: false,
    ).hasMatch(text)) {
      return 'Browser storage is full or unavailable. Allow site data or free up space and retry.';
    }
    return null;
  }

  bool _looksLikeBrowserNetworkBlock(DioException error) {
    final String message = (error.message ?? '').toLowerCase();
    return error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.unknown ||
        message.contains('xmlhttprequest') ||
        message.contains('failed to fetch') ||
        message.contains('network layer') ||
        message.contains('connection errored');
  }
}
