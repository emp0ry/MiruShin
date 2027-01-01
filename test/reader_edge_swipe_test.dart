import 'dart:convert';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/downloads/application/downloads_provider.dart';
import 'package:mirushin/features/downloads/data/downloaded_chapter.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/downloads/presentation/offline_title_page.dart';
import 'package:mirushin/features/library/application/episode_progress_provider.dart';
import 'package:mirushin/features/library/application/local_library_provider.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/reader/reader_page.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
import 'package:mirushin/features/reader/reader_resources.dart';
import 'package:mirushin/shared/models/library_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _manga = MediaItem.fromJson({
  'id': 'anilist:123',
  'title': 'Offline manga',
  'type': 'manga',
  'externalIds': {'anilist': '123', 'anilist_type': 'MANGA'},
});

class _Downloads extends DownloadController {
  @override
  List<DownloadedEpisode> build() => [
    for (final ordinal in [1, 2])
      DownloadedEpisode.fromJson({
        'id': 'offline-chapter-$ordinal',
        'mediaId': _manga.id,
        'media': _manga.toJson(),
        'kind': 'manga',
        'addonId': 'network:books',
        'episodeNumber': ordinal,
        'episodeTitle': 'Offline chapter $ordinal',
        'episodeData': {
          'networkType': 'manga',
          'networkTitle': 'moon',
          'networkChapter': 'ch$ordinal',
          'networkVolume': ordinal,
          'networkNumber': ordinal == 1 ? 8 : 1,
        },
        'status': 'completed',
        'totalSegments': 3,
      }),
  ];

  @override
  Future<DownloadedChapter?> chapterForReading(
    DownloadedEpisode episode,
  ) async => _Chapter();
}

class _Chapter extends DownloadedChapter {
  _Chapter() : super('', const [1, 1, 1], true);

  @override
  Future<Uint8List> readPage(int index) async => base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPgqmgHAAGZAQqWcLk1AAAAAElFTkSuQmCC',
  );
}

class _Library extends LocalLibraryController {
  @override
  List<LibraryItem> build() => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));

  testWidgets(
    'left edge turns a page in the offline reader',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.reset);

      const platform = MethodChannel('mirushin/reader');
      final edges = <bool>[];
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(platform, (
        call,
      ) async {
        if (call.method == 'setLeftEdgePaging') {
          edges.add(call.arguments as bool);
        }
        if (call.method == 'setImmersive') return true;
        return null;
      });
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          platform,
          null,
        ),
      );

      await t.pumpWidget(
        ProviderScope(
          overrides: [
            downloadsProvider.overrideWith(_Downloads.new),
            localLibraryProvider.overrideWith(_Library.new),
            readerRepositoryProvider.overrideWithValue(null),
            mediaDetailsProvider.overrideWith((_, _) async => _manga),
            mediaEpisodeProgressProvider.overrideWith(
              (_, _) => Stream.value({}),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: const [AppLocalizations.delegate],
            theme: EditorialTheme.fromLegacy(AppTheme.light()),
            home: Scaffold(body: OfflineTitlePage(mediaId: _manga.id)),
          ),
        ),
      );
      await t.pumpAndSettle();
      // Chapter numbers restart at 1 in the second volume.
      await t.tap(find.text('Chapter 1'));
      await t.pumpAndSettle();

      final reader = find.byType(AddonPageReader);
      final readerContext = t.element(reader);
      final route = ModalRoute.of(readerContext)!;
      expect(
        route.popGestureEnabled,
        defaultTargetPlatform == TargetPlatform.android,
      );
      Iterable<int> shown() => t
          .widgetList<ReaderImage>(find.byType(ReaderImage))
          .map((p) => p.index);
      expect(shown(), [0]);

      // RTL back at the beginning enters the end of the previous volume.
      await t.flingFrom(const Offset(330, 422), const Offset(-270, 0), 1500);
      await t.pumpAndSettle();
      expect(t.widget<AddonPageReader>(reader).title, 'Offline chapter 1');
      expect(shown(), [2]);
      expect(ModalRoute.of(t.element(reader)), same(route));
      // At 440 logical pixels the provisional 720px scan formerly created
      // a fractional horizontal scroll range on entering the next chapter.
      t.view.physicalSize = const Size(440, 956);
      await t.pumpAndSettle();
      final next = find.byKey(const ValueKey('reader-next-chapter'));
      for (var i = 0; i < 50 && next.evaluate().isEmpty; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump(const Duration(milliseconds: 20));
      }
      await t.tap(next);
      await t.pumpAndSettle();
      expect(t.widget<AddonPageReader>(reader).title, 'Offline chapter 2');
      expect(shown(), [0]);

      await t.flingFrom(const Offset(3, 422), const Offset(290, 0), 1800);
      await t.pumpAndSettle();
      expect(reader, findsOneWidget);
      expect(shown(), [1]);

      // A deliberate drag still turns if the finger slows before lifting.
      await t.dragFrom(const Offset(330, 422), const Offset(-180, 0));
      await t.pumpAndSettle();
      expect(shown(), [0]);
      await t.dragFrom(const Offset(45, 422), const Offset(170, 0));
      await t.pumpAndSettle();
      expect(shown(), [1]);

      if (defaultTargetPlatform == TargetPlatform.android) {
        expect(edges, [true]);
        Future<void> gesture(String name) async {
          final message = MethodCall(
            name,
            name == 'startBackGesture'
                ? {
                    'touchOffset': [0.0, 76.0],
                    'progress': 0.0,
                    'swipeEdge': SwipeEdge.left.index,
                  }
                : null,
          );
          await t.binding.defaultBinaryMessenger.handlePlatformMessage(
            SystemChannels.backGesture.name,
            SystemChannels.backGesture.codec.encodeMethodCall(message),
            null,
          );
          await t.pumpAndSettle();
        }

        await gesture('startBackGesture');
        await gesture('cancelBackGesture');
        expect(shown(), [1]);
        await gesture('startBackGesture');
        await gesture('commitBackGesture');
        expect(shown(), [2]);
        expect(reader, findsOneWidget);
        showDialog<void>(
          context: t.element(reader),
          builder: (_) => const AlertDialog(),
        );
        await t.pumpAndSettle();
        expect(edges, [true, false]);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(edges, [true, false, true]);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(edges, [true, false, true, false]);
      } else {
        await t.tap(find.byTooltip('Back'));
        await t.pumpAndSettle();
        expect(edges, isEmpty);
      }
      expect(reader, findsNothing);
      expect(find.byType(OfflineTitlePage), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
    skip: kIsWeb,
  );
}
