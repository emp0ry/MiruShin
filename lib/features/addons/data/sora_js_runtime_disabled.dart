import 'package:dio/dio.dart';

import '../domain/sora_models.dart';
import 'sora_addon_store.dart';

class SoraJsRuntime {
  SoraJsRuntime({
    required SoraAddonStore store,
    Dio? dio,
    String? webProxyUrl,
    bool Function(String addonId)? canExecute,
  });

  static const SoraAddonException _unavailable = SoraAddonException(
    'Legacy JavaScript execution is unavailable in this build.',
  );

  Future<List<SoraSearchResult>> searchResults({
    required SoraInstalledAddon addon,
    required String keyword,
    required String languageCode,
    required List<SoraTitleVariant> titleVariants,
    bool Function()? shouldCancel,
  }) async => throw _unavailable;

  Future<Object?> readResource(
    SoraInstalledAddon addon,
    String href, {
    required bool pages,
  }) => throw _unavailable;

  Future<SoraSourceDetails> extractDetails({
    required SoraInstalledAddon addon,
    required SoraSearchResult result,
  }) async => throw _unavailable;

  Future<List<SoraEpisode>> extractEpisodes({
    required SoraInstalledAddon addon,
    required SoraSearchResult result,
  }) async => throw _unavailable;

  Future<SoraResolvedStreams> extractStreams({
    required SoraInstalledAddon addon,
    required SoraEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) async => throw _unavailable;

  Future<SoraResolvedStreams> refreshStream({
    required SoraInstalledAddon addon,
    required SoraEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) async => throw _unavailable;

  void invalidate(String addonId) {}
  void invalidateAll() {}
  void cancelActiveSearches() {}
  Future<void> shutdown() async {}
}
