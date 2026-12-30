import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:intl/intl.dart';

import '../../app/app_routes.dart';
import '../../core/content/content_safety_policy.dart';
import '../../shared/models/anilist_models.dart';
import '../../shared/models/anime_airing.dart';
import '../../shared/models/calendar_item.dart';
import '../../shared/models/media_item.dart';
import '../notifications/airing_notification_scope.dart';
import '../profile/domain/anilist_profile_models.dart';
import '../profile/domain/local_statistics.dart';
import '../tracking/domain/tracking_sync_models.dart' show MediaIdentity;
import '../watch/application/episode_resume.dart';
import '../watch/application/resume_choice.dart';
import '../watch/domain/normalized_models.dart';
import 'widget_kind.dart';

typedef WidgetEvent = ({
  String id,
  DateTime at,
  int progress,
  int volumes,
  double part,
  bool completed,
});
typedef HistoryVisit = ({
  MediaItem media,
  DateTime date,
  double part,
  bool completed,
  bool resume,
  int? page,
  double? fraction,
  AniListActivity? activity,
});

typedef Checkpoints = Map<(int, double), EpisodeProgress>;
typedef WidgetData = Map<String, Object>;
typedef WidgetCacheScope = ({String workspace, String owner, int? viewer});
typedef WidgetMetric = ({String value, String label});

String widgetUrl(String action, [String? id]) => Uri(
  scheme: 'mirushin',
  host: 'widget',
  pathSegments: [action, ?id],
).toString();

// A widget can be visible outside the session that permitted the title.
const _public = ContentSafetyPolicy(showMature: false);
bool widgetSafe(MediaItem item, ContentSafetyPolicy policy) =>
    ContentSafetyPolicy.allowsPublicPresence(item.externalIds) &&
    policy.allowsRecommendation(item) &&
    _public.allowsRecommendation(item);

// Named entities aren't rated works. Require the exact AniList entity kind
// and id, and allow only its own CDN artwork (studios have no portrait).
bool widgetFavourite(
  MediaItem item,
  AniListFavouriteKind kind,
  ContentSafetyPolicy policy,
) {
  final ids = item.externalIds;
  final id = ids['anilist'] ?? '';
  if (!RegExp(r'^[1-9][0-9]{0,9}$').hasMatch(id) ||
      int.parse(id) > 2147483647 ||
      !ContentSafetyPolicy.allowsPublicPresence(ids)) {
    return false;
  }
  final entity = switch (kind) {
    AniListFavouriteKind.characters => 'character',
    AniListFavouriteKind.staff => 'staff',
    AniListFavouriteKind.studios => 'studio',
    _ => null,
  };
  if (entity != null) {
    return ids['anilist_kind'] == entity.toUpperCase() &&
        item.id == 'anilist:$entity:$id';
  }
  return (kind == AniListFavouriteKind.manga
          ? item.isReading && item.id == 'anilist:manga:$id'
          : item.type == MediaType.anime &&
                (item.id == 'anilist:$id' || item.id == 'anilist:anime:$id')) &&
      widgetSafe(item, policy);
}

/// Compact data only. No raw media objects, private notes, access tokens,
/// addon URLs, user avatars, messages or remote artwork URLs cross the channel.
class HomeSnapshot {
  HomeSnapshot({
    required this.now,
    required this.russian,
    required this.policy,
    required this.entries,
    required this.events,
    this.choices = const {},
    this.extra = const {},
    this.checkpoints = const {},
    this.friends = const [],
    this.favourites = const {},
    this.calendar = const [],
    this.profile,
    this.loadingProfile = false,
    this.loadingLocal = false,
    this.profileUnavailable = false,
    this.libraryError = false,
    this.eventsError = false,
    this.signedIn = false,
    this.waitingForLibrary = false,
    this.pendingSources = const {},
    this.failedSources = const {},
  });

  final DateTime now;
  final bool russian, signedIn;
  final bool waitingForLibrary;
  final Set<HomeKind> pendingSources, failedSources;
  final ContentSafetyPolicy policy;
  final List<AniListAnimeListEntry> entries;
  final List<WidgetEvent> events;
  final Map<String, ResumeChoice> choices;
  final Map<String, MediaItem> extra;
  final Map<String, Checkpoints> checkpoints;
  final List<AniListActivity> friends;
  final Map<AniListFavouriteKind, List<MediaItem>> favourites;
  final List<CalendarItem> calendar;
  final AniListUserProfile? profile;
  final bool loadingProfile,
      loadingLocal,
      profileUnavailable,
      libraryError,
      eventsError;
  final Map<String, String> artwork = {};

  String _t(String en, String ru) => russian ? ru : en;
  String _episode(num n) => '${_t("Episode", "Эпизод")} $n';
  String _chapter(num n) => '${_t("Chapter", "Глава")} $n';
  String _date(DateTime date) =>
      DateFormat('d MMM, HH:mm', russian ? 'ru' : 'en').format(date.toLocal());
  String _duration(int seconds) =>
      '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, "0")}';
  static String _short(String text) =>
      String.fromCharCodes(text.trim().runes.take(100));

  // A private title can arrive under another tracker's ID in the public
  // calendar or favourites. Keep anime, manga and named entities distinct.
  static Iterable<String> _keys(MediaItem item) sync* {
    yield item.id;
    if (!AppRoutes.isCatalogTitle(item.id) || item.id.startsWith('tmdb:')) {
      return;
    }
    final ids = MediaIdentity.fromExternalIds(
      item.externalIds,
      mediaId: item.id,
    );
    final type = item.isReading ? 'manga' : 'anime';
    if (ids.anilistId != null) yield 'anilist:$type:${ids.anilistId}';
    if (ids.malId != null) yield 'mal:$type:${ids.malId}';
    if (ids.shikimoriId != null) yield 'shikimori:$type:${ids.shikimoriId}';
  }

  late final _hidden = {
    for (final entry in entries)
      if (entry.private ||
          entry.hiddenFromStatusLists ||
          !widgetSafe(entry.mediaItem, policy))
        ..._keys(entry.mediaItem),
  };
  bool _isHidden(MediaItem item) => _keys(item).any(_hidden.contains);
  late final _saved = {
    for (final entry in _library.values) ..._keys(entry.mediaItem),
  };
  bool _isSaved(MediaItem item) => _keys(item).any(_saved.contains);

  late final _library = {
    for (final entry in entries)
      if (!_isHidden(entry.mediaItem)) entry.mediaItem.id: entry,
  };
  late final _ordered = _library.values.toList()
    ..sort((a, b) => (b.updatedAt ?? 0).compareTo(a.updatedAt ?? 0));
  late final _titles = <String, MediaItem>{
    for (final item in extra.values)
      if (!_isHidden(item) && widgetSafe(item, policy)) item.id: item,
    for (final entry in _ordered) entry.mediaItem.id: entry.mediaItem,
  };
  static int _day(DateTime date) =>
      DateTime.utc(date.year, date.month, date.day).millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;
  late final int _today = _day(now.toLocal());
  bool _matches(MediaItem item, WidgetMedia filter) =>
      filter == WidgetMedia.both ||
      (filter == WidgetMedia.manga
          ? item.isReading
          : item.type == MediaType.anime);

  String _image(MediaItem? media, bool hero) {
    if (media == null) return '';
    bool permitted(bool backdrop) =>
        _public.artworkFor(media, backdrop: backdrop) ==
            ArtworkVisibility.normal &&
        policy.artworkFor(media, backdrop: backdrop) ==
            ArtworkVisibility.normal;
    final backdrop = hero && media.backdropUrl.isNotEmpty && permitted(true);
    final portrait = switch (media.externalIds['anilist_kind']) {
      'CHARACTER' => 'character',
      'STAFF' => 'staff',
      'STUDIO' => 'studio',
      _ => null,
    };
    if (portrait == 'studio' ||
        (portrait == null && !backdrop && !permitted(false))) {
      return '';
    }
    final url = backdrop ? media.backdropUrl : media.posterUrl;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.hasQuery ||
        uri.hasFragment ||
        (portrait != null &&
            (!const {'s4.anilist.co', 's3.anilist.co'}.contains(uri.host) ||
                !uri.path.startsWith('/file/anilistcdn/$portrait/'))) ||
        !const {
          's4.anilist.co',
          's3.anilist.co',
          'image.tmdb.org',
          'cdn.myanimelist.net',
          'shikimori.one',
          'shikimori.io',
          'desu.shikimori.one',
          'kawai.shikimori.one',
          'nyaa.shikimori.one',
          'dere.shikimori.one',
        }.contains(uri.host)) {
      return '';
    }
    final key = sha256.convert(utf8.encode(url)).toString().substring(0, 24);
    artwork[key] = url;
    return key;
  }

  WidgetData _item({
    MediaItem? media,
    String? title,
    String subtitle = '',
    String detail = '',
    String? link,
    DateTime? at,
    double progress = -1,
    bool hero = false,
  }) => {
    'title': _short(title ?? media?.title ?? ''),
    'subtitle': _short(subtitle),
    'detail': _short(detail),
    'link': link ?? widgetUrl('media', media!.id),
    'image': _image(media, hero),
    'time': (at?.millisecondsSinceEpoch ?? 0) ~/ 1000,
    'progress': progress.isFinite && progress >= 0
        ? progress.clamp(0.0, 1.0)
        : -1.0,
  };

  WidgetData? _continue(MediaItem media, ResumeChoice choice) {
    final entry = _library[media.id];
    if (!AppRoutes.isCatalogTitle(media.id) || !policy.allowsSources(media)) {
      return null;
    }
    final link = widgetUrl('resume', media.id);
    if (media.isReading) {
      final ch = resumeChapter(
        choice,
        trackerProgress: entry?.progress ?? 0,
        last: media.episodeCount,
        label: _chapter,
      );
      if (ch == null) return null;
      final label = ch.chapterFinished ? ch.next : ch.label;
      return _item(
        media: media,
        link: link,
        hero: true,
        subtitle: label.isNotEmpty ? label : _chapter(ch.number.toInt()),
        progress: ch.chapterFinished ? 0 : ch.read,
        detail: ch.chapterFinished || ch.pages <= 0
            ? ''
            : '${_t("p.", "Стр.")} ${ch.page + 1} / ${ch.pages}',
      );
    }
    final own =
        !choice.isLegacy && (choice.title != null || choice.titleMissing);
    final available = media.type == MediaType.movie
        ? 1
        : media.type == MediaType.anime
        ? ongoingAnimeAvailability(media, now: now)?.aired ?? media.episodeCount
        : media.seasons
              .where((e) => e.seasonNumber == choice.season)
              .firstOrNull
              ?.episodeCount;
    final next = resumeEpisode(
      checkpoints: checkpoints[media.id] ?? const {},
      trackerProgress: own ? 0 : entry?.progress ?? 0,
      season: choice.season,
      last: choice.number,
      available: own ? null : available,
    );
    if (next == null) return null;
    final p = next.progress;
    final n = next.number;
    return _item(
      media: media,
      link: link,
      hero: true,
      subtitle: n <= 0 || media.type == MediaType.movie
          ? _t('Continue', 'Продолжить')
          : [
              if (choice.season > 1)
                '${_t("Season", "Сезон")} ${choice.season}',
              _episode(n == n.toInt() ? n.toInt() : n),
            ].join(' · '),
      detail: p == null
          ? ''
          : [
              _duration(p.positionSeconds),
              if ((p.durationSeconds ?? 0) > 0) _duration(p.durationSeconds!),
            ].join(' / '),
      progress: p?.fraction ?? 0,
    );
  }

  Iterable<WidgetData> _resumes(bool reading, WidgetOptions options) sync* {
    for (final e in choices.entries) {
      final media = _titles[e.key];
      if (media == null || media.isReading != reading) continue;
      if (options.libraryOnly && !_isSaved(media)) continue;
      final item = _continue(media, e.value);
      if (item != null) yield item;
    }
  }

  List<WidgetData> _airings(WidgetOptions options) {
    final events = <(String, int), (MediaItem, DateTime)>{};
    final scope = options.schedule == WidgetSchedule.watching
        ? AiringNotificationScope.watchingAndRewatching
        : AiringNotificationScope.all;
    for (final entry in _ordered) {
      if (!scope.includesStatus(entry.status)) continue;
      final media = entry.mediaItem;
      if (!AppRoutes.isCatalogTitle(media.id)) continue;
      final schedule = AnimeAiringSchedule.forLibrary(
        media,
        nextEpisode: entry.nextEpisode,
        airingAt: entry.airingAt,
        now: now,
      );
      if (schedule.isUpcoming(now)) {
        events[(
          media.externalIds['anilist'] ?? media.id,
          schedule.nextEpisode!,
        )] = (
          media,
          schedule.airingAt!,
        );
      }
    }
    if (options.schedule == WidgetSchedule.all) {
      for (final event in calendar) {
        final media = event.mediaItem;
        if (event.type != CalendarItemType.animeAiring ||
            !event.date.isAfter(now) ||
            !AppRoutes.isCatalogTitle(media.id) ||
            _isHidden(media) ||
            !widgetSafe(media, policy)) {
          continue;
        }
        final number = int.tryParse(event.id.split(':').last);
        if (number == null || number <= 0) continue;
        events[(media.externalIds['anilist'] ?? media.id, number)] = (
          media,
          event.date,
        );
      }
    }
    final sorted = events.entries.toList()
      ..sort((a, b) => a.value.$2.compareTo(b.value.$2));
    return [
      for (final event in sorted.take(12))
        _item(
          media: event.value.$1,
          subtitle: _episode(event.key.$2),
          detail: _date(event.value.$2),
          at: event.value.$2,
          hero: true,
        ),
    ];
  }

  bool _inShelf(AniListListStatus status, WidgetShelf shelf) =>
      shelf == WidgetShelf.all ||
      status.name == shelf.name ||
      shelf == WidgetShelf.current && status == AniListListStatus.repeating;

  Iterable<WidgetData> _cards(HomeKind kind, WidgetOptions options) sync* {
    switch (kind) {
      case HomeKind.watch:
      case HomeKind.read:
        yield* _resumes(kind == HomeKind.read, options);
      case HomeKind.countdown:
      case HomeKind.schedule:
        yield* _airings(options);
      case HomeKind.library:
      case HomeKind.updates:
        for (final entry in _ordered) {
          if (kind == HomeKind.library &&
              !_inShelf(entry.status, options.shelf)) {
            continue;
          }
          final media = entry.mediaItem;
          if (!_matches(media, options.media) ||
              !AppRoutes.isCatalogTitle(media.id)) {
            continue;
          }
          final total = media.episodeCount ?? 0;
          if (kind == HomeKind.updates) {
            if (entry.status != AniListListStatus.current &&
                entry.status != AniListListStatus.repeating &&
                !(options.includePaused &&
                    entry.status == AniListListStatus.paused)) {
              continue;
            }
            final known =
                ongoingAnimeAvailability(
                  media,
                  now: now,
                  nextEpisode: entry.nextEpisode,
                  airingAt: entry.airingAt,
                )?.aired ??
                (const {
                      'FINISHED',
                      'FINISHED_AIRING',
                      'RELEASED',
                    }.contains(media.statusLabel.toUpperCase())
                    ? total
                    : 0);
            if (known <= entry.progress) continue;
            yield _item(
              media: media,
              subtitle: media.isReading ? _chapter(known) : _episode(known),
              detail: '+${known - entry.progress}',
            );
          } else {
            yield _item(
              media: media,
              subtitle: media.isReading
                  ? _chapter(entry.progress)
                  : _episode(entry.progress),
              detail: total > 0 ? '${entry.progress} / $total' : '',
              progress: total > 0 ? entry.progress / total : -1,
            );
          }
        }
      case HomeKind.shortcuts:
        for (final action in {options.shortcut, ...WidgetShortcut.values}) {
          final label = switch (action) {
            WidgetShortcut.search => _t('Search', 'Поиск'),
            WidgetShortcut.library => _t('Library', 'Моё'),
            WidgetShortcut.history => _t('History', 'История'),
            WidgetShortcut.downloads => _t('Downloads', 'Загрузки'),
          };
          yield _item(title: label, link: widgetUrl(action.name));
        }
      case HomeKind.history:
        final seen = <String>{};
        for (final row in history()) {
          final media = row.media;
          if (!_matches(media, options.media) || !seen.add(media.id)) continue;
          if (options.period != WidgetPeriod.all &&
              _today - _day(row.date) >= options.period.days) {
            continue;
          }
          final n = row.part == row.part.truncate()
              ? row.part.toInt()
              : row.part;
          yield _item(
            media: media,
            at: row.date,
            subtitle: n <= 0
                ? media.type.name
                : media.isReading
                ? _chapter(n)
                : _episode(n),
            detail: _date(row.date),
          );
        }
      case HomeKind.feed:
        for (final activity in friends) {
          final media = activity.media;
          if (media == null ||
              activity.isPrivate ||
              (options.libraryOnly && !_isSaved(media)) ||
              _isHidden(media) ||
              !_matches(media, options.media) ||
              !AppRoutes.isCatalogTitle(media.id) ||
              !widgetSafe(media, policy)) {
            continue;
          }
          final progress = activity.progressLabel ?? '';
          yield _item(
            media: media,
            title: activity.primaryUser.name,
            subtitle: media.title,
            detail: progress.isNotEmpty ? progress : activity.statusLabel ?? '',
            at: activity.createdAt,
          );
        }
      case HomeKind.character:
      case HomeKind.favouriteAnime:
      case HomeKind.favouriteManga:
      case HomeKind.favouriteStaff:
      case HomeKind.favouriteStudio:
        if (!signedIn) return;
        final category = kind.favouriteKind!;
        final choices = [
          for (final media in favourites[category] ?? const <MediaItem>[])
            if (!_isHidden(media) &&
                widgetFavourite(media, category, policy) &&
                (options.favourite.isEmpty || media.id == options.favourite))
              media,
        ];
        if (choices.isEmpty) return;
        final selected = choices[options.rotate ? _today % choices.length : 0];
        yield _item(
          media: selected,
          subtitle: _t('AniList favourite', 'Избранное AniList'),
          detail: selected.year > 0 ? selected.year.toString() : '',
        );
      case HomeKind.animeStats:
      case HomeKind.mangaStats:
      case HomeKind.stats:
        final hero = _ordered
            .where((entry) => _matches(entry.mediaItem, options.filter(kind)))
            .firstOrNull;
        if (hero != null) {
          yield _item(
            media: hero.mediaItem,
            hero: true,
            link: widgetUrl('profile'),
          );
        }
      case HomeKind.weekly:
      case HomeKind.activity:
      case HomeKind.streak:
        break;
    }
  }

  ({List<int> days, List<WidgetMetric> metrics}) _numbers(
    HomeKind kind,
    WidgetOptions options,
  ) {
    final days = List.filled(161, 0);
    int episodes = 0, chapters = 0, volumes = 0, minutes = 0, completed = 0;
    final filter = options.filter(kind);
    final viewer = signedIn && options.needsProfile(kind) ? profile : null;
    final titles = <String>{};
    final cutoff = options.period.days;
    for (final e in events) {
      final media = _titles[e.id];
      if (media == null || !_matches(media, filter)) continue;
      final offset = _today - _day(e.at.toLocal());
      if (offset < 0) continue;
      if (offset < days.length) days[days.length - 1 - offset]++;
      if (offset < cutoff) {
        titles.add(media.id);
        if (media.isReading) {
          chapters += e.progress;
          volumes += e.volumes;
        } else {
          episodes += e.progress;
          minutes += e.progress * (media.runtimeMinutes ?? 0);
        }
        if (e.completed) completed++;
      }
    }
    // AniList gives daily totals, not media IDs. Apply them only to the
    // combined calendar. An action synced from this device may be in both
    // sources, so take the larger daily count rather than adding them.
    if (viewer != null && filter == WidgetMedia.both) {
      final history = <int, int>{};
      for (final day in viewer.activityHistory) {
        if (day.count <= 0) continue;
        final date = DateTime.fromMillisecondsSinceEpoch(day.date * 1000);
        final index = days.length - 1 - (_today - _day(date));
        if (index < 0 || index >= days.length) continue;
        history[index] = (history[index] ?? 0) + day.count;
      }
      history.forEach(
        (index, count) => days[index] = math.max(days[index], count),
      );
    }
    final metrics = <WidgetMetric>[];
    void metric(Object value, String en, String ru) =>
        metrics.add((value: value.toString(), label: _t(en, ru)));
    if (kind.isStats) {
      int count = titles.length;
      if (cutoff == 0) {
        final subset = _ordered.where((e) => _matches(e.mediaItem, filter));
        final anime =
            viewer?.animeStats ??
            localLibraryStatistics(
              subset.where((e) => !e.mediaItem.isReading),
              manga: false,
            );
        final manga =
            viewer?.mangaStats ??
            localLibraryStatistics(
              subset.where((e) => e.mediaItem.isReading),
              manga: true,
            );
        episodes = anime.episodesWatched;
        minutes = anime.minutesWatched;
        chapters = manga.chaptersRead;
        volumes = manga.volumesRead;
        count = filter == WidgetMedia.manga ? manga.count : anime.count;
        completed = viewer == null
            ? subset
                  .where((e) => e.status == AniListListStatus.completed)
                  .length
            : [
                    if (filter != WidgetMedia.manga) anime,
                    if (filter != WidgetMedia.anime) manga,
                  ]
                  .expand((s) => s.statuses)
                  .where((s) => s.label.toUpperCase() == 'COMPLETED')
                  .fold(0, (sum, s) => sum + s.count);
      }
      if (filter != WidgetMedia.manga) {
        final duration = minutes < 60
            ? '$minutes ${_t("min", "мин")}'
            : '${(minutes / 60).round()} ${_t("h", "ч")}';
        metric(
          episodes > 0 && minutes == 0 ? '—' : '≈ $duration',
          'Watched',
          'Просмотрено',
        );
        metric(episodes, 'Episodes', 'Эпизоды');
      }
      if (filter != WidgetMedia.anime) metric(chapters, 'Chapters', 'Главы');
      if (filter == WidgetMedia.manga) metric(volumes, 'Volumes', 'Тома');
      if (filter != WidgetMedia.both) metric(count, 'Titles', 'Тайтлы');
      metric(completed, 'Completed', 'Завершено');
    } else if (kind == HomeKind.weekly) {
      int week(int skip) =>
          days.reversed.skip(skip).take(7).fold(0, (a, b) => a + b);
      final recent = week(0), previous = week(7);
      metric(recent, 'Last 7 days', 'За 7 дней');
      metric(previous, 'Previous 7', 'Предыдущие 7');
      metric(
        '${recent > previous ? "+" : ""}${recent - previous}',
        'Change',
        'Разница',
      );
    } else {
      int current = 0, best = 0;
      for (final day in days) {
        current = day > 0 ? current + 1 : 0;
        best = math.max(current, best);
      }
      metric(current, 'Days in a row', 'Дней подряд');
      metric(days.where((d) => d > 0).length, 'Active days', 'Активные дни');
      metric(best, 'Best streak', 'Рекорд');
    }
    return (days: days, metrics: metrics);
  }

  WidgetData _widget(HomeKind kind, WidgetOptions options) {
    final hidden = options.private;
    final numeric = kind.isStats || kind.isActivity;
    final usesProfile = signedIn && options.needsProfile(kind);
    final pending =
        numeric &&
        (loadingLocal && !(usesProfile && profile != null) ||
            usesProfile && loadingProfile);
    final unavailable =
        numeric &&
        !(usesProfile && profile != null) &&
        (libraryError ||
            eventsError &&
                (kind.isActivity || options.period != WidgetPeriod.all) ||
            usesProfile &&
                profileUnavailable &&
                (kind.isActivity ? events.isEmpty : _ordered.isEmpty));
    final numbers = numeric && !hidden && !pending && !unavailable
        ? _numbers(kind, options)
        : null;
    final target = switch (kind) {
      HomeKind.animeStats ||
      HomeKind.mangaStats ||
      HomeKind.stats ||
      HomeKind.streak ||
      HomeKind.weekly ||
      HomeKind.activity => 'profile',
      HomeKind.feed => 'feed',
      HomeKind.shortcuts => options.shortcut.name,
      _ when kind.favouriteKind != null => 'favourites',
      HomeKind.history => 'history',
      HomeKind.schedule || HomeKind.countdown => 'calendar',
      _ => 'library',
    };
    final empty = hidden
        ? _t('Hidden for privacy', 'Данные скрыты')
        : switch (kind) {
            _ when pending || pendingSources.contains(kind) => _t(
              'Updating…',
              'Обновление…',
            ),
            _ when unavailable || failedSources.contains(kind) => _t(
              'Refresh widgets in MiruShin',
              'Обновите виджеты в MiruShin',
            ),
            _
                when !signedIn &&
                    (kind == HomeKind.feed || kind.favouriteKind != null) =>
              _t(
                'Connect AniList in MiruShin',
                'Подключите AniList в MiruShin',
              ),
            _ when kind.favouriteKind != null => _t(
              'Choose an AniList favourite in MiruShin',
              'Выберите избранное AniList в MiruShin',
            ),
            HomeKind.watch => _t(
              'Start watching in MiruShin',
              'Начните смотреть в MiruShin',
            ),
            HomeKind.read => _t(
              'Start reading in MiruShin',
              'Начните читать в MiruShin',
            ),
            HomeKind.schedule || HomeKind.countdown => _t(
              'No scheduled episodes',
              'Нет ближайших серий',
            ),
            HomeKind.updates => _t(
              'No new releases in your list',
              'Пока нет новых выпусков',
            ),
            _ => _t('Nothing here yet', 'Пока пусто'),
          };
    final period = !kind.isStats
        ? ''
        : switch (options.period) {
            WidgetPeriod.all => '',
            WidgetPeriod.week => _t(' · 7 days', ' · 7 дней'),
            WidgetPeriod.month => _t(' · 30 days', ' · 30 дней'),
            WidgetPeriod.year => _t(' · 365 days', ' · 365 дней'),
          };
    return {
      'title': kind.label(russian) + period,
      'empty': empty,
      'link': widgetUrl(hidden ? 'settings' : target),
      'theme': options.theme.name,
      'background': options.background.name,
      'color': options.color,
      'items': hidden || pending || unavailable
          ? const <WidgetData>[]
          : _cards(kind, options).take(12).toList(),
      if (numbers != null)
        'asOf':
            DateTime(now.year, now.month, now.day, 12).millisecondsSinceEpoch ~/
            1000,
      'days': numbers?.days ?? const <int>[],
      'metrics': [
        for (final metric in numbers?.metrics ?? const <WidgetMetric>[])
          {'value': metric.value, 'label': metric.label},
      ],
    };
  }

  // The profile keeps one visit per title per local day. The small home
  // widget uses just the latest visit for each title. Never attach today's
  // chapter number or resume action to an older visit.
  List<HistoryVisit> history([Iterable<AniListActivity> remote = const []]) {
    final rows = <(int, String), HistoryVisit>{};
    void add(HistoryVisit visit) {
      final media = visit.media;
      if (!AppRoutes.isCatalogTitle(media.id) || visit.date.isAfter(now)) {
        return;
      }
      final key = (
        _day(visit.date),
        media.externalIds['anilist'] == null
            ? media.id
            : 'anilist:${media.isReading ? "manga" : "anime"}:${media.externalIds["anilist"]}',
      );
      final old = rows[key];
      if (old == null ||
          visit.date.isAfter(old.date) ||
          visit.date == old.date && visit.resume) {
        rows[key] = visit;
      }
    }

    for (final event in events) {
      final media = _titles[event.id];
      if (media == null) continue;
      add((
        media: media,
        date: event.at.toLocal(),
        part: event.part,
        completed: event.completed,
        resume: false,
        page: null,
        fraction: null,
        activity: null,
      ));
    }
    for (final entry in choices.entries) {
      final media = _titles[entry.key];
      if (media == null) continue;
      final choice = entry.value;
      final checkpoint =
          checkpoints[entry.key]?[(choice.season, choice.number)];
      final saved = choice.saved * Duration.millisecondsPerMinute;
      final time = math.max(
        saved,
        checkpoint?.updatedAt.millisecondsSinceEpoch ?? 0,
      );
      if (time <= 0) continue;
      final fraction = media.isReading ? choice.read : checkpoint?.fraction;
      add((
        media: media,
        date: DateTime.fromMillisecondsSinceEpoch(time),
        part: choice.number,
        completed: false,
        resume: _continue(media, choice) != null,
        page: media.isReading && choice.pages > 0 ? choice.page + 1 : null,
        fraction: fraction != null && fraction.isFinite && fraction > 0
            ? fraction.clamp(0.0, 1.0)
            : null,
        activity: null,
      ));
    }
    if (signedIn && !loadingLocal && !libraryError) {
      for (final record in remote) {
        final media = record.media;
        final date = record.createdAt;
        if (record.isPrivate ||
            media == null ||
            date == null ||
            _isHidden(media) ||
            !widgetSafe(media, policy) ||
            !const {
              'watched episode',
              'rewatched episode',
              'read chapter',
              'reread chapter',
              'completed',
            }.contains(record.statusLabel?.trim().toLowerCase())) {
          continue;
        }
        add((
          media: media,
          date: date.toLocal(),
          part: 0,
          completed: false,
          resume: false,
          page: null,
          fraction: null,
          activity: record,
        ));
      }
    }
    return rows.values.toList()..sort((a, b) => b.date.compareTo(a.date));
  }

  // Only a digest crosses the channel. A cached card must not outlive the
  // viewer, library visibility rules, content policy or its own filters.
  String _digest(Object value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();

  WidgetData build(
    Set<HomeKind> active,
    WidgetPrefs prefs, {
    WidgetCacheScope? scope,
  }) {
    final cards = <String, Object>{};
    late final visibility = _digest([
      scope!.workspace,
      scope.owner,
      scope.viewer,
      signedIn,
      russian,
      policy.distribution.name,
      policy.storeEdition,
      policy.knownMinor,
      policy.adultEligible,
      policy.deviceAdultConfirmed,
      policy.guestDeclared,
      policy.deviceAdultOptIn,
      policy.tmdbAdultOptIn,
      policy.aniListAdultOptIn,
      policy.showMature,
      policy.blurSensitiveArtwork,
      _hidden.toList()..sort(),
    ]);
    late final saved = _digest(_saved.toList()..sort());
    for (final kind in HomeKind.values.where(active.contains)) {
      final options = prefs[kind] ?? const WidgetOptions();
      final card = _widget(kind, options);
      if (scope != null && !options.private && !libraryError) {
        final incomplete =
            pendingSources.contains(kind) || failedSources.contains(kind);
        card[incomplete ? 'fallbackKey' : 'cacheKey'] = _digest([
          visibility,
          kind.name,
          options,
          if (options.libraryOnly) saved,
        ]);
      }
      cards[kind.name] = card;
    }
    return cards;
  }
}
