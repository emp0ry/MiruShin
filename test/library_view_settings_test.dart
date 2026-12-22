import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/features/mirushin_id/application/library_view_settings.dart';
import 'package:mirushin/features/settings/data/workspace_preferences_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const workspace = 'anilist:12345';
  String key(String field) => workspacePreferenceKey(workspace, field);
  Future<LibraryViewSettings> device(
    Map<String, Object> data, {
    Set<String> opened = const {},
  }) async {
    SharedPreferences.setMockInitialValues(data);
    return LibraryViewSettings(
      await SharedPreferences.getInstance(),
      'owner',
      workspace,
      opened,
    );
  }

  test(
    'AniList view preferences stay with one viewer and exclude credentials and device permission',
    () async {
      SharedPreferences.setMockInitialValues({
        key(
          WorkspacePreferencesStore.userSettingsCacheKey,
        ): '{"airingNotifications":true,"displayAdultContent":true,"token":"private"}',
      });
      final prefs = await SharedPreferences.getInstance();
      final settings = LibraryViewSettings(
        prefs,
        'owner',
        workspace,
        {},
        includeAniList: true,
      );
      final cloud = settings.read();
      final airing = cloud.keys.singleWhere((k) => k.endsWith('.aniAiring'));
      expect(cloud[airing], 'on');
      expect(cloud.toString(), isNot(contains('private')));
      expect(cloud.toString(), isNot(contains('12345')));
      final prefix = airing.substring(0, airing.lastIndexOf('.'));
      final values = {
        airing: 'off',
        '$prefix.aniLanguage': 'RUSSIAN',
        '$prefix.aniPage': 'current',
        '$prefix.aniScope': 'watchingAndRewatching',
        '$prefix.aniProgress': 'off',
      };
      for (final e in values.entries) {
        await settings.apply(e.key, e.value);
      }
      expect(settings.read(), values);
      expect(settings.handles('$prefix.browserPermission'), isFalse);
      expect(settings.handles('$prefix.aniToken'), isFalse);
      expect(
        LibraryViewSettings(
          prefs,
          'owner',
          'anilist:27',
          {},
          includeAniList: true,
        ).handles(airing),
        isFalse,
      );
      expect(
        LibraryViewSettings(
          prefs,
          'other',
          workspace,
          {},
          includeAniList: true,
        ).handles(airing),
        isFalse,
      );
      expect(
        LibraryViewSettings(prefs, 'owner', workspace, {}).handles(airing),
        isFalse,
      );
      await expectLater(settings.apply(airing, 'yes'), throwsFormatException);
      expect(settings.read()[airing], 'off');
    },
  );

  test(
    'search priority and separate tab settings round trip without query or account data',
    () async {
      const anime = 'library.anilist.ANIME.current';
      const manga = 'library.anilist.MANGA.current';
      const custom = 'library.anilist.MANGA.新しい 本';
      final original = await device({
        LegacyJsNames.sourceLanguagesKey: <String>['ja', 'ru'],
        key('$anime.sort'): 'airingNearest',
        key('$anime.flags'): <String>['behind'],
        key('$anime.tags.excluded'): <String>['Drama'],
        key('$anime.adultFilter'): 'exclude',
        key('$anime.minScore'): 7.5,
        key('$manga.sort'): 'avgScoreLow',
        key('$custom.sort'): 'updatedOldest',
        key('library.local.sort'): 'addedOldest',
        key('library.local.minRating'): 8.0,
        key('library.local.types.excluded'): <String>['movie'],
        key('$anime.search'): 'query',
        key('$anime.grid'): true,
        'mirushinId.secret': 'credential',
        workspacePreferenceKey('local', '$anime.sort'): 'repeatLow',
      });
      final cloud = original.read();
      expect(cloud.length, 7);
      expect(cloud['searchLanguages'], 'ja,ru');
      expect(
        cloud.toString(),
        isNot(matches(RegExp('query|credential|12345|新しい|repeatLow|grid'))),
      );
      final other = await device({}, opened: {key(custom)});
      for (final e in cloud.entries) {
        await other.apply(e.key, e.value);
      }
      expect(other.read(), cloud);
      expect(other.prefs.getString(key('$anime.sort')), 'airingNearest');
      expect(other.prefs.getString(key('$manga.sort')), 'avgScoreLow');
      expect(other.prefs.getString(key('$custom.sort')), 'updatedOldest');
      expect(other.prefs.getStringList(key('$anime.tags.excluded')), ['Drama']);
      expect(other.prefs.getStringList(LegacyJsNames.sourceLanguagesKey), [
        'ja',
        'ru',
      ]);
      expect(other.prefs.getDouble(key('library.local.minRating')), 8);
      expect(other.prefs.containsKey(key('$anime.grid')), false);
      final isolated = LibraryViewSettings(other.prefs, 'owner', 'local', {});
      expect(cloud.keys.where(isolated.handles), ['searchLanguages']);
      expect(isolated.changes(cloud, isolated.read(), cloud), isEmpty);
    },
  );

  test(
    'clearing a filter overrides legacy values, preserves other changes and survives reopening',
    () async {
      const tab = 'library.anilist.ANIME.All';
      final d = await device({
        '$tab.licensedFilter': 'include',
        '$tab.genres': <String>['Action'],
        key('$tab.sort'): 'updatedNewest',
      });
      final old = d.read();
      final filter = old.keys.singleWhere((k) => k.endsWith('.filters'));
      final sort = old.keys.singleWhere((k) => k.endsWith('.sort'));
      expect(d.changes({}, old, {sort: 'titleZA'}), {filter: old[filter]});
      await d.apply(filter, null);
      expect(d.read(), {sort: 'updatedNewest'});
      expect(d.changes(old, d.read(), {...old, sort: 'scoreLow'}), {
        filter: null,
      });
      await d.apply(sort, null);
      expect(d.read(), isEmpty);
      expect(d.prefs.getString(key('$tab.sort')), 'titleAZ');
      expect(d.prefs.getString(key('$tab.licensedFilter')), 'any');
    },
  );

  test('reject unrecognized preferences before modifying a tab', () async {
    final d = await device({'library.anilist.ANIME.planning.minScore': 4.0});
    final old = d.read();
    for (final input in [
      '{"search":"private"}',
      '{"tags":["https://example.org"]}',
      '{"minScore":30}',
    ]) {
      await expectLater(d.apply(old.keys.single, input), throwsFormatException);
    }
    await expectLater(
      d.apply('searchLanguages', 'ru,ru'),
      throwsFormatException,
    );
    expect(d.read(), old);
  });
}
