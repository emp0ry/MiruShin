import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/features/tracking/domain/tracking_sync_models.dart';
import 'package:mirushin/features/tracking/presentation/anilist_entry_editor.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';

void main() {
  setUpAll(() => AppLocalizations.load(const Locale('en')));

  MediaItem title(
    String id,
    MediaType type, [
    Map<String, String> externalIds = const {},
  ]) => MediaItem(
    id: id,
    title: 'One Piece',
    originalTitle: 'One Piece',
    overview: '',
    type: type,
    year: 1997,
    posterUrl: '',
    backdropUrl: '',
    rating: 0,
    genres: const [],
    sourceProvider: 'Test',
    externalIds: externalIds,
    statusLabel: '',
  );

  test('every sign of a manga is enough to treat a title as reading', () {
    expect(title('mal:13', MediaType.manga).isReading, isTrue);
    expect(title('anilist:manga:30013', MediaType.anime).isReading, isTrue);
    expect(title('mal:manga:13', MediaType.anime).isReading, isTrue);
    expect(title('shikimori:manga:13', MediaType.anime).isReading, isTrue);
    expect(
      title('x', MediaType.anime, {'anilist_type': 'MANGA'}).isReading,
      isTrue,
    );
    expect(title('anilist:21', MediaType.anime).isReading, isFalse);
    expect(
      title('mal:21', MediaType.anime, {'anilist_type': 'ANIME'}).isReading,
      isFalse,
    );
  });

  test('a manga ID never resolves to the anime with the same number', () {
    final manga = MediaIdentity.fromExternalIds(const {
      'mal': '13',
    }, mediaId: 'mal:manga:13');
    expect(manga.mediaKind, 'manga');
    expect(
      manga.matches(
        MediaIdentity.fromExternalIds(const {'mal': '13'}, mediaId: 'mal:13'),
      ),
      isFalse,
    );
  });

  for (final (item, shown, hidden) in [
    (
      title('mal:13', MediaType.manga, {'mal': '13'}),
      ['Reading', 'Rereading'],
      ['Watching', 'Rewatching', 'Repeating'],
    ),
    (
      title('anilist:21', MediaType.anime, {'anilist': '21'}),
      ['Watching', 'Rewatching'],
      ['Reading', 'Rereading', 'Repeating'],
    ),
  ]) {
    testWidgets('the ${item.type.name} editor names statuses for its medium', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('en'),
            theme: AppTheme.dark().copyWith(platform: TargetPlatform.macOS),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => FilledButton(
                  onPressed: () => showAniListEntryEditor(
                    context,
                    ref: ref,
                    entry: AniListAnimeListEntry(
                      id: 0,
                      status: AniListListStatus.current,
                      progress: 3,
                      mediaItem: item,
                    ),
                    status: AniListListStatus.current,
                    progress: 3,
                    score: null,
                    notes: '',
                    repeat: 0,
                    scoreFormat: 'POINT_10_DECIMAL',
                  ),
                  child: const Text('Open editor'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open editor'));
      await tester.pumpAndSettle();
      expect(find.text(shown.first), findsOneWidget);

      await tester.tap(find.text(shown.first));
      await tester.pumpAndSettle();
      for (final label in shown) {
        expect(find.text(label), findsWidgets);
      }
      for (final label in hidden) {
        expect(find.text(label), findsNothing);
      }
    });
  }
}
