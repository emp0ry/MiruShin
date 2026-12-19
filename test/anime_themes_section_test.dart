import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/widgets/poster_image.dart';
import 'package:mirushin/features/media_details/data/anime_themes_client.dart';
import 'package:mirushin/features/media_details/presentation/media_details_page.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/shared/models/media_item.dart';

class _Client extends AnimeThemesClient {
  final result = Completer<AnimeThemesAnime?>();

  @override
  Future<AnimeThemesAnime?> findForMediaItem(MediaItem item) => result.future;
}

const _video = 'https://v.animethemes.moe/Test-OP1.webm';

Map<String, dynamic> _theme(
  String slug, {
  bool nsfw = false,
  String link = _video,
}) => {
  'slug': slug,
  'song': {
    'title': {'romaji': 'Song $slug'},
  },
  'entries': [
    {
      'nsfw': nsfw,
      'videos': {
        'nodes': [
          {'link': link, 'tags': 'NCBD1080'},
        ],
      },
    },
  ],
};

AnimeThemesAnime _anime(List<Map<String, dynamic>> themes) =>
    AnimeThemesAnime.fromJson({'slug': 'test', 'themes': themes});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await AppLocalizations.load(const Locale('en'));
  });
  final item = MediaItem.fromJson({
    'id': 'anilist:23',
    'type': 'anime',
    'title': 'Test',
  });
  late _Client client;
  MediaPlaybackItem? playback;

  Future<void> mount(WidgetTester tester, {String? cover}) async {
    playback = null;
    client = _Client();
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Scaffold(
            body: Column(
              children: [AnimeThemesSection(item: item, posterUrl: cover)],
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.watchPlay,
          builder: (_, state) {
            playback = state.extra! as MediaPlaybackItem;
            return const Scaffold(body: Text('Player'));
          },
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [animeThemesClientProvider.overrideWithValue(client)],
        child: MaterialApp.router(
          routerConfig: router,
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          locale: const Locale('en'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  void expectCollapsed(WidgetTester tester) {
    expect(tester.getSize(find.byType(AnimeThemesSection)).height, 0);
    expect(find.textContaining('Anime Themes'), findsNothing);
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
  }

  testWidgets('waiting and failed requests leave no title, error or space', (
    tester,
  ) async {
    await mount(tester);
    expectCollapsed(tester);
    client.result.completeError(TimeoutException('offline'));
    await tester.pumpAndSettle();
    expectCollapsed(tester);
  });

  for (final (label, result) in [
    ('unmatched', null),
    ('empty', _anime([])),
    (
      'no playable entries',
      _anime([
        _theme('OP1', nsfw: true),
        _theme('ED1', link: ''),
        _theme('ED2', link: 'https://example.org/url.webm'),
        _theme('ED3', link: 'http://v.animethemes.moe/clip.webm'),
      ]),
    ),
  ]) {
    testWidgets('collapses the entire section for $label', (tester) async {
      await mount(tester);
      client.result.complete(result);
      await tester.pumpAndSettle();
      expectCollapsed(tester);
    });
  }

  testWidgets('opening and ending use the AniList poster and retain labels', (
    tester,
  ) async {
    const cover = 'https://s4.anilist.co/cover.jpg';
    await mount(tester, cover: cover);
    client.result.complete(
      AnimeThemesAnime.fromJson({
        'slug': 'test',
        'imagesV2': [
          {'facet': 'LARGE_COVER', 'link': 'https://example.org/theme.jpg'},
        ],
        'themes': [_theme('OP1'), _theme('ED1')],
      }),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<PosterImage>(find.byType(PosterImage))
          .map((p) => p.imageUrl),
      [cover, cover],
    );
    expect(find.byIcon(Icons.play_arrow_rounded), findsNWidgets(2));
    expect(find.text('OP1'), findsWidgets);
    expect(find.text('ED1'), findsWidgets);
  });

  testWidgets('Play opens the clip independently of episode progress', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await mount(tester);
    client.result.complete(_anime([_theme('OP1'), _theme('ED1', nsfw: true)]));
    await tester.pumpAndSettle();
    expect(find.text('Anime Themes'), findsOneWidget);
    expect(find.text('Song OP1'), findsOneWidget);
    expect(find.text('Song ED1'), findsNothing);
    expect(find.byIcon(Icons.open_in_new_rounded), findsOneWidget);
    expect(playback, isNull);
    await tester.tap(find.byTooltip('Play'));
    await tester.pumpAndSettle();
    expect(find.text('Player'), findsOneWidget);
    final clip = playback!;
    expect(clip.contentMedia, same(item));
    expect(clip.id, isNot(item.id));
    expect(clip.servers.single.url, _video);
    expect(clip.servers.single.headers, isEmpty);
    expect(clip.startPolicy, PlaybackStartPolicy.forceBeginning);
    expect(clip.ignoreProgress, isTrue);
    expect(clip.episodeNumber, 0);
    expect(clip.seasons, isEmpty);
  });
}
