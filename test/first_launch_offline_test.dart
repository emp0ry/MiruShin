import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/app.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/core/cache/metadata_cache_store.dart';
import 'package:mirushin/features/board/presentation/board_page.dart';
import 'package:mirushin/features/catalog/application/catalog_mode.dart';
import 'package:mirushin/features/catalog/application/catalog_repository.dart';
import 'package:mirushin/features/catalog/application/catalog_status.dart';
import 'package:mirushin/features/library/presentation/library_page.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/features/welcome/application/welcome_prompt.dart';
import 'package:mirushin/features/welcome/presentation/welcome_page.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));

  testWidgets(
    'fresh Linux guest can retry the offline Board and open Library',
    (tester) async {
      tester.platformDispatcher.localeTestValue = const Locale('en');
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});

      final preferences = await SharedPreferences.getInstance();
      final initialRoute = await claimWelcome(preferences)
          ? AppRoutes.welcome
          : AppRoutes.board;
      final client = _OfflineAniList();
      const library = TrackerLocalAnimeLibrary(
        folders: [],
        pendingMutations: [],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            trackerLocalAnimeLibraryProvider.overrideWith((_) async => library),
            trackerLocalMangaLibraryProvider.overrideWith((_) async => library),
            catalogRepositoryProvider(CatalogMode.anilist).overrideWith(
              (ref) => AniListCatalogRepository(
                client: client,
                cache: const _EmptyCache(),
                cacheScope: 'test.first-launch',
                onOffline: (error, {required operation, required usingCache}) {
                  markCatalogOffline(
                    ref,
                    mode: CatalogMode.anilist,
                    sourceName: 'AniList',
                    operation: operation,
                    usingCache: usingCache,
                    error: error,
                  );
                },
              ),
            ),
          ],
          child: MiruShinApp(initialRoute: initialRoute),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(WelcomePage), findsOneWidget);
      expect(find.byKey(const ValueKey('welcome-sign-in')), findsOneWidget);
      expect(client.boardRequests, 0);

      await tester.tap(find.byKey(const ValueKey('welcome-guest')));
      await tester.pumpAndSettle();

      expect(find.byType(BoardPage), findsOneWidget);
      final initialRequests = client.boardRequests;
      expect(initialRequests, greaterThan(0));
      expect(await claimWelcome(preferences), isFalse);
      final outage = find.text('AniList is temporarily unavailable');
      expect(outage, findsOneWidget);
      await tester.tap(outage);
      await tester.pumpAndSettle();
      expect(
        find.text('There is no saved copy of this page yet. Try again later.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(client.boardRequests, greaterThan(initialRequests));

      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();
      expect(find.byType(LibraryPage), findsOneWidget);
      expect(
        find.text('Add anime to your MiruShin Library to see it here.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );
}

class _OfflineAniList extends AniListApiClient {
  int boardRequests = 0;

  @override
  Future<Map<String, List<MediaItem>>> getBoardHead({
    required int perPage,
  }) async {
    boardRequests++;
    throw const SocketException('Network is unreachable');
  }
}

class _EmptyCache extends MetadataCacheStore {
  const _EmptyCache();

  @override
  Future<Map<String, dynamic>?> read(String key) async => null;
}
