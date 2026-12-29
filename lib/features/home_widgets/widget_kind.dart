import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/platform/tv_platform.dart';

bool get supportsHomeWidgets =>
    !kIsWeb &&
    !TvPlatform.isAndroidTv &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);

/// The enum names are wire identifiers shared by both widget hosts.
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
  countdown('Next episode', 'До выхода серии');

  const HomeKind(this.en, this.ru);
  final String en, ru;
  String label(bool russian) => russian ? ru : en;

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

enum WidgetMedia { both, anime, manga }

enum WidgetPeriod { all, week, month, year }

class WidgetOptions {
  const WidgetOptions({
    this.theme = WidgetTheme.auto,
    this.media = WidgetMedia.both,
    this.period = WidgetPeriod.all,
    this.private = false,
    this.character = '',
  });
  final WidgetTheme theme;
  final WidgetMedia media;
  final WidgetPeriod period;
  final bool private;
  final String character;
  WidgetOptions copyWith({
    WidgetTheme? theme,
    WidgetMedia? media,
    WidgetPeriod? period,
    bool? private,
    String? character,
  }) => WidgetOptions(
    theme: theme ?? this.theme,
    media: media ?? this.media,
    period: period ?? this.period,
    private: private ?? this.private,
    character: character ?? this.character,
  );

  factory WidgetOptions.decode(Map data) => WidgetOptions(
    theme: WidgetTheme.values.asNameMap()[data['theme']] ?? WidgetTheme.auto,
    media: WidgetMedia.values.asNameMap()[data['media']] ?? WidgetMedia.both,
    period: WidgetPeriod.values.asNameMap()[data['period']] ?? WidgetPeriod.all,
    private: data['private'] == true,
    character: data['character'] is String ? data['character'] as String : '',
  );

  Map<String, Object> toJson() => {
    'theme': theme.name,
    'media': media.name,
    'period': period.name,
    'private': private,
    if (character.isNotEmpty) 'character': character,
  };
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
