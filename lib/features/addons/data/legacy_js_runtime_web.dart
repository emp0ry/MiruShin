import 'package:dio/dio.dart';

import '../domain/legacy_js_models.dart';
import '../domain/legacy_js_parsers.dart';
import 'legacy_js_addon_store.dart';
import 'legacy_js_bridge.dart';

/// No browser eval. Each operation has a fresh, disposable QuickJS VM.
class LegacyJsRuntime {
  LegacyJsRuntime({
    required LegacyJsAddonStore store,
    Dio? dio,
    String? webProxyUrl,
    bool Function(String addonId)? canExecute,
  }) : _store = store,
       _allowed = canExecute;
  final LegacyJsAddonStore _store;
  final bool Function(String)? _allowed;

  Future<Object?> _call(
    LegacyJsInstalledAddon addon,
    String action,
    List<String> args, [
    bool Function()? shouldCancel,
    Set<String>? media,
  ]) async {
    void check() {
      if (_allowed?.call(addon.id) != true ||
          shouldCancel?.call() == true ||
          legacyJsConnection().isEmpty) {
        throw const LegacyJsAddonException(
          'Connect your Worker and enable Legacy Web first.',
        );
      }
    }

    check();
    final script = await _store.readScript(addon);
    check();
    // Such a module expects the page itself. The bridge reads it straight into
    // the sandbox, so a long episode list is never copied through Dart.
    final readPage =
        action == 'episodes' &&
        addon.manifest.raw['asyncJS'].toString().toLowerCase() != 'true' &&
        Uri.tryParse(args.first)?.scheme == 'https';
    final result = await legacyJsRequest('run', {
      'id': addon.id,
      'action': action,
      'args': args,
      if (readPage) 'document': args.first,
      'script': script,
      'base': addon.manifest.baseUrl,
      'search': addon.manifest.searchBaseUrl,
    }, media: media);
    check();
    return decodeLegacyJsPayload(result);
  }

  Future<List<LegacyJsSearchResult>> searchResults({
    required LegacyJsInstalledAddon addon,
    required String keyword,
    required String languageCode,
    required List<LegacyJsTitleVariant> titleVariants,
    bool Function()? shouldCancel,
  }) async {
    if (shouldCancel?.call() == true) return [];
    final result = await _call(addon, 'search', [keyword], shouldCancel);
    return parseLegacyJsSearchResults(
      payload: result,
      addonId: addon.id,
      addonName: addon.manifest.sourceName,
      languageCode: languageCode,
      query: keyword,
      titleVariants: titleVariants,
      imageBaseUrl: addon.manifest.baseUrl.isNotEmpty
          ? addon.manifest.baseUrl
          : addon.manifest.searchBaseUrl,
    );
  }

  Future<Object?> readResource(
    LegacyJsInstalledAddon addon,
    String href, {
    required bool pages,
  }) => _call(addon, pages ? 'pages' : 'chapters', [href]);

  Future<LegacyJsSourceDetails> extractDetails({
    required LegacyJsInstalledAddon addon,
    required LegacyJsSearchResult result,
  }) async => parseLegacyJsDetails(
    await _call(addon, 'details', [result.href]),
    result.title,
  );
  Future<List<LegacyJsEpisode>> extractEpisodes({
    required LegacyJsInstalledAddon addon,
    required LegacyJsSearchResult result,
    bool Function()? shouldCancel,
  }) async {
    final items = parseLegacyJsEpisodes(
      await _call(addon, 'episodes', [result.href], shouldCancel),
    );
    return items.isNotEmpty
        ? items
        : [
            LegacyJsEpisode(
              number: 1,
              href: result.href,
              title: result.title,
              image: result.image,
              description: '',
              duration: '',
            ),
          ];
  }

  Future<LegacyJsResolvedStreams> extractStreams({
    required LegacyJsInstalledAddon addon,
    required LegacyJsEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) async {
    final media = <String>{};
    final result = await _call(
      addon,
      'streams',
      [
        episode.href,
        if (voiceover != null && voiceover.trim().isNotEmpty) voiceover.trim(),
      ],
      shouldCancel,
      media,
    );
    return LegacyJsResolvedStreams(
      addonId: addon.id,
      episode: episode,
      candidates: parseLegacyWebStreams(result, directMedia: media),
      raw: result,
    );
  }

  Future<LegacyJsResolvedStreams> refreshStream({
    required LegacyJsInstalledAddon addon,
    required LegacyJsEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) => extractStreams(
    addon: addon,
    episode: episode,
    voiceover: voiceover,
    shouldCancel: shouldCancel,
  );
  void invalidate(String addonId) => cancelLegacyJsRequests(addonId, false);
  void invalidateAll() => cancelLegacyJsRequests('', false);
  void cancelActiveSearches() => cancelLegacyJsRequests('', true);
  Future<void> shutdown() async => invalidateAll();
}
