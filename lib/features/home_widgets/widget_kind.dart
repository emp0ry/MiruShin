import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/platform/tv_platform.dart';
import '../../core/security/app_secure_storage.dart';
import '../profile/domain/anilist_profile_models.dart';

const homeWidgetChannel = MethodChannel('mirushin/widgets');

abstract final class HomeWidgetPlatform {
  static bool _macSupported = false;

  /// The host checks the OS version and the bundled widget extension.
  /// An older or unavailable host must never block application startup.
  static Future<void> ensureInitialized() async {
    _macSupported = false;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;
    try {
      _macSupported =
          await homeWidgetChannel
              .invokeMethod<bool>('supported')
              .timeout(const Duration(seconds: 1)) ==
          true;
    } on Object {
      // No widget support in this build or session.
    }
  }

  // The Keychain gate runs after the capability probe. A temporary session
  // must leave the saved profile's widgets and resume permissions untouched.
  static bool get isAvailable =>
      !kIsWeb &&
      !TvPlatform.isAndroidTv &&
      switch (defaultTargetPlatform) {
        TargetPlatform.iOS || TargetPlatform.android => true,
        TargetPlatform.macOS =>
          _macSupported && AppSecureStorage.macCredentials?.temporary != true,
        _ => false,
      };
}

bool get supportsHomeWidgets => HomeWidgetPlatform.isAvailable;

/// The enum names are wire identifiers shared by all widget hosts.
enum HomeKind {
  watch('Continue watching', 'Продолжить просмотр'),
  read('Continue reading', 'Продолжить чтение'),
  schedule('Upcoming episodes', 'Расписание'),
  updates('New releases', 'Новые выпуски'),
  library('My library', 'Моя библиотека'),
  shortcuts('Quick actions', 'Быстрый доступ'),
  stats('Statistics', 'Статистика'),
  activity('Activity calendar', 'Календарь активности'),
  history('History', 'История'),
  streak('Streak', 'Дни подряд'),
  feed('Friends on AniList', 'Друзья в AniList'),
  weekly('Weekly recap', 'Итоги недели'),
  character('Favourite character', 'Любимый персонаж'),
  countdown('Next episode', 'До выхода серии'),
  favouriteAnime('Favourite anime', 'Любимое аниме'),
  favouriteManga('Favourite manga', 'Любимая манга'),
  favouriteStaff('Favourite staff', 'Любимый автор'),
  favouriteStudio('Favourite studio', 'Любимая студия'),
  animeStats('Anime statistics', 'Статистика аниме'),
  mangaStats('Manga statistics', 'Статистика манги');

  const HomeKind(this.en, this.ru);
  final String en, ru;
  String label(bool russian) => russian ? ru : en;

  AniListFavouriteKind? get favouriteKind => switch (this) {
    character => AniListFavouriteKind.characters,
    favouriteAnime => AniListFavouriteKind.anime,
    favouriteManga => AniListFavouriteKind.manga,
    favouriteStaff => AniListFavouriteKind.staff,
    favouriteStudio => AniListFavouriteKind.studios,
    _ => null,
  };

  bool get isStats => this == stats || this == animeStats || this == mangaStats;
  bool get isActivity => this == activity || this == streak || this == weekly;
  bool get isSchedule => this == schedule || this == countdown;

  bool get supportsFilter => switch (this) {
    updates ||
    library ||
    stats ||
    activity ||
    streak ||
    history ||
    feed ||
    weekly => true,
    _ => false,
  };
}

enum WidgetTheme { auto, light, dark }

enum WidgetBackground { artwork, solid, transparent }

enum WidgetMedia { both, anime, manga }

enum WidgetPeriod {
  all(0),
  week(7),
  month(30),
  year(365);

  const WidgetPeriod(this.days);
  final int days;
}

enum WidgetSchedule { library, watching, all }

enum WidgetShelf { all, current, planning, paused, completed, dropped }

enum WidgetShortcut { search, library, history, downloads }

class WidgetOptions {
  const WidgetOptions({
    this.theme = WidgetTheme.auto,
    this.background = WidgetBackground.artwork,
    this.color = 0x191933,
    this.media = WidgetMedia.both,
    this.period = WidgetPeriod.all,
    this.private = false,
    this.favourite = '',
    this.favouritePage = 1,
    this.rotate = false,
    this.schedule = WidgetSchedule.library,
    this.shelf = WidgetShelf.all,
    this.shortcut = WidgetShortcut.search,
    this.libraryOnly = false,
    this.includePaused = false,
    this.useProfile = true,
  });
  final WidgetTheme theme;
  final WidgetBackground background;
  final int color;
  final WidgetMedia media;
  final WidgetPeriod period;
  final bool private;
  final String favourite;
  final int favouritePage;
  final WidgetSchedule schedule;
  final WidgetShelf shelf;
  final WidgetShortcut shortcut;
  final bool rotate, libraryOnly, includePaused, useProfile;

  WidgetMedia filter(HomeKind kind) => switch (kind) {
    HomeKind.animeStats => WidgetMedia.anime,
    HomeKind.mangaStats => WidgetMedia.manga,
    _ => media,
  };

  bool needsProfile(HomeKind kind) =>
      !private &&
      useProfile &&
      ((kind.isActivity && media == WidgetMedia.both) ||
          (kind.isStats && period == WidgetPeriod.all));

  // Large Apple statistics widgets show the journal heatmap below the totals.
  bool needsEvents(HomeKind kind) =>
      !private && (kind == HomeKind.history || kind.isActivity || kind.isStats);

  WidgetOptions copyWith({
    WidgetTheme? theme,
    WidgetBackground? background,
    int? color,
    WidgetMedia? media,
    WidgetPeriod? period,
    bool? private,
    String? favourite,
    int? favouritePage,
    bool? rotate,
    WidgetSchedule? schedule,
    WidgetShelf? shelf,
    WidgetShortcut? shortcut,
    bool? libraryOnly,
    bool? includePaused,
    bool? useProfile,
  }) => WidgetOptions(
    theme: theme ?? this.theme,
    background: background ?? this.background,
    color: color ?? this.color,
    media: media ?? this.media,
    period: period ?? this.period,
    private: private ?? this.private,
    favourite: favourite ?? this.favourite,
    favouritePage: favouritePage ?? this.favouritePage,
    rotate: rotate ?? this.rotate,
    schedule: schedule ?? this.schedule,
    shelf: shelf ?? this.shelf,
    shortcut: shortcut ?? this.shortcut,
    libraryOnly: libraryOnly ?? this.libraryOnly,
    includePaused: includePaused ?? this.includePaused,
    useProfile: useProfile ?? this.useProfile,
  );

  factory WidgetOptions.decode(Map data) => WidgetOptions(
    background:
        WidgetBackground.values.asNameMap()[data['background']] ??
        WidgetBackground.artwork,
    color: switch (data['color']) {
      final int rgb when rgb >= 0 && rgb <= 0xffffff => rgb,
      _ => 0x191933,
    },
    theme: WidgetTheme.values.asNameMap()[data['theme']] ?? WidgetTheme.auto,
    media: WidgetMedia.values.asNameMap()[data['media']] ?? WidgetMedia.both,
    period: WidgetPeriod.values.asNameMap()[data['period']] ?? WidgetPeriod.all,
    private: data['private'] == true,
    favourite: switch (data['favourite'] ?? data['character']) {
      final String id => id,
      _ => '',
    },
    favouritePage: switch (data['favouritePage']) {
      final int page when page > 0 => page,
      _ => 1,
    },
    rotate: data['rotate'] == true,
    schedule:
        WidgetSchedule.values.asNameMap()[data['schedule']] ??
        WidgetSchedule.library,
    shelf: WidgetShelf.values.asNameMap()[data['shelf']] ?? WidgetShelf.all,
    shortcut:
        WidgetShortcut.values.asNameMap()[data['shortcut']] ??
        WidgetShortcut.search,
    libraryOnly: data['libraryOnly'] == true,
    includePaused: data['includePaused'] == true,
    useProfile: data['useProfile'] != false,
  );

  Map<String, Object> toJson() => {
    'theme': theme.name,
    'background': background.name,
    'color': color,
    'media': media.name,
    'period': period.name,
    'private': private,
    if (favourite.isNotEmpty) 'favourite': favourite,
    if (favouritePage != 1) 'favouritePage': favouritePage,
    if (rotate) 'rotate': true,
    'schedule': schedule.name,
    'shelf': shelf.name,
    'shortcut': shortcut.name,
    'libraryOnly': libraryOnly,
    'includePaused': includePaused,
    'useProfile': useProfile,
  };
}

// Some ad-hoc installations display the widget without reporting its kind
// through WidgetCenter. A user can opt individual kinds into local updates.
final macWidgetUpdatesProvider =
    AsyncNotifierProvider<MacWidgetUpdates, Set<HomeKind>>(
      MacWidgetUpdates.new,
    );

class MacWidgetUpdates extends AsyncNotifier<Set<HomeKind>> {
  static const _key = 'mac.widgets.manual.v1';
  @override
  Future<Set<HomeKind>> build() async {
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getStringList(_key) ?? const [];
    return HomeKind.values.where((kind) => enabled.contains(kind.name)).toSet();
  }

  Future<void> setEnabled(HomeKind kind, bool enabled) async {
    final next = {...state.requireValue};
    if (enabled) {
      next.add(kind);
    } else {
      next.remove(kind);
    }
    state = AsyncData(next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, next.map((kind) => kind.name).toList());
  }
}

typedef WidgetPrefs = Map<HomeKind, WidgetOptions>;
final widgetPrefsProvider =
    AsyncNotifierProvider<WidgetPreferences, WidgetPrefs>(
      WidgetPreferences.new,
    );

class WidgetPreferences extends AsyncNotifier<WidgetPrefs> {
  static const _key = 'home_widgets.options.v1';
  @override
  Future<WidgetPrefs> build() async {
    final prefs = await SharedPreferences.getInstance();
    final decoded = jsonDecode(prefs.getString(_key) ?? '{}') as Map;
    return {
      for (final kind in HomeKind.values)
        if (decoded[kind.name] case final Map data)
          kind: WidgetOptions.decode(data),
    };
  }

  Future<void> save(HomeKind kind, WidgetOptions options) async {
    final next = {...state.requireValue, kind: options};
    state = AsyncData(next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode({for (final e in next.entries) e.key.name: e.value}),
    );
  }
}
