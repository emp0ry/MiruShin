import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/platform/legacy_js_names.dart';
import '../../../features/settings/application/settings_state.dart';
import '../../../shared/models/media_item.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../library/application/canonical_library_repository.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../settings/application/content_safety_preferences.dart';
import '../../watch/domain/normalized_models.dart';
import '../data/anime_titles_service.dart';
import '../data/legacy_js_runtime.dart';
import '../domain/legacy_js_models.dart';
import '../domain/legacy_js_parsers.dart';
import '../domain/legacy_js_reader.dart';
import 'addon_capabilities.dart';
import 'legacy_addon_access.dart';
import 'legacy_js_addons_provider.dart';
import 'legacy_reader_policy.dart';
import 'title_variant_session.dart';

/// Stable key for title-variant resolution: excludes addonId so variants are
/// computed once and shared across all addons searching the same media.
class _TitleVariantsKey {
  const _TitleVariantsKey({
    required this.media,
    required this.languageCodes,
    this.epoch = 0,
  });

  final MediaItem media;
  final List<String> languageCodes;
  final int epoch;

  @override
  bool operator ==(Object other) {
    if (other is! _TitleVariantsKey) return false;
    if (other.epoch != epoch) return false;
    if (other.media.externalIds['shikimori'] !=
        media.externalIds['shikimori']) {
      return false;
    }
    if (other.media.id != media.id) return false;
    if (other.media.title != media.title) return false;
    if (other.media.originalTitle != media.originalTitle) return false;
    if (other.media.originalLanguage != media.originalLanguage) return false;
    if (other.media.externalIds['tmdb'] != media.externalIds['tmdb']) {
      return false;
    }
    if (other.media.externalIds['anilist'] != media.externalIds['anilist']) {
      return false;
    }
    if (other.media.externalIds['mal'] != media.externalIds['mal']) {
      return false;
    }
    if (other.media.externalIds[LegacyJsNames.seasonNumber] !=
        media.externalIds[LegacyJsNames.seasonNumber]) {
      return false;
    }
    if (other.media.externalIds[LegacyJsNames.seasonName] !=
        media.externalIds[LegacyJsNames.seasonName]) {
      return false;
    }
    if (other.media.externalIds[LegacyJsNames.seasonOriginalName] !=
        media.externalIds[LegacyJsNames.seasonOriginalName]) {
      return false;
    }
    if (other.media.externalIds[LegacyJsNames.seasonAliases] !=
        media.externalIds[LegacyJsNames.seasonAliases]) {
      return false;
    }
    if (!_sameStringList(other.media.aliases, media.aliases)) return false;
    if (other.languageCodes.length != languageCodes.length) return false;
    for (int i = 0; i < languageCodes.length; i++) {
      if (other.languageCodes[i] != languageCodes[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    media.id,
    epoch,
    media.externalIds['shikimori'],
    media.title,
    media.originalTitle,
    media.originalLanguage,
    media.externalIds['tmdb'],
    media.externalIds['anilist'],
    media.externalIds['mal'],
    media.externalIds[LegacyJsNames.seasonNumber],
    media.externalIds[LegacyJsNames.seasonName],
    media.externalIds[LegacyJsNames.seasonOriginalName],
    media.externalIds[LegacyJsNames.seasonAliases],
    Object.hashAll(media.aliases),
    Object.hashAll(languageCodes),
  );
}

final legacyJsSourceLanguagesProvider =
    NotifierProvider<LegacyJsSourceLanguageController, List<String>>(
      LegacyJsSourceLanguageController.new,
    );

final legacyJsTitleVariantsProvider =
    FutureProvider.family<List<LegacyJsTitleVariant>, _TitleVariantsKey>((
      Ref ref,
      _TitleVariantsKey key,
    ) async {
      final List<LegacyJsTitleVariant> variants = await _buildTitleVariants(
        media: key.media,
        languageCodes: key.languageCodes,
        settings: ref.watch(settingsProvider),
        catalogMode: ref.watch(catalogModeProvider),
      );
      _debugPrintTitleVariants(key.media.title, variants, key.languageCodes);
      return variants;
    });

final _titleSessions = <TitleVariantSession>{};
final _titleSessionProvider = Provider.autoDispose
    .family<TitleVariantSession, _TitleVariantsKey>((ref, key) {
      final session = createSourceTitleSession(
        media: key.media,
        languageCodes: key.languageCodes,
        settings: ref.watch(settingsProvider),
        catalogMode: ref.watch(catalogModeProvider),
      );
      _titleSessions.add(session);
      ref.onDispose(() {
        session.cancel();
        _titleSessions.remove(session);
      });
      return session;
    });

TitleVariantSession createSourceTitleSession({
  required MediaItem media,
  required List<String> languageCodes,
  required SettingsState settings,
  CatalogMode catalogMode = CatalogMode.anilist,
  Dio? titleClient,
}) {
  final token = CancelToken();
  late final TitleVariantSession session;
  session = TitleVariantSession(
    _titleVariantBatches(
      media: media,
      languageCodes: languageCodes,
      settings: settings,
      catalogMode: catalogMode,
      cancelToken: token,
      titleClient: titleClient,
      onRussianSettled: () => session.markLanguageSettled('ru'),
    ),
    onCancel: () => token.cancel('source search cancelled'),
  );
  return session;
}

Stream<List<LegacyJsTitleVariant>> _titleVariantBatches({
  required MediaItem media,
  required List<String> languageCodes,
  required SettingsState settings,
  required CatalogMode catalogMode,
  required CancelToken cancelToken,
  required void Function() onRussianSettled,
  Dio? titleClient,
}) async* {
  final codes = languageCodes.isEmpty
      ? LegacyJsSearchLanguage.defaultPriority
      : languageCodes;
  yield await _buildTitleVariants(
    media: media,
    languageCodes: codes,
    settings: settings,
    catalogMode: catalogMode,
    resolveNetwork: false,
  );
  if (cancelToken.isCancelled) return;
  if (media.type != MediaType.anime) {
    yield await _buildTitleVariants(
      media: media,
      languageCodes: languageCodes,
      settings: settings,
      catalogMode: catalogMode,
    );
    return;
  }
  final seasonName = media.externalIds[LegacyJsNames.seasonName] ?? '';
  final distinctSeason =
      seasonName.isNotEmpty &&
      !RegExp(r'^Season\s+\d+$', caseSensitive: false).hasMatch(seasonName) &&
      seasonName.toLowerCase() != media.title.toLowerCase() &&
      seasonName.toLowerCase() != media.originalTitle.toLowerCase();
  // Parent IDs identify the series, not an independently selected season.
  // Never enrich that season with the parent's Russian title.
  await for (final titles in AnimeTitlesService.watch(
    anilistId: distinctSeason ? null : media.externalIds['anilist'],
    malId: distinctSeason ? null : media.externalIds['mal'],
    shikimoriId: distinctSeason ? null : media.externalIds['shikimori'],
    languageCodes: codes,
    titleCandidates: distinctSeason
        ? [
            seasonName,
            media.externalIds[LegacyJsNames.seasonOriginalName] ?? '',
            ...(media.externalIds[LegacyJsNames.seasonAliases] ?? '').split(
              '\n',
            ),
          ]
        : [media.title, media.originalTitle, ...media.aliases],
    cancelToken: cancelToken,
    dio: titleClient,
  )) {
    if (cancelToken.isCancelled) return;
    yield await _buildTitleVariants(
      media: media,
      languageCodes: languageCodes,
      settings: settings,
      catalogMode: catalogMode,
      resolveNetwork: false,
      resolvedTitles: titles,
    );
    if (titles.settledProviders.contains('shiki')) onRussianSettled();
  }
}

@visibleForTesting
Future<List<LegacyJsTitleVariant>> buildLegacyJsTitleVariantsForTest({
  required MediaItem media,
  required List<String> languageCodes,
  required SettingsState settings,
  CatalogMode catalogMode = CatalogMode.tmdb,
}) {
  return _buildTitleVariants(
    media: media,
    languageCodes: languageCodes,
    settings: settings,
    catalogMode: catalogMode,
  );
}

// Monotonically increasing epoch. Incrementing it synchronously cancels every
// running search loop without touching Riverpod providers (which would restart
// them while their listeners are still alive).
int _legacyJsSearchEpoch = 0;
final Map<String, LegacyJsSourceSearchBundle> _legacyJsSearchCompletedCache =
    <String, LegacyJsSourceSearchBundle>{};

/// Call this synchronously before switching away from the Find Sources tab.
/// Every in-flight search loop will see the stale epoch and break on its next
/// await, without restarting the providers.
void cancelAllLegacyJsSearches([LegacyJsRuntime? runtime]) {
  _legacyJsSearchEpoch++;
  for (final session in _titleSessions.toList()) {
    session.cancel();
  }
  runtime?.cancelActiveSearches();
  debugPrint(
    '[Addons] Search loading cancel requested epoch=$_legacyJsSearchEpoch',
  );
}

// Readers share the video picker UI, but never query video modules, send
// manga IDs to anime metadata services, or reuse cached video matches.
final legacyJsReaderSearchProvider = FutureProvider.autoDispose
    .family<LegacyJsSourceSearchBundle, LegacyJsSourceSearchRequest>((
      ref,
      request,
    ) async {
      const empty = LegacyJsSourceSearchBundle(
        variants: [],
        results: [],
        errors: [],
      );
      final id = request.addonId;
      final content = ref.watch(metadataContentPolicyProvider);
      if (id == null ||
          !isReadingMedia(request.media) ||
          ref.watch(contentSafetyPreferencesProvider).isLoading ||
          !content.allowsInstalledAddonSources(request.media) ||
          ref.watch(legacyAddonAccessProvider).value?.allows(id) != true) {
        return empty;
      }
      final addon = ref.watch(legacyJsAddonsProvider).byId(id);
      if (addon == null) return empty;
      final policy = legacyReaderPolicy(addon, content);
      if (!addon.enabled ||
          legacyReadingTypes(addon.manifest).isEmpty ||
          !readerAllows(policy, addon.manifest.raw)) {
        return empty;
      }
      final runtime = ref.watch(legacyJsRuntimeProvider);
      final codes = request.languageCodes.isEmpty
          ? LegacyJsSearchLanguage.defaultPriority
          : request.languageCodes;
      final custom = request.customQuery?.trim();
      final variants = custom == null
          ? await _buildTitleVariants(
              media: request.media,
              languageCodes: codes,
              settings: ref.watch(settingsProvider),
              catalogMode: ref.watch(catalogModeProvider),
              resolveNetwork: false,
            )
          : [
              LegacyJsTitleVariant(
                languageCode: _detectLanguageCode(custom, codes.first),
                title: custom,
              ),
            ];
      final queries = <String, LegacyJsTitleVariant>{};
      // Try the best title in each preferred language before the extra aliases.
      for (final code in codes) {
        final localized = variants.where((v) => v.languageCode == code);
        final first =
            localized.where((v) => v.source != 'alias').firstOrNull ??
            localized.firstOrNull;
        if (first != null) queries[first.title.toLowerCase()] = first;
      }
      for (final v in variants) {
        if (queries.isEmpty || codes.contains(v.languageCode)) {
          queries.putIfAbsent(v.title.toLowerCase(), () => v);
        }
      }
      final hits = <String, LegacyJsSearchResult>{};
      for (final v in queries.values.take(3)) {
        if (!ref.mounted) return empty;
        try {
          final rows = await runtime.searchResults(
            addon: addon,
            keyword: v.title,
            languageCode: v.languageCode,
            titleVariants: variants,
            shouldCancel: () => !ref.mounted,
          );
          for (final row
              in rows.where((r) => validReaderMatch(r, policy)).take(100)) {
            hits.putIfAbsent(row.href, () => row);
          }
          if (hits.values.any((r) => r.score >= 0.85)) break;
        } on LegacyJsAddonException catch (e) {
          if (hits.isEmpty) {
            return LegacyJsSourceSearchBundle(
              variants: variants,
              results: const [],
              errors: [
                LegacyJsSourceError(
                  addonId: id,
                  addonName: addon.manifest.sourceName,
                  message: e.message,
                ),
              ],
            );
          }
          break;
        }
      }
      // Preserve the provider's order for equal scores (editions, spin-offs).
      final ranked = hits.values.indexed.toList()
        ..sort((a, b) {
          final score = b.$2.score.compareTo(a.$2.score);
          return score == 0 ? a.$1.compareTo(b.$1) : score;
        });
      return LegacyJsSourceSearchBundle(
        variants: variants,
        results: [for (final row in ranked.take(100)) row.$2],
        errors: const [],
      );
    });

final legacyJsSourceSearchProvider = FutureProvider.autoDispose
    .family<LegacyJsSourceSearchBundle, LegacyJsSourceSearchRequest>((
      Ref ref,
      LegacyJsSourceSearchRequest request,
    ) async {
      final LegacyAddonConsent consent =
          ref.watch(legacyAddonAccessProvider).value ??
          const LegacyAddonConsent();
      if (!consent.enabled || isReadingMedia(request.media)) {
        return const LegacyJsSourceSearchBundle(
          variants: [],
          results: [],
          errors: [],
        );
      }
      final addons = ref
          .watch(legacyJsAddonsProvider)
          .enabled
          .where(
            (addon) =>
                consent.allows(addon.id) &&
                legacyVideoTypes(
                  addon.manifest,
                ).contains(request.media.type.name) &&
                (request.addonId == null || addon.id == request.addonId),
          )
          .toList(growable: false);
      final addonIds = addons.map((addon) => addon.id).toSet();
      final String cacheKey = _legacyJsSearchCacheKey(request);

      final LegacyJsSourceSearchBundle? cached =
          _legacyJsSearchCompletedCache[cacheKey];
      if (cached != null) {
        debugPrint(
          '[Addons] Search loading cache hit ${_legacyJsSearchDebugLabel(request)}',
        );
        return LegacyJsSourceSearchBundle(
          variants: cached.variants,
          results: cached.results
              .where((result) => addonIds.contains(result.addonId))
              .toList(),
          errors: cached.errors,
        );
      }
      final Stopwatch searchStopwatch = Stopwatch()..start();
      final String searchLabel = _legacyJsSearchDebugLabel(request);
      debugPrint('[Addons] Search loading start $searchLabel');
      // Capture epoch at provider start. Any later increment stops this run.
      final int myEpoch = _legacyJsSearchEpoch;
      bool providerDisposed = false;
      bool completed = false;
      ref.onDispose(() {
        providerDisposed = true;
        if (!completed) {
          debugPrint(
            '[Addons] Search loading disposed $searchLabel '
            'elapsed=${searchStopwatch.elapsedMilliseconds}ms',
          );
        }
      });
      bool shouldStop() => providerDisposed || _legacyJsSearchEpoch != myEpoch;

      try {
        final TitleVariantSession titleSession = ref.watch(
          _titleSessionProvider(
            _TitleVariantsKey(
              media: request.media,
              languageCodes: request.languageCodes,
              epoch: myEpoch,
            ),
          ),
        );
        List<LegacyJsTitleVariant> variants = request.customQuery != null
            ? await titleSession.initial
            : await titleSession.forLanguage(
                (request.languageCodes.isEmpty
                        ? LegacyJsSearchLanguage.defaultPriority
                        : request.languageCodes)
                    .first,
              );
        debugPrint(
          '[Addons] Search loading variants $searchLabel '
          'variants=${variants.length} addons=${addons.length} '
          'elapsed=${searchStopwatch.elapsedMilliseconds}ms',
        );
        if (shouldStop()) {
          completed = true;
          debugPrint(
            '[Addons] Search loading cancelled $searchLabel '
            'stage=variants elapsed=${searchStopwatch.elapsedMilliseconds}ms',
          );
          return LegacyJsSourceSearchBundle(
            variants: variants,
            results: const <LegacyJsSearchResult>[],
            errors: const <LegacyJsSourceError>[],
          );
        }
        if (addons.isEmpty) {
          completed = true;
          debugPrint(
            '[Addons] Search loading done $searchLabel '
            'reason=no_addons elapsed=${searchStopwatch.elapsedMilliseconds}ms',
          );
          return LegacyJsSourceSearchBundle(
            variants: variants,
            results: const <LegacyJsSearchResult>[],
            errors: const <LegacyJsSourceError>[],
          );
        }

        final Map<String, LegacyJsSearchResult> deduped =
            <String, LegacyJsSearchResult>{};
        final List<LegacyJsSourceError> errors = <LegacyJsSourceError>[];
        final Set<String> matchedAddonIds = <String>{};
        final blocked = <String>{};
        final List<String> languageCodes = request.languageCodes.isEmpty
            ? LegacyJsSearchLanguage.defaultPriority
            : request.languageCodes;
        final runtime = ref.watch(legacyJsRuntimeProvider);
        final queryLedger = TitleQueryLedger();

        final batches = request.customQuery != null
            ? Stream.value(variants)
            : titleSession.watch();
        await for (final batch in batches) {
          if (shouldStop()) break;
          if (matchedAddonIds.length + blocked.length == addons.length) break;
          variants = batch;
          outer:
          for (
            int languageIndex = 0;
            languageIndex < languageCodes.length;
            languageIndex += 1
          ) {
            if (shouldStop()) break;
            final String languageCode = languageCodes[languageIndex];
            final List<String> queries = queryLedger.acceptBatch(
              languageCode,
              request.customQuery != null
                  ? <String>[request.customQuery!]
                  : _queriesForLanguage(
                      variants: variants,
                      languageCode: languageCode,
                      fallbackTitle: request.media.title,
                      fallbackOriginalTitle: request.media.originalTitle,
                    ),
            );
            debugPrint(
              '[Addons] Search loading language $searchLabel '
              'language=$languageCode queries=${queries.length}',
            );
            for (final LegacyJsInstalledAddon addon in addons) {
              if (shouldStop()) break outer;
              if (matchedAddonIds.contains(addon.id) ||
                  blocked.contains(addon.id)) {
                continue;
              }
              for (final String query
                  in queries
                      .where(
                        (query) => !queryLedger.wasAttempted(
                          addon.id,
                          languageCode,
                          query,
                        ),
                      )
                      .take(3)) {
                if (shouldStop()) break outer;
                if (!queryLedger.claim(addon.id, languageCode, query)) {
                  continue;
                }
                final Stopwatch queryStopwatch = Stopwatch()..start();
                try {
                  debugPrint(
                    '[Addons] Search addon="${addon.manifest.sourceName}" '
                    'language=$languageCode query="$query"',
                  );
                  final List<LegacyJsSearchResult> results = await runtime
                      .searchResults(
                        addon: addon,
                        keyword: query,
                        languageCode: languageCode,
                        titleVariants: variants,
                        shouldCancel: shouldStop,
                      );
                  if (shouldStop()) break outer;
                  debugPrint(
                    '[Addons] Search result addon="${addon.manifest.sourceName}" '
                    'language=$languageCode query="$query" '
                    'count=${results.length} '
                    'elapsed=${queryStopwatch.elapsedMilliseconds}ms',
                  );
                  for (final LegacyJsSearchResult result in results) {
                    final String key = '${addon.id}:${result.href}';
                    final LegacyJsSearchResult? previous = deduped[key];
                    if (previous == null || result.score > previous.score) {
                      deduped[key] = result;
                    }
                  }
                  if (results.isNotEmpty) {
                    matchedAddonIds.add(addon.id);
                    break;
                  }
                } on Object catch (error) {
                  if (shouldStop()) break outer;
                  debugPrint(
                    '[Addons] Search error addon="${addon.manifest.sourceName}" '
                    'language=$languageCode query="$query" '
                    'elapsed=${queryStopwatch.elapsedMilliseconds}ms '
                    'error=${_friendlyError(error)}',
                  );
                  if (error is LegacyJsAddonException &&
                      !error.retryWithAnotherTitle) {
                    blocked.add(addon.id);
                  }
                  errors.add(
                    LegacyJsSourceError(
                      addonId: addon.id,
                      addonName: addon.manifest.sourceName,
                      message: _friendlyError(error),
                    ),
                  );
                  break;
                }
              }
            }
          }
          if (matchedAddonIds.length + blocked.length == addons.length) break;
        }

        final List<LegacyJsSearchResult> results = deduped.values.toList();
        results.sort((LegacyJsSearchResult a, LegacyJsSearchResult b) {
          final int score = b.score.compareTo(a.score);
          if (score != 0) {
            return score;
          }
          final int language = languageCodes
              .indexOf(a.languageCode)
              .compareTo(languageCodes.indexOf(b.languageCode));
          if (language != 0) {
            return language;
          }
          return a.title.compareTo(b.title);
        });
        final List<LegacyJsSourceError> uniqueErrors = _uniqueErrors(errors);
        final bool cancelled = shouldStop();
        final LegacyJsSourceSearchBundle bundle = LegacyJsSourceSearchBundle(
          variants: variants,
          results: results,
          errors: uniqueErrors,
        );
        completed = true;
        if (cancelled) {
          debugPrint(
            '[Addons] Search loading cancelled $searchLabel '
            'results=${results.length} errors=${uniqueErrors.length} '
            'matchedAddons=${matchedAddonIds.length} '
            'elapsed=${searchStopwatch.elapsedMilliseconds}ms',
          );
        } else {
          // An outage/empty lookup must remain retryable after metadata or a
          // provider recovers, rather than becoming a permanent empty cache.
          if (results.isNotEmpty && uniqueErrors.isEmpty) {
            // A home-screen app can stay alive across many different titles.
            // Keep the latest successful rows without retaining every search.
            if (kIsWeb) {
              _legacyJsSearchCompletedCache.remove(cacheKey);
              if (_legacyJsSearchCompletedCache.length >= 48) {
                _legacyJsSearchCompletedCache.remove(
                  _legacyJsSearchCompletedCache.keys.first,
                );
              }
            }
            _legacyJsSearchCompletedCache[cacheKey] = bundle;
          }
          debugPrint(
            '[Addons] Search loading done $searchLabel '
            'results=${results.length} errors=${uniqueErrors.length} '
            'matchedAddons=${matchedAddonIds.length} '
            'elapsed=${searchStopwatch.elapsedMilliseconds}ms',
          );
        }
        return bundle;
      } on Object catch (error) {
        completed = true;
        debugPrint(
          '[Addons] Search loading failed $searchLabel '
          'elapsed=${searchStopwatch.elapsedMilliseconds}ms '
          'error=${_friendlyError(error)}',
        );
        rethrow;
      } finally {
        if (!completed && shouldStop()) {
          debugPrint(
            '[Addons] Search loading cancelled $searchLabel '
            'elapsed=${searchStopwatch.elapsedMilliseconds}ms',
          );
        }
      }
    });

// These two dependent providers describe one playback attempt. Retrying at
// either layer hides errors from the picker and multiplies auto-next retries.
// The picker and the auto-next coordinator already own explicit retries.
final legacyJsStreamResolveProvider =
    FutureProvider.family<LegacyJsResolvedStreams, LegacyJsStreamRequest>((
      Ref ref,
      LegacyJsStreamRequest request,
    ) async {
      final LegacyJsInstalledAddon? addon = ref
          .watch(legacyJsAddonsProvider)
          .byId(request.addonId);
      final video = _requireVideoAddon(addon);
      return ref
          .watch(legacyJsRuntimeProvider)
          .extractStreams(
            addon: video,
            episode: request.episode,
            voiceover: request.voiceover,
            shouldCancel: () => !ref.mounted,
          );
    }, retry: (_, _) => null);

final legacyJsStreamBundleProvider =
    FutureProvider.family<NormalizedStreamBundle, LegacyJsStreamRequest>((
      Ref ref,
      LegacyJsStreamRequest request,
    ) async {
      final LegacyJsInstalledAddon? addon = ref
          .watch(legacyJsAddonsProvider)
          .byId(request.addonId);
      final video = _requireVideoAddon(addon);
      final LegacyJsResolvedStreams streams = await ref.watch(
        legacyJsStreamResolveProvider(request).future,
      );
      return _playbackBundle(
        ref.container,
        ref.watch(legacyJsRuntimeProvider),
        video,
        request,
        streams,
      );
    }, retry: (_, _) => null);

LegacyJsInstalledAddon _requireVideoAddon(LegacyJsInstalledAddon? addon) {
  if (addon == null ||
      !addon.enabled ||
      legacyVideoTypes(addon.manifest).isEmpty) {
    throw const LegacyJsAddonException(
      'This addon is unavailable for video playback.',
    );
  }
  return addon;
}

/// An automatic transition owns its lookup. Never put an unfinished or
/// cancelled lookup into the picker or watch party's shared provider cache.
Future<NormalizedStreamBundle> resolveNextLegacyJsStream(
  ProviderContainer container,
  LegacyJsStreamRequest request, {
  required bool Function() isCancelled,
}) async {
  final addon = _requireVideoAddon(
    container.read(legacyJsAddonsProvider).byId(request.addonId),
  );
  final runtime = container.read(legacyJsRuntimeProvider);
  final streams = await runtime.extractStreams(
    addon: addon,
    episode: request.episode,
    voiceover: request.voiceover,
    shouldCancel: isCancelled,
  );
  if (isCancelled() ||
      !identical(
        container.read(legacyJsAddonsProvider).byId(request.addonId),
        addon,
      )) {
    throw const LegacyJsAddonException('Stream resolution cancelled.');
  }
  return _playbackBundle(container, runtime, addon, request, streams);
}

NormalizedStreamBundle _playbackBundle(
  ProviderContainer container,
  LegacyJsRuntime runtime,
  LegacyJsInstalledAddon addon,
  LegacyJsStreamRequest request,
  LegacyJsResolvedStreams streams,
) {
  Future<NormalizedStreamBundle> refreshBundle(
    bool Function() isCancelled,
  ) async {
    if (isCancelled()) {
      throw const LegacyJsAddonException('Stream resolution cancelled.');
    }
    invalidateLegacyJsStreamCaches(container.invalidate, request);
    final refreshed = await runtime.refreshStream(
      addon: addon,
      episode: request.episode,
      voiceover: request.voiceover,
      shouldCancel: isCancelled,
    );
    if (isCancelled()) {
      throw const LegacyJsAddonException('Stream resolution cancelled.');
    }
    return _playbackBundle(container, runtime, addon, request, refreshed);
  }

  final bundle = parseLegacyJsStreamBundle(
    streams,
    streamType: addon.manifest.streamType,
    refresh: () => refreshBundle(() => false),
    refreshCancellable: refreshBundle,
  );
  if (bundle.availableServers.isEmpty) {
    throw LegacyJsAddonException(
      '${addon.manifest.sourceName} did not return any playable streams.',
    );
  }
  return bundle;
}

final legacyJsEpisodeProgressProvider =
    NotifierProvider<LegacyJsEpisodeProgressController, Set<String>>(
      LegacyJsEpisodeProgressController.new,
    );

class LegacyJsSourceSearchBundle {
  const LegacyJsSourceSearchBundle({
    required this.variants,
    required this.results,
    required this.errors,
  });

  final List<LegacyJsTitleVariant> variants;
  final List<LegacyJsSearchResult> results;
  final List<LegacyJsSourceError> errors;
}

class LegacyJsSourceError {
  const LegacyJsSourceError({
    required this.addonId,
    required this.addonName,
    required this.message,
  });

  final String addonId;
  final String addonName;
  final String message;
}

class LegacyJsSourceLanguageController extends Notifier<List<String>> {
  static const String preferenceKey = LegacyJsNames.sourceLanguagesKey;

  @override
  List<String> build() {
    unawaited(_load());
    return const <String>[];
  }

  Future<void> toggle(String code) async {
    final Set<String> supportedCodes = LegacyJsSearchLanguage.supported
        .map((LegacyJsSearchLanguage language) => language.code)
        .toSet();
    if (!supportedCodes.contains(code)) {
      return;
    }
    final List<String> next = <String>[...state];
    if (next.contains(code)) {
      next.remove(code);
    } else {
      next.add(code);
    }
    if (next.isEmpty) {
      next.add(LegacyJsSearchLanguage.defaultPriority.first);
    }
    state = next;
    debugPrint('[Addons] Source language order: ${state.join(' -> ')}');
    await _save();
  }

  Future<void> move(String code, int direction) async {
    final List<String> next = <String>[...state];
    final int index = next.indexOf(code);
    final int target = index + direction;
    if (index == -1 || target < 0 || target >= next.length) {
      return;
    }
    next
      ..removeAt(index)
      ..insert(target, code);
    state = next;
    debugPrint('[Addons] Source language order: ${state.join(' -> ')}');
    await _save();
  }

  Future<void> _load() async {
    try {
      final SharedPreferences preferences =
          await SharedPreferences.getInstance();
      final List<String>? saved = preferences.getStringList(preferenceKey);
      final List<String> supportedCodes = LegacyJsSearchLanguage.supported
          .map((LegacyJsSearchLanguage language) => language.code)
          .toList(growable: false);
      final bool hadUnsupportedCodes =
          saved?.any((String code) => !supportedCodes.contains(code)) ?? false;
      final List<String> filtered =
          (saved ?? LegacyJsSearchLanguage.defaultPriority)
              .where(supportedCodes.contains)
              .toList(growable: false);
      final List<String> next = filtered.isEmpty
          ? LegacyJsSearchLanguage.defaultPriority
          : hadUnsupportedCodes
          ? _withMissingDefaultLanguages(filtered)
          : filtered;
      if (!_sameStringList(state, next)) {
        state = next;
      }
      if (saved != null && !_sameStringList(saved, next)) {
        await preferences.setStringList(preferenceKey, next);
      }
    } catch (_) {
      if (state.isEmpty) {
        state = LegacyJsSearchLanguage.defaultPriority;
      }
    }
  }

  Future<void> _save() async {
    final SharedPreferences preferences = await SharedPreferences.getInstance();
    await preferences.setStringList(preferenceKey, state);
  }
}

List<String> _withMissingDefaultLanguages(List<String> languageCodes) {
  final List<String> next = <String>[...languageCodes];
  for (final String code in LegacyJsSearchLanguage.defaultPriority) {
    if (!next.contains(code)) {
      next.add(code);
    }
  }
  return next;
}

bool _sameStringList(List<String> a, List<String> b) {
  if (a.length != b.length) {
    return false;
  }
  for (int index = 0; index < a.length; index += 1) {
    if (a[index] != b[index]) {
      return false;
    }
  }
  return true;
}

class LegacyJsEpisodeProgressController extends Notifier<Set<String>> {
  static const String _baseKey = LegacyJsNames.watchedEpisodesKey;
  late LibraryWorkspaceScope _workspace;

  @override
  Set<String> build() {
    _workspace = ref.watch(libraryWorkspaceScopeProvider);
    unawaited(_load(_workspace));
    return <String>{};
  }

  String keyFor({
    required String mediaId,
    required LegacyJsSearchResult result,
    required LegacyJsEpisode episode,
  }) {
    return '$mediaId|${result.addonId}|${result.href}|${episode.href}';
  }

  Future<void> _load(LibraryWorkspaceScope workspace) async {
    final String key = '$_baseKey.${workspace.replicaNamespace}';
    final SharedPreferences preferences = await SharedPreferences.getInstance();
    final List<String>? scoped = preferences.getStringList(key);
    final List<String> loaded =
        scoped ??
        (workspace.importsLegacyData
            ? preferences.getStringList(_baseKey)
            : null) ??
        const <String>[];
    if (scoped == null && loaded.isNotEmpty) {
      await preferences.setStringList(key, loaded);
    }
    if (!ref.mounted || _workspace.workspaceId != workspace.workspaceId) return;
    state = loaded.toSet();
  }
}

Future<List<LegacyJsTitleVariant>> _buildTitleVariants({
  required MediaItem media,
  required List<String> languageCodes,
  required SettingsState settings,
  required CatalogMode catalogMode,
  bool resolveNetwork = true,
  AnimeTitles? resolvedTitles,
}) async {
  final Map<String, LegacyJsTitleVariant> variants =
      <String, LegacyJsTitleVariant>{};
  void add(String languageCode, String title, String source) {
    final String trimmed = title.trim();
    if (trimmed.isEmpty) {
      return;
    }
    variants.putIfAbsent(
      '${languageCode.toLowerCase()}|${trimmed.toLowerCase()}',
      () => LegacyJsTitleVariant(
        languageCode: languageCode,
        title: trimmed,
        source: source,
      ),
    );
  }

  final List<String> codes = languageCodes.isEmpty
      ? LegacyJsSearchLanguage.defaultPriority
      : languageCodes;
  final bool isAnime = media.type == MediaType.anime;
  final int seasonNumber =
      int.tryParse(media.externalIds[LegacyJsNames.seasonNumber] ?? '') ?? 0;
  final String seasonName = media.externalIds[LegacyJsNames.seasonName] ?? '';
  final String seasonFullTitle =
      media.externalIds[LegacyJsNames.seasonFullTitle] ?? '';
  final String originalSeasonName =
      media.externalIds[LegacyJsNames.seasonOriginalName] ?? '';
  final List<String> seasonAliases =
      (media.externalIds[LegacyJsNames.seasonAliases] ?? '')
          .split('\n')
          .map((String value) => value.trim())
          .where((String value) => value.isNotEmpty)
          .toList(growable: false);

  final bool canReadTmdbTranslations =
      resolveNetwork &&
      catalogMode == CatalogMode.tmdb &&
      settings.effectiveTmdbReadAccessToken.isNotEmpty &&
      media.externalIds['tmdb'] != null;
  Map<String, String> translated = const <String, String>{};
  Map<String, String> seasonTranslated = const <String, String>{};
  if (canReadTmdbTranslations) {
    try {
      translated = await _fetchTmdbTranslations(
        media: media,
        languageCodes: codes,
        settings: settings,
      );
    } on Object {
      // Translation lookup is a best-effort search enhancement.
    }
    if (codes.contains('en') && (translated['en'] ?? '').trim().isEmpty) {
      try {
        final String englishTitle = await _fetchTmdbTitleForLanguage(
          media: media,
          language: 'en-US',
          settings: settings,
        );
        if (englishTitle.trim().isNotEmpty) {
          translated = <String, String>{...translated, 'en': englishTitle};
        }
      } on Object {
        // English title fallback is also best-effort.
      }
    }
    if (seasonNumber > 0) {
      try {
        seasonTranslated = await _fetchTmdbSeasonTranslations(
          media: media,
          seasonNumber: seasonNumber,
          languageCodes: codes,
          settings: settings,
        );
      } on Object {
        // Season translation lookup is a best-effort search enhancement.
      }
    }
  }

  // Resolve anime-specific titles from AniList / Jikan / Shikimori.
  if (isAnime && resolveNetwork && resolvedTitles == null) {
    final String? anilistId = media.externalIds['anilist'];
    final String? malId = media.externalIds['mal'];
    final List<String> animeTitleCandidates = <String>[
      media.title,
      media.originalTitle,
      ...media.aliases,
      seasonName,
      originalSeasonName,
      ...seasonAliases,
    ];

    // When a specific season with a distinctive name is selected, run a
    // second season-specific Shikimori search (no MAL ID -> falls through to
    // title search) so we get the correct season title in all languages.
    // Many multi-season anime have separate MAL entries per season/movie.
    final bool hasDistinctSeasonName =
        seasonName.isNotEmpty &&
        !RegExp(r'^Season\s+\d+$').hasMatch(seasonName) &&
        seasonName.toLowerCase() != media.title.toLowerCase() &&
        seasonName.toLowerCase() != media.originalTitle.toLowerCase();

    if (anilistId != null ||
        malId != null ||
        animeTitleCandidates.any((String title) => title.trim().isNotEmpty)) {
      try {
        // Series resolve (uses MAL/AniList IDs) and optional season resolve
        // (title-search only, season name first) run in parallel.
        final List<AnimeTitles> resolved = await Future.wait(
          <Future<AnimeTitles>>[
            AnimeTitlesService.resolve(
              anilistId: anilistId,
              malId: malId,
              shikimoriId: media.externalIds['shikimori'],
              languageCodes: codes,
              titleCandidates: animeTitleCandidates,
            ).catchError((_) async => const AnimeTitles()),
            if (hasDistinctSeasonName)
              AnimeTitlesService.resolve(
                titleCandidates: <String>[
                  seasonName,
                  originalSeasonName,
                  ...seasonAliases,
                ],
              ).catchError((_) async => const AnimeTitles()),
          ],
        );

        final AnimeTitles seriesAt = resolved[0];
        final AnimeTitles seasonAt = resolved.length > 1
            ? resolved[1]
            : const AnimeTitles();

        // Prefer season-specific titles; fall back to series-level titles.
        final String en = seasonAt.english.isNotEmpty
            ? seasonAt.english
            : seriesAt.english;
        final String romaji = seasonAt.romaji.isNotEmpty
            ? seasonAt.romaji
            : seriesAt.romaji;
        final String japanese = seasonAt.japanese.isNotEmpty
            ? seasonAt.japanese
            : seriesAt.japanese;
        final String ru = seasonAt.russian.isNotEmpty
            ? seasonAt.russian
            : seriesAt.russian;

        if (en.isNotEmpty) add('en', en, 'anime-api');
        if (romaji.isNotEmpty) add('ja', romaji, 'anime-api-romaji');
        if (japanese.isNotEmpty) add('ja', japanese, 'anime-api');
        if (ru.isNotEmpty) add('ru', ru, 'anime-api');
      } on Object {
        // Best-effort anime title enrichment.
      }
    }
  }

  if (resolvedTitles != null) {
    add('en', resolvedTitles.english, 'anime-api');
    add('ja', resolvedTitles.romaji, 'anime-api-romaji');
    add('ja', resolvedTitles.japanese, 'anime-api');
    add('ru', resolvedTitles.russian, 'anime-api');
  }

  final String metadataLanguageCode = settings.effectiveTmdbLanguage
      .split('-')
      .first
      .toLowerCase();
  for (final String code in codes) {
    final String? localizedTitle = translated[code];
    final String? title = localizedTitle;
    if (title != null && title.trim().isNotEmpty) {
      add(code, title, 'tmdb-$code');
    }

    if (code == metadataLanguageCode &&
        _textLooksLikeLanguage(media.title, code)) {
      add(code, media.title, 'metadata');
    }

    final String? localizedSeasonTitle = seasonTranslated[code];
    final String? metadataSeasonTitle = code == metadataLanguageCode
        ? seasonName
        : null;
    final String? seasonTitle = _realSeasonTitle(
      localizedSeasonTitle ?? metadataSeasonTitle,
      seasonNumber,
    );
    if (seasonTitle != null &&
        (localizedSeasonTitle != null ||
            _textLooksLikeLanguage(seasonTitle, code))) {
      final String seasonSource = localizedSeasonTitle != null
          ? 'tmdb-season-$code'
          : 'metadata-season';
      add(code, seasonTitle, seasonSource);
      if (title != null && title.trim().isNotEmpty) {
        final String? combined = _combinedTitleAndSeason(title, seasonTitle);
        if (combined != null) {
          add(code, combined, '$seasonSource-combined');
        }
      }
    }
  }

  // Full season title (e.g. "Jujutsu Kaisen: Shibuya Incident" or the raw
  // Japanese "青春ブタ野郎はサンタクロースの夢を見ない"). Language is detected
  // from the text itself so a Japanese TVDB season name goes into [ja], an
  // English one into [en], etc. Kept outside the language loop to avoid
  // duplicate adds and to bypass the _textLooksLikeLanguage guard.
  if (seasonFullTitle.isNotEmpty) {
    final String lang = _detectLanguageCode(
      seasonFullTitle,
      metadataLanguageCode,
    );
    add(lang, seasonFullTitle, 'season-full-title');
  }

  for (final String seasonAlias in <String>[
    originalSeasonName,
    ...seasonAliases,
  ]) {
    final String trimmed = seasonAlias.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == seasonName.toLowerCase()) {
      continue;
    }
    final String lang = _detectLanguageCode(trimmed, metadataLanguageCode);
    add(lang, trimmed, 'season-alias');
    final String? fullAlias = _combinedTitleAndSeason(media.title, trimmed);
    if (fullAlias != null) {
      add(lang, fullAlias, 'season-alias-combined');
    }
  }

  // Keep script detection in charge: romaji/Latin anime aliases should remain
  // usable in English searches, while Japanese-script aliases stay Japanese.
  final String titleLangCode = _detectLanguageCode(
    media.title,
    metadataLanguageCode,
  );
  add(titleLangCode, media.title, 'metadata');

  final String originalLangCode = _detectLanguageCode(
    media.originalTitle,
    metadataLanguageCode,
  );
  if (media.originalTitle.trim().isNotEmpty &&
      media.originalTitle.trim().toLowerCase() !=
          media.title.trim().toLowerCase()) {
    add(originalLangCode, media.originalTitle, 'original-title');
  }
  for (final String alias in media.aliases) {
    if (alias.trim().isNotEmpty) {
      add(_detectLanguageCode(alias, metadataLanguageCode), alias, 'alias');
    }
  }

  final List<LegacyJsTitleVariant> list = variants.values.toList();
  list.sort((LegacyJsTitleVariant a, LegacyJsTitleVariant b) {
    final int language = _languageIndex(
      codes,
      a.languageCode,
    ).compareTo(_languageIndex(codes, b.languageCode));
    if (language != 0) {
      return language;
    }
    return b.title.length.compareTo(a.title.length);
  });
  return list;
}

Future<Map<String, String>> _fetchTmdbTranslations({
  required MediaItem media,
  required List<String> languageCodes,
  required SettingsState settings,
}) async {
  final String tmdbId = media.externalIds['tmdb'] ?? '';
  if (tmdbId.isEmpty) {
    return const <String, String>{};
  }
  final String path = media.type == MediaType.movie
      ? '/movie/$tmdbId/translations'
      : '/tv/$tmdbId/translations';
  final Response<dynamic> response =
      await Dio(
        BaseOptions(
          baseUrl: 'https://api.themoviedb.org/3',
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 14),
        ),
      ).get<dynamic>(
        path,
        options: Options(
          headers: <String, String>{
            'Authorization': 'Bearer ${settings.effectiveTmdbReadAccessToken}',
            'accept': 'application/json',
          },
        ),
      );
  final Object? data = response.data;
  if (data is! Map<String, dynamic> || data['translations'] is! List<dynamic>) {
    return const <String, String>{};
  }
  final Map<String, String> titles = <String, String>{};
  for (final Object? item in data['translations'] as List<dynamic>) {
    if (item is! Map<String, dynamic>) {
      continue;
    }
    final String languageCode = item['iso_639_1']?.toString() ?? '';
    if (!languageCodes.contains(languageCode)) {
      continue;
    }
    final Object? translationData = item['data'];
    if (translationData is! Map<String, dynamic>) {
      continue;
    }
    final String title =
        (translationData['title'] ?? translationData['name'] ?? '').toString();
    if (title.trim().isNotEmpty) {
      titles[languageCode] = title.trim();
    }
  }
  return titles;
}

Future<Map<String, String>> _fetchTmdbSeasonTranslations({
  required MediaItem media,
  required int seasonNumber,
  required List<String> languageCodes,
  required SettingsState settings,
}) async {
  final String tmdbId = media.externalIds['tmdb'] ?? '';
  if (tmdbId.isEmpty || seasonNumber <= 0) {
    return const <String, String>{};
  }
  final Response<dynamic> response =
      await Dio(
        BaseOptions(
          baseUrl: 'https://api.themoviedb.org/3',
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 14),
        ),
      ).get<dynamic>(
        '/tv/$tmdbId/season/$seasonNumber/translations',
        options: Options(
          headers: <String, String>{
            'Authorization': 'Bearer ${settings.effectiveTmdbReadAccessToken}',
            'accept': 'application/json',
          },
        ),
      );
  final Object? data = response.data;
  if (data is! Map<String, dynamic> || data['translations'] is! List<dynamic>) {
    return const <String, String>{};
  }
  final Map<String, String> titles = <String, String>{};
  for (final Object? item in data['translations'] as List<dynamic>) {
    if (item is! Map<String, dynamic>) {
      continue;
    }
    final String languageCode = item['iso_639_1']?.toString() ?? '';
    if (!languageCodes.contains(languageCode)) {
      continue;
    }
    final Object? translationData = item['data'];
    if (translationData is! Map<String, dynamic>) {
      continue;
    }
    final String title =
        (translationData['name'] ?? translationData['title'] ?? '').toString();
    if (title.trim().isNotEmpty) {
      titles[languageCode] = title.trim();
    }
  }
  return titles;
}

Future<String> _fetchTmdbTitleForLanguage({
  required MediaItem media,
  required String language,
  required SettingsState settings,
}) async {
  final String tmdbId = media.externalIds['tmdb'] ?? '';
  if (tmdbId.isEmpty) {
    return '';
  }
  final String path = media.type == MediaType.movie
      ? '/movie/$tmdbId'
      : '/tv/$tmdbId';
  final Response<dynamic> response =
      await Dio(
        BaseOptions(
          baseUrl: 'https://api.themoviedb.org/3',
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 14),
        ),
      ).get<dynamic>(
        path,
        queryParameters: <String, String>{
          'language': language,
          'region': settings.tmdbRegion,
        },
        options: Options(
          headers: <String, String>{
            'Authorization': 'Bearer ${settings.effectiveTmdbReadAccessToken}',
            'accept': 'application/json',
          },
        ),
      );
  final Object? data = response.data;
  if (data is! Map<String, dynamic>) {
    return '';
  }
  return (data['title'] ?? data['name'] ?? '').toString().trim();
}

List<String> _queriesForLanguage({
  required List<LegacyJsTitleVariant> variants,
  required String languageCode,
  required String fallbackTitle,
  required String fallbackOriginalTitle,
}) {
  final List<String> queries = variants
      .where(
        (LegacyJsTitleVariant variant) => variant.languageCode == languageCode,
      )
      .map((LegacyJsTitleVariant variant) => variant.title)
      .toList(growable: true);
  if (queries.isEmpty) {
    if (_textLooksLikeLanguage(fallbackTitle, languageCode)) {
      queries.add(fallbackTitle);
    }
    if (fallbackOriginalTitle != fallbackTitle &&
        _textLooksLikeLanguage(fallbackOriginalTitle, languageCode)) {
      queries.add(fallbackOriginalTitle);
    }
  }
  final Set<String> seen = <String>{};
  return queries
      .where((String query) {
        final String key = query.trim().toLowerCase();
        if (key.isEmpty || seen.contains(key)) {
          return false;
        }
        seen.add(key);
        return true;
      })
      .toList(growable: false);
}

String? _realSeasonTitle(String? value, int seasonNumber) {
  final String title = value?.trim() ?? '';
  if (title.isEmpty || _isGenericSeasonName(title, seasonNumber)) {
    return null;
  }
  return title;
}

String? _combinedTitleAndSeason(String title, String seasonTitle) {
  final String trimmedTitle = title.trim();
  final String trimmedSeason = seasonTitle.trim();
  if (trimmedTitle.isEmpty || trimmedSeason.isEmpty) {
    return null;
  }
  final String normalizedTitle = _normalizedSeasonText(trimmedTitle);
  final String normalizedSeason = _normalizedSeasonText(trimmedSeason);
  if (normalizedTitle.contains(normalizedSeason) ||
      normalizedSeason.contains(normalizedTitle)) {
    return null;
  }
  return '$trimmedTitle: $trimmedSeason';
}

bool _isGenericSeasonName(String value, int seasonNumber) {
  final String normalized = _normalizedSeasonText(value);
  if (normalized.isEmpty) {
    return value.trim().isEmpty;
  }
  return normalized == 'season $seasonNumber' ||
      normalized == '$seasonNumber' ||
      normalized == 'series $seasonNumber' ||
      normalized == 's $seasonNumber' ||
      normalized == 's$seasonNumber';
}

String _normalizedSeasonText(String value) {
  return value
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

int _languageIndex(List<String> languageCodes, String languageCode) {
  final int index = languageCodes.indexOf(languageCode);
  return index == -1 ? languageCodes.length : index;
}

String _detectLanguageCode(String text, String fallback) {
  if (_containsJapaneseScript(text)) {
    return 'ja';
  }
  if (_containsCyrillicScript(text)) {
    return 'ru';
  }
  if (_textLooksLikeLanguage(text, 'en')) {
    return 'en';
  }
  final String normalizedFallback = fallback.trim().toLowerCase();
  if (normalizedFallback == 'eng') return 'en';
  if (normalizedFallback == 'rus' || normalizedFallback == 'ru') return 'ru';
  if (normalizedFallback == 'jpn' || normalizedFallback == 'ja') return 'ja';
  if (normalizedFallback.length >= 2) return normalizedFallback.substring(0, 2);
  return 'en';
}

bool _textLooksLikeLanguage(String text, String languageCode) {
  final String trimmed = text.trim();
  if (trimmed.isEmpty) {
    return false;
  }
  return switch (languageCode) {
    'ru' => _containsCyrillicScript(trimmed),
    'ja' => _containsJapaneseScript(trimmed),
    'en' =>
      !_containsCyrillicScript(trimmed) && !_containsJapaneseScript(trimmed),
    _ => false,
  };
}

bool _containsJapaneseScript(String text) {
  return text.runes.any(
    (int rune) =>
        (rune >= 0x3040 && rune <= 0x30FF) ||
        (rune >= 0x3400 && rune <= 0x9FFF),
  );
}

bool _containsCyrillicScript(String text) {
  return RegExp(r'[Ѐ-ӿ]').hasMatch(text);
}

List<LegacyJsSourceError> _uniqueErrors(List<LegacyJsSourceError> errors) {
  final Set<String> seen = <String>{};
  return errors
      .where((LegacyJsSourceError error) {
        final String key = '${error.addonId}|${error.message}';
        if (seen.contains(key)) {
          return false;
        }
        seen.add(key);
        return true;
      })
      .toList(growable: false);
}

String _friendlyError(Object error) {
  if (error is LegacyJsAddonException) {
    return error.message;
  }
  if (kIsWeb && _looksLikeBrowserNetworkBlock(error)) {
    return 'Browser blocked this source request. Configure Settings > API Connections > Addon web proxy URL, or use a source that allows browser CORS requests.';
  }
  return error.toString();
}

bool _looksLikeBrowserNetworkBlock(Object error) {
  if (error is DioException) {
    final String message = (error.message ?? '').toLowerCase();
    return error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.unknown ||
        message.contains('xmlhttprequest') ||
        message.contains('failed to fetch') ||
        message.contains('network layer') ||
        message.contains('connection errored');
  }
  final String message = error.toString().toLowerCase();
  return message.contains('xmlhttprequest') ||
      message.contains('failed to fetch') ||
      message.contains('network layer') ||
      message.contains('connection errored') ||
      message.contains('cors');
}

void _debugPrintTitleVariants(
  String mediaTitle,
  List<LegacyJsTitleVariant> variants,
  List<String> languageCodes,
) {
  final List<String> codes = languageCodes.isEmpty
      ? LegacyJsSearchLanguage.defaultPriority
      : languageCodes;
  final Map<String, List<String>> variantsByLang = <String, List<String>>{};
  for (final LegacyJsTitleVariant v in variants) {
    variantsByLang
        .putIfAbsent(v.languageCode, () => <String>[])
        .add('"${v.title}"');
  }
  final StringBuffer sb = StringBuffer('[Addons] Find Sources - "$mediaTitle"');
  for (final String code in codes) {
    final List<String> titles = variantsByLang[code] ?? const <String>[];
    sb.write('\n  [$code] ${titles.isEmpty ? "(none)" : titles.join(", ")}');
  }
  debugPrint(sb.toString());
}

String _legacyJsSearchDebugLabel(LegacyJsSourceSearchRequest request) {
  final String title = request.media.title
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final String addon = request.addonId == null
      ? 'all'
      : request.addonId!.trim();
  final String custom = request.customQuery?.trim() ?? '';
  return 'media="${title.isEmpty ? request.media.id : title}" '
      'id=${request.media.id} addon=$addon '
      'custom=${custom.isEmpty ? "none" : "\"$custom\""}';
}

String _legacyJsSearchCacheKey(LegacyJsSourceSearchRequest request) {
  return <String>[
    request.media.id,
    request.media.title,
    request.media.originalTitle,
    request.media.externalIds['anilist'] ?? '',
    request.media.externalIds['mal'] ?? '',
    request.media.externalIds['shikimori'] ?? '',
    request.media.aliases.join('\u0001'),
    request.media.externalIds[LegacyJsNames.seasonNumber] ?? '',
    request.media.externalIds[LegacyJsNames.seasonName] ?? '',
    request.media.externalIds[LegacyJsNames.seasonOriginalName] ?? '',
    request.media.externalIds[LegacyJsNames.seasonAliases] ?? '',
    request.addonId ?? '',
    request.customQuery ?? '',
    request.languageCodes.join('\u0001'),
  ].join('\u0002');
}

void invalidateLegacyJsStreamCaches(
  dynamic invalidate,
  LegacyJsStreamRequest request,
) {
  invalidate(legacyJsStreamResolveProvider(request));
  invalidate(legacyJsStreamBundleProvider(request));
}
