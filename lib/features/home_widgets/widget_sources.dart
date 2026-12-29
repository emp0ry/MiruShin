import 'dart:async';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_routes.dart';
import '../../shared/models/anilist_models.dart';
import '../../shared/models/calendar_item.dart';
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
  final query = db.customSelect(
    r'''
    SELECT json_extract(m.media_json, '$.id') AS media_id,
      o.occurred_at_ms AS at_ms,
      CAST(COALESCE(json_extract(o.after_json, '$.episode.episode'),
                    json_extract(o.after_json, '$.state.progress'), 0) AS REAL) AS part,
      MAX(0, COALESCE(json_extract(o.after_json, '$.state.progress'), 0)
          - COALESCE(json_extract(o.before_json, '$.state.progress'), 0)) AS delta,
      MAX(0, COALESCE(json_extract(o.after_json, '$.state.progressVolumes'), 0)
          - COALESCE(json_extract(o.before_json, '$.state.progressVolumes'), 0)) AS volume_delta,
      CASE WHEN json_extract(o.after_json, '$.state.status') = 'completed'
         AND COALESCE(json_extract(o.before_json, '$.state.status'),'') != 'completed'
         THEN 1 ELSE 0 END AS finished
    FROM library_operation_records o
    JOIN canonical_media_records m ON m.local_id = o.local_id
    WHERE o.visible_in_log = 1 AND o.origin_kind IN ('user','player')
      AND o.occurred_at_ms >= ? AND json_valid(o.after_json)
      AND json_valid(o.before_json) AND json_valid(m.media_json)
    AND (delta > 0 OR volume_delta > 0 OR finished = 1 OR o.intent = 'episodeCompleted')
    ORDER BY o.occurred_at_ms DESC
  ''',
    variables: [Variable<int>(from.millisecondsSinceEpoch)],
    readsFrom: {db.libraryOperationRecords, db.canonicalMediaRecords},
  );
  return db
      .trackReadStream(query.watch())
      .map(
        (rows) => [
          for (final row in rows)
            if (row.readNullable<String>('media_id') case final id?)
              (
                id: id,
                at: DateTime.fromMillisecondsSinceEpoch(row.read<int>('at_ms')),
                progress: row.read<int>('delta'),
                volumes: row.read<int>('volume_delta'),
                part: row.read<double>('part'),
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

// The profile overview only loads four favourites per category. Fetch the
// selected page so a pinned favourite can be outside that preview.
typedef FavouritePage = ({int viewer, AniListFavouriteKind kind, int page});
final widgetFavouritePageProvider = FutureProvider.autoDispose
    .family<AniListPagedChunk<MediaItem>, FavouritePage>((ref, key) async {
      if (!ref.watch(aniListSignedInProvider) ||
          ref.watch(aniListViewerIdProvider) != key.viewer) {
        return const AniListPagedChunk(items: [], hasNextPage: false);
      }
      final policy = ref.watch(metadataContentPolicyProvider);
      final result = await ref
          .watch(aniListProfileClientProvider)
          .fetchFavouritePage(
            userId: key.viewer,
            kind: key.kind,
            page: key.page,
          );
      return AniListPagedChunk(
        items: result.items
            .where((item) => widgetFavourite(item, key.kind, policy))
            .toList(),
        hasNextPage: result.hasNextPage,
      );
    });

final widgetCalendarProvider = FutureProvider.autoDispose<List<CalendarItem>>((
  ref,
) {
  final from = clock.now();
  return ref
      .watch(aniListProfileClientProvider)
      .getAiringSchedule(from: from, to: from.add(const Duration(days: 7)));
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
      final prefs = ref.watch(widgetPrefsProvider).asData?.value;
      WidgetOptions options(HomeKind kind) =>
          prefs?[kind] ?? const WidgetOptions();
      final requested = HomeKind.values.where(needs).toSet();
      final signedIn = ref.watch(aniListSignedInProvider);
      final viewer = signedIn ? ref.watch(aniListViewerIdProvider) : null;
      final wantsHistory = needs(HomeKind.history);
      final wantsChoices =
          needs(HomeKind.watch) || needs(HomeKind.read) || wantsHistory;
      final wantsActivity =
          wantsHistory ||
          requested.any((kind) => kind.isActivity || kind.isStats);
      final wantsProfile =
          viewer != null &&
          requested.any((kind) => options(kind).needsProfile(kind));
      final profileState = wantsProfile
          ? ref.watch(aniListViewerProfileProvider)
          : null;
      final profile = profileState?.value;
      final viewerProfile = viewer != null && profile?.id == viewer
          ? profile
          : null;
      final wantsAllAirings = requested.any(
        (kind) =>
            kind.isSchedule && options(kind).schedule == WidgetSchedule.all,
      );
      final wantsFavourites = requested.any(
        (kind) => kind.favouriteKind != null,
      );
      final library =
          wantsChoices ||
              wantsActivity ||
              wantsFavourites ||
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
            if (!needs(HomeKind.watch) && !wantsHistory) continue;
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
      final libraryError =
          wantsActivity &&
          library == null &&
          (ref.watch(trackerLocalAnimeLibraryProvider).hasError ||
              ref.watch(trackerLocalMangaLibraryProvider).hasError);
      final favourites = <AniListFavouriteKind, List<MediaItem>>{};
      if (viewer != null && library != null && wantsFavourites) {
        for (final kind in requested) {
          final category = kind.favouriteKind;
          if (category == null) continue;
          final page = ref.watch(
            widgetFavouritePageProvider((
              viewer: viewer,
              kind: category,
              page: options(kind).favouritePage,
            )),
          );
          if (!page.isLoading && page.asData != null) {
            favourites[category] = page.requireValue.items;
          }
        }
      }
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
        profile: viewerProfile,
        loadingProfile:
            viewerProfile == null && profileState?.isLoading == true,
        profileUnavailable:
            wantsProfile &&
            viewerProfile == null &&
            profileState?.isLoading != true,
        loadingLocal:
            wantsActivity &&
            (library == null && !libraryError ||
                activity?.isLoading == true && activity?.hasError != true),
        libraryError: libraryError,
        eventsError: activity?.hasError == true,
        favourites: favourites,
        calendar: library != null && wantsAllAirings
            ? ref.watch(widgetCalendarProvider).asData?.value ?? const []
            : const [],
        signedIn: signedIn,
      );
    });
