import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_colors.dart';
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
      expect(
        tester.widget<Icon>(find.byIcon(Icons.star_rounded)).color,
        AppColors.warning,
      );
    },
  );

  testWidgets('the continue button shows only under the mouse', (tester) async {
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
        label: '2026\n8.6\nTest Anime',
        customActions: const [CustomSemanticsAction(label: 'Continue')],
        isButton: true,
        isFocusable: true,
        hasTapAction: true,
        hasFocusAction: true,
      ),
    );
    expect(find.byIcon(Icons.star_rounded), findsOneWidget);
    double opacity() =>
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;

    // Without a mouse the middle of the poster opens the title.
    expect(opacity(), 0);
    await tester.tap(find.text('Watch'), warnIfMissed: false);
    expect(calls, ['open']);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(500, 500));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Test Anime')));
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    await tester.tap(find.text('Watch'));
    await tester.tap(find.text('2026'), warnIfMissed: false);
    expect(calls, ['open', 'continue', 'open']);

    await mouse.moveTo(const Offset(500, 500));
    await tester.pumpAndSettle();
    expect(opacity(), 0);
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
