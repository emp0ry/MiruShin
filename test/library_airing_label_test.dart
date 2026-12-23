import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/features/library/presentation/library_page.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/anime_airing.dart';
import 'package:mirushin/shared/models/media_item.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('library next-airing label', () {
    late AppLocalizations l10n;
    setUpAll(
      () async => l10n = await AppLocalizations.load(const Locale('en')),
    );
    final DateTime now = DateTime(2026, 9, 13, 19, 45);

    test('hides an expired AniList schedule retained by MAL fallback', () {
      expect(
        libraryNextAiringLabel(
          l10n,
          nextEpisode: 1178,
          airingAt: DateTime(2026, 9, 13, 18, 16),
          now: now,
        ),
        isNull,
      );
    });

    test('formats a genuinely imminent episode without "in soon"', () {
      expect(
        libraryNextAiringLabel(
          l10n,
          nextEpisode: 12,
          airingAt: now.add(const Duration(seconds: 30)),
          now: now,
        ),
        'Ep 12 airing soon',
      );
    });

    test('keeps the normal future countdown', () {
      expect(
        libraryNextAiringLabel(
          l10n,
          nextEpisode: 12,
          airingAt: now.add(const Duration(hours: 3)),
          now: now,
        ),
        'Ep 12 in 3h',
      );
    });

    test('is translated together with its time', () async {
      Future<String?> label(String language, Duration left) async =>
          libraryNextAiringLabel(
            await AppLocalizations.load(Locale(language)),
            nextEpisode: 1181,
            airingAt: now.add(left),
            now: now,
          );
      const days = Duration(days: 12);
      expect(await label('en', days), 'Ep 1181 in 12d');
      expect(await label('ru', days), 'Эп. 1181 через 12 дн.');
      expect(await label('ja', days), '第1181話 12日後');
      expect(
        await label('ru', const Duration(minutes: 5)),
        'Эп. 1181 через 5 мин',
      );
      expect(
        await label('ru', const Duration(seconds: 5)),
        'Эп. 1181 скоро выйдет',
      );
    });
  });

  group('canonical Library airing presentation', () {
    final now = DateTime.utc(2026, 10, 12, 12);
    test('finished SAKAMOTO DAYS has no behind badge with 4 of 11 watched', () {
      final entry = _entry(
        progress: 4,
        releaseStatus: 'FINISHED',
        ids: {shikimoriEpisodesAiredKey: '11'},
      );
      expect(libraryEpisodesBehind(entry, now: now), isNull);
      expect(libraryUpcomingEntries([entry], now: now), isEmpty);
      expect(entry.progress, 4);
      expect(entry.status, AniListListStatus.current);
    });
    for (final releaseStatus in [
      'FINISHED',
      'finished_airing',
      'Released',
      'CANCELLED',
      'canceled',
    ]) {
      test(
        '$releaseStatus overrides stale future AniList and Shikimori schedules',
        () {
          final entry = _entry(
            progress: 4,
            releaseStatus: releaseStatus,
            nextEpisode: 12,
            airingAt: now.add(const Duration(days: 1)),
            ids: {
              anilistNextAiringEpisodeKey: '12',
              anilistNextAiringAtKey:
                  '${now.add(const Duration(days: 1)).millisecondsSinceEpoch ~/ 1000}',
              shikimoriEpisodesAiredKey: '11',
              shikimoriNextEpisodeAtKey: now
                  .add(const Duration(days: 2))
                  .toIso8601String(),
            },
          );
          expect(libraryEpisodesBehind(entry, now: now), isNull);
          expect(libraryUpcomingEntries([entry], now: now), isEmpty);
          expect(
            AnimeAiringSchedule.forLibrary(
              entry.mediaItem,
              now: now,
            ).nextEpisode,
            isNull,
          );
        },
      );
    }
    for (final releaseStatus in [
      'RELEASING',
      'currently_airing',
      'Ongoing',
      'airing',
    ]) {
      test('$releaseStatus still shows aired but unwatched episodes', () {
        final entry = _entry(
          progress: 4,
          releaseStatus: releaseStatus,
          ids: {shikimoriEpisodesAiredKey: '11'},
        );
        expect(libraryEpisodesBehind(entry, now: now), 7);
        // List status is the user's choice, not the broadcast status.
        expect(
          libraryEpisodesBehind(
            entry.copyWith(status: AniListListStatus.completed),
            now: now,
          ),
          7,
        );
      });
    }
    for (final releaseStatus in [
      'NOT_YET_RELEASED',
      'not_yet_aired',
      'anons',
      'HIATUS',
      '',
      'AniList',
    ]) {
      test('$releaseStatus does not turn an old aired counter into behind', () {
        final entry = _entry(
          progress: 4,
          releaseStatus: releaseStatus,
          nextEpisode: 12,
          airingAt: now.subtract(const Duration(days: 1)),
          ids: {shikimoriEpisodesAiredKey: '11'},
        );
        expect(libraryEpisodesBehind(entry, now: now), isNull);
      });
    }
    test('not-yet-released premiere can appear in upcoming but not behind', () {
      final entry = _entry(
        progress: 0,
        releaseStatus: 'NOT_YET_RELEASED',
        nextEpisode: 1,
        airingAt: now.add(const Duration(days: 1)),
      );
      expect(libraryUpcomingEntries([entry], now: now).single.nextEpisode, 1);
      expect(libraryEpisodesBehind(entry, now: now), isNull);
    });
    test('fresh metadata repairs old next episode in both behind and strip', () {
      final entry = _entry(
        progress: 12,
        nextEpisode: 13,
        airingAt: now.subtract(const Duration(days: 7)),
        ids: {
          anilistNextAiringEpisodeKey: '15',
          anilistNextAiringAtKey:
              '${now.add(const Duration(days: 2)).millisecondsSinceEpoch ~/ 1000}',
        },
      );
      expect(libraryEpisodesBehind(entry, now: now), 2);
      final upcoming = libraryUpcomingEntries([entry], now: now);
      expect(upcoming.single.nextEpisode, 15);
      expect(upcoming.single.airingAt, now.add(const Duration(days: 2)));
      expect(libraryEpisodesBehind(entry, progress: 14, now: now), isNull);
    });
    test(
      'counts an elapsed episode exactly once without guessing later airings',
      () {
        final entry = _entry(
          progress: 12,
          nextEpisode: 13,
          airingAt: now.subtract(const Duration(days: 21)),
        );
        expect(libraryEpisodesBehind(entry, now: now), 1);
        expect(
          libraryEpisodesBehind(entry, now: now.add(const Duration(days: 7))),
          1,
        );
        expect(libraryUpcomingEntries([entry], now: now), isEmpty);
      },
    );
    test(
      'episodes not yet aired and fully watched titles have no behind badge',
      () {
        expect(
          libraryEpisodesBehind(
            _entry(
              progress: 0,
              nextEpisode: 1,
              airingAt: now.add(const Duration(hours: 1)),
            ),
            now: now,
          ),
          isNull,
        );
        expect(
          libraryEpisodesBehind(
            _entry(
              progress: 12,
              nextEpisode: 13,
              airingAt: now.add(const Duration(days: 1)),
            ),
            now: now,
          ),
          isNull,
        );
        expect(libraryEpisodesBehind(_entry(progress: 8), now: now), isNull);
      },
    );
    test(
      'explicit empty schedule clears obsolete fields, unlike missing metadata',
      () {
        final entry = _entry(
          progress: 0,
          nextEpisode: 2,
          airingAt: now.add(const Duration(days: 1)),
          ids: {anilistAiringKnownKey: 'true'},
        );
        expect(libraryUpcomingEntries([entry], now: now), isEmpty);
        expect(libraryEpisodesBehind(entry, now: now), isNull);
      },
    );
    test('Shikimori schedule and aired count work with no AniList data', () {
      final entry = _entry(
        progress: 4,
        ids: {
          shikimoriEpisodesAiredKey: '6',
          shikimoriNextEpisodeAtKey: now
              .add(const Duration(days: 1))
              .toIso8601String(),
        },
      );
      expect(libraryEpisodesBehind(entry, now: now), 2);
      expect(libraryUpcomingEntries([entry], now: now).single.nextEpisode, 7);
      final countOnly = _entry(
        progress: 4,
        ids: {shikimoriEpisodesAiredKey: '6'},
      );
      expect(libraryEpisodesBehind(countOnly, now: now), 2);
      expect(libraryUpcomingEntries([countOnly], now: now), isEmpty);
    });
    test('an elapsed Shikimori date adds exactly one available episode', () {
      final entry = _entry(
        progress: 6,
        ids: {
          shikimoriEpisodesAiredKey: '6',
          shikimoriNextEpisodeAtKey: now.toIso8601String(),
        },
      );
      expect(
        libraryEpisodesBehind(
          entry,
          now: now.subtract(const Duration(seconds: 1)),
        ),
        isNull,
      );
      expect(libraryEpisodesBehind(entry, now: now), 1);
      expect(
        libraryEpisodesBehind(entry, now: now.add(const Duration(days: 14))),
        1,
      );
    });
    test('all known future titles are sorted instead of only the legacy row', () {
      final first = _entry(
        progress: 0,
        ids: {
          anilistNextAiringEpisodeKey: '3',
          anilistNextAiringAtKey:
              '${now.add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000}',
        },
      );
      final later = _entry(
        progress: 65,
        nextEpisode: 1181,
        airingAt: now.add(const Duration(days: 80)),
      );
      expect(
        libraryUpcomingEntries([
          later,
          first,
        ], now: now).map((e) => e.nextEpisode),
        [3, 1181],
      );
      // A genuine long-running title's absolute episode numbers must not be
      // truncated or converted into an arbitrary one-episode warning.
      expect(libraryEpisodesBehind(later, now: now), 1115);
    });
  });
}

AniListAnimeListEntry _entry({
  required int progress,
  int? nextEpisode,
  DateTime? airingAt,
  Map<String, String> ids = const {},
  String releaseStatus = 'RELEASING',
}) => AniListAnimeListEntry(
  id: 10,
  status: AniListListStatus.current,
  progress: progress,
  nextEpisode: nextEpisode,
  airingAt: airingAt,
  mediaItem: MediaItem(
    id: 'anilist:10',
    title: 'Airing title',
    originalTitle: '',
    overview: '',
    type: MediaType.anime,
    year: 2026,
    posterUrl: '',
    backdropUrl: '',
    rating: 0,
    genres: const [],
    sourceProvider: 'AniList',
    externalIds: {'anilist': '10', ...ids},
    statusLabel: releaseStatus,
  ),
);
