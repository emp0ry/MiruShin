import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/core/widgets/media_poster_card.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets(
    'poster places metadata and status on the artwork and leaves the title below',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 180,
                height: 280,
                child: MediaPosterCard(
                  item: _item(),
                  compact: true,
                  statusBadgeLabel: 'Completed',
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('Completed'), findsOneWidget);

      final ClipRRect posterClip = tester.widget<ClipRRect>(
        find.byKey(const ValueKey<String>('media-poster-clip')),
      );
      final Stack posterStack = tester.widget<Stack>(
        find.byKey(const ValueKey<String>('media-poster-stack')),
      );
      final Rect art = tester.getRect(
        find.byKey(const ValueKey<String>('media-poster-clip')),
      );
      expect(
        tester.getTopLeft(find.text('Test Anime')).dy,
        greaterThan(art.bottom),
      );
      expect(
        tester.getRect(find.text('Completed')).bottom,
        lessThan(art.bottom),
      );
      expect(posterClip.clipBehavior, Clip.hardEdge);
      expect(posterStack.clipBehavior, Clip.hardEdge);
      final Rect year = tester.getRect(find.text('2026'));
      final Rect rating = tester.getRect(find.text('8.6'));
      expect(year.bottom, lessThan(art.bottom));
      expect(rating.bottom, lessThan(art.bottom));
      expect(year.left, lessThan(art.center.dx));
      expect(rating.right, greaterThan(art.center.dx));
      expect(year.center.dy, closeTo(rating.center.dy, 1));
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);
    },
  );

  testWidgets('a poster and its continue button are read out as buttons', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final calls = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: SizedBox(
              width: 180,
              height: 280,
              child: MediaPosterCard(
                item: _item(),
                onTap: () => calls.add('open'),
                onContinue: () => calls.add('continue'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('Test Anime')),
      matchesSemantics(
        label: '2026\nTest Anime',
        isButton: true,
        isFocusable: true,
        hasTapAction: true,
        hasFocusAction: true,
      ),
    );
    await tester.tap(find.byTooltip('Continue'));
    await tester.tap(find.text('Test Anime'));
    expect(calls, ['continue', 'open']);
    semantics.dispose();
  });
}

MediaItem _item() {
  return const MediaItem(
    id: 'anilist:1',
    title: 'Test Anime',
    originalTitle: 'Test Anime',
    overview: '',
    type: MediaType.anime,
    year: 2026,
    posterUrl: '',
    backdropUrl: '',
    rating: 8.6,
    genres: <String>[],
    sourceProvider: 'AniList',
    externalIds: <String, String>{'anilist': '1'},
    statusLabel: 'FINISHED',
  );
}
