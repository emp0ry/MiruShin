import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/features/library/application/google_drive_sync_controller.dart';
import 'package:mirushin/features/library/application/library_refresh_controller.dart';
import 'package:mirushin/features/library/presentation/library_page.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/tracking/application/tracker_sync_coordinator.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/anime_airing.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb) setUpAll(() => AppLocalizations.load(const Locale('en')));
  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.windows,
    TargetPlatform.macOS,
  ]) {
    testWidgets(
      'Library refreshes each tab by gesture and only reports confirmed failures ($platform)',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'catalog.mode': 'anilist',
          'settings.appLanguage': 'en',
        });
        tester.view.physicalSize = const Size(900, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final gate = Completer<TrackerLibrarySnapshot>();
        final calls = <String>[];
        final kinds = <MediaType>{};
        TrackerLocalAnimeLibrary library(MediaType type) =>
            TrackerLocalAnimeLibrary(
              folders: kinds.contains(type) ? [_folder(type)] : [],
              pendingMutations: const [],
              canonical: true,
            );
        late void Function() showPriority;
        final controller = LibraryRefreshController((
          kind,
          force,
          priority,
        ) async {
          expect(force, isTrue);
          calls.add(kind);
          if (kind == 'anime') {
            showPriority = priority;
            return gate.future;
          }
          return const TrackerLibrarySnapshot(
            folders: [],
            fromCache: true,
            refreshIssue: TrackerLibraryRefreshIssue.authentication,
          );
        });
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              settingsProvider.overrideWith(_Settings.new),
              googleDriveSyncControllerProvider.overrideWith(_IdleDrive.new),
              libraryRefreshControllerProvider.overrideWithValue(controller),
              trackerLocalAnimeLibraryProvider.overrideWith(
                (ref) async => library(MediaType.anime),
              ),
              trackerLocalMangaLibraryProvider.overrideWith(
                (ref) async => library(MediaType.manga),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('en'),
              theme: AppTheme.dark().copyWith(platform: platform),
              scrollBehavior: const MaterialScrollBehavior().copyWith(
                dragDevices: {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.trackpad,
                },
              ),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: const [
                if (kIsWeb) LibraryTestLabels() else AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: const Scaffold(body: LibraryPage()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final scroll = find.byType(CustomScrollView).hitTestable().first;
        Future<void> pull() async {
          if (platform == TargetPlatform.macOS) {
            await tester.sendEventToBinding(
              PointerScrollEvent(
                position: tester.getCenter(scroll),
                scrollDelta: const Offset(0, -200),
              ),
            );
            return;
          }
          final pointer = platform == TargetPlatform.windows
              ? PointerDeviceKind.mouse
              : PointerDeviceKind.touch;
          await tester.drag(scroll, const Offset(0, 450), kind: pointer);
        }

        await pull();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(calls, ['anime']);
        expect(find.text('Library is empty'), findsOneWidget);
        expect(find.byTooltip('Refresh library'), findsNothing);
        expect(find.byType(RefreshProgressIndicator), findsOneWidget);
        expect(find.text('Refreshing library…'), findsNothing);
        showPriority();
        await tester.pumpAndSettle();
        expect(find.byType(RefreshProgressIndicator), findsNothing);
        expect(find.text('Refreshing the rest of the library…'), findsNothing);
        expect(gate.isCompleted, isFalse);
        expect(find.byType(SnackBar), findsNothing);
        gate.complete(
          const TrackerLibrarySnapshot(folders: [], fromCache: false),
        );
        await tester.pumpAndSettle();
        expect(find.text('Library refreshed'), findsNothing);
        void expectNoSwitcher() {
          expect(find.text('Anime'), findsNothing);
          expect(find.text('Manga'), findsNothing);
        }

        expectNoSwitcher();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(LibraryPage)),
          listen: false,
        );
        kinds.add(MediaType.anime);
        container.invalidate(trackerLocalAnimeLibraryProvider);
        await tester.pumpAndSettle();
        expectNoSwitcher();
        final behind = find.text('2 ep behind');
        final label = tester.widget<Text>(behind);
        expect(label.style?.fontWeight, FontWeight.bold);
        expect(
          label.style?.color,
          Theme.of(tester.element(behind)).colorScheme.primary,
        );

        kinds.add(MediaType.manga);
        container.invalidate(trackerLocalMangaLibraryProvider);
        await tester.pumpAndSettle();
        expect(find.text('Anime'), findsOneWidget);
        await tester.tap(find.text('Manga'));
        await tester.pumpAndSettle();
        await pull();
        await tester.pumpAndSettle();
        expect(calls, ['anime', 'manga']);
        expect(find.byType(SnackBar), findsOneWidget);
        expect(
          find.text(
            'Reconnect the selected catalog account to refresh your library.',
          ),
          findsOneWidget,
        );
        kinds.remove(MediaType.anime);
        container.invalidate(trackerLocalAnimeLibraryProvider);
        await tester.pumpAndSettle();
        expectNoSwitcher();
        expect(find.text('Manga title'), findsOneWidget);
        expect(behind, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

class _Settings extends SettingsController {
  @override
  SettingsState build() => const SettingsState();
}

class _IdleDrive extends GoogleDriveSyncController {
  @override
  Future<GoogleDriveSyncState> build() async =>
      const GoogleDriveSyncState(configured: false, connected: false);
  @override
  Future<void> syncNow({
    bool background = false,
    bool localChangesOnly = false,
    bool remoteChangesOnly = false,
    bool automaticRetry = false,
  }) async {}
}

AniListAnimeListFolder _folder(MediaType type) {
  final manga = type == MediaType.manga;
  final id = manga ? 2 : 1;
  final title = manga ? 'Manga title' : 'Anime title';
  return AniListAnimeListFolder(
    name: manga ? 'Reading' : 'Watching',
    status: AniListListStatus.current,
    entries: [
      AniListAnimeListEntry(
        id: id,
        status: AniListListStatus.current,
        progress: 3,
        mediaItem: MediaItem(
          id: 'anilist:$id',
          title: title,
          originalTitle: title,
          overview: '',
          type: type,
          year: 2026,
          posterUrl: '',
          backdropUrl: '',
          rating: 8,
          genres: const [],
          sourceProvider: 'AniList',
          externalIds: {
            'anilist': '$id',
            'anilist_type': manga ? 'MANGA' : 'ANIME',
            'anilist_is_adult': 'false',
            if (!manga) shikimoriEpisodesAiredKey: '5',
          },
          statusLabel: 'RELEASING',
        ),
      ),
    ],
  );
}
