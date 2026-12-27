import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/catalog_request_context.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../profile/application/anilist_profile_provider.dart';
import '../../tracking/data/anilist_api_client.dart';
import '../../tracking/domain/anilist_connections.dart';

// An optional panel with an explicit retry must not spend the catalog budget
// on repeated background attempts while the user is reading the title.
final titleConnectionsProvider = FutureProvider.autoDispose
    .family<TitleConnections?, TitleKey>((ref, key) async {
      final client = ref.watch(anilistApiClientProvider);
      final request = CatalogRequestContext();
      ref.onDispose(request.cancel);
      final TitleConnections? result;
      try {
        result = await request.run(() => client.titleConnections(key));
      } on DioException catch (error) {
        // A MAL record may have no counterpart on AniList.
        if (error.response?.statusCode == 404) return null;
        rethrow;
      }
      if (result != null && ref.mounted) {
        final link = ref.keepAlive();
        final expiry = Timer(const Duration(minutes: 3), link.close);
        ref.onDispose(expiry.cancel);
      }
      return result;
    }, retry: (_, _) => null);

final entityProfileProvider = FutureProvider.autoDispose
    .family<EntityProfile, EntityKey>((ref, key) {
      final client = ref.watch(aniListProfileClientProvider);
      final request = CatalogRequestContext();
      ref.onDispose(request.cancel);
      return request.run(() => client.entityProfile(key));
    });

final voiceLanguageProvider = NotifierProvider<VoiceLanguage, String>(
  VoiceLanguage.new,
);

class VoiceLanguage extends Notifier<String> {
  static const _key = 'catalog.voiceLanguage';
  bool _chosen = false;
  @override
  String build() {
    unawaited(_restore());
    return 'Japanese';
  }

  Future<void> _restore() async {
    final saved = (await SharedPreferences.getInstance()).getString(_key);
    if (ref.mounted && !_chosen && saved != null && saved.isNotEmpty) {
      state = saved;
    }
  }

  Future<void> select(String language) async {
    _chosen = true;
    state = language;
    final prefs = await SharedPreferences.getInstance();
    if (ref.mounted && state == language) await prefs.setString(_key, language);
  }
}

// A toggle is not idempotent. Always check current membership first and
// reconcile ambiguous writes by reading the account instead of retrying.
final entityWritesProvider = NotifierProvider<EntityWrites, Set<EntityKey>>(
  EntityWrites.new,
);

class EntityWrites extends Notifier<Set<EntityKey>> {
  @override
  Set<EntityKey> build() {
    ref.watch(aniListProfileClientProvider);
    return {};
  }

  Future<void> setFavourite(EntityKey key, bool desired) async {
    final viewer = ref.read(aniListViewerIdProvider);
    if (viewer == null || !ref.read(aniListSignedInProvider)) {
      throw StateError('AniList login required');
    }
    final client = ref.read(aniListProfileClientProvider);
    if (state.contains(key)) return;
    bool current() =>
        ref.mounted &&
        ref.read(aniListViewerIdProvider) == viewer &&
        identical(ref.read(aniListProfileClientProvider), client);
    state = {...state, key};
    try {
      final previous = await client.entityFavourite(key);
      if (!current()) return;
      if (previous != desired) {
        try {
          await client.toggleEntityFavourite(key);
        } catch (_) {
          if (!current()) return;
          if (await client.entityFavourite(key) != desired) rethrow;
        }
      }
    } finally {
      if (current()) {
        ref.invalidate(entityProfileProvider(key));
        ref.invalidate(aniListProfileFavouritesProvider(viewer));
        state = {...state}..remove(key);
      }
    }
  }
}
