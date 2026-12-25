import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/addons/application/library_addon_identity.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/presentation/library_addon_sources_page.dart';
import 'package:mirushin/features/library/application/episode_progress_provider.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/metadata/data/anime_episode_metadata_client.dart';
import 'package:mirushin/features/metadata/domain/anime_episode_metadata.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

MediaItem _title({String anilist = '123'}) => MediaItem.fromJson({
  'id': 'anilist:$anilist',
  'title': 'Example',
  'type': 'anime',
  'episodeCount': 3,
  'externalIds': {
    'anilist': anilist,
    'shikimori': '5',
    'anilist_is_adult': 'false',
  },
});

class _Mappings extends AnimeEpisodeMetadataClient {
  int lookups = 0;

  @override
  Future<Map<String, Object?>?> fetchAniZipMappings(
    String provider,
    int id,
  ) async {
    lookups++;
    return {'anilistId': id};
  }
}

class _Addons extends UniversalAddons {
  @override
  Future<List<NetworkAddon>> build() async => [
    NetworkAddon(
      key: _key,
      url: Uri.parse('https://video.invalid/manifest.json'),
      allowLocal: false,
      rawCapabilities: null,
      rawManifest: const {
        'id': 'org.example.video',
        'name': 'Example',
        'version': '1.0.0',
        'types': ['anime', 'series'],
        'catalogs': <Object>[],
        'resources': ['stream'],
      },
    ),
  ];
}

/// Rebuilds with a new object for the same title, as the watch page does.
class _Page extends StatefulWidget {
  const _Page();

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  int? episode;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    child: Column(
      children: [
        Text('continue $episode'),
        LibraryAddonEpisodePicker(
          item: _title(),
          source: const LibraryVideoSource(_key),
          initialSeason: 1,
          onContinueChanged: (value, _) => setState(() => episode = value),
        ),
      ],
    ),
  );
}

void main() {
  test('a title is the same lookup only while its IDs are the same', () {
    expect(LibraryAddonTitle(_title()), LibraryAddonTitle(_title()));
    expect(
      LibraryAddonTitle(_title()),
      isNot(LibraryAddonTitle(_title(anilist: '124'))),
    );
  });

  EpisodeProgress seen(int seconds, {bool completed = false}) =>
      EpisodeProgress(
        positionSeconds: seconds,
        durationSeconds: 600,
        updatedAt: DateTime.utc(2026),
        completed: completed,
      );

  Future<void> wait(WidgetTester tester) async {
    for (var frame = 0; frame < 30; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<_Mappings> open(
    WidgetTester tester,
    Map<(int, double), EpisodeProgress> checkpoints,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() => AppLocalizations.load(const Locale('en')));
    final mappings = _Mappings();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          universalAddonsProvider.overrideWith(_Addons.new),
          addonAnimeMappingProvider.overrideWithValue(mappings),
          animeEpisodeMetadataProvider.overrideWith(
            (ref, request) async => AnimeEpisodeMetadataBundle.empty,
          ),
          mediaEpisodeProgressProvider.overrideWith(
            (ref, id) => Stream.value(checkpoints),
          ),
        ],
        child: MaterialApp(
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          locale: const Locale('en'),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: const Scaffold(body: _Page()),
        ),
      ),
    );
    await wait(tester);
    return mappings;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  testWidgets('a started episode does not restart the ID lookup forever', (
    tester,
  ) async {
    // Loading the settings can repeat the first lookup.
    final mappings = await open(tester, {(1, 1.0): seen(60)});
    final lookups = mappings.lookups;
    expect(lookups, greaterThan(0));
    await wait(tester);
    expect(mappings.lookups, lookups);
    // The episode row keeps its own watched bar, which has a value.
    expect(
      find.byWidgetPredicate(
        (widget) => widget is LinearProgressIndicator && widget.value == null,
      ),
      findsNothing,
    );
    await close(tester);
  });

  testWidgets('Continue follows the watched episodes, not the started ones', (
    tester,
  ) async {
    await open(tester, {(1, 1.0): seen(5), (1, 2.0): seen(60)});
    expect(find.text('continue null'), findsOneWidget);
    expect(find.text('Continue'), findsNothing);
    await close(tester);

    await open(tester, {
      (1, 1.0): seen(0, completed: true),
      (1, 2.0): seen(60),
      (1, 3.0): seen(5),
    });
    expect(find.text('continue 2'), findsOneWidget);
    expect(find.text('Watched'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
    await close(tester);
  });
}
