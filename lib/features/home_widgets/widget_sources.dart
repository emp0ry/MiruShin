import 'dart:async';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_routes.dart';
import '../../shared/models/anilist_models.dart';
import '../../shared/models/media_item.dart';
import '../library/application/canonical_library_repository.dart';
import '../library/application/episode_progress_provider.dart';
import '../library/application/local_library_provider.dart';
import '../metadata/application/metadata_content_policy.dart';
import '../metadata/application/metadata_providers.dart';
import '../profile/application/anilist_profile_provider.dart';
import '../profile/domain/anilist_profile_models.dart';
import '../tracking/application/tracker_library_provider.dart';
import '../watch/application/resume_choice.dart';
import 'widget_data.dart';
import 'widget_kind.dart';

/// Use the journal directly: the History page caps its list at 500 operations
/// (including background imports). Select only the fields needed for charts.
final widgetEventsProvider = StreamProvider.autoDispose<List<WidgetEvent>>((
  ref,
) {
  final db = ref.watch(canonicalLibraryRepositoryProvider).database;
  final from = clock.now().subtract(const Duration(days: 366));
  return db
      .customSelect(
        r'''
    SELECT json_extract(m.media_json, '$.id') AS media_id,
      o.occurred_at_ms AS at_ms,
      MAX(0, COALESCE(json_extract(o.after_json, '$.state.progress'), 0)
          - COALESCE(json_extract(o.before_json, '$.state.progress'), 0)) AS delta,
      CASE WHEN json_extract(o.after_json, '$.state.status') = 'completed'
         AND COALESCE(json_extract(o.before_json, '$.state.status'),'') != 'completed'
         THEN 1 ELSE 0 END AS finished
    FROM library_operation_records o
    JOIN canonical_media_records m ON m.local_id = o.local_id
    WHERE o.visible_in_log = 1 AND o.origin_kind IN ('user','player')
      AND o.occurred_at_ms >= ? AND json_valid(o.after_json)
      AND json_valid(o.before_json) AND json_valid(m.media_json)
    AND (delta > 0 OR finished = 1 OR o.intent = 'episodeCompleted')
    ORDER BY o.occurred_at_ms DESC
  ''',
        variables: [Variable<int>(from.millisecondsSinceEpoch)],
        readsFrom: {db.libraryOperationRecords, db.canonicalMediaRecords},
      )
      .watch()
      .map(
        (rows) => [
          for (final row in rows)
            if (row.readNullable<String>('media_id') case final id?)
              (
                id: id,
                at: DateTime.fromMillisecondsSinceEpoch(row.read<int>('at_ms')),
                progress: row.read<int>('delta'),
                completed: row.read<int>('finished') == 1,
              ),
        ],
      );
});

final _library = Provider.autoDispose((ref) {
  final anime = ref.watch(trackerLocalAnimeLibraryProvider);
  final manga = ref.watch(trackerLocalMangaLibraryProvider);
  if (anime.isLoading || manga.isLoading || anime.hasError || manga.hasError) {
    return null;
  }
  return <AniListAnimeListEntry>[
    for (final group in [anime, manga])
      for (final folder in group.requireValue.folders) ...folder.entries,
  ];
});

final _choices = StreamProvider.autoDispose((ref) async* {
  final library = ref.watch(_library);
  if (library == null) return;
  final choices = ref.watch(resumeChoicesProvider);
  Future<Map<String, ResumeChoice>> read() =>
      choices.recent(library.map((e) => e.mediaItem));
  yield await read();
  await for (final _ in choices.changes) {
    yield await read();
  }
});

final widgetCharactersProvider = Provider.autoDispose<List<MediaItem>>((ref) {
  final id = ref.watch(aniListViewerIdProvider);
  if (id == null || !ref.watch(aniListSignedInProvider)) return const [];
  final result = ref.watch(aniListProfileFavouritesProvider(id));
  return [
    if (!result.isLoading && result.asData != null)
      for (final item
          in result.requireValue[AniListFavouriteKind.characters]?.items ??
              const <MediaItem>[])
        if (widgetCharacter(item)) item,
  ];
});

final _feed = Provider.autoDispose<List<AniListActivity>>((ref) {
  final viewer = ref.watch(aniListViewerIdProvider);
  if (viewer == null || !ref.watch(aniListSignedInProvider)) return const [];
  final activities = ref.watch(
    aniListActivitiesProvider(
      AniListActivitiesQuery(
        userIdNot: viewer,
        isFollowing: true,
        typeIn: const ['ANIME_LIST', 'MANGA_LIST'],
        perPage: 12,
      ),
    ),
  );
  return activities.isLoading
      ? const []
      : activities.asData?.value.items ?? const [];
});

/// Only subscribe to sources that an installed, non-private widget needs.
final homeSnapshotProvider = Provider.autoDispose
    .family<HomeSnapshot, ({int mask, bool russian})>((ref, key) {
      bool needs(HomeKind kind) => key.mask & (1 << kind.index) != 0;
      final wantsHistory = needs(HomeKind.history);
      final wantsChoices =
          needs(HomeKind.watch) || needs(HomeKind.read) || wantsHistory;
      final wantsActivity =
          wantsHistory ||
          needs(HomeKind.streak) ||
          needs(HomeKind.stats) ||
          needs(HomeKind.activity) ||
          needs(HomeKind.weekly);
      final library =
          wantsChoices ||
              wantsActivity ||
              needs(HomeKind.library) ||
              needs(HomeKind.feed) ||
              needs(HomeKind.schedule) ||
              needs(HomeKind.countdown) ||
              needs(HomeKind.updates)
          ? ref.watch(_library)
          : const <AniListAnimeListEntry>[];
      final recent = wantsChoices && library != null
          ? ref.watch(_choices)
          : null;
      final choices = recent?.isLoading == true
          ? const <String, ResumeChoice>{}
          : recent?.asData?.value ?? const <String, ResumeChoice>{};
      final extra = <String, MediaItem>{};
      final checkpoints = <String, Checkpoints>{};
      if (library != null && (wantsChoices || needs(HomeKind.library))) {
        for (final entry in ref.watch(localLibraryProvider)) {
          extra[entry.mediaItem.id] = entry.mediaItem;
        }
      }
      if (wantsChoices && library != null) {
        final titles = {
          ...extra,
          for (final entry in library) entry.mediaItem.id: entry.mediaItem,
        };
        int videos = 0, books = 0, lookups = 0;
        final store = ref.watch(resumeChoicesProvider);
        for (final e in choices.entries) {
          final reading = MediaItem.isReadingId(e.key);
          if (reading
              ? books >= 6 || (!needs(HomeKind.read) && !wantsHistory)
              : videos >= 6 || (!needs(HomeKind.watch) && !wantsHistory)) {
            continue;
          }
          MediaItem? media = titles[e.key];
          if (media == null &&
              AppRoutes.isCatalogTitle(e.key) &&
              lookups++ < 3) {
            media = ref.watch(mediaDetailsProvider(e.key)).asData?.value;
            if (media != null) extra[e.key] = media;
          }
          if (media == null) continue;
          if (media.isReading) {
            books++;
          } else {
            videos++;
            if (!needs(HomeKind.watch)) continue;
            final id = e.value.progressId.isEmpty
                ? media.id
                : e.value.progressId;
            final local = currentEpisodeCheckpoints(
              ref.watch(mediaEpisodeProgressProvider(id)),
            );
            checkpoints[e.key] = store.withAccount(
              local,
              resumeTitle(media).key,
            );
          }
        }
      }
      final activity = wantsActivity ? ref.watch(widgetEventsProvider) : null;
      return HomeSnapshot(
        russian: key.russian,
        policy: ref.watch(metadataContentPolicyProvider),
        now: clock.now(),
        entries: library ?? const [],
        extra: extra,
        choices: choices,
        checkpoints: checkpoints,
        events: activity == null || activity.isLoading
            ? const []
            : activity.asData?.value ?? const [],
        friends: library != null && needs(HomeKind.feed)
            ? ref.watch(_feed)
            : const [],
        characters: needs(HomeKind.character)
            ? ref.watch(widgetCharactersProvider)
            : const [],
        signedIn: ref.watch(aniListSignedInProvider),
      );
    });
