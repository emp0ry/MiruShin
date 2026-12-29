import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/navigation/browser_history.dart';
import 'package:mirushin/app/router.dart';
import 'package:mirushin/core/widgets/page_back_button.dart';
import 'package:mirushin/features/calendar/application/calendar_items_provider.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/application/local_library_provider.dart';
import 'package:mirushin/features/library/presentation/library_sync_page.dart';
import 'package:mirushin/features/media_details/presentation/media_details_page.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/settings/presentation/app_log_page.dart';
import 'package:mirushin/features/settings/presentation/settings_page.dart';
import 'package:mirushin/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/tracking/domain/anilist_connections.dart';
import 'package:mirushin/shared/models/library_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

class _EmptyLibrary extends LocalLibraryController {
  @override
  List<LibraryItem> build() => [];
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<GoRouter> _start(
  WidgetTester tester,
  String path, {
  double width = 1250,
  void Function(int)? move,
}) async {
  SharedPreferences.setMockInitialValues({'settings.appLanguage': 'en'});
  tester.view.physicalSize = Size(width, 840);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = buildAppRouter(path);
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localLibraryProvider.overrideWith(_EmptyLibrary.new),
        trackerLocalAnimeLibraryProvider.overrideWith(
          (_) async =>
              const TrackerLocalAnimeLibrary(folders: [], pendingMutations: []),
        ),
        calendarItemsProvider.overrideWith((_, _) async => []),
        libraryActivityProvider.overrideWith((_) => Stream.value([])),
        libraryConflictsProvider.overrideWith((_) => Stream.value([])),
        pendingProviderAccountPreviewsProvider.overrideWith((_) async => []),
        mediaDetailsProvider.overrideWith((_, _) async => null),
      ],
      child: MaterialApp.router(
        routerConfig: move == null ? router : browserRouterConfig(router, move),
        localizationsDelegates: const [LibraryTestLabels()],
      ),
    ),
  );
  await _frames(tester);
  return router;
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

Future<void> _reveal(WidgetTester tester, Finder target, String section) async {
  final list = find
      .descendant(
        of: find.byKey(PageStorageKey<String>('settings-$section')),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(target, 300, scrollable: list);
  await tester.ensureVisible(target);
  await _frames(tester);
}

void main() {
  testWidgets('web history moves once per pop and does not bounce on Forward', (
    tester,
  ) async {
    final moves = <int>[];
    final router = await _start(
      tester,
      AppRoutes.settingsData,
      move: moves.add,
    );
    final provider = router.routeInformationProvider;
    final parent = provider.value;
    router.push(AppRoutes.librarySync);
    await _frames(tester);
    final child = provider.value;
    expect(child.uri.path, AppRoutes.librarySync);
    expect(moves, isEmpty);
    await tester.tap(find.byType(PageBackButton));
    await _frames(tester);
    expect(moves, [-1]);
    await provider.didPushRouteInformation(parent);
    await _frames(tester);
    expect(router.state.uri, parent.uri);
    await provider.didPushRouteInformation(child);
    await _frames(tester);
    expect(find.byType(LibrarySyncPage), findsOneWidget);
    expect(moves, [-1]);
    await provider.didPushRouteInformation(parent);
    await _frames(tester);
    expect(router.state.uri, parent.uri);
    expect(moves, [-1]);
    await _close(tester);
  });

  testWidgets(
    'Back follows the active leaf across nested pages and tab changes',
    (tester) async {
      final moves = <int>[];
      final router = await _start(
        tester,
        AppRoutes.addonsSources,
        move: moves.add,
      );
      final base = router.routeInformationProvider.value;
      router.push(AppRoutes.settingsConnections);
      await _frames(tester);
      await tester.tap(find.text('Data and storage'));
      await _frames(tester);
      // Revisit an identical URL before pushing a child. The parent is
      // the most recent visit even though both copies have the same page key.
      await tester.tap(find.text('Playback'));
      await _frames(tester);
      await tester.tap(find.text('Data and storage'));
      await _frames(tester);
      final settings = router.routeInformationProvider.value;
      router.push(AppRoutes.libraryImport);
      await _frames(tester);
      await tester.tap(find.byType(PageBackButton));
      await _frames(tester);
      expect(moves, [-1]);
      await router.routeInformationProvider.didPushRouteInformation(settings);
      await _frames(tester);
      expect(router.state.uri.toString(), AppRoutes.settingsData);
      await tester.tap(find.byType(PageBackButton));
      await _frames(tester);
      expect(moves, [-1, -4]);
      await router.routeInformationProvider.didPushRouteInformation(base);
      await _frames(tester);
      expect(router.state.uri.path, AppRoutes.addonsSources);
      await _close(tester);
    },
  );

  testWidgets(
    'direct links respect system Back without visiting an external page',
    (tester) async {
      final moves = <int>[];
      final router = await _start(tester, AppRoutes.appLog, move: moves.add);
      await tester.binding.handlePopRoute();
      await _frames(tester);
      expect(router.state.uri.toString(), AppRoutes.settingsData);
      expect(moves, isEmpty);
      await _close(tester);
    },
  );

  testWidgets(
    'system Back on a direct package link opens the license list first',
    (tester) async {
      final router = await _start(tester, '/settings/licenses?package=flutter');
      await tester.binding.handlePopRoute();
      await _frames(tester);
      expect(router.state.uri.toString(), AppRoutes.licenses);
      await tester.binding.handlePopRoute();
      await _frames(tester);
      expect(router.state.uri.toString(), AppRoutes.settingsApp);
      await _close(tester);
    },
  );

  testWidgets(
    'history restores a loaded credits shelf when extras are absent',
    (tester) async {
      final router = await _start(tester, AppRoutes.notifications);
      const path = '/anilist/media/42/credits/characters';
      const credit = Credit(
        person: CatalogEntity((
          kind: EntityKind.character,
          id: 4,
        ), 'Local fixture'),
      );
      router.push(path, extra: (first: const CreditPage([credit]), page: 1));
      await _frames(tester);
      expect(find.text('Local fixture'), findsOneWidget);
      final provider = router.routeInformationProvider;
      final shelf = provider.value;
      expect(shelf.uri.path, path);
      router.push(AppRoutes.libraryImport);
      await _frames(tester);
      await provider.didPushRouteInformation(shelf);
      await _frames(tester);
      expect(router.state.extra, isNull);
      expect(find.text('Local fixture'), findsOneWidget);
      await _close(tester);
    },
  );

  testWidgets(
    'discovery keeps its parent and reflects changes from the browser',
    (tester) async {
      final router = await _start(tester, AppRoutes.notifications);
      router.push(AppRoutes.discoverySearch);
      await _frames(tester);
      await tester.tap(find.text('Manga').first);
      await _frames(tester);
      final manga = router.routeInformationProvider.value;
      expect(manga.uri.toString(), '/discovery?kind=manga');
      await tester.tap(find.text('Anime').first);
      await _frames(tester);
      expect(router.state.uri.toString(), AppRoutes.discovery);
      await router.routeInformationProvider.didPushRouteInformation(manga);
      await _frames(tester);
      expect(find.text('Popular'), findsOneWidget);
      await tester.tap(find.byType(PageBackButton));
      await _frames(tester);
      expect(router.state.uri.path, AppRoutes.notifications);
      await _close(tester);
    },
  );

  testWidgets('percent escapes in media IDs are decoded exactly once', (
    tester,
  ) async {
    const id = 'local:item%2Fname%100';
    final router = await _start(tester, AppRoutes.mediaDetailsPath(id));
    expect(
      tester.widget<MediaDetailsPage>(find.byType(MediaDetailsPage)).id,
      id,
    );
    await tester.tap(find.byType(PageBackButton));
    await _frames(tester);
    expect(router.state.uri.path, AppRoutes.discovery);
    await _close(tester);
  });

  testWidgets('calendar mode round trips through the URL', (tester) async {
    final router = await _start(tester, '/calendar?view=week');
    Set<String> selection() => tester
        .widget<SegmentedButton<String>>(find.byType(SegmentedButton<String>))
        .selected;
    expect(selection(), {'Week'});
    await tester.tap(find.text('Month'));
    await _frames(tester);
    expect(router.state.uri.toString(), '/calendar?view=month');
    router.go(AppRoutes.calendar);
    await _frames(tester);
    expect(selection(), {'List'});
    await _close(tester);
  });

  testWidgets(
    'a player link without a live session restores only the public title',
    (tester) async {
      const title = 'anilist:manga:42';
      expect(
        AppRoutes.playbackPath('https://example.invalid/private'),
        AppRoutes.watchPlay,
      );
      final router = await _start(tester, AppRoutes.playbackPath(title));
      expect(router.state.uri.toString(), AppRoutes.watchPath(title));
      await _close(tester);
    },
  );

  for (final width in [390.0, 1250.0]) {
    testWidgets(
      'Settings → Data → Library Log preserves the pane at width $width',
      (tester) async {
        final router = await _start(tester, AppRoutes.settings, width: width);
        if (width < 790) {
          await tester.tap(find.text('Preferences'));
          await _frames(tester);
        }
        await tester.tap(
          find.text('Data and storage').last,
          // CheckedPopupMenuItem uses an ink response above the label.
          warnIfMissed: width >= 790,
        );
        await _frames(tester);
        expect(
          router.routeInformationProvider.value.uri.toString(),
          AppRoutes.settingsData,
        );
        final row = find.widgetWithText(SettingsRow, 'Library Log');
        final open = find.descendant(of: row, matching: find.text('Open'));
        await _reveal(tester, open, 'data');
        await _frames(tester);
        final offset = tester.getTopLeft(row);
        final state = tester.state(find.byType(SettingsPage));
        await tester.tap(open);
        await _frames(tester);
        expect(find.byType(LibrarySyncPage), findsOneWidget);
        expect(
          router.routeInformationProvider.value.uri.path,
          AppRoutes.librarySync,
        );
        await tester.tap(find.byType(PageBackButton));
        await _frames(tester);
        expect(router.state.uri.toString(), AppRoutes.settingsData);
        expect(tester.state(find.byType(SettingsPage)), same(state));
        expect(tester.getTopLeft(row), offset);
        await _close(tester);
      },
    );
  }

  testWidgets(
    'a direct log link returns to Data and browser changes update the same settings instance',
    (tester) async {
      final moves = <int>[];
      final router = await _start(
        tester,
        AppRoutes.librarySync,
        move: moves.add,
      );
      final updates = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.navigation,
        (call) async {
          if (call.method == 'routeInformationUpdated') {
            updates.add(call.arguments);
          }
          return null;
        },
      );
      await tester.tap(find.byType(PageBackButton));
      await _frames(tester);
      expect(moves, isEmpty);
      expect(updates.last, containsPair('uri', AppRoutes.settingsData));
      expect(updates.last, containsPair('replace', true));
      expect(router.state.uri.toString(), AppRoutes.settingsData);
      expect(find.text('Library sync'), findsOneWidget);
      final state = tester.state(find.byType(SettingsPage));
      router.go(AppRoutes.settingsApp);
      await _frames(tester);
      expect(tester.state(find.byType(SettingsPage)), same(state));
      expect(find.text('Library Log'), findsNothing);
      await _reveal(tester, find.text('Third-party licenses'), 'app');
      router.go('/settings?section=unknown');
      await _frames(tester);
      expect(find.text('Appearance'), findsOneWidget);
      await _close(tester);
    },
  );

  testWidgets(
    'pushed Settings retains its caller through tab switches and system Back',
    (tester) async {
      final router = await _start(tester, AppRoutes.addonsSources);
      router.push(AppRoutes.settingsConnections);
      await _frames(tester);
      await tester.tap(find.text('Data and storage'));
      await _frames(tester);
      final row = find.widgetWithText(SettingsRow, 'App log');
      final open = find.descendant(of: row, matching: find.text('Open'));
      await _reveal(tester, open, 'data');
      await tester.tap(open);
      await _frames(tester);
      expect(find.byType(AppLogPage), findsOneWidget);
      expect(router.routeInformationProvider.value.uri.path, AppRoutes.appLog);
      await tester.binding.handlePopRoute();
      await _frames(tester);
      expect(router.state.uri.toString(), AppRoutes.settingsData);
      await tester.tap(find.byType(PageBackButton));
      await _frames(tester);
      expect(router.state.uri.path, AppRoutes.addonsSources);
      await _close(tester);
    },
  );
}
