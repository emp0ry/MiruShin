import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/app.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_colors.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
import 'package:mirushin/core/widgets/compact_switch.dart';
import 'package:mirushin/core/widgets/expandable_description.dart';
import 'package:mirushin/core/widgets/glass_card.dart';
import 'package:mirushin/core/widgets/metadata_chip.dart';
import 'package:mirushin/features/calendar/application/calendar_items_provider.dart';
import 'package:mirushin/features/calendar/presentation/calendar_page.dart';
import 'package:mirushin/features/library/application/local_library_provider.dart';
import 'package:mirushin/features/media_details/application/anilist_connections.dart';
import 'package:mirushin/features/media_details/application/imdb_rating_provider.dart';
import 'package:mirushin/features/media_details/application/watch_order_provider.dart';
import 'package:mirushin/features/media_details/domain/watch_order.dart';
import 'package:mirushin/features/media_details/presentation/media_details_page.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:mirushin/features/tracking/application/anilist_library_provider.dart';
import 'package:mirushin/features/tracking/domain/anilist_connections.dart';
import 'package:mirushin/features/tracking/presentation/anilist_entry_editor.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/features/watch_party/domain/watch_party_models.dart';
import 'package:mirushin/features/watch_party/presentation/join_room_screen.dart';
import 'package:mirushin/features/watch_party/presentation/watch_party_screen.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/calendar_item.dart';
import 'package:mirushin/shared/models/library_item.dart';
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
      'catalog.mode': 'tmdb',
      'settings.appLanguage': 'en',
    });
  });

  testWidgets(
    'eligible titles share the overview and details layout and revalidate age',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 980);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // The id is a fixture, not a title or keyword exception.
      const id = 'anilist:104829';
      const overview =
          '性教育と虐待。The documentary discusses pornography and abuse. العُنف والصحة.';
      MediaItem item(bool adult) => MediaItem.fromJson({
        'id': id,
        'type': 'anime',
        'title': 'Multilingual archive',
        'originalTitle': '記録',
        'overview': overview,
        'genres': ['Drama', 'Documentary'],
        'episodeCount': 2,
        'runtimeMinutes': 30,
        'statusLabel': 'FINISHED',
        'aliases': ['Documentary archive', 'A second title'],
        'seasons': [
          {
            'name': 'Related archive',
            'externalIds': {'anilist': '910', 'anilist_is_adult': 'false'},
          },
          {
            'name': 'Unknown record',
            'externalIds': {'anilist': '911'},
          },
        ],
        'sourceProvider': 'AniList',
        'externalIds': {
          'anilist': '104829',
          'anilist_is_adult': adult.toString(),
          'anilist_source': 'LIGHT_NOVEL',
          'anilist_format': 'OVA',
          'anilist_country': 'JP',
          'anilist_popularity': '19000',
          'anilist_favourites': '271',
          'anilist_start_date': '2008-04-18',
          'anilist_end_date': '2008-04-25',
          'anilist_staff': '[{"name":"Test Director","role":"Director"}]',
        },
      });
      Future<void> show(
        MediaItem media,
        ContentSafetyPolicy policy,
        int sequence,
      ) async {
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey(sequence),
            overrides: [
              mediaDetailsProvider.overrideWith((ref, id) async => media),
              titleConnectionsProvider.overrideWith((ref, key) async => null),
              metadataContentPolicyProvider.overrideWithValue(policy),
              watchOrderProvider(
                104829,
              ).overrideWith((ref) async => const WatchOrder()),
            ],
            child: MaterialApp(
              locale: const Locale('en'),
              theme: AppTheme.dark(),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: Scaffold(
                body: MediaDetailsPage(id: media.id, initialItem: media),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Rect checkInfo() {
        final panel = find.ancestor(
          of: find.text('Details'),
          matching: find.byType(GlassCard),
        );
        expect(panel, findsOneWidget);
        for (final text in [
          '19K',
          '271',
          '2',
          'Japan',
          'Light Novel',
          'Finished',
          'Apr 18, 2008',
          'Apr 25, 2008',
          'Drama',
        ]) {
          expect(
            find.descendant(of: panel, matching: find.text(text)),
            findsOneWidget,
            reason: text,
          );
        }
        final watch = tester.getRect(
          find.byKey(const ValueKey('details-watch-action')),
        );
        final overview = tester.getRect(find.byType(ExpandableDescription));
        final info = tester.getRect(panel);
        expect(watch.bottom, lessThan(overview.top));
        expect(overview.bottom, lessThan(info.top));
        return info;
      }

      await show(item(false), const ContentSafetyPolicy(), 1);
      final ordinary = checkInfo();
      final episodes = tester.getTopLeft(find.text('Episodes'));
      final status = tester.getTopLeft(find.text('Status'));
      final duration = tester.getTopLeft(find.text('Duration'));
      expect(episodes.dy, status.dy);
      expect(status.dy, duration.dy);
      expect(episodes.dx, lessThan(status.dx));
      expect(status.dx, lessThan(duration.dx));
      expect(
        tester.getTopLeft(find.text('Finished')).dy,
        greaterThan(status.dy),
      );
      expect(
        tester
            .widget<ExpandableDescription>(find.byType(ExpandableDescription))
            .text,
        overview,
      );
      expect(
        find.byKey(const ValueKey('details-watch-action')),
        findsOneWidget,
      );
      await show(
        item(true),
        const ContentSafetyPolicy(adultEligible: true, aniListAdultOptIn: true),
        2,
      );
      expect(
        tester
            .widget<ExpandableDescription>(find.byType(ExpandableDescription))
            .text,
        overview,
      );
      expect(
        find.byKey(const ValueKey('details-watch-action')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('details-edit-action')), findsOneWidget);
      final designated = checkInfo();
      expect(designated.topLeft, ordinary.topLeft);
      expect(designated.width, ordinary.width);
      expect(find.text('Test Director · Director'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Staff')).dy,
        greaterThan(designated.bottom),
      );
      expect(find.text('Related archive'), findsOneWidget);
      expect(find.text('Unknown record'), findsNothing);
      expect(find.text('Released · 2008-04-18'), findsNothing);
      expect(find.text('Recommendations and official services'), findsNothing);
      expect(
        find.byKey(const ValueKey('details-trailer-action')),
        findsNothing,
      );
      await show(
        item(true),
        const ContentSafetyPolicy(
          knownMinor: true,
          adultEligible: true,
          aniListAdultOptIn: true,
        ),
        3,
      );
      expect(find.byKey(const ValueKey('details-unavailable')), findsOneWidget);
      expect(find.byType(ExpandableDescription), findsNothing);
      expect(find.text('Staff'), findsNothing);
      expect(find.text('Details'), findsNothing);

      tester.view.physicalSize = const Size(320, 740);
      const guest = ContentSafetyPolicy(
        distribution: DistributionProfile.desktop,
        guestDeclared: true,
        deviceAdultOptIn: true,
        aniListAdultOptIn: true,
      );
      await show(item(true), guest, 4);
      checkInfo();
      expect(find.text('Documentary archive · A second title'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final manga = MediaItem.fromJson({
        ...item(true).toJson(),
        'id': 'anilist:manga:104829',
        'type': 'manga',
        'sourceProvider': 'AniList Manga',
        'runtimeMinutes': null,
        'externalIds': {
          ...item(true).externalIds,
          'anilist_type': 'MANGA',
          'volumes': '3',
        },
        'overview': '',
      });
      await show(manga, guest, 5);
      expect(find.byKey(const ValueKey('details-read-action')), findsOneWidget);
      expect(find.byKey(const ValueKey('details-watch-action')), findsNothing);
      expect(find.byType(ExpandableDescription), findsNothing);
      expect(find.text('Chapters'), findsOneWidget);
      expect(find.text('Volume count'), findsOneWidget);
      expect(tester.takeException(), isNull);

      for (final profile in [
        DistributionProfile.appleAppStore,
        DistributionProfile.googlePlay,
        DistributionProfile.microsoftStore,
      ]) {
        await show(
          item(true),
          ContentSafetyPolicy(
            distribution: profile,
            adultEligible: true,
            aniListAdultOptIn: true,
          ),
          6 + profile.index,
        );
        expect(
          find.byKey(const ValueKey('details-watch-action')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('details-classified-video-sources')),
          findsNothing,
        );
        expect(find.text('Details'), findsOneWidget);
        expect(find.text('Staff'), findsNothing);
        expect(find.text('19K'), findsNothing);
        expect(find.text('Related archive'), findsNothing);
        expect(find.text('Alternative titles'), findsNothing);
        expect(find.byType(ExpandableDescription), findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'desktop navigation adds Profile only after switching to AniList',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const ProviderScope(child: MiruShinApp()));
      await tester.pumpAndSettle();

      expect(find.text('Board'), findsWidgets);
      expect(find.text('Discovery'), findsWidgets);
      expect(find.text('Library'), findsWidgets);
      expect(find.text('Calendar'), findsWidgets);
      expect(find.text('Addons'), findsWidgets);
      expect(find.text('Settings'), findsWidgets);
      expect(find.text('Profile'), findsNothing);

      await tester.tap(find.text('MiruShin').first);
      await tester.pump();

      expect(find.text('Switched to AniList'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Profile'), findsWidgets);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'compact navigation keeps Profile inside More only in AniList mode',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const ProviderScope(child: MiruShinApp()));
      await tester.pumpAndSettle();

      final Finder navBar = find.byType(NavigationBar);
      expect(
        find.descendant(of: navBar, matching: find.text('Board')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: navBar, matching: find.text('Discovery')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: navBar, matching: find.text('Library')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: navBar, matching: find.text('More')),
        findsOneWidget,
      );

      await tester.tap(
        find.descendant(of: navBar, matching: find.text('More')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Calendar'), findsWidgets);
      expect(find.text('Addons'), findsWidgets);
      expect(find.text('Settings'), findsWidgets);
      expect(find.text('Profile'), findsNothing);

      await tester.tap(find.text('Switch Catalog Mode').last);
      await tester.pump();
      expect(find.text('Switched to AniList'), findsOneWidget);
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(of: navBar, matching: find.text('More')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Profile'), findsWidgets);
      expect(find.text('Settings'), findsWidgets);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('Board search focuses the compact Discovery query', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const ProviderScope(child: MiruShinApp()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();

    final Finder search = find.byType(EditableText);
    expect(search, findsOneWidget);
    expect(tester.widget<EditableText>(search).focusNode.hasFocus, isTrue);

    await tester.enterText(search, 'Cowboy Bebop');
    await tester.pump();
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(tester.widget<EditableText>(search).controller.text, isEmpty);
    expect(tester.widget<EditableText>(search).focusNode.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Calendar shows the selected day in Week and Month and restores the full List',
    (tester) async {
      final today = DateUtils.dateOnly(DateTime.now());
      final next = DateTime(today.year, today.month, today.day + 1);
      const item = MediaItem(
        id: 'tmdb:1',
        statusLabel: 'Released',
        title: 'Release',
        originalTitle: 'Release',
        overview: '',
        type: MediaType.movie,
        year: 2026,
        posterUrl: '',
        backdropUrl: '',
        rating: 0,
        genres: [],
        sourceProvider: 'TMDB',
        externalIds: {'tmdb_adult': 'false'},
      );
      final events = [
        for (final day in [today, next])
          CalendarItem(
            id: day.toIso8601String(),
            mediaItem: item,
            date: day,
            title: day == today ? 'First release' : 'Second release',
            description: '',
            type: CalendarItemType.movieRelease,
            isFromLibrary: false,
          ),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            calendarItemsProvider.overrideWith((_, range) async => events),
          ],
          child: const MiruShinApp(initialRoute: '/calendar'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Second release'), findsOneWidget);
      await tester.tap(find.text('Week'));
      await tester.pumpAndSettle();
      expect(find.text('First release'), findsOneWidget);
      expect(find.text('Second release'), findsNothing);
      await tester.tap(find.text('Month'));
      await tester.pumpAndSettle();
      final local = MaterialLocalizations.of(
        tester.element(find.byType(CalendarPage)),
      );
      if (next.month != today.month) {
        await tester.tap(find.byTooltip(local.nextPageTooltip));
        await tester.pumpAndSettle();
      }
      final day = find.bySemanticsLabel(
        RegExp(RegExp.escape(local.formatFullDate(next))),
      );
      await tester.ensureVisible(day);
      await tester.tap(day);
      await tester.pumpAndSettle();
      expect(find.text('Second release'), findsOneWidget);
      expect(find.text('First release'), findsNothing);
      await tester.ensureVisible(find.text('List'));
      await tester.tap(find.text('List'));
      await tester.pumpAndSettle();
      expect(find.text('First release'), findsOneWidget);
      expect(find.text('Second release'), findsOneWidget);
    },
  );

  testWidgets('TMDB settings hide sign-in and AniList-only controls', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const ProviderScope(child: MiruShinApp()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings').first);
    await tester.pumpAndSettle();

    expect(find.text('Sign in'), findsNothing);
    expect(find.text('Auto Progress', skipOffstage: false), findsOneWidget);
    expect(find.text('Default Library page'), findsNothing);
    expect(find.text('Score format'), findsNothing);
    expect(find.text('Show adult content'), findsNothing);
    expect(find.text('Theme mode'), findsWidgets);
    final startup = find.text('Startup page');
    final appearance = find.ancestor(
      of: startup,
      matching: find.byType(SettingsSection),
    );
    final startupRow = find.ancestor(
      of: startup,
      matching: find.byType(SettingsRow),
    );
    final languageRow = find.ancestor(
      of: find.text('App language'),
      matching: find.byType(SettingsRow),
    );
    expect(tester.getSize(startupRow).height, 48);
    expect(tester.getSize(languageRow).height, 48);
    expect(
      tester.getBottomLeft(appearance).dy - tester.getBottomLeft(startupRow).dy,
      4,
    );

    await tester.tap(find.text('Playback'));
    await tester.pumpAndSettle();
    final seekLabel = find.text('Horizontal swipe seeking');
    final diagnosticsLabel = find.text('Playback diagnostics');
    final seekRow = find.ancestor(
      of: seekLabel,
      matching: find.byType(SettingsRow),
    );
    final diagnosticsRow = find.ancestor(
      of: diagnosticsLabel,
      matching: find.byType(CompactSwitchTile),
    );
    expect(
      tester.getTopLeft(diagnosticsLabel).dx,
      tester.getTopLeft(seekLabel).dx,
    );
    expect(
      tester
          .getTopRight(
            find.descendant(
              of: diagnosticsRow,
              matching: find.byKey(CompactSwitch.trackKey),
            ),
          )
          .dx,
      tester
          .getTopRight(
            find.descendant(
              of: seekRow,
              matching: find.byKey(CompactSwitch.trackKey),
            ),
          )
          .dx,
    );

    await tester.tap(find.text('Connections'));
    await tester.pumpAndSettle();
    expect(find.text('Fanart.tv API key'), findsOneWidget);
    final Finder fanartField = find.byKey(
      const ValueKey<String>('Enter Fanart.tv API key:'),
    );
    expect(
      tester
          .widget<EditableText>(
            find.descendant(
              of: fanartField,
              matching: find.byType(EditableText),
            ),
          )
          .obscureText,
      isTrue,
    );
    await tester.tap(find.text('Data and storage'));
    await tester.pumpAndSettle();
    expect(find.text('Export config'), findsOneWidget);
    expect(find.text('Import config'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AniList settings hide TMDB-only metadata language', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const ProviderScope(child: MiruShinApp()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('MiruShin').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings').first);
    await tester.pumpAndSettle();

    expect(find.text('App language'), findsWidgets);
    expect(find.text('Metadata language'), findsNothing);
    expect(find.text('Region / country preference'), findsNothing);
    await tester.tap(find.text('Connections'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Fanart.tv API key'),
      400,
      scrollable: find
          .descendant(
            of: find.byKey(
              const PageStorageKey<String>('settings-connections'),
            ),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('Fanart.tv API key'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('profile without AniList is built from the local library', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const ProviderScope(child: MiruShinApp()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('MiruShin').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Profile').first);
    // The library database does not open here, so its progress keeps spinning.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('Want the full profile?'), findsOneWidget);
    expect(find.text('Sign in with AniList'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('Media details page lays out on desktop and compact sizes', (
    WidgetTester tester,
  ) async {
    MethodCall? clipboardCall;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') clipboardCall = call;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    const MediaItem item = MediaItem(
      id: 'tmdb:movie:1',
      title: 'A Very Long Cinematic Movie Title That Still Needs To Fit',
      originalTitle: 'Original Cinematic Title',
      overview:
          'A metadata-only overview for a media item. It should be readable, polished, and never imply playback, streaming, scraping, or downloads.',
      type: MediaType.movie,
      year: 2026,
      posterUrl: 'https://example.invalid/details-poster.jpg',
      backdropUrl: 'https://example.invalid/details-backdrop.jpg',
      rating: 8.4,
      genres: <String>[
        'Drama',
        'Science Fiction',
        'Adventure',
        'Mystery',
        'Thriller',
        'Fantasy',
        'Family',
        'Animation',
        'Action',
        'Comedy',
      ],
      sourceProvider: 'TMDB',
      externalIds: <String, String>{'tmdb': '1', 'tmdb_adult': 'false'},
      runtimeMinutes: 126,
      statusLabel: 'Released',
      trailer: MediaTrailer(id: 'demo-trailer', site: 'YouTube'),
    );

    Future<void> pumpDetails(
      Size size, {
      bool expectCompactPoster = false,
      bool forceCompactMode = false,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            tmdbProviderProvider.overrideWithValue(null),
            localLibraryProvider.overrideWith(() => _SavedMovieLibrary(item)),
            imdbRatingProvider.overrideWith(
              (Ref ref, ImdbRatingRequest request) async => 8.4,
            ),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: const Scaffold(body: MediaDetailsPage(id: 'tmdb:movie:1')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (forceCompactMode) {
        ProviderScope.containerOf(
          tester.element(find.byType(MediaDetailsPage)),
        ).read(settingsProvider.notifier).setCompactMode(true);
        await tester.pumpAndSettle();
      }
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('IMDB 8.4'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('details-imdb-rating')),
        findsOneWidget,
      );
      final stars = find.descendant(
        of: find.byKey(const ValueKey<String>('details-hero')),
        matching: find.byIcon(Icons.star_rounded),
      );
      expect(stars, findsNWidgets(2));
      expect(
        tester.widgetList<Icon>(stars).map((icon) => icon.color),
        everyElement(AppColors.warning),
      );
      final List<String> heroChipLabels = tester
          .widgetList<MetadataChip>(
            find.descendant(
              of: find.byKey(const ValueKey<String>('details-hero')),
              matching: find.byType(MetadataChip),
            ),
          )
          .map((MetadataChip chip) => chip.label)
          .toList(growable: false);
      expect(
        heroChipLabels.indexOf('IMDB 8.4'),
        heroChipLabels.indexOf('8.4') + 1,
      );
      expect(
        find.byKey(const ValueKey<String>('details-watch-action')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('details-trailer-action')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('details-edit-action')),
        findsOneWidget,
      );
      final Finder linksAction = find.byKey(
        const ValueKey<String>('details-links-action'),
      );
      expect(linksAction, findsOneWidget);
      await tester.tap(linksAction);
      await tester.pumpAndSettle();
      expect(find.text('Media links'), findsOneWidget);
      expect(find.text('TMDB link'), findsOneWidget);
      expect(find.text('https://www.themoviedb.org/movie/1'), findsOneWidget);
      expect(find.text('MiruShin link'), findsOneWidget);
      expect(
        find.text('https://mirushin.emp0ry.com/tmdb/movie/1'),
        findsOneWidget,
      );
      clipboardCall = null;
      await tester.tap(find.byTooltip('Copy link').last);
      await tester.pump();
      expect(clipboardCall?.method, 'Clipboard.setData');
      expect(
        (clipboardCall?.arguments as Map<Object?, Object?>?)?['text'],
        'https://mirushin.emp0ry.com/tmdb/movie/1',
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('details-poster-open')),
        findsOneWidget,
      );
      final Finder posterButton = find.byKey(
        const ValueKey<String>('details-poster-open'),
      );
      final Finder detailsHero = find.byKey(
        const ValueKey<String>('details-hero'),
      );
      expect(
        tester.getSize(detailsHero).height,
        greaterThanOrEqualTo(expectCompactPoster ? 235 : 330),
      );
      final Finder heroOverview = find.descendant(
        of: detailsHero,
        matching: find.text(item.overview),
      );
      expect(
        find.descendant(of: detailsHero, matching: posterButton),
        findsOneWidget,
      );
      expect(heroOverview, findsNothing);
      expect(find.text(item.overview), findsOneWidget);
      expect(
        find.ancestor(of: posterButton, matching: find.byType(Tooltip)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: posterButton,
          matching: find.byIcon(Icons.fullscreen_rounded),
        ),
        findsNothing,
      );
      expect(tester.widget<InkWell>(posterButton).onTap, isNotNull);
      final Finder backdropButton = find.byKey(
        const ValueKey<String>('details-backdrop-open'),
      );
      expect(backdropButton, findsOneWidget);
      expect(
        find.ancestor(of: backdropButton, matching: find.byType(Tooltip)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: backdropButton,
          matching: find.byIcon(Icons.fullscreen_rounded),
        ),
        findsNothing,
      );
      expect(tester.widget<GestureDetector>(backdropButton).onTap, isNotNull);
      final Size watchSize = tester.getSize(
        find.byKey(const ValueKey<String>('details-watch-action')),
      );
      final Size trailerSize = tester.getSize(
        find.byKey(const ValueKey<String>('details-trailer-action')),
      );
      final Size editSize = tester.getSize(
        find.byKey(const ValueKey<String>('details-edit-action')),
      );
      final Rect posterRect = tester.getRect(posterButton);
      final back = find.descendant(
        of: detailsHero,
        matching: find.byTooltip('Back'),
      );
      expect(back.hitTestable(), findsOneWidget);
      final controlsBottom = tester.getRect(linksAction).bottom;
      for (final chip
          in find
              .descendant(of: detailsHero, matching: find.byType(MetadataChip))
              .evaluate()) {
        expect(
          tester.getRect(find.byWidget(chip.widget)).top,
          greaterThanOrEqualTo(controlsBottom),
        );
      }
      expect(tester.getRect(back).overlaps(posterRect), isFalse);
      final Finder heroTitle = find.text(item.title);
      final Rect titleRect = tester.getRect(heroTitle);
      expect(watchSize.height, greaterThanOrEqualTo(44));
      double paintedActionHeight(String action) => tester
          .getSize(
            find.descendant(
              of: find.byKey(ValueKey<String>('details-$action-action')),
              matching: find.byType(InkWell),
            ),
          )
          .height;
      expect(paintedActionHeight('trailer'), paintedActionHeight('watch'));
      expect(paintedActionHeight('edit'), paintedActionHeight('watch'));
      expect(watchSize.width, greaterThanOrEqualTo(118));
      if (expectCompactPoster) {
        expect(posterRect.width, lessThan(188));
        expect(posterRect.right, lessThan(titleRect.left));
      }
      if (size.width < 600) {
        expect(tester.widget<Text>(heroTitle).style?.fontSize, lessThan(32));
        expect(trailerSize.height, greaterThanOrEqualTo(40));
        expect(editSize.height, greaterThanOrEqualTo(40));
        expect(
          tester.getRect(detailsHero).width,
          greaterThan(trailerSize.width + editSize.width),
        );
      } else {
        expect(trailerSize.width, greaterThan(editSize.width));
      }
      expect(tester.takeException(), isNull);
    }

    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpDetails(const Size(1280, 900));
    await pumpDetails(const Size(390, 844), expectCompactPoster: true);
    await pumpDetails(const Size(320, 740), expectCompactPoster: true);

    await pumpDetails(
      const Size(1280, 900),
      expectCompactPoster: true,
      forceCompactMode: true,
    );
  });

  testWidgets('Join room always shows an explicit back button', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          watchPartyProvider.overrideWith(_IdleWatchPartyController.new),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          theme: AppTheme.dark(),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: const JoinRoomScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('join-room-back')),
      findsOneWidget,
    );
    expect(find.byType(BackButton), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Watch with Friends always shows an explicit back button', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          watchPartyProvider.overrideWith(_IdleWatchPartyController.new),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          theme: AppTheme.dark(),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: const WatchPartyScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('watch-party-back')),
      findsOneWidget,
    );
    expect(find.byType(BackButton), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AniList stats wrap without overflowing narrow details cards', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'catalog.mode': 'anilist',
      'settings.appLanguage': 'en',
    });
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const MediaItem item = MediaItem(
      id: 'anilist:1',
      title: 'Narrow Anime',
      originalTitle: 'Narrow Anime',
      overview: 'Anime details used to verify the responsive statistics row.',
      type: MediaType.anime,
      year: 2026,
      posterUrl: '',
      backdropUrl: '',
      rating: 8.2,
      genres: <String>[],
      sourceProvider: 'AniList',
      externalIds: <String, String>{
        'anilist': '1',
        'anilist_is_adult': 'false',
        'anilist_type': 'ANIME',
        'anilist_source': 'MANGA',
        'anilist_season': 'WINTER',
        'anilist_popularity': '142000',
        'anilist_favourites': '4300',
      },
      statusLabel: 'Releasing',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          titleConnectionsProvider.overrideWith(
            (ref, key) async => const TitleConnections(
              1,
              {},
              studios: [
                (
                  studio: CatalogEntity((
                    kind: EntityKind.studio,
                    id: 1,
                  ), 'Studio One'),
                  main: true,
                ),
                (
                  studio: CatalogEntity((
                    kind: EntityKind.studio,
                    id: 2,
                  ), 'Second Animation Studio'),
                  main: true,
                ),
                (
                  studio: CatalogEntity((
                    kind: EntityKind.studio,
                    id: 3,
                  ), 'Producer'),
                  main: false,
                ),
              ],
            ),
          ),
          imdbRatingProvider.overrideWith(
            (Ref ref, ImdbRatingRequest request) async => 8.4,
          ),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          theme: AppTheme.dark(),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: const Scaffold(
            body: MediaDetailsPage(id: 'anilist:1', initialItem: item),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('IMDB 8.4'), findsOneWidget);

    final Finder linksAction = find.byKey(
      const ValueKey<String>('details-links-action'),
    );
    expect(linksAction, findsOneWidget);
    await tester.tap(linksAction);
    await tester.pumpAndSettle();
    expect(find.text('AniList link'), findsOneWidget);
    expect(find.text('https://anilist.co/anime/1'), findsOneWidget);
    expect(
      find.text('https://mirushin.emp0ry.com/anilist/anime/1'),
      findsOneWidget,
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    expect(find.text('Studio One'), findsOneWidget);
    expect(find.text('Second Animation Studio'), findsOneWidget);
    expect(find.widgetWithText(ActionChip, 'Producer'), findsOneWidget);
    final studios = tester.getTopLeft(find.text('Studios'));
    final source = tester.getTopLeft(find.text('Source'));
    final season = tester.getTopLeft(find.text('Season'));
    expect(source.dy, lessThan(studios.dy));
    expect(studios.dy, season.dy);
    expect(studios.dx, lessThan(season.dx));
    expect(
      tester.getTopLeft(find.text('Studio One')).dy,
      greaterThan(studios.dy),
    );
    expect(find.text('142K'), findsOneWidget);
    expect(find.text('watching'), findsOneWidget);
    expect(find.text('4.3K'), findsOneWidget);
    expect(find.text('favorites'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MAL details keep actions and editor fields usable', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const MediaItem item = MediaItem(
      id: 'mal:5114',
      title: 'Fullmetal Alchemist: Brotherhood',
      originalTitle: 'Hagane no Renkinjutsushi',
      overview: 'MAL fallback details.',
      type: MediaType.anime,
      year: 2009,
      posterUrl: '',
      backdropUrl: '',
      rating: 9.1,
      genres: <String>['Action'],
      sourceProvider: 'MyAnimeList',
      externalIds: <String, String>{'mal': '5114', 'mal_nsfw': 'white'},
      episodeCount: 64,
      statusLabel: 'FINISHED_AIRING',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(_AniListOutageSettings.new),
          mediaDetailsProvider.overrideWith((Ref ref, String id) async => item),
          titleConnectionsProvider.overrideWith((ref, key) async => null),
          anilistAnimeListProvider.overrideWith(_EmptyAniListLibrary.new),
          anilistAnimePreviewListProvider.overrideWith(
            (Ref ref) async => const <AniListAnimeListFolder>[],
          ),
          watchOrderProvider(
            5114,
          ).overrideWith((Ref ref) async => const WatchOrder()),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: const Scaffold(
            body: MediaDetailsPage(id: 'mal:5114', initialItem: item),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder watch = find.byKey(
      const ValueKey<String>('details-watch-action'),
    );
    final Finder edit = find.byKey(
      const ValueKey<String>('details-edit-action'),
    );
    expect(watch, findsOneWidget);
    expect(edit, findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('tracker-favorite-anime:mal:5114')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<InkWell>(
            find.descendant(of: watch, matching: find.byType(InkWell)),
          )
          .onTap,
      isNotNull,
    );
    expect(
      tester
          .widget<InkWell>(
            find.descendant(of: edit, matching: find.byType(InkWell)),
          )
          .onTap,
      isNotNull,
    );
    for (final Size size in [const Size(1280, 900), const Size(320, 844)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      await tester.tap(edit);
      await tester.pumpAndSettle();
      expect(find.text('Add to Library'), findsWidgets);
      expect(find.text('Not chosen'), findsOneWidget);

      final Finder score = find.byType(AniListScoreEditor);
      final Rect scoreRect = tester.getRect(score);
      final Rect repeatLabel = tester.getRect(find.text('Repeat count'));
      expect(repeatLabel.left, scoreRect.left);
      expect(repeatLabel.top - scoreRect.bottom, greaterThanOrEqualTo(16));

      final Finder sheet = find.byType(BottomSheet);
      final Finder scroll = find
          .descendant(of: sheet, matching: find.byType(Scrollable))
          .first;
      final Finder malOptions = find.text('MyAnimeList options');
      await tester.scrollUntilVisible(malOptions, 160, scrollable: scroll);
      await tester.tap(malOptions);
      await tester.pumpAndSettle();

      final Finder priority = find.text('MAL priority');
      await tester.scrollUntilVisible(priority, 120, scrollable: scroll);
      final Finder priorityField = find
          .byType(DropdownButtonFormField<int>)
          .first;
      expect(priority.hitTestable(), findsOneWidget);
      expect(tester.getRect(priority).left, repeatLabel.left);
      expect(
        tester.getRect(priorityField).top,
        greaterThan(tester.getRect(priority).bottom),
      );
      expect(tester.takeException(), isNull);
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await tester.pumpAndSettle();
    }
  });
}

class _SavedMovieLibrary extends LocalLibraryController {
  _SavedMovieLibrary(this.item);

  final MediaItem item;

  @override
  List<LibraryItem> build() {
    final savedAt = DateTime.utc(2026);
    return [
      LibraryItem(
        id: item.id,
        mediaItem: item,
        status: LibraryStatus.planned,
        progress: 0,
        addedAt: savedAt,
        updatedAt: savedAt,
        trackingSyncState: '',
      ),
    ];
  }
}

class _AniListOutageSettings extends SettingsController {
  @override
  SettingsState build() => SettingsState(
    anilistAccessToken: 'saved-token',
    anilistExpiresAt: DateTime.utc(2100),
    anilistViewerId: 1,
  );
}

class _EmptyAniListLibrary extends AniListLibraryNotifier {
  @override
  Future<List<AniListAnimeListFolder>> build() async =>
      const <AniListAnimeListFolder>[];
}

class _IdleWatchPartyController extends WatchPartyController {
  @override
  WatchPartyRoomState build() => WatchPartyRoomState.idle;
}
