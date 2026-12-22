import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/utils/settings_preferences.dart';
import '../../../shared/models/anilist_models.dart';
import '../../addons/application/legacy_js_source_providers.dart';
import '../../addons/domain/legacy_js_models.dart';
import '../../settings/data/workspace_preferences_store.dart';

const _languages = 'searchLanguages';
const _orders = {
  'titleAZ',
  'titleZA',
  'scoreHigh',
  'scoreLow',
  'progressHigh',
  'progressLow',
  'updatedNewest',
  'updatedOldest',
  'addedNewest',
  'addedOldest',
  'repeatHigh',
  'repeatLow',
  'airingNearest',
  'avgScoreHigh',
  'avgScoreLow',
};
const _catalogLists = [
  'statuses',
  'genres',
  'formats',
  'mediaStatuses',
  'sources',
  'tags',
  'flags',
];
const _localLists = ['statuses', 'types', 'providers', 'genres'];
const _toggles = ['adultFilter', 'licensedFilter'];
const _languageKey = LegacyJsSourceLanguageController.preferenceKey;

typedef ViewValues = Map<String, Object?>;

bool _safeLabel(Object? value) =>
    value is String &&
    value.isNotEmpty &&
    utf8.encode(value).length <= 160 &&
    !RegExp(r'[\x00-\x1f\x7f]|://').hasMatch(value);

/// Only explicitly selected fields are portable. A digest binds each tab to
/// the signed-in owner and workspace without sending account IDs or list names.
class LibraryViewSettings {
  LibraryViewSettings(
    this.prefs,
    String owner,
    this.workspace,
    Set<String> opened, {
    bool includeAniList = false,
  }) {
    if (includeAniList &&
        RegExp(r'^anilist:[1-9][0-9]*$').hasMatch(workspace)) {
      final id = sha256
          .convert(
            utf8.encode(jsonEncode([owner, workspace, 'anilistSettings'])),
          )
          .toString()
          .substring(0, 32);
      for (final name in _allowed.keys) {
        _aniFields['view.$id.$name'] = name;
      }
    }
    final scope = workspacePreferenceKey(workspace, '');
    final tabs = {
      'library.local',
      for (final type in ['ANIME', 'MANGA'])
        for (final status in [
          'All',
          ...AniListListStatus.values.map((s) => s.name),
        ])
          'library.anilist.$type.$status',
    };
    void add(String key) {
      if (!key.startsWith(scope)) return;
      final raw = key.substring(scope.length);
      if (raw.startsWith('library.anilist.ANIME.') ||
          raw.startsWith('library.anilist.MANGA.')) {
        tabs.add(Uri.decodeComponent(raw));
      }
    }

    opened.forEach(add);
    for (final k in prefs.getKeys()) {
      if (k.endsWith('.sort')) add(k.substring(0, k.length - 5));
    }
    for (final tab in tabs) {
      final id = sha256
          .convert(utf8.encode(jsonEncode([owner, workspace, tab])))
          .toString()
          .substring(0, 32);
      _tabs['view.$id.sort'] = tab;
      _tabs['view.$id.filters'] = tab;
    }
  }

  final SharedPreferences prefs;
  final String workspace;
  final _tabs = <String, String>{};
  final _aniFields = <String, String>{};
  static const _allowed = <String, Set<String>>{
    'aniLanguage': {'ENGLISH', 'ROMAJI', 'NATIVE', 'RUSSIAN'},
    'aniPage': {
      'all',
      'current',
      'planning',
      'completed',
      'dropped',
      'paused',
      'repeating',
    },
    'aniScope': {'all', 'watchingAndRewatching'},
    'aniAiring': {'on', 'off'},
    'aniProgress': {'on', 'off'},
  };
  String? aniField(String key) => _aniFields[key];
  bool handles(String key) =>
      key == _languages ||
      _tabs.containsKey(key) ||
      _aniFields.containsKey(key);

  String? _readAni(String field) {
    final store = WorkspacePreferencesStore(prefs);
    Object? get(String name) => store.read(workspace, name);
    Object? setting;
    switch (field) {
      case 'aniLanguage':
        setting = get(SettingsPreferences.anilistTitleLanguageKey);
      case 'aniPage':
        setting = get(SettingsPreferences.anilistLibraryDefaultPageKey);
      case 'aniScope':
        setting = get(WorkspacePreferencesStore.airingScopeKey);
      case 'aniProgress':
        setting = get(WorkspacePreferencesStore.playerAutoTrackKey);
      case 'aniAiring':
        setting = get(WorkspacePreferencesStore.syncedAiringKey);
        final raw = get(WorkspacePreferencesStore.userSettingsCacheKey);
        if (setting == null && raw is String) {
          try {
            final value = jsonDecode(raw);
            if (value is Map) setting = value['airingNotifications'];
          } on FormatException {
            return null;
          }
        }
    }
    if (setting is bool) setting = setting ? 'on' : 'off';
    return setting is String && _allowed[field]!.contains(setting)
        ? setting
        : null;
  }

  Future<void> _applyAni(String field, Object? value) async {
    if (value == null) return;
    if (!_allowed[field]!.contains(value)) {
      throw const FormatException('Invalid AniList setting');
    }
    final store = WorkspacePreferencesStore(prefs);
    Future<void> set(String key, Object? v) => store.write(workspace, key, v);
    switch (field) {
      case 'aniLanguage':
        await set(SettingsPreferences.anilistTitleLanguageKey, value);
        await set(WorkspacePreferencesStore.syncedTitleKey, value);
      case 'aniPage':
        await set(SettingsPreferences.anilistLibraryDefaultPageKey, value);
      case 'aniScope':
        await set(WorkspacePreferencesStore.airingScopeKey, value);
      case 'aniAiring':
        await set(WorkspacePreferencesStore.syncedAiringKey, value == 'on');
      case 'aniProgress':
        await set(WorkspacePreferencesStore.playerAutoTrackKey, value == 'on');
    }
  }

  static List<String>? _priority(List<String> list) {
    if (list.isEmpty ||
        list.toSet().length != list.length ||
        !list.every(LegacyJsSearchLanguage.defaultPriority.contains)) {
      return null;
    }
    return list;
  }

  static Iterable<String> _lists(bool local) sync* {
    for (final field in local ? _localLists : _catalogLists) {
      yield field;
      yield '$field.excluded';
    }
  }

  static String _defaultSort(bool local) => local ? 'addedNewest' : 'titleAZ';

  Object? readField(String key) {
    if (_aniFields[key] case final String field) return _readAni(field);
    if (key == _languages) {
      final order = _priority(prefs.getStringList(_languageKey) ?? []);
      return order == null ||
              order.join(',') ==
                  LegacyJsSearchLanguage.defaultPriority.join(',')
          ? null
          : order.join(',');
    }
    final tab = _tabs[key]!;
    final local = tab == 'library.local';
    Object? get(String field) {
      final raw = '$tab.$field';
      final scoped = workspacePreferenceKey(workspace, raw);
      return prefs.get(prefs.containsKey(scoped) ? scoped : raw);
    }

    if (key.endsWith('.sort')) {
      final sort = get('sort');
      return _orders.contains(sort) && sort != _defaultSort(local)
          ? sort
          : null;
    }
    final filters = <String, Object?>{};
    for (final field in _lists(local)) {
      final values = get(field);
      if (values is List &&
          values.isNotEmpty &&
          values.length <= 128 &&
          values.every(_safeLabel)) {
        filters[field] = values.cast<String>().toSet().toList()..sort();
      }
    }
    if (!local) {
      for (final field in _toggles) {
        final value = get(field);
        if (value == 'include' || value == 'exclude') filters[field] = value;
      }
    }
    final threshold = local ? 'minRating' : 'minScore';
    final score = get(threshold);
    if (score is num && score > 0 && score <= 10) {
      filters[threshold] = score.toDouble();
    }
    if (filters.isEmpty) return null;
    final encoded = jsonEncode(filters);
    if (utf8.encode(encoded).length > 8192) {
      throw const FormatException('Too many filters');
    }
    return encoded;
  }

  ViewValues read() => {
    for (final key in [_languages, ..._tabs.keys, ..._aniFields.keys])
      if (readField(key) case final String value) key: value,
  };

  /// On first use, adopt existing cloud fields and contribute missing ones.
  /// Thereafter a missing field means reset. Never delete an inactive tab.
  ViewValues changes(
    ViewValues baseline,
    ViewValues local,
    ViewValues remote,
  ) => {
    for (final key in {...baseline.keys, ...local.keys})
      if (handles(key) &&
          (!_aniFields.containsKey(key) || local[key] != null) &&
          local[key] != baseline[key] &&
          baseline[key] == remote[key])
        key: local[key],
  };

  Future<void> apply(String key, Object? value) async {
    if (_aniFields[key] case final String field) return _applyAni(field, value);
    if (key == _languages) {
      final languages = value == null
          ? LegacyJsSearchLanguage.defaultPriority
          : _priority((value as String).split(','));
      if (languages == null ||
          !await prefs.setStringList(_languageKey, languages)) {
        throw const FormatException('Invalid language priority');
      }
      return;
    }
    final tab = _tabs[key]!;
    final local = tab == 'library.local';
    final store = WorkspacePreferencesStore(prefs);
    Future<void> put(String field, Object v) async {
      final raw = '$tab.$field';
      if (v is! List && store.read(workspace, raw) == v) return;
      if (v is List &&
          jsonEncode(store.read(workspace, raw)) == jsonEncode(v)) {
        return;
      }
      await store.write(workspace, raw, v);
    }

    if (key.endsWith('.sort')) {
      final sort = value ?? _defaultSort(local);
      if (!_orders.contains(sort)) throw const FormatException('Invalid sort');
      await put('sort', sort);
      return;
    }
    final filters = value == null
        ? <String, dynamic>{}
        : jsonDecode(value as String) as Map<String, dynamic>;
    final threshold = local ? 'minRating' : 'minScore';
    final fields = <String, Object>{};
    for (final field in _lists(local)) {
      final list = filters.remove(field) ?? const [];
      if (list is! List || list.length > 128 || !list.every(_safeLabel)) {
        throw const FormatException('Invalid filter');
      }
      fields[field] = list.cast<String>();
    }
    if (!local) {
      for (final field in _toggles) {
        final choice = filters.remove(field);
        if (choice != null && choice != 'include' && choice != 'exclude') {
          throw const FormatException('Invalid choice');
        }
        fields[field] = choice ?? 'any';
      }
    }
    final min = filters.remove(threshold) ?? 0;
    if (filters.isNotEmpty || min is! num || min < 0 || min > 10) {
      throw const FormatException('Invalid filters');
    }
    fields[threshold] = min.toDouble();
    for (final e in fields.entries) {
      await put(e.key, e.value);
    }
  }
}
