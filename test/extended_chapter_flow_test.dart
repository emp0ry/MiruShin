import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
import 'package:mirushin/features/addons/application/legacy_js_addons_provider.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/presentation/addon_catalog_shelf.dart';
import 'package:mirushin/features/addons/presentation/addon_page_reader.dart';
import 'package:mirushin/features/addons/presentation/chapter_picker_list.dart';
import 'package:mirushin/features/addons/protocol/addon_media.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:mirushin/features/downloads/application/downloaded_reading.dart';
import 'package:mirushin/features/downloads/application/downloads_provider.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/player/application/discord_connection.dart';
import 'package:mirushin/features/player/application/player_settings.dart';
import 'package:mirushin/features/player/data/discord_mobile_presence.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
import 'package:mirushin/features/reader/reader_translation_picker.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

class _Downloads extends DownloadController {
  final requests = <List<AddonChapterDownload>>[];
  Completer<int>? pending;
  MediaItem? library;

  @override
  List<DownloadedEpisode> build() => [];

  void existing(String id, DownloadStatus status, {String title = 'one'}) {
    state = [
      ...state,
      DownloadedEpisode.fromJson({
        'id': '$title-$id',
        'mediaId': 'anilist:77',
        'media': {'id': 'anilist:77', 'type': 'manga', 'title': 'Paper Moon'},
        'kind': 'manga',
        'addonId': 'network:book',
        'episodeData': {
          'networkTitle': title,
          'networkType': 'manga',
          'networkChapter': id,
        },
        'status': status.name,
      }),
    ];
  }

  @override
  Future<int> enqueueAddonChapters({
    required NetworkAddon addon,
    required AddonMedia title,
    required List<AddonChapterDownload> chapters,
    MediaItem? libraryManga,
  }) async {
    requests.add(chapters);
    library = libraryManga;
    return pending?.future ?? chapters.length;
  }
}

class _Source extends UniversalAddons {
  @override
  Future<List<NetworkAddon>> build() async => [
    NetworkAddon(
      key: 'book',
      url: Uri.parse('https://demo.invalid/manifest.json'),
      allowLocal: false,
      rawManifest: {
        'id': 'qa.book',
        'version': '1.0.0',
        'name': 'Extended books',
        'types': ['manga'],
        'resources': ['catalog', 'meta'],
        'catalogs': [],
      },
      rawCapabilities: {
        'namespace': 'org.mirushin.addon',
        'version': 1,
        'classification': 'general',
        'capabilities': {'reader': 1},
        'catalogs': [
          {
            'id': 'demo',
            'type': 'manga',
            'name': 'Library',
            'extra': [
              {'name': 'search'},
            ],
          },
        ],
      },
    ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb) setUpAll(() => AppLocalizations.load(const Locale('en')));
  const item = MediaItem(
    id: 'anilist:77',
    title: 'Paper Moon',
    originalTitle: 'Paper Moon',
    overview: '',
    type: MediaType.manga,
    year: 2022,
    posterUrl: '',
    backdropUrl: '',
    rating: 8,
    genres: [],
    sourceProvider: 'AniList',
    statusLabel: 'FINISHED',
    externalIds: {
      'anilist': '77',
      'anilist_type': 'MANGA',
      'anilist_is_adult': 'false',
    },
  );
  test('a conflicting AniList id excludes a shared MAL match', () {
    final withMal = item.copyWith(
      externalIds: {...item.externalIds, 'mal': '10'},
    );
    final conflicting = MediaItem.fromJson({
      ...item.toJson(),
      'id': 'anilist:88',
      'externalIds': {'anilist': '88', 'mal': '10', 'anilist_type': 'MANGA'},
    });
    expect(
      chapterTrackerEntry(withMal, [
        AniListAnimeListFolder(
          name: 'Reading',
          status: AniListListStatus.current,
          entries: [
            AniListAnimeListEntry(
              id: 88,
              status: AniListListStatus.current,
              progress: 9,
              mediaItem: conflicting,
            ),
          ],
        ),
      ]),
      isNull,
    );
  });
  Future<void> openSource(
    WidgetTester t, {
    List<AddonJson>? translations,
    _Downloads? downloads,
    DownloadedEpisode? offlineChapter,
  }) async {
    SharedPreferences.setMockInitialValues({});
    if (offlineChapter != null) {
      await offlineChapter.savePage(
        await SharedPreferences.getInstance(),
        null,
        3,
      );
    }
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(480, 820);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    const book = {
      'id': 'one',
      'name': 'Paper Moon · English',
      'type': 'manga',
      'classification': 'general',
      'externalIds': {'anilist': '77'},
    };
    var chapterAttempts = 0;
    final transport = AddonTransport(
      fetch:
          (
            uri, {
            required allowLocal,
            required cancellation,
            required maxBytes,
            required accept,
          }) async {
            final p = uri.path;
            if (p.contains('/chapters/') && chapterAttempts++ == 0) {
              throw const AddonException('Temporary failure');
            }
            if (p.endsWith('.png')) {
              return AddonPayload(
                base64Decode(
                  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPgqmgHAAGZAQqWcLk1AAAAAElFTkSuQmCC',
                ),
                contentType: 'image/png',
              );
            }
            final data = p.contains('/catalog/')
                ? {
                    'metas': [book],
                  }
                : p.contains('/meta/')
                ? {'meta': book}
                : p.contains('/chapters/')
                ? {
                    'chapters':
                        translations ??
                        [
                          for (int i = 1; i < 7; i++)
                            {
                              'id': 'c$i',
                              if (i <= 2) 'trackerChapter': i,
                              if (i >= 3) 'number': i == 3 ? 3 : i + 1,
                              'name': 'Chapter $i',
                              'downloadAllowed': true,
                              'classification': 'general',
                            },
                        ],
                  }
                : {
                    'pages': [
                      for (int i = 1; i <= 5; i++)
                        {'url': 'https://demo.invalid/$i.png'},
                    ],
                    'chapterId': uri.pathSegments.last.split('.').first,
                    'classification': 'general',
                  };
            return AddonPayload(
              Uint8List.fromList(utf8.encode(jsonEncode(data))),
            );
          },
    );
    addTearDown(transport.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          readerRepositoryProvider.overrideWithValue(null),
          if (downloads != null)
            downloadsProvider.overrideWith(() => downloads),
          trackerLocalMangaLibraryProvider.overrideWith(
            (_) async => const TrackerLocalAnimeLibrary(
              canonical: true,
              pendingMutations: [],
              folders: [
                AniListAnimeListFolder(
                  name: 'Reading',
                  status: AniListListStatus.current,
                  entries: [
                    AniListAnimeListEntry(
                      id: 77,
                      status: AniListListStatus.current,
                      progress: 1,
                      progressVolumes: 1,
                      mediaItem: item,
                    ),
                  ],
                ),
              ],
            ),
          ),
          universalAddonsProvider.overrideWith(_Source.new),
          addonProtocolProvider.overrideWithValue(AddonProtocol(transport)),
        ],
        child: MaterialApp(
          localizationsDelegates: const [
            if (kIsWeb) LibraryTestLabels() else AppLocalizations.delegate,
          ],
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          home: const LibraryAddonReadingSourcesPage(item: item),
        ),
      ),
    );
    await t.pumpAndSettle();
    final container = ProviderScope.containerOf(
      t.element(find.byType(LibraryAddonReadingSourcesPage)),
      listen: false,
    );
    expect(container.exists(legacyJsAddonsProvider), isFalse);
    await t.tap(find.text('Paper Moon · English'));
    await t.pumpAndSettle();
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(chapterAttempts, 2);
  }

  final canDownload =
      offlineDownloadsAvailable &&
      DistributionProfile.current.allowsAddonDownloads;
  if (canDownload) {
    testWidgets('pick chapters in any order and submit one ordered batch', (
      t,
    ) async {
      final downloads = _Downloads();
      await openSource(t, downloads: downloads);
      await t.tap(find.byTooltip('Download'));
      await t.pumpAndSettle();
      expect(find.text('Continue Ch. 2'), findsNothing);
      expect(find.text('Select chapters to download.'), findsOneWidget);
      await t.tap(find.text('Download 0'));
      expect(downloads.requests, isEmpty);
      await t.tap(find.text('Chapter 3'));
      await t.pump();
      await t.tap(find.byType(Checkbox).first);
      await t.pump();
      expect(find.byType(AddonPageReader), findsNothing);
      expect(find.text('Download 2'), findsOneWidget);
      downloads.pending = Completer<int>();
      await t.tap(find.text('Download 2'));
      await t.pump();
      await t.tap(find.text('Download 2'));
      expect(downloads.requests, hasLength(1));
      final batch = downloads.requests.single;
      expect(batch.map((e) => e.chapterId), ['c1', 'c3']);
      expect(batch.map((e) => e.sourceNumber), [1, 3]);
      expect(batch.map((e) => e.trackerChapter), [1, null]);
      expect(downloads.library?.id, item.id);
      downloads.pending!.complete(2);
      await t.pumpAndSettle();
      expect(find.text('Added to Downloads · 2'), findsOneWidget);
      expect(find.text('Continue Ch. 2'), findsOneWidget);
      expect(find.byType(Checkbox), findsNothing);
    });

    testWidgets(
      'select all follows live download status and excludes denied rows',
      (t) async {
        final downloads = _Downloads();
        await openSource(
          t,
          downloads: downloads,
          translations: [
            for (int n = 1; n <= 6; n++)
              {
                'id': 'c$n',
                'name': 'Chapter $n',
                'number': n,
                if (n != 6) 'classification': 'general',
                'downloadAllowed': n != 3,
              },
          ],
        );
        t.view.physicalSize = const Size(320, 760);
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('Download'));
        await t.pumpAndSettle();
        downloads.existing('c1', DownloadStatus.completed);
        downloads.existing('c2', DownloadStatus.queued);
        downloads.existing('c4', DownloadStatus.queued, title: 'another');
        await t.pumpAndSettle();
        expect(find.byTooltip('Downloaded'), findsOneWidget);
        expect(find.byTooltip('Queued'), findsOneWidget);
        await t.tap(find.text('Chapter 3'));
        await t.tap(find.text('Chapter 1'));
        await t.pumpAndSettle();
        expect(find.text('Download 0'), findsOneWidget);
        await t.tap(find.text('Select all'));
        await t.pumpAndSettle();
        expect(find.text('Download 2'), findsOneWidget);
        await t.tap(find.text('Clear'));
        await t.pumpAndSettle();
        expect(find.text('Download 0'), findsOneWidget);
        await t.tap(find.text('Select all'));
        await t.pump();
        downloads.existing('c5', DownloadStatus.downloading);
        await t.pumpAndSettle();
        await t.tap(find.text('Download 1'));
        await t.pumpAndSettle();
        expect(downloads.requests.single.single.chapterId, 'c4');
      },
    );

    testWidgets('cancel selection and keep quick download and normal reading', (
      t,
    ) async {
      final downloads = _Downloads();
      await openSource(t, downloads: downloads);
      await t.tap(find.byTooltip('Download'));
      await t.pumpAndSettle();
      await t.tap(find.text('Select all'));
      await t.pump();
      expect(find.text('Download 6'), findsOneWidget);
      await t.tap(find.byTooltip('Cancel'));
      await t.pumpAndSettle();
      expect(downloads.requests, isEmpty);
      await t.tap(find.byTooltip('Download chapter').first);
      await t.pumpAndSettle();
      expect(downloads.requests.single.single.chapterId, 'c1');
      await t.tap(find.text('Chapter 2'));
      await t.pumpAndSettle();
      expect(find.byType(AddonPageReader), findsOneWidget);
    });

    testWidgets(
      'batch uses filtered translations and keeps selection after failure',
      (t) async {
        final downloads = _Downloads();
        await openSource(
          t,
          downloads: downloads,
          translations: [
            for (int n = 1; n <= 2; n++)
              for (final lang in ['en', 'ru'])
                {
                  'id': '$lang$n',
                  'name': '$lang $n',
                  'trackerChapter': n,
                  'language': lang,
                  'classification': 'general',
                  'downloadAllowed': true,
                },
          ],
        );
        await t.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('Russian'),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Apply'));
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('Download'));
        await t.pumpAndSettle();
        await t.tap(find.text('Select all'));
        await t.pump();
        downloads.pending = Completer<int>();
        await t.tap(find.text('Download 2'));
        downloads.pending!.completeError(StateError('fixture'));
        await t.pumpAndSettle();
        expect(find.text('Could not queue this download.'), findsOneWidget);
        expect(find.text('Download 2'), findsOneWidget);
        final batch = downloads.requests.single;
        expect(batch.map((e) => e.chapterId), ['ru1', 'ru2']);
        expect(batch.map((e) => e.ordinal), [2, 4]);
        expect(batch.map((e) => e.chapterTitle), [
          'ru 1 — Russian',
          'ru 2 — Russian',
        ]);
        expect(batch.map((e) => e.trackerChapter), [null, null]);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.byType(ReaderTranslationButton), findsOneWidget);
        expect(find.text('ru 1'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'Find Sources resumes a downloaded chapter and saves the new page back',
    (t) async {
      final copy = DownloadedEpisode.fromJson({
        'id': 'file-3',
        'mediaId': item.id,
        'media': item.toJson(),
        'kind': 'manga',
        'addonId': 'network:book',
        'episodeData': {
          'networkTitle': 'one',
          'networkType': 'manga',
          'networkChapter': 'c3',
        },
        'status': 'completed',
      });
      await openSource(t, offlineChapter: copy);
      await t.tap(find.text('Continue Ch. 3'));
      await t.pumpAndSettle();
      final reader = t.widget<AddonPageReader>(find.byType(AddonPageReader));
      expect(reader.title, 'Chapter 3');
      expect(reader.initialPage, 3);
      expect(reader.source!.offline, isFalse);
      expect(reader.source!.book, copy.edition!.book);
      await reader.onPage(1);
      final local = await OfflineReading.load([copy], null);
      expect(local.resume, copy.id);
      expect(local.pages[copy.id], 1);
      await t.pageBack();
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'mobile manga stays fullscreen across chapters and exits in one step',
    (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final modes = <bool>[];
      final messenger = t.binding.defaultBinaryMessenger;
      final android = defaultTargetPlatform == TargetPlatform.android;
      final channel = android
          ? const MethodChannel('mirushin/reader')
          : SystemChannels.platform;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setImmersive') {
          modes.add(call.arguments as bool);
          return true;
        }
        if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
          modes.add(call.arguments == SystemUiMode.immersiveSticky.toString());
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await openSource(t);
      t.view.physicalSize = const Size(440, 956);
      await t.pumpAndSettle();
      await t.tap(find.text('Continue Ch. 2'));
      await t.pumpAndSettle();
      expect(find.byType(AddonPageReader), findsOneWidget);
      expect(find.byIcon(Icons.fullscreen_rounded), findsNothing);
      expect(find.byIcon(Icons.fullscreen_exit_rounded), findsNothing);
      expect(modes, [true]);

      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pumpAndSettle();
      if (android) {
        // Change chapters before Android allows immersive mode again.
        t.view.viewInsets = const FakeViewPadding(bottom: 240);
        await t.pump();
        t.view.resetViewInsets();
        await t.pump();
      }
      await t.tap(find.byTooltip('Next chapter'));
      await t.pumpAndSettle();
      expect(
        t.widget<AddonPageReader>(find.byType(AddonPageReader)).title,
        'Chapter 3',
      );
      expect(find.text('1 / 5'), findsOneWidget);
      await t.flingFrom(const Offset(350, 440), const Offset(-270, 0), 1400);
      await t.pumpAndSettle();
      expect(find.text('2 / 5'), findsOneWidget);
      expect(modes, [true]);

      if (android) {
        await t.pump(const Duration(seconds: 1));
        expect(modes, [true, true]);
        await t.binding.handlePopRoute();
      } else {
        await t.tap(find.byTooltip('Back'));
      }
      await t.pumpAndSettle();
      expect(find.byType(AddonPageReader), findsNothing);
      expect(modes, [true, if (android) true, false]);
    },
    skip: kIsWeb,
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'Discord follows the rendered manga, chapter changes and reader switch',
    (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      FlutterSecureStorage.setMockInitialValues({
        if (defaultTargetPlatform == TargetPlatform.iOS)
          'discord.session.v1': jsonEncode(
            DiscordSession(
              access: 'ios',
              refresh: 'refresh',
              expiresAt: DateTime.now().toUtc().add(const Duration(days: 3)),
            ).toJson(),
          ),
      });
      final calls = <MethodCall>[];
      final messenger = t.binding.defaultBinaryMessenger;
      DiscordMobilePresence.debugSupported = true;
      messenger.setMockMethodCallHandler(DiscordMobilePresence.channel, (
        call,
      ) async {
        calls.add(call);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(DiscordMobilePresence.channel, null);
        DiscordMobilePresence.reset();
      });
      await openSource(t);
      await t.tap(find.text('Continue Ch. 2'));
      await t.pumpAndSettle();
      final scope = ProviderScope.containerOf(
        t.element(find.byType(AddonPageReader)),
        listen: false,
      );
      expect(calls, isEmpty);
      Map activity() => calls.last.arguments['activity'] as Map;
      Future<void> waitForPage(String state) async {
        // The image codec completes outside the test clock. Allow the mobile
        // channel to coalesce page updates once the image is actually shown.
        for (var i = 0; i < 60; i++) {
          if (calls.isNotEmpty &&
              calls.last.method == 'show' &&
              activity()['state'] == state) {
            return;
          }
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await t.pump(const Duration(milliseconds: 100));
        }
        fail('No Discord activity for $state');
      }

      scope.read(settingsProvider.notifier).setDiscordRpcEnabled(true);
      await t.pumpAndSettle();
      await waitForPage('Chapter 2 · Page 1 of 5');
      expect(calls.single.method, 'show');
      expect(
        calls.single.arguments['token'],
        defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : null,
      );
      expect(activity()['details'], 'Paper Moon');
      expect(
        activity()['details_url'],
        'https://mirushin.emp0ry.com/anilist/manga/77',
      );
      expect(activity()['timestamps'].keys, ['start']);

      final start = activity()['timestamps']['start'];
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await t.pumpAndSettle();
      await waitForPage('Chapter 2 · Page 2 of 5');
      expect(activity()['timestamps']['start'], start);
      await t.sendKeyEvent(LogicalKeyboardKey.bracketRight);
      await t.pumpAndSettle();
      await waitForPage('Chapter 3 · Page 1 of 5');

      final nav = Navigator.of(t.element(find.byType(AddonPageReader)));
      unawaited(
        nav.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())),
      );
      await t.pumpAndSettle();
      await t.pump(const Duration(minutes: 2));
      expect(calls.last.method, 'clear');
      nav.pop();
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 5));
      expect(calls.last.method, 'show');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump();
      expect(calls.last.method, 'clear');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump(const Duration(seconds: 5));
      expect(calls.last.method, 'show');
      expect(activity()['state'], 'Chapter 3 · Page 1 of 5');
      await t.sendKeyEvent(LogicalKeyboardKey.keyS);
      await t.pumpAndSettle();
      final toggle = find.text('Discord RPC');
      await t.scrollUntilVisible(
        toggle.hitTestable(),
        200,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.pumpAndSettle();
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(calls.last.method, 'clear');
      expect(scope.read(settingsProvider).discordRpcEnabled, isTrue);
      expect(
        scope.read(playerSettingsProvider).requireValue.discordRpcEnabled,
        isTrue,
      );
      scope.invalidate(playerSettingsProvider);
      await t.pumpAndSettle();
      expect(
        scope.read(playerSettingsProvider).requireValue.readerDiscordRpcEnabled,
        isFalse,
      );
      await t.tap(toggle);
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 5));
      expect(calls.last.method, 'show');
      await t.tap(find.byType(CloseButton));
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      await t.pump(const Duration(minutes: 2));
      expect(calls.last.method, 'clear');
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
    },
    skip: kIsWeb,
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'vertical auto-next keeps scrolling and a fresh pull returns to the previous end',
    (t) async {
      await openSource(
        t,
        translations: [
          for (final n in [2, 3])
            {
              'id': 'c$n',
              'name': 'Chapter $n',
              'number': n == 2 ? 9 : 1,
              'volume': n - 1,
              'classification': 'general',
            },
        ],
      );
      await t.tap(find.text('Chapter 2'));
      await t.pumpAndSettle();
      final reader = find.byType(AddonPageReader);
      String title() => t.widget<AddonPageReader>(reader).title;
      ScrollPosition strip() => t
          .widgetList<SingleChildScrollView>(
            find.descendant(
              of: reader,
              matching: find.byType(SingleChildScrollView),
            ),
          )
          .singleWhere((w) => w.scrollDirection == Axis.vertical)
          .controller!
          .position;
      Future<void> waitFor(String expected) async {
        for (var i = 0; i < 50; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await t.pump(const Duration(milliseconds: 80));
          if (reader.evaluate().isNotEmpty &&
              title() == expected &&
              find.byType(RawImage).evaluate().isNotEmpty) {
            break;
          }
        }
        await t.pumpAndSettle();
        expect(title(), expected);
      }

      await waitFor('Chapter 2');
      await t.sendKeyEvent(LogicalKeyboardKey.keyS);
      await t.pumpAndSettle();
      await t.tap(find.text('Vertical scroll'));
      await t.pumpAndSettle();
      final toggle = find.text('Open next chapter automatically');
      await t.scrollUntilVisible(
        toggle.hitTestable(),
        180,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.pumpAndSettle();
      await t.tap(toggle);
      await t.pumpAndSettle();
      await t.tap(find.byType(CloseButton));
      await t.pumpAndSettle();
      expect(strip().maxScrollExtent, greaterThan(1000));
      const middle = Offset(240, 410);
      // Read down the strip in short strokes before the final flick.
      for (var i = 0; i < 10 && strip().extentAfter > 550; i++) {
        await t.dragFrom(middle, const Offset(0, -320));
        await t.pumpAndSettle();
      }
      expect(strip().extentAfter, inInclusiveRange(1, 550));
      await t.flingFrom(middle, const Offset(0, -310), 5600);
      await waitFor('Chapter 3');
      expect(strip().pixels, 0);
      await t.dragFrom(middle, const Offset(0, -175));
      await t.pumpAndSettle();
      expect(strip().pixels, greaterThan(90));
      await t.flingFrom(middle, const Offset(0, 230), 1800);
      await t.pumpAndSettle();
      expect(strip().pixels, 0);
      expect(title(), 'Chapter 3');
      await t.dragFrom(middle, const Offset(0, 170));
      await waitFor('Chapter 2');
      expect(strip().maxScrollExtent, greaterThan(1000));
      expect(strip().pixels, closeTo(strip().maxScrollExtent, 1));
      await t.pump(const Duration(seconds: 2));
      expect(title(), 'Chapter 2');
      await t.sendKeyEvent(LogicalKeyboardKey.bracketRight);
      await waitFor('Chapter 3');
      t.binding.handlePointerEvent(
        const PointerScrollEvent(
          position: middle,
          scrollDelta: Offset(0, -120),
        ),
      );
      await waitFor('Chapter 2');
      expect(strip().pixels, closeTo(strip().maxScrollExtent, 1));
      await t.sendKeyEvent(LogicalKeyboardKey.bracketRight);
      await waitFor('Chapter 3');
      final trackpad = await t.createGesture(kind: PointerDeviceKind.trackpad);
      await trackpad.panZoomStart(middle);
      await trackpad.panZoomUpdate(middle, pan: const Offset(0, 30));
      await trackpad.panZoomUpdate(middle, pan: const Offset(0, 160));
      await trackpad.panZoomEnd();
      await waitFor('Chapter 2');
      expect(strip().pixels, closeTo(strip().maxScrollExtent, 1));
      await t.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets('Find Sources opens Extended chapters and the reader', (t) async {
    await openSource(t);
    expect(
      find.byTooltip('Download'),
      canDownload ? findsOneWidget : findsNothing,
    );
    expect(find.byType(ReaderTranslationButton), findsNothing);
    expect(find.text(kIsWeb ? 'Chapter read' : 'Read'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
    expect(find.text('Continue reading'), findsNothing);
    expect(t.getCenter(find.text('Continue Ch. 2')).dx, greaterThan(240));
    await t.tap(find.text('Continue Ch. 2'));
    await t.pumpAndSettle();
    expect(find.byType(AddonPageReader), findsOneWidget);
    final linked = t.widget<AddonPageReader>(find.byType(AddonPageReader));
    expect(linked.onFinish, isNotNull);
    expect(linked.autoFinish, isTrue);
    final route = ModalRoute.of(t.element(find.byType(AddonPageReader)));
    t.widget<AddonPageReader>(find.byType(AddonPageReader)).nextChapter!();
    await t.pumpAndSettle();
    expect(
      t.widget<AddonPageReader>(find.byType(AddonPageReader)).title,
      'Chapter 3',
    );
    expect(ModalRoute.of(t.element(find.byType(AddonPageReader))), same(route));
    expect(
      t.widget<AddonPageReader>(find.byType(AddonPageReader)).onFinish,
      isNull,
    );
    // Chapter 4 is missing. Do not offer a jump to 5 as the next chapter.
    final third = t.widget<AddonPageReader>(find.byType(AddonPageReader));
    expect(third.nextChapter, isNull);
    expect(third.previousChapter, isNotNull);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Chapter 2'), findsOneWidget);
  });

  testWidgets(
    'Extended translations preserve chapter identity and blocked boundaries',
    (t) async {
      AddonJson row(
        int n,
        String language, {
        String? team,
        bool blocked = false,
      }) => {
        'id': 'c$n$language',
        'name': '$language $n',
        'number': n,
        'trackerChapter': n,
        'language': language,
        'translation': ?team,
        'classification': blocked ? 'prohibited' : 'general',
      };
      await openSource(
        t,
        translations: [
          row(1, 'ru', team: 'Alpha'),
          row(1, 'en'),
          row(2, 'ru', team: 'Alpha'),
          row(2, 'en'),
          row(3, 'en'),
          row(3, 'fr', blocked: true),
          row(4, 'en'),
        ],
      );
      expect(find.text('4 chapters'), findsOneWidget);
      await t.tap(find.byIcon(Icons.close_rounded));
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      await t.tap(find.byType(ReaderTranslationButton));
      await t.pumpAndSettle();
      expect(find.text('French'), findsNothing);
      await t.tap(find.text('Russian'));
      await t.pumpAndSettle();
      expect(find.text('2 chapters'), findsOneWidget);
      await t.tap(find.text('Apply'));
      await t.pumpAndSettle();
      expect(find.text('en 1'), findsNothing);
      expect(find.text('ru 1'), findsOneWidget);
      await t.tap(find.text('ru 1'));
      await t.pumpAndSettle();
      AddonPageReader reader() =>
          t.widget<AddonPageReader>(find.byType(AddonPageReader));
      expect(reader().title, 'ru 1');
      // Multiple editions of the same tracker number remain ambiguous even
      // when the active filter shows only one of them.
      expect(reader().onFinish, isNull);
      expect(reader().source!.chapters.map((c) => c.title), ['ru 1', 'ru 2']);
      reader().nextChapter!();
      await t.pumpAndSettle();
      expect(reader().title, 'ru 2');
      expect(reader().source!.index, 1);
      expect(reader().previousChapter, isNotNull);
      expect(reader().nextChapter, isNull);
      reader().source!.translations!.select((language: 'en', team: ''));
      await t.pumpAndSettle();
      expect(reader().title, 'en 2');
      expect(reader().source!.index, 1);
      expect(reader().source!.chapters.map((c) => c.title), [
        'en 1',
        'en 2',
        'en 3',
        'en 4',
      ]);
      reader().nextChapter!();
      await t.pumpAndSettle();
      expect(reader().title, 'en 3');
      expect(reader().nextChapter, isNull);
      // No Russian version of this chapter. Return to the filtered chapter
      // picker instead of silently starting another one.
      reader().source!.translations!.select((language: 'ru', team: 'Alpha'));
      await t.pumpAndSettle();
      expect(find.byType(AddonPageReader), findsNothing);
      expect(find.text('ru 2'), findsOneWidget);
      expect(find.text('en 2'), findsNothing);
      expect(
        t
            .widget<ReaderTranslationButton>(
              find.byType(ReaderTranslationButton),
            )
            .current,
        (language: 'ru', team: 'Alpha'),
      );
    },
  );
}
