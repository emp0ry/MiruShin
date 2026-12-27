import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../metadata/application/metadata_cache_provider.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../tracking/application/tracker_sync_coordinator.dart';
import '../../tracking/domain/tracker_models.dart';
import '../data/watch_order_repository.dart';
import '../domain/watch_order.dart';

final watchOrderRepositoryProvider = Provider<WatchOrderRepository>((ref) {
  return WatchOrderRepository(
    shikimori: ref.watch(shikimoriClientProvider),
    anilist: ref.watch(anilistApiClientProvider),
    malFallback: ref.watch(malCatalogClientProvider),
    onPrimaryFailure: (Object error) {
      unawaited(
        ref
            .read(trackerSyncCoordinatorProvider)
            .recordProviderFailure(TrackerSource.anilist, error),
      );
    },
    onPrimarySuccess: () {
      unawaited(
        ref
            .read(trackerSyncCoordinatorProvider)
            .recordProviderSuccess(TrackerSource.anilist),
      );
    },
    cache: ref.watch(metadataCacheStoreProvider),
  );
});

final watchOrderProvider = FutureProvider.autoDispose.family<WatchOrder, int>(
  (ref, malId) => ref.watch(watchOrderRepositoryProvider).get(malId),
  retry: (_, _) => null,
);
