import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/notifications/airing_notification_scope.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';

void main() {
  test('only unblurred artwork is eligible for the lock screen', () {
    const anime = MediaItem(
      id: 'anilist:21',
      title: 'Example',
      originalTitle: '',
      overview: '',
      type: MediaType.anime,
      year: 2026,
      posterUrl:
          'https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/bx21.jpg',
      backdropUrl: '',
      rating: 8,
      genres: [],
      sourceProvider: 'AniList',
      externalIds: {'anilist': '21', 'anilist_is_adult': 'false'},
      statusLabel: '',
    );
    expect(airingPosterUrl(anime), anime.posterUrl);
    for (final invalid in [
      '',
      'http://localhost/cover.jpg',
      '${anime.posterUrl}?private=1',
      anime.posterUrl.replaceFirst('anilist.co', 'anilist.co.example.org'),
      anime.posterUrl.replaceFirst('/large/', '/large/../'),
    ]) {
      expect(airingPosterUrl(anime.copyWith(posterUrl: invalid)), isNull);
    }
    for (final flags in [
      {'poster_classification': 'sensitive'},
      {'artwork_classification': 'explicit'},
      {'anilist_is_adult': 'true'},
    ]) {
      final item = anime.copyWith(
        externalIds: {...anime.externalIds, ...flags},
      );
      expect(airingPosterUrl(item), isNull, reason: flags.toString());
    }
  });

  test('all scope preserves existing eligible airing statuses', () {
    expect(
      AiringNotificationScope.all.includesStatus(AniListListStatus.current),
      isTrue,
    );
    expect(
      AiringNotificationScope.all.includesStatus(AniListListStatus.planning),
      isTrue,
    );
    expect(
      AiringNotificationScope.all.includesStatus(AniListListStatus.repeating),
      isTrue,
    );
    expect(
      AiringNotificationScope.all.includesStatus(AniListListStatus.paused),
      isFalse,
    );
  });

  test('watching and rewatching scope excludes planned entries', () {
    expect(
      AiringNotificationScope.watchingAndRewatching.includesStatus(
        AniListListStatus.current,
      ),
      isTrue,
    );
    expect(
      AiringNotificationScope.watchingAndRewatching.includesStatus(
        AniListListStatus.repeating,
      ),
      isTrue,
    );
    expect(
      AiringNotificationScope.watchingAndRewatching.includesStatus(
        AniListListStatus.planning,
      ),
      isFalse,
    );
  });

  test('user settings cache persists local airing notification scope', () {
    const AniListUserSettings settings = AniListUserSettings(
      airingNotificationScope: AiringNotificationScope.watchingAndRewatching,
    );

    final Map<String, dynamic> cache = settings.toCacheJson();
    expect(
      cache['airingNotificationScope'],
      AiringNotificationScope.watchingAndRewatching.cacheValue,
    );
    expect(
      AniListUserSettings.fromCacheJson(cache).airingNotificationScope,
      AiringNotificationScope.watchingAndRewatching,
    );
    expect(
      settings.toGraphQlVariables(),
      isNot(contains('airingNotificationScope')),
    );
  });
}
