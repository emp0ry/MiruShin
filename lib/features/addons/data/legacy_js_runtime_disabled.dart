import 'package:dio/dio.dart';

import '../domain/legacy_js_models.dart';
import 'legacy_js_addon_store.dart';

class LegacyJsRuntime {
  LegacyJsRuntime({
    required LegacyJsAddonStore store,
    Dio? dio,
    String? webProxyUrl,
    bool Function(String addonId)? canExecute,
  });

  static const LegacyJsAddonException _unavailable = LegacyJsAddonException(
    'Legacy JavaScript execution is unavailable in this build.',
  );

  Future<List<LegacyJsSearchResult>> searchResults({
    required LegacyJsInstalledAddon addon,
    required String keyword,
    required String languageCode,
    required List<LegacyJsTitleVariant> titleVariants,
    bool Function()? shouldCancel,
  }) async => throw _unavailable;

  Future<Object?> readResource(
    LegacyJsInstalledAddon addon,
    String href, {
    required bool pages,
  }) => throw _unavailable;

  Future<LegacyJsSourceDetails> extractDetails({
    required LegacyJsInstalledAddon addon,
    required LegacyJsSearchResult result,
  }) async => throw _unavailable;

  Future<List<LegacyJsEpisode>> extractEpisodes({
    required LegacyJsInstalledAddon addon,
    required LegacyJsSearchResult result,
    bool Function()? shouldCancel,
  }) async => throw _unavailable;

  Future<LegacyJsResolvedStreams> extractStreams({
    required LegacyJsInstalledAddon addon,
    required LegacyJsEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) async => throw _unavailable;

  Future<LegacyJsResolvedStreams> refreshStream({
    required LegacyJsInstalledAddon addon,
    required LegacyJsEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) async => throw _unavailable;

  void invalidate(String addonId) {}
  void invalidateAll() {}
  void cancelActiveSearches() {}
  Future<void> shutdown() async {}
}
