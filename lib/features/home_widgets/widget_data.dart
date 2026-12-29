import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:intl/intl.dart';

import '../../app/app_routes.dart';
import '../../core/content/content_safety_policy.dart';
import '../../shared/models/anilist_models.dart';
import '../../shared/models/anime_airing.dart';
import '../../shared/models/media_item.dart';
import '../notifications/airing_notification_scope.dart';
import '../profile/domain/anilist_profile_models.dart';
import '../profile/domain/local_statistics.dart';
import '../watch/application/episode_resume.dart';
import '../watch/application/resume_choice.dart';
import '../watch/domain/normalized_models.dart';
import 'widget_kind.dart';

typedef WidgetEvent = ({String id, DateTime at, int progress, bool completed});
typedef Checkpoints = Map<(int, double), EpisodeProgress>;
typedef WidgetData = Map<String, Object>;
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

/// AniList character nodes have a name and an image but no work rating.
/// Accept only actual character entities and their own AniList portraits.
bool widgetCharacter(MediaItem item) {
  final ids = item.externalIds;
  return ids['anilist_kind'] == 'CHARACTER' &&
      item.id == 'anilist:character:${ids['anilist']}' &&
      RegExp(r'^anilist:character:[1-9][0-9]*$').hasMatch(item.id) &&
      ContentSafetyPolicy.allowsPublicPresence(ids);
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
    this.characters = const [],
    this.signedIn = false,
  });

  final DateTime now;
  final bool russian, signedIn;
  final ContentSafetyPolicy policy;
  final List<AniListAnimeListEntry> entries;
  final List<WidgetEvent> events;
  final Map<String, ResumeChoice> choices;
  final Map<String, MediaItem> extra;
  final Map<String, Checkpoints> checkpoints;
  final List<AniListActivity> friends;
  final List<MediaItem> characters;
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

  late final _hidden = {
    for (final entry in entries)
      if (entry.private ||
          entry.hiddenFromStatusLists ||
          !widgetSafe(entry.mediaItem, policy))
        entry.mediaItem.id,
  };
  late final _library = {
    for (final entry in entries)
      if (!_hidden.contains(entry.mediaItem.id)) entry.mediaItem.id: entry,
  };
  late final _ordered = _library.values.toList()
    ..sort((a, b) => (b.updatedAt ?? 0).compareTo(a.updatedAt ?? 0));
  late final _titles = <String, MediaItem>{
    for (final item in extra.values)
      if (!_hidden.contains(item.id) && widgetSafe(item, policy)) item.id: item,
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
    final character = widgetCharacter(media);
    if (!character && !backdrop && !permitted(false)) return '';
    final url = backdrop ? media.backdropUrl : media.posterUrl;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.hasQuery ||
        uri.hasFragment ||
        (character &&
            (!const {'s4.anilist.co', 's3.anilist.co'}.contains(uri.host) ||
                !uri.path.startsWith('/file/anilistcdn/character/'))) ||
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

  Iterable<WidgetData> _resumes(bool reading) sync* {
    for (final e in choices.entries) {
      final media = _titles[e.key];
      if (media == null || media.isReading != reading) continue;
      final item = _continue(media, e.value);
      if (item != null) yield item;
    }
  }

  List<WidgetData> _airings() {
    final list = <WidgetData>[];
    for (final entry in _ordered) {
      if (!AiringNotificationScope.all.includesStatus(entry.status)) continue;
      final media = entry.mediaItem;
      final schedule = AnimeAiringSchedule.forLibrary(
        media,
        nextEpisode: entry.nextEpisode,
        airingAt: entry.airingAt,
        now: now,
      );
      if (!schedule.isUpcoming(now)) continue;
      final at = schedule.airingAt!;
      list.add(
        _item(
          media: media,
          subtitle: _episode(schedule.nextEpisode!),
          detail: _date(at),
          at: at,
          hero: true,
        ),
      );
    }
    list.sort((a, b) => (a['time'] as int).compareTo(b['time'] as int));
    return list.take(12).toList();
  }

  Iterable<WidgetData> _cards(HomeKind kind, WidgetOptions options) sync* {
    switch (kind) {
      case HomeKind.watch:
      case HomeKind.read:
        yield* _resumes(kind == HomeKind.read);
      case HomeKind.countdown:
      case HomeKind.schedule:
        yield* _airings();
      case HomeKind.library:
      case HomeKind.updates:
        for (final entry in _ordered) {
          final media = entry.mediaItem;
          if (!_matches(media, options.media) ||
              !AppRoutes.isCatalogTitle(media.id)) {
            continue;
          }
          final total = media.episodeCount ?? 0;
          if (kind == HomeKind.updates) {
            if (entry.status != AniListListStatus.current &&
                entry.status != AniListListStatus.repeating) {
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
        for (final action in [
          ('search', _t('Search', 'Поиск')),
          ('library', _t('Library', 'Моё')),
          ('history', _t('History', 'История')),
          ('downloads', _t('Downloads', 'Загрузки')),
        ]) {
          yield _item(title: action.$2, link: widgetUrl(action.$1));
        }
      case HomeKind.history:
        final latest = <String, int>{
          for (final e in choices.entries) e.key: e.value.saved * 60000,
        };
        for (final event in events) {
          latest[event.id] = math.max(
            latest[event.id] ?? 0,
            event.at.millisecondsSinceEpoch,
          );
        }
        final rows = latest.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        for (final row in rows) {
          final media = _titles[row.key];
          if (media == null ||
              !_matches(media, options.media) ||
              !AppRoutes.isCatalogTitle(media.id)) {
            continue;
          }
          final date = DateTime.fromMillisecondsSinceEpoch(row.value);
          final n =
              choices[row.key]?.number.toInt() ??
              _library[row.key]?.progress ??
              0;
          yield _item(
            media: media,
            at: date,
            subtitle: n <= 0
                ? media.type.name
                : media.isReading
                ? _chapter(n)
                : _episode(n),
            detail: _date(date),
          );
        }
      case HomeKind.feed:
        for (final activity in friends) {
          final media = activity.media;
          if (media == null ||
              activity.isPrivate ||
              _hidden.contains(media.id) ||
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
        for (final media in characters) {
          if (options.character.isNotEmpty && media.id != options.character) {
            continue;
          }
          if (widgetCharacter(media)) {
            yield _item(
              media: media,
              link: widgetUrl('media', media.id),
              subtitle: _t('AniList favourite', 'Избранное AniList'),
            );
          }
        }
      case HomeKind.stats:
        final hero = _ordered
            .where((entry) => _matches(entry.mediaItem, options.media))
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
    int episodes = 0, chapters = 0, minutes = 0, completed = 0;
    final cutoff = switch (options.period) {
      WidgetPeriod.all => 0,
      WidgetPeriod.week => 7,
      WidgetPeriod.month => 30,
      WidgetPeriod.year => 365,
    };
    for (final e in events) {
      final media = _titles[e.id];
      if (media == null || !_matches(media, options.media)) continue;
      final offset = _today - _day(e.at.toLocal());
      if (offset < 0) continue;
      if (offset < days.length) days[days.length - 1 - offset]++;
      if (offset < cutoff) {
        if (media.isReading) {
          chapters += e.progress;
        } else {
          episodes += e.progress;
          minutes += e.progress * (media.runtimeMinutes ?? 0);
        }
        if (e.completed) completed++;
      }
    }
    final metrics = <WidgetMetric>[];
    void metric(Object value, String en, String ru) =>
        metrics.add((value: value.toString(), label: _t(en, ru)));
    if (kind == HomeKind.stats) {
      if (cutoff == 0) {
        final subset = _ordered.where(
          (e) => _matches(e.mediaItem, options.media),
        );
        final anime = localLibraryStatistics(
          subset.where((e) => !e.mediaItem.isReading),
          manga: false,
        );
        final manga = localLibraryStatistics(
          subset.where((e) => e.mediaItem.isReading),
          manga: true,
        );
        episodes = anime.episodesWatched;
        minutes = anime.minutesWatched;
        chapters = manga.chaptersRead;
        completed = subset
            .where((e) => e.status == AniListListStatus.completed)
            .length;
      }
      final duration = minutes < 60
          ? '$minutes ${_t("min", "мин")}'
          : '${(minutes / 60).round()} ${_t("h", "ч")}';
      metric(
        episodes > 0 && minutes == 0 ? '—' : '≈ $duration',
        'Watched',
        'Просмотрено',
      );
      metric(episodes, 'Episodes', 'Эпизоды');
      metric(chapters, 'Chapters', 'Главы');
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
    final numeric = const {
      HomeKind.stats,
      HomeKind.weekly,
      HomeKind.activity,
      HomeKind.streak,
    }.contains(kind);
    final numbers = numeric && !hidden ? _numbers(kind, options) : null;
    final target = switch (kind) {
      HomeKind.stats ||
      HomeKind.streak ||
      HomeKind.weekly ||
      HomeKind.activity => 'profile',
      HomeKind.feed => 'feed',
      HomeKind.character => 'favourites',
      HomeKind.history => 'history',
      HomeKind.schedule || HomeKind.countdown => 'calendar',
      HomeKind.shortcuts => 'search',
      _ => 'library',
    };
    final empty = hidden
        ? _t('Hidden for privacy', 'Данные скрыты')
        : switch (kind) {
            HomeKind.feed || HomeKind.character when !signedIn => _t(
              'Connect AniList in MiruShin',
              'Подключите AniList в MiruShin',
            ),
            HomeKind.character => _t(
              'Add a favourite character on AniList',
              'Добавьте персонажа в избранное AniList',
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
    final period = kind != HomeKind.stats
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
      'items': hidden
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

  List<WidgetData> history(WidgetOptions options) =>
      _cards(HomeKind.history, options).take(60).toList();

  WidgetData build(Set<HomeKind> active, WidgetPrefs prefs) => {
    for (final kind in HomeKind.values)
      if (active.contains(kind))
        kind.name: _widget(kind, prefs[kind] ?? const WidgetOptions()),
  };
}
