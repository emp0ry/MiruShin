import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_colors.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/widgets/media_poster_card.dart';
import 'package:mirushin/core/widgets/neutral_placeholder.dart';
import 'package:mirushin/core/widgets/section_header.dart';
import 'package:mirushin/features/board/presentation/board_page.dart';
import 'package:mirushin/features/catalog/application/catalog_mode.dart';
import 'package:mirushin/features/catalog/application/catalog_repository.dart';
import 'package:mirushin/features/library/application/episode_progress_provider.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/mirushin_id/application/mirushin_id_controller.dart';
import 'package:mirushin/features/mirushin_id/application/portable_choice.dart';
import 'package:mirushin/features/mirushin_id/application/portable_journal.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/tracking/application/anilist_library_provider.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/watch/application/resume_choice.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/anime_airing.dart';
import 'package:mirushin/shared/models/calendar_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await AppLocalizations.load(const Locale('en'));
  });

  setUp(() {
    binding.platformDispatcher.localeTestValue = const Locale('en');
    addTearDown(binding.platformDispatcher.clearLocaleTestValue);
    SharedPreferences.setMockInitialValues(<String, Object>{
      'catalog.mode': 'anilist',
      'settings.appLanguage': 'en',
    });
  });

  for (final width in [360.0, 1200.0]) {
    testWidgets(
      'Board shows personal status on featured and catalog cards at $width',
      (tester) async {
        final featured = _item(1).copyWith(
          externalIds: {
            'anilist': '1',
            'mal': '82',
            'anilist_is_adult': 'false',
          },
          runtimeMinutes: 24,
        );
        final saved = _item(
          88,
        ).copyWith(externalIds: {'mal': '82', 'anilist_is_adult': 'false'});
        await _pumpBoard(
          tester,
          size: Size(width, 1000),
          rails: BoardRails(
            topAnime: [featured],
            recentMovies: [featured, _item(2)],
            recentSeries: [featured],
          ),
          folders: [
            AniListAnimeListFolder(
              name: 'Planning',
              status: AniListListStatus.planning,
              entries: [
                AniListAnimeListEntry(
                  id: 88,
                  status: AniListListStatus.planning,
                  progress: 0,
                  mediaItem: saved,
                ),
              ],
            ),
          ],
        );
        final status = find.byKey(const ValueKey('board-featured-status'));
        expect(tester.widget<Text>(status).data, 'Planning');
        expect(
          find.ancestor(of: status, matching: find.byType(Wrap)),
          findsWidgets,
        );
        final cards = tester.widgetList<MediaPosterCard>(
          find.byType(MediaPosterCard),
        );
        expect(
          cards
              .where((c) => c.item.id == featured.id)
              .map((c) => c.statusBadgeLabel),
          ['Planning', 'Planning', 'Planning'],
        );
        expect(
          cards.singleWhere((c) => c.item.id == 'anilist:2').statusBadgeLabel,
          isNull,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'light Board uses the same yellow for featured and poster ratings',
    (tester) async {
      await _pumpBoard(
        tester,
        theme: AppTheme.light(),
        rails: BoardRails(recentSeries: [_item()]),
      );
      final stars = find.byIcon(Icons.star_rounded);
      expect(stars, findsAtLeastNWidgets(2));
      expect(
        tester.widgetList<Icon>(stars).map((icon) => icon.color),
        everyElement(AppColors.warning),
      );
    },
  );

  testWidgets(
    'compact Board clips horizontal overscroll but keeps hover room',
    (WidgetTester tester) async {
      await _pumpBoard(
        tester,
        rails: BoardRails(recentSeries: <MediaItem>[_item()]),
      );

      final Iterable<ListView> posterRows = tester.widgetList<ListView>(
        find.byKey(const ValueKey<String>('media-section-horizontal-list')),
      );
      final Iterable<ClipRect> horizontalClips = tester.widgetList<ClipRect>(
        find.byKey(const ValueKey<String>('media-section-horizontal-clip')),
      );
      final SingleChildScrollView pageScrollView = tester.widget(
        find.byKey(const ValueKey<String>('board-page-scroll-view')),
      );
      expect(posterRows, isNotEmpty);
      expect(
        posterRows.every((ListView row) => row.clipBehavior == Clip.none),
        isTrue,
      );
      expect(horizontalClips.length, posterRows.length);
      for (final ClipRect clip in horizontalClips) {
        final Rect bounds = clip.clipper!.getClip(const Size(320, 300));
        expect(bounds.left, 0);
        expect(bounds.right, 320);
        expect(bounds.top, lessThan(0));
        expect(bounds.bottom, greaterThan(300));
      }
      expect(pageScrollView.clipBehavior, Clip.none);
      final Finder details = find.widgetWithText(FilledButton, 'Details');
      expect(details, findsOneWidget);
      final Finder detailsLabel = find.descendant(
        of: details,
        matching: find.text('Details'),
      );
      expect(
        DefaultTextStyle.of(tester.element(detailsLabel)).style.fontWeight,
        FontWeight.bold,
      );

      final Positioned heroHairline = tester.widget<Positioned>(
        find.byKey(const ValueKey<String>('board-hero-bottom-hairline')),
      );
      final ClipRRect heroClip = tester.widget<ClipRRect>(
        find.byKey(const ValueKey<String>('board-hero-clip')),
      );
      final Stack heroStack = tester.widget<Stack>(
        find.byKey(const ValueKey<String>('board-hero-stack')),
      );
      final Iterable<ClipRRect> posterClips = tester.widgetList<ClipRRect>(
        find.byKey(const ValueKey<String>('media-poster-clip')),
      );
      final Iterable<Stack> posterStacks = tester.widgetList<Stack>(
        find.byKey(const ValueKey<String>('media-poster-stack')),
      );
      expect(heroClip.clipBehavior, Clip.hardEdge);
      expect(heroStack.clipBehavior, Clip.hardEdge);
      expect(posterClips, isNotEmpty);
      expect(
        posterClips.every(
          (ClipRRect clip) => clip.clipBehavior == Clip.hardEdge,
        ),
        isTrue,
      );
      expect(posterStacks, isNotEmpty);
      expect(
        posterStacks.every(
          (Stack stack) => stack.clipBehavior == Clip.hardEdge,
        ),
        isTrue,
      );
      expect(heroHairline.height, 1);
      expect(
        find.byKey(const ValueKey<String>('media-poster-bottom-hairline')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact Board loads the next page near the end without a button',
    (WidgetTester tester) async {
      final _RecordingCatalogRepository repository =
          _RecordingCatalogRepository();
      await _pumpBoard(
        tester,
        rails: BoardRails(
          recentSeries: List<MediaItem>.generate(
            4,
            (int index) => _item(index + 1),
          ),
        ),
        repository: repository,
      );

      ListView compactRow = tester.widget<ListView>(
        find.byKey(const ValueKey<String>('media-section-horizontal-list')),
      );
      expect(compactRow.childrenDelegate.estimatedChildCount, 7);
      expect(find.text('Load more'), findsNothing);

      await tester.drag(
        find.byKey(const ValueKey<String>('media-section-horizontal-list')),
        const Offset(-800, 0),
      );
      await tester.pumpAndSettle();

      compactRow = tester.widget<ListView>(
        find.byKey(const ValueKey<String>('media-section-horizontal-list')),
      );
      expect(compactRow.childrenDelegate.estimatedChildCount, 9);
      expect(find.text('Load more'), findsNothing);
      expect(repository.lastSearch, '');
      expect(repository.lastType, isNull);
      expect(repository.lastFilter, 'Popular');
      expect(repository.lastPage, 2);
      expect(repository.lastAniListKind, 'anime');
      expect(repository.lastPageSize, 20);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'wide Board defaults to compact rows and offers a grid on demand',
    (WidgetTester tester) async {
      await _pumpBoard(
        tester,
        size: const Size(1600, 1000),
        rails: BoardRails(
          recentSeries: List<MediaItem>.generate(
            4,
            (int index) => _item(index + 1),
          ),
        ),
      );

      final ProviderContainer container = ProviderScope.containerOf(
        tester.element(find.byType(BoardPage)),
      );
      expect(container.read(settingsProvider).compactCards, isTrue);
      expect(find.byType(GridView), findsNothing);

      container.read(settingsProvider.notifier).setCompactCards(false);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('media-section-horizontal-list')),
        findsNothing,
      );
      expect(find.byType(GridView), findsWidgets);
      final stars = find.byIcon(Icons.star_rounded);
      expect(stars, findsWidgets);
      expect(
        tester.widgetList<Icon>(stars).map((icon) => icon.color),
        everyElement(AppColors.warning),
      );

      container.read(settingsProvider.notifier).setCompactCards(true);
      await tester.pumpAndSettle();

      expect(container.read(settingsProvider).compactCards, isTrue);
      expect(
        find.byKey(const ValueKey<String>('media-section-horizontal-list')),
        findsWidgets,
      );
      expect(find.byType(GridView), findsNothing);
      expect(stars, findsWidgets);
      expect(
        tester.widgetList<Icon>(stars).map((icon) => icon.color),
        everyElement(AppColors.warning),
      );
      expect(find.text('Load more'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('wide Board uses up to 8 columns and loads three rows', (
    WidgetTester tester,
  ) async {
    final _RecordingCatalogRepository repository =
        _RecordingCatalogRepository();
    await _pumpBoard(
      tester,
      size: const Size(1600, 1000),
      rails: BoardRails(
        recentSeries: List<MediaItem>.generate(
          24,
          (int index) => _item(index + 1),
        ),
      ),
      repository: repository,
    );

    ProviderScope.containerOf(
      tester.element(find.byType(BoardPage)),
    ).read(settingsProvider.notifier).setCompactCards(false);
    await tester.pumpAndSettle();

    GridView grid = tester.widget<GridView>(find.byType(GridView));
    expect(
      (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
          .crossAxisCount,
      8,
    );
    expect(grid.childrenDelegate.estimatedChildCount, 24);

    await tester.ensureVisible(find.text('Load more'));
    await tester.tap(find.text('Load more'));
    await tester.pumpAndSettle();
    expect(repository.lastPageSize, 24);

    tester.view.physicalSize = const Size(1360, 1000);
    await tester.pumpAndSettle();
    grid = tester.widget<GridView>(find.byType(GridView));
    expect(
      (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
          .crossAxisCount,
      7,
    );
    expect(grid.childrenDelegate.estimatedChildCount, 21);

    tester.view.physicalSize = const Size(1280, 1000);
    await tester.pumpAndSettle();
    grid = tester.widget<GridView>(find.byType(GridView));
    expect(
      (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
          .crossAxisCount,
      6,
    );
    expect(grid.childrenDelegate.estimatedChildCount, 18);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Board stays empty until the first metadata arrives', (
    WidgetTester tester,
  ) async {
    final Completer<BoardRails> railsCompleter = Completer<BoardRails>();
    await _pumpBoard(tester, railsFuture: railsCompleter.future, settle: false);

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(NeutralPlaceholder), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('board-page-scroll-view')),
      findsNothing,
    );
    expect(find.text('No live metadata yet'), findsNothing);

    railsCompleter.complete(BoardRails(recentSeries: <MediaItem>[_item()]));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('board-page-scroll-view')),
      findsOneWidget,
    );
    expect(find.text('Test Anime 1'), findsWidgets);
  });

  testWidgets('Board removes a titled saved card when eligibility ends', (
    tester,
  ) async {
    final eligibility = NotifierProvider<_TestEligibility, bool>(
      _TestEligibility.new,
    );
    final restricted = _item(
      2,
    ).copyWith(externalIds: {'anilist': '2', 'anilist_is_adult': 'true'});
    await _pumpBoard(
      tester,
      rails: BoardRails(topAnime: [_item(), restricted]),
      folders: [
        AniListAnimeListFolder(
          name: 'Watching',
          status: AniListListStatus.current,
          entries: [
            AniListAnimeListEntry(
              id: 2,
              status: AniListListStatus.current,
              progress: 1,
              mediaItem: restricted,
            ),
          ],
        ),
      ],
      eligibility: eligibility,
    );
    expect(find.text('Test Anime 2'), findsOneWidget);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(BoardPage)),
    );
    container.read(eligibility.notifier).signOut();
    await tester.pumpAndSettle();
    expect(find.text('Test Anime 1'), findsWidgets);
    expect(find.text('Test Anime 2'), findsNothing);
  });

  testWidgets('Continue Watching returns when the next episode airs', (
    tester,
  ) async {
    final next = clock.now().add(const Duration(minutes: 5));
    await _pumpBoard(
      tester,
      rails: BoardRails(topAnime: [_item(99)]),
      folders: [
        AniListAnimeListFolder(
          name: 'Watching',
          status: AniListListStatus.current,
          entries: [
            AniListAnimeListEntry(
              id: 1,
              status: AniListListStatus.current,
              progress: 5,
              nextEpisode: 6,
              airingAt: next,
              mediaItem: _item(
                1,
              ).copyWith(statusLabel: 'RELEASING', episodeCount: 12),
            ),
          ],
        ),
      ],
    );
    expect(find.text('Continue Watching'), findsNothing);
    await tester.pump(const Duration(minutes: 5));
    await tester.pumpAndSettle();
    expect(find.text('Continue Watching'), findsOneWidget);
    expect(find.text('Test Anime 1'), findsWidgets);
  });

  testWidgets('Continue cards name what comes next and open it', (
    tester,
  ) async {
    AniListAnimeListFolder folder(MediaItem item, int progress) =>
        AniListAnimeListFolder(
          name: 'Current',
          status: AniListListStatus.current,
          entries: [
            AniListAnimeListEntry(
              id: 1,
              status: AniListListStatus.current,
              progress: progress,
              mediaItem: item,
            ),
          ],
        );
    const manga = MediaItem(
      id: 'anilist:manga:3',
      title: 'Test Manga',
      originalTitle: 'Test Manga',
      overview: '',
      type: MediaType.manga,
      year: 2022,
      posterUrl: '',
      backdropUrl: '',
      rating: 8,
      genres: [],
      sourceProvider: 'AniList Manga',
      statusLabel: 'FINISHED',
      externalIds: {'anilist': '3', 'anilist_is_adult': 'false'},
      episodeCount: 455,
    );
    await _pumpBoard(
      tester,
      size: const Size(390, 1600),
      rails: BoardRails(topAnime: [_item(99)]),
      folders: [
        folder(_item(1).copyWith(episodeCount: 12), 3),
        folder(_item(2).copyWith(episodeCount: 12), 5),
      ],
      manga: [folder(manga, 202)],
      checkpoints: {
        'anilist:1': {
          (1, 4.0): EpisodeProgress(
            positionSeconds: 900,
            durationSeconds: 1200,
            updatedAt: DateTime.utc(2026),
          ),
        },
      },
    );
    MediaPosterCard card(String id) => tester.widget<MediaPosterCard>(
      find.byWidgetPredicate((w) => w is MediaPosterCard && w.item.id == id),
    );
    expect(card('anilist:1').statusBadgeLabel, 'Episode 4');
    expect(card('anilist:1').watchProgress, .75);
    expect(card('anilist:2').statusBadgeLabel, 'Episode 6');
    expect(card('anilist:2').watchProgress, isNull);
    expect(card(manga.id).statusBadgeLabel, 'Chapter 203');
    expect(card(manga.id).onContinue, isNotNull);
    expect(card('anilist:99').onContinue, isNull);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(BoardPage)),
    );
    final choices = container.read(resumeChoicesProvider);
    for (final (number, read, expected) in [
      (203.0, .125, .125),
      (0.0, .09, .09),
      (202.0, .55, null),
      (203.0, 1.0, null),
    ]) {
      final saved = ResumeChoice(
        addon: 'demo',
        addonName: 'Demo',
        number: number,
        label: number == 0 ? '' : 'Том 22 · Глава 203 — Перспектива',
        page: 4,
        pages: 40,
        text: number == 0,
        read: read,
      );
      await choices.save(manga.type, manga.id, saved);
      await tester.pumpAndSettle();
      expect(card(manga.id).statusBadgeLabel, 'Chapter 203');
      expect(card(manga.id).watchProgress, expected);
      final stored = await choices.read(manga.type, manga.id);
      expect(stored?.label, saved.label);
      expect(stored?.page, saved.page);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows how far another device got', (tester) async {
    final anime = _item(1).copyWith(episodeCount: 12);
    final account = _Account();
    void got(MediaItem item, double number, int percent, int offset) {
      final key = resumeTitle(item).key!;
      account.choices[key] = PortableChoice(
        minute: 29800000,
        addon: '0123456789ab',
        number: number,
        percent: percent,
      );
      account.points[key] = (season: 1, part: number, offset: offset);
    }

    got(anime, 4, 75, 900);
    AniListAnimeListFolder folder(MediaItem item, int progress) =>
        AniListAnimeListFolder(
          name: 'Current',
          status: AniListListStatus.current,
          entries: [
            AniListAnimeListEntry(
              id: 1,
              status: AniListListStatus.current,
              progress: progress,
              mediaItem: item,
            ),
          ],
        );
    await _pumpBoard(
      tester,
      size: const Size(390, 1600),
      rails: BoardRails(topAnime: [_item(99)]),
      folders: [folder(anime, 3)],
      account: account,
    );
    MediaPosterCard card() => tester.widget<MediaPosterCard>(
      find.byWidgetPredicate(
        (w) => w is MediaPosterCard && w.item.id == anime.id,
      ),
    );
    expect(card().statusBadgeLabel, 'Episode 4');
    expect(card().watchProgress, .75);

    // The next sync moves the card without opening the page again.
    got(anime, 4, 100, 0);
    account.changed();
    await tester.pumpAndSettle();
    expect(card().statusBadgeLabel, 'Episode 5');
    expect(card().watchProgress, isNull);
  });

  testWidgets('caught-up titles do not use the 12 Continue Watching slots', (
    tester,
  ) async {
    AniListAnimeListEntry entry(
      int id,
      int progress, {
      String status = 'ONGOING',
      int? aired,
    }) {
      final item = _item(id);
      return AniListAnimeListEntry(
        id: id,
        status: AniListListStatus.current,
        progress: progress,
        updatedAt: 100 - id,
        mediaItem: item.copyWith(
          statusLabel: status,
          externalIds: {
            ...item.externalIds,
            if (aired != null) shikimoriEpisodesAiredKey: '$aired',
          },
        ),
      );
    }

    await _pumpBoard(
      tester,
      size: const Size(1200, 950),
      rails: BoardRails(topAnime: [_item(99)]),
      folders: [
        AniListAnimeListFolder(
          name: 'Watching',
          status: AniListListStatus.current,
          entries: [
            for (int id = 1; id <= 12; id++) entry(id, 5, aired: 5),
            entry(13, 4, aired: 5),
            entry(14, 4),
            entry(15, 4, status: 'FINISHED', aired: 4),
          ],
        ),
      ],
    );
    final ids = tester
        .widgetList<MediaPosterCard>(find.byType(MediaPosterCard))
        .map((card) => card.item.id)
        .where((id) => id != 'anilist:99');
    expect(ids, ['anilist:13', 'anilist:14', 'anilist:15']);
  });

  testWidgets('AniList Board shows the requested sections in order', (
    WidgetTester tester,
  ) async {
    final Map<String, List<MediaItem>> additionalSections =
        <String, List<MediaItem>>{
          'Favorites': <MediaItem>[_item(4)],
          'Airing': <MediaItem>[_item(5)],
          'Upcoming': <MediaItem>[_item(6)],
          'Finished': <MediaItem>[_item(7)],
          'Newest': <MediaItem>[_item(8)],
          'Recently Updated': <MediaItem>[_item(9)],
        };
    await _pumpBoard(
      tester,
      rails: BoardRails(
        recentMovies: <MediaItem>[_item(1)],
        recentSeries: <MediaItem>[_item(2)],
        topAnime: <MediaItem>[_item(3)],
        additionalSections: additionalSections,
      ),
      folders: <AniListAnimeListFolder>[
        AniListAnimeListFolder(
          name: 'Watching',
          status: AniListListStatus.current,
          entries: <AniListAnimeListEntry>[
            AniListAnimeListEntry(
              id: 100,
              status: AniListListStatus.current,
              progress: 1,
              mediaItem: _item(100),
            ),
          ],
        ),
      ],
    );

    const List<String> expectedTitles = <String>[
      'Continue Watching',
      'Trending',
      'Popular',
      'Top Rated',
      'Favorites',
      'Airing',
      'Upcoming',
      'Finished',
      'Newest',
      'Recently Updated',
    ];
    double previousTop = double.negativeInfinity;
    for (final String title in expectedTitles) {
      final Finder sectionTitle = find.descendant(
        of: find.widgetWithText(SectionHeader, title),
        matching: find.text(title),
      );
      expect(sectionTitle, findsOneWidget);
      final double top = tester.getTopLeft(sectionTitle).dy;
      expect(top, greaterThan(previousTop));
      previousTop = top;
    }
    expect(find.text('AniList Library'), findsNothing);
  });

  testWidgets('the lower shelves open by themselves after the first ones', (
    WidgetTester tester,
  ) async {
    const names = [
      'Favorites',
      'Airing',
      'Upcoming',
      'Finished',
      'Newest',
      'Recently Updated',
    ];
    Finder header(String name) => find.widgetWithText(SectionHeader, name);
    var response = Completer<BoardRails>();
    var requests = 0;
    await _pumpBoard(
      tester,
      rails: BoardRails(topAnime: [_item(3)]),
      shelves: () {
        requests++;
        return response.future;
      },
      settle: false,
    );
    await tester.pump();
    expect(header('Top Rated'), findsOneWidget);
    expect(header('Favorites'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // A failed request leaves one button, not a dead end.
    response.complete(BoardRails.empty());
    await tester.pumpAndSettle();
    response = Completer()
      ..complete(
        BoardRails(
          additionalSections: {
            for (final (i, name) in names.indexed) name: [_item(10 + i)],
          },
        ),
      );
    await tester.ensureVisible(find.text('Retry'));
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(find.text('Retry'), findsNothing);
    for (final (i, name) in names.indexed) {
      expect(header(name), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is MediaPosterCard && w.item.id == _item(10 + i).id,
        ),
        findsOneWidget,
      );
    }
    expect(find.byIcon(Icons.expand_more), findsNothing);
  });
}

class _Account extends ChangeNotifier implements MirushinIdController {
  @override
  final Map<String, PortableChoice> choices = {};
  final points = <String, ResumePoint>{};
  void changed() => notifyListeners();
  @override
  PortableChoice? choice(String? key) => choices[key];
  @override
  ResumePoint? resumePoint(String? key) => points[key];
  @override
  Null get user => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpBoard(
  WidgetTester tester, {
  BoardRails? rails,
  ThemeData? theme,
  Future<BoardRails>? railsFuture,
  Future<BoardRails> Function()? shelves,
  CatalogRepository? repository,
  List<AniListAnimeListFolder> folders = const <AniListAnimeListFolder>[],
  List<AniListAnimeListFolder> manga = const <AniListAnimeListFolder>[],
  Map<String, Map<(int, double), EpisodeProgress>> checkpoints = const {},
  bool settle = true,
  NotifierProvider<_TestEligibility, bool>? eligibility,
  Size size = const Size(390, 844),
  MirushinIdController? account,
}) async {
  assert((rails == null) != (railsFuture == null));
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (account != null)
          resumeChoicesProvider.overrideWith((ref) {
            final choices = ResumeChoices('me', account: account);
            ref.onDispose(choices.dispose);
            return choices;
          }),
        if (eligibility != null)
          metadataContentPolicyProvider.overrideWith(
            (ref) => ContentSafetyPolicy(
              adultEligible: ref.watch(eligibility),
              aniListAdultOptIn: true,
            ),
          ),
        boardRailsProvider.overrideWith(
          (Ref ref) => railsFuture ?? Future<BoardRails>.value(rails!),
        ),
        boardShelvesProvider.overrideWith(
          (ref) => shelves?.call() ?? BoardRails.empty(),
        ),
        if (repository != null)
          activeCatalogRepositoryProvider.overrideWithValue(repository),
        for (final (provider, folders) in [
          (trackerLocalAnimeLibraryProvider, <AniListAnimeListFolder>[]),
          (trackerLocalMangaLibraryProvider, manga),
        ])
          provider.overrideWith(
            (_) async => TrackerLocalAnimeLibrary(
              folders: folders,
              pendingMutations: const [],
            ),
          ),
        mediaEpisodeProgressProvider.overrideWith(
          (_, id) => Stream.value(checkpoints[id] ?? const {}),
        ),
        anilistAnimeListProvider.overrideWith(
          () => _TestAniListLibrary(folders),
        ),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        theme: EditorialTheme.fromLegacy(theme ?? AppTheme.dark()),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const Scaffold(body: BoardPage()),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

class _TestAniListLibrary extends AniListLibraryNotifier {
  _TestAniListLibrary(this.folders);

  final List<AniListAnimeListFolder> folders;

  @override
  Future<List<AniListAnimeListFolder>> build() async => folders;
}

class _RecordingCatalogRepository implements CatalogRepository {
  String? lastSearch;
  MediaType? lastType;
  String? lastFilter;
  int? lastPage;
  int? lastPageSize;
  String? lastAniListKind;

  @override
  CatalogMode get mode => CatalogMode.anilist;

  @override
  Future<BoardRails> boardRails() async => BoardRails.empty();

  @override
  Future<BoardRails> boardShelves() async => BoardRails.empty();

  @override
  Future<List<CalendarItem>> calendar({
    required DateTime from,
    required DateTime to,
  }) async => const <CalendarItem>[];

  @override
  Future<MediaItem?> details(String id) async => null;

  @override
  Future<List<MediaItem>> discover({
    required String search,
    required MediaType? type,
    required String filter,
    required int page,
    int pageSize = 20,
    String? anilistKind,
    CatalogRequestContext? context,
  }) async {
    lastSearch = search;
    lastType = type;
    lastFilter = filter;
    lastPage = page;
    lastPageSize = pageSize;
    lastAniListKind = anilistKind;
    return <MediaItem>[_item(), _item(5)];
  }
}

MediaItem _item([int index = 1]) {
  return MediaItem(
    id: 'anilist:$index',
    title: 'Test Anime $index',
    originalTitle: 'Test Anime $index',
    overview: '',
    type: MediaType.anime,
    year: 2026,
    posterUrl: '',
    backdropUrl: 'https://example.invalid/banner.png',
    rating: 8,
    genres: <String>[],
    sourceProvider: 'AniList',
    externalIds: <String, String>{
      'anilist': '$index',
      'anilist_is_adult': 'false',
    },
    statusLabel: 'FINISHED',
  );
}

class _TestEligibility extends Notifier<bool> {
  @override
  bool build() => true;
  void signOut() => state = false;
}
