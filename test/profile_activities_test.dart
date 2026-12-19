import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/features/media_details/presentation/poster_fullscreen_viewer.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/features/profile/presentation/profile_page.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async => AppLocalizations.load(const Locale('en')));

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'Global Activity renders markup and hides spoilers until tapped',
    (tester) async {
      final client = _ActivityClient()
        ..allOverride = _chunk(const [
          AniListActivity(
            id: 80,
            type: 'TEXT',
            primaryUser: _mika,
            text: 'New update',
            markup:
                '**New update** [Details](/activity/80)\n\n~!Hidden ending!~',
          ),
        ]);
      await _pumpPage(tester, client, page: const ProfileFeedPage());

      expect(find.text('Global'), findsOneWidget);
      expect(
        find.textContaining('New update', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('Details', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('Hidden ending', findRichText: true),
        findsNothing,
      );
      await tester.tap(find.textContaining('Spoiler', findRichText: true));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Hidden ending', findRichText: true),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'feed avatar, nickname and inline mention open the right profiles',
    (tester) async {
      final client = _ActivityClient()
        ..allOverride = _chunk(const [
          AniListActivity(
            id: 80,
            type: 'TEXT',
            primaryUser: _mika,
            markup: '~~~__Hello__~~~\n\n@Haru',
            text: 'Hello',
          ),
        ]);
      await _pumpPage(tester, client, page: const ProfileFeedPage());
      expect(find.textContaining('Hello', findRichText: true), findsOneWidget);
      expect(find.textContaining('~~~', findRichText: true), findsNothing);
      for (final (target, id) in [
        (find.byType(CircleAvatar), 2),
        (find.text('Mika'), 2),
        (find.text('@Haru', findRichText: true), 1),
      ]) {
        // The paragraph is wider than the mention's hit target.
        await tester.tapAt(
          tester.getRect(target.first).centerLeft + const Offset(10, 0),
        );
        await tester.pumpAndSettle();
        expect(find.text('User $id'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets('avatar and banner use the shared fullscreen viewer', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      _ActivityClient(),
      page: const ProfileUserPage(userId: 2),
      profile: const AniListUserProfile(
        id: 2,
        name: 'Mika',
        avatarUrl: 'https://example.org/avatar.jpg',
        bannerUrl: 'https://example.org/banner.jpg',
      ),
    );
    for (final key in ['profile-avatar-open', 'profile-banner-open']) {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(posterFullscreenViewerKey), findsOneWidget);
      await tester.tap(find.byKey(posterViewerCloseKey));
      await tester.pumpAndSettle();
      expect(find.byKey(posterFullscreenViewerKey), findsNothing);
    }
  });

  testWidgets('profile links work before expanding a long biography', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      _ActivityClient(),
      page: const ProfileUserPage(userId: 2),
      profile: const AniListUserProfile(
        id: 2,
        name: 'Mika',
        about:
            '[Profile](/user/Haru/)\n\n__Line two__\n\nHidden at first\n~!Secret!~',
      ),
    );
    expect(find.text('Show more'), findsOneWidget);
    expect(
      find.textContaining('Hidden at first', findRichText: true),
      findsNothing,
    );
    expect(find.textContaining('Secret', findRichText: true), findsNothing);
    final link = find.textContaining('Profile', findRichText: true).last;
    await tester.tapAt(tester.getTopLeft(link) + const Offset(9, 8));
    await tester.pumpAndSettle();
    expect(find.text('User 1'), findsOneWidget);
  });

  testWidgets('a public profile keeps its formatted biography expandable', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      _ActivityClient(),
      page: const ProfileUserPage(userId: 2),
    );
    expect(find.text('Show more'), findsOneWidget);
    expect(find.byType(HtmlWidget), findsNothing);
    await tester.tap(find.text('Show more'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(HtmlWidget),
        matching: find.textContaining('Collection', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(find.text('Show less'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'profile genre bars reflect only the visible top four of each list',
    (tester) async {
      await _pumpPage(
        tester,
        _ActivityClient(),
        page: const ProfileUserPage(userId: 2),
        profile: const AniListUserProfile(
          id: 2,
          name: 'Mika',
          animeStats: AniListUserStatistics(
            genres: [
              AniListStatisticValue(label: ' ', count: 50),
              AniListStatisticValue(label: 'Action', count: 10),
              AniListStatisticValue(label: 'Fantasy', count: 5),
              AniListStatisticValue(label: 'Drama', count: 3),
              AniListStatisticValue(label: 'Adventure', count: 2),
              AniListStatisticValue(label: 'Comedy', count: 1),
            ],
          ),
          mangaStats: AniListUserStatistics(
            genres: [
              AniListStatisticValue(label: 'Horror', count: 1),
              AniListStatisticValue(label: 'Mystery', count: 1),
              AniListStatisticValue(label: 'Sports', count: 0),
            ],
          ),
        ),
      );

      expect(find.text('10 Entries'), findsOneWidget);
      expect(find.text('1 Entry'), findsNWidgets(2));
      expect(find.text('Comedy'), findsNothing);
      expect(find.text('Sports'), findsNothing);
      for (final (type, shares) in const [
        ('Anime', [0.5, 0.25, 0.15, 0.1]),
        ('Manga', [0.5, 0.5]),
      ]) {
        final bar = find.byKey(ValueKey('profile-genre-bar-$type'));
        final width = tester.getSize(bar).width;
        final segments = find.descendant(
          of: bar,
          matching: find.byType(ColoredBox),
        );
        expect(segments, findsNWidgets(shares.length));
        for (final (index, share) in shares.indexed) {
          expect(
            tester.getSize(segments.at(index)).width,
            closeTo(width * share, 0.01),
          );
        }
      }
    },
  );

  testWidgets(
    'profile localizes genre counts at large text sizes and hides empty lists',
    (tester) async {
      const locale = Locale('ru');
      await tester.runAsync(() => AppLocalizations.load(locale));
      await _pumpPage(
        tester,
        _ActivityClient(),
        page: const ProfileUserPage(userId: 2),
        size: const Size(360, 1600),
        textScale: 1.6,
        locale: locale,
        profile: const AniListUserProfile(
          id: 2,
          name: 'Mika',
          animeStats: AniListUserStatistics(
            genres: [
              AniListStatisticValue(label: 'Action', count: 101),
              AniListStatisticValue(label: 'Fantasy', count: 84),
              AniListStatisticValue(label: 'Psychological', count: 11),
            ],
          ),
        ),
      );
      expect(find.text('101 запись'), findsOneWidget);
      expect(find.text('84 записи'), findsOneWidget);
      expect(find.text('11 записей'), findsOneWidget);
      expect(find.text('Психологическое'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('profile-genre-bar-Manga')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'puts activity metadata above distinct tracking, post, and message cards',
    (tester) async {
      await _pumpPage(tester, _ActivityClient(), size: const Size(1280, 900));
      final item = find.byKey(const ValueKey(30));
      final header = find.descendant(
        of: item,
        matching: find.byKey(const ValueKey('activity-header')),
      );
      final card = find.descendant(
        of: item,
        matching: find.byKey(const ValueKey('activity-content')),
      );
      expect(
        tester.getBottomLeft(header).dy,
        lessThan(tester.getTopLeft(card).dy),
      );
      expect(
        find.descendant(
          of: header,
          matching: find.textContaining('Anime update'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text('Watched episode 8')),
        findsOneWidget,
      );
      expect(find.text('Far Horizon'), findsOneWidget);
      expect(find.text('Read chapter 42'), findsOneWidget);
      expect(find.byTooltip('Pinned activity'), findsOneWidget);
      expect(find.byTooltip('Private message'), findsOneWidget);
      final actions = find.descendant(
        of: item,
        matching: find.byKey(const ValueKey('activity-actions')),
      );
      final title = find.text('Far Horizon');
      expect(
        tester.getTopLeft(actions).dx,
        greaterThan(tester.getTopLeft(title).dx),
      );
      expect(
        tester.getBottomRight(actions).dy,
        lessThanOrEqualTo(tester.getBottomRight(card).dy),
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey(10)),
          matching: find.text('Haru'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Far Horizon'));
      await tester.pumpAndSettle();
      expect(find.text('Opened anilist:30'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'uses the latest category response and searches loaded and older activities',
    (tester) async {
      final lateAnime = Completer<AniListPagedChunk<AniListActivity>>();
      final client = _ActivityClient()..animeOverride = lateAnime.future;
      await _pumpPage(tester, client, size: const Size(1280, 900));
      await tester.tap(find.widgetWithText(ChoiceChip, 'Anime'));
      await tester.pump();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Manga'));
      await tester.pumpAndSettle();
      expect(find.text('Moon Letters'), findsOneWidget);
      lateAnime.complete(_chunk([_anime]));
      await tester.pumpAndSettle();
      expect(find.text('Moon Letters'), findsOneWidget);
      expect(find.text('Far Horizon'), findsNothing);

      await tester.enterText(find.byType(TextField), 'tsuki 42');
      await tester.pumpAndSettle();
      expect(find.text('Moon Letters'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'long ago');
      await tester.pumpAndSettle();
      expect(find.text('No matching activities'), findsOneWidget);
      expect(client.calls, isNot(contains(('MANGA_LIST', 2))));
      await tester.tap(find.text('Search older activities'));
      await tester.pumpAndSettle();
      expect(client.calls, contains(('MANGA_LIST', 2)));
      expect(find.text('Long Ago'), findsOneWidget);
    },
  );

  testWidgets(
    'updates reactions and keeps the composer available on a narrow screen',
    (tester) async {
      final client = _ActivityClient();
      await _pumpPage(tester, client);
      final item = find.byKey(const ValueKey(30));
      Finder within(Finder child) => find.descendant(of: item, matching: child);

      await tester.tap(within(find.byTooltip('Like')));
      await tester.pumpAndSettle();
      expect(client.liked, [30]);
      expect(within(find.byTooltip('Unlike')), findsOneWidget);
      expect(within(find.text('5')), findsOneWidget);

      await tester.tap(within(find.byTooltip('Subscribe')));
      await tester.pumpAndSettle();
      expect(client.subscriptions, [(30, true)]);
      expect(within(find.byTooltip('Unsubscribe')), findsOneWidget);

      await tester.tap(find.byTooltip('New Post'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '  A new update  ',
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pumpAndSettle();
      expect(client.post, 'A new update');
      expect(find.text('A new update'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('keeps compact filters level with search on a short phone', (
    tester,
  ) async {
    final client = _ActivityClient();
    await _pumpPage(tester, client, size: const Size(320, 620));
    final filter = find.byTooltip('Filter activities');
    final search = find.byType(TextField);
    expect(
      tester.getSize(filter).height,
      closeTo(tester.getSize(search).height, 1),
    );
    await tester.tap(filter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Messages'));
    await tester.pumpAndSettle();
    expect(client.calls, contains(('MESSAGE', 1)));
    expect(find.text('That chapter was wonderful.'), findsOneWidget);
    expect(find.text('Far Horizon'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'long media titles and wrapped actions leave older pages reachable',
    (tester) async {
      const longTitle =
          'Far Horizon and the Unfinished Chronicle of the Northern Plateau';
      final longUpdate = AniListActivity(
        id: 70,
        type: 'ANIME_LIST',
        primaryUser: const AniListUserSnippet(
          id: 4,
          name: 'Haru of the Midnight Library',
        ),
        media: _media(70, longTitle),
        statusLabel: 'watched episode',
        progressLabel: '42–49',
        likeCount: 34567,
        replyCount: 156,
        createdAt: _date,
        siteUrl: 'https://anilist.co/activity/70',
      );
      final client = _ActivityClient()
        ..allOverride = _chunk([longUpdate, _post, _message], more: true);
      await _pumpPage(
        tester,
        client,
        size: const Size(320, 560),
        textScale: 1.55,
      );
      final item = find.byKey(const ValueKey(70));
      final actions = find.descendant(
        of: item,
        matching: find.byKey(const ValueKey('activity-actions')),
      );
      final title = find.text(longTitle);
      expect(tester.widget<Text>(title).maxLines, isNull);
      expect(
        tester.getBottomLeft(title).dy,
        lessThan(tester.getTopLeft(actions).dy),
      );
      expect(tester.takeException(), isNull);

      final load = find.text('Load more');
      await tester.scrollUntilVisible(
        load,
        140,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(load.hitTestable(), findsOneWidget);
      expect(
        tester.getBottomRight(load).dy,
        lessThan(tester.getBottomRight(find.byType(CustomScrollView)).dy),
      );
      await tester.tap(load);
      await tester.pumpAndSettle();
      expect(client.calls, contains((null, 2)));
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _pumpPage(
  WidgetTester tester,
  _ActivityClient client, {
  Size size = const Size(390, 844),
  double textScale = 1,
  Widget page = const ProfileActivitiesPage(),
  AniListUserProfile? profile,
  Locale locale = const Locale('en'),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(
    initialLocation: AppRoutes.profileActivities,
    overridePlatformDefaultLocation: true,
    routes: [
      GoRoute(
        path: AppRoutes.profileActivities,
        builder: (_, _) => Scaffold(body: page),
      ),
      GoRoute(
        path: AppRoutes.profileUser,
        builder: (_, state) => Scaffold(
          appBar: AppBar(),
          body: Text("User ${state.pathParameters['id']}"),
        ),
      ),
      GoRoute(
        path: AppRoutes.mediaDetails,
        builder: (_, state) =>
            Scaffold(body: Text('Opened ${(state.extra! as MediaItem).id}')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        aniListViewerIdProvider.overrideWithValue(1),
        aniListSignedInProvider.overrideWithValue(true),
        aniListUserProfileProvider.overrideWith(
          (ref, id) async =>
              profile ??
              AniListUserProfile(
                id: id,
                name: 'Mika',
                about:
                    'Line one\nLine two\n[Collection](https://example.com/list)',
              ),
        ),
        aniListProfileFavouritesProvider.overrideWith((ref, id) async => {}),
        aniListProfileClientProvider.overrideWithValue(client),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        theme: AppTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
      ),
    ),
  );
  await tester.pumpAndSettle();
}

AniListPagedChunk<AniListActivity> _chunk(
  List<AniListActivity> items, {
  bool more = false,
}) => AniListPagedChunk(items: items, hasNextPage: more);

final _date = DateTime.utc(2025, 10, 23, 18, 45);
const _haru = AniListUserSnippet(id: 1, name: 'Haru');
const _mika = AniListUserSnippet(id: 2, name: 'Mika');

MediaItem _media(
  int id,
  String title, {
  bool manga = false,
  List<String> aliases = const [],
}) => MediaItem(
  id: 'anilist:$id',
  title: title,
  originalTitle: title,
  overview: '',
  type: manga ? MediaType.manga : MediaType.anime,
  year: 2024,
  posterUrl: '',
  backdropUrl: '',
  rating: 0,
  genres: [],
  aliases: aliases,
  sourceProvider: 'AniList',
  externalIds: {'anilist': '$id', 'anilist_is_adult': 'false'},
  statusLabel: 'RELEASING',
);

final _anime = AniListActivity(
  id: 30,
  type: 'ANIME_LIST',
  primaryUser: _haru,
  media: _media(30, 'Far Horizon'),
  statusLabel: 'watched episode',
  progressLabel: '8',
  likeCount: 4,
  replyCount: 2,
  createdAt: _date,
);

final _manga = AniListActivity(
  id: 20,
  type: 'MANGA_LIST',
  primaryUser: _haru,
  media: _media(20, 'Moon Letters', manga: true, aliases: ['Tsuki no Tegami']),
  statusLabel: 'read chapter',
  progressLabel: '42',
  createdAt: _date,
);

final _oldManga = AniListActivity(
  id: 5,
  type: 'MANGA_LIST',
  primaryUser: _haru,
  media: _media(5, 'Long Ago', manga: true),
);

final _message = AniListActivity(
  id: 10,
  type: 'MESSAGE',
  primaryUser: _mika,
  secondaryUser: _haru,
  text: 'That chapter was wonderful.',
  isPrivate: true,
  createdAt: _date,
);

final _post = AniListActivity(
  id: 31,
  type: 'TEXT',
  primaryUser: _haru,
  text: 'My weekend watchlist',
  isPinned: true,
  createdAt: _date,
);

class _ActivityClient extends AniListApiClient {
  @override
  Future<int?> userIdByName(String name) async => name == 'Haru' ? 1 : null;

  Future<AniListPagedChunk<AniListActivity>>? animeOverride;
  AniListPagedChunk<AniListActivity>? allOverride;
  final calls = <(String?, int)>[];
  final liked = <int>[];
  final subscriptions = <(int, bool)>[];
  String? post;

  @override
  Future<AniListPagedChunk<AniListActivity>> fetchActivities({
    int? userId,
    int? userIdNot,
    bool? isFollowing,
    bool? hasRepliesOrText,
    List<String>? typeIn,
    int page = 1,
    int perPage = 50,
    bool authenticated = true,
  }) async {
    final category = typeIn?.length == 1 ? typeIn!.single : null;
    calls.add((category, page));
    if (category == null && allOverride != null) {
      return page == 1 ? allOverride! : _chunk([_oldManga]);
    }
    return switch (category) {
      'ANIME_LIST' => animeOverride ?? _chunk([_anime]),
      'MANGA_LIST' =>
        page == 1 ? _chunk([_manga], more: true) : _chunk([_oldManga]),
      'TEXT' => _chunk([_post]),
      'MESSAGE' => _chunk([_message]),
      _ => _chunk([
        if (post case final text?)
          AniListActivity(id: 32, type: 'TEXT', primaryUser: _haru, text: text),
        _post,
        _anime,
        _manga,
        _message,
      ]),
    };
  }

  @override
  Future<void> toggleActivityLike(int id) async => liked.add(id);

  @override
  Future<void> toggleActivitySubscription({
    required int id,
    required bool subscribe,
  }) async => subscriptions.add((id, subscribe));

  @override
  Future<void> saveTextActivity({String? text, int? id}) async => post = text;
}
