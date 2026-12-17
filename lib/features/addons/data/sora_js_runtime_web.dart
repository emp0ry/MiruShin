import 'package:dio/dio.dart';

import '../domain/sora_models.dart';
import '../domain/sora_parsers.dart';
import 'sora_addon_store.dart';
import 'sora_bridge.dart';

/// No browser eval. Each operation has a fresh, disposable QuickJS VM.
class SoraJsRuntime {
  SoraJsRuntime({
    required SoraAddonStore store,
    Dio? dio,
    String? webProxyUrl,
    bool Function(String addonId)? canExecute,
  }) : _store = store,
       _allowed = canExecute;
  final SoraAddonStore _store;
  final bool Function(String)? _allowed;

  Future<Object?> _call(
    SoraInstalledAddon addon,
    String action,
    List<String> args, [
    bool Function()? shouldCancel,
    Set<String>? media,
  ]) async {
    void check() {
      if (_allowed?.call(addon.id) != true ||
          shouldCancel?.call() == true ||
          soraConnection().isEmpty) {
        throw const SoraAddonException(
          'Connect your Worker and enable Sora Web first.',
        );
      }
    }

    check();
    final script = await _store.readScript(addon);
    check();
    if (action == 'episodes' &&
        addon.manifest.raw['asyncJS'].toString().toLowerCase() != 'true' &&
        Uri.tryParse(args.first)?.scheme == 'https') {
      args = [
        await soraRequest('get', {'url': args.first}) as String,
      ];
      check();
    }
    final result = await soraRequest('run', {
      'id': addon.id,
      'action': action,
      'args': args,
      'script': script,
      'base': addon.manifest.baseUrl,
      'search': addon.manifest.searchBaseUrl,
    }, media: media);
    check();
    return decodeSoraPayload(result);
  }

  Future<List<SoraSearchResult>> searchResults({
    required SoraInstalledAddon addon,
    required String keyword,
    required String languageCode,
    required List<SoraTitleVariant> titleVariants,
    bool Function()? shouldCancel,
  }) async {
    if (shouldCancel?.call() == true) return [];
    final result = await _call(addon, 'search', [keyword], shouldCancel);
    return parseSoraSearchResults(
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
    SoraInstalledAddon addon,
    String href, {
    required bool pages,
  }) => _call(addon, pages ? 'pages' : 'chapters', [href]);

  Future<SoraSourceDetails> extractDetails({
    required SoraInstalledAddon addon,
    required SoraSearchResult result,
  }) async => parseSoraDetails(
    await _call(addon, 'details', [result.href]),
    result.title,
  );
  Future<List<SoraEpisode>> extractEpisodes({
    required SoraInstalledAddon addon,
    required SoraSearchResult result,
  }) async {
    final items = parseSoraEpisodes(
      await _call(addon, 'episodes', [result.href]),
    );
    return items.isNotEmpty
        ? items
        : [
            SoraEpisode(
              number: 1,
              href: result.href,
              title: result.title,
              image: result.image,
              description: '',
              duration: '',
            ),
          ];
  }

  Future<SoraResolvedStreams> extractStreams({
    required SoraInstalledAddon addon,
    required SoraEpisode episode,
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
    return SoraResolvedStreams(
      addonId: addon.id,
      episode: episode,
      candidates: parseSoraWebStreams(result, directMedia: media),
      raw: result,
    );
  }

  Future<SoraResolvedStreams> refreshStream({
    required SoraInstalledAddon addon,
    required SoraEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) => extractStreams(
    addon: addon,
    episode: episode,
    voiceover: voiceover,
    shouldCancel: shouldCancel,
  );
  void invalidate(String addonId) => cancelSoraRequests(addonId, false);
  void invalidateAll() => cancelSoraRequests('', false);
  void cancelActiveSearches() => cancelSoraRequests('', true);
  Future<void> shutdown() async => invalidateAll();
}
