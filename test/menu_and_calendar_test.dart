import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/navigation/overlay_observer.dart';
import 'package:mirushin/features/calendar/application/calendar_items_provider.dart';
import 'package:mirushin/shared/models/calendar_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  setUp(
    () => SharedPreferences.setMockInitialValues({
      'catalog.mode': 'anilist',
      'settings.appLanguage': 'en',
    }),
  );

  testWidgets('the anime calendar marks aired episodes and has no type '
      'filters, and the menu closes with the page below it', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime.now();
    CalendarItem episode(int number, DateTime date) => CalendarItem(
      id: '$number',
      mediaItem: MediaItem.fromJson({
        'id': 'anilist:$number',
        'type': 'anime',
        'title': 'Fixture $number',
        'sourceProvider': 'AniList',
        'externalIds': {
          'anilist': '$number',
          'anilist_type': 'ANIME',
          'anilist_is_adult': 'false',
        },
      }),
      date: date,
      title: 'Episode $number · Fixture $number',
      description: '',
      type: CalendarItemType.animeAiring,
      isFromLibrary: false,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          calendarItemsProvider.overrideWith(
            (_, range) async => [
              episode(1, now.subtract(const Duration(minutes: 1))),
              episode(2, now.add(const Duration(hours: 2))),
            ],
          ),
        ],
        child: const MiruShinApp(initialRoute: '/calendar'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Episode 1 · Fixture 1', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('Aired'), findsOneWidget);
    expect(find.text('Movies'), findsNothing);
    expect(find.text('Library Only'), findsOneWidget);

    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.text('Switch Catalog Mode'), findsOneWidget);
    // The browser's back button changes the page in the same way.
    GoRouter.of(
      tester.element(find.text('Switch Catalog Mode')),
    ).go('/library');
    // The library keeps a loading animation without a database.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Switch Catalog Mode'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the page knows when a dialog or menu is open', (tester) async {
    final changes = <bool>[];
    void record({required bool open}) => changes.add(open);
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [OverlayObserver(onChanged: record)],
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => const Text('dialog'),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    expect(changes, isEmpty);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(changes, [true]);
    Navigator.of(tester.element(find.text('dialog'))).pop();
    await tester.pumpAndSettle();
    expect(changes, [true, false]);
  });

  test('numbered titles keep the name after the number', () async {
    final l10n = await AppLocalizations.load(const Locale('ru'));
    expect(l10n.numbered('Episode 12 · Frieren'), 'Эпизод 12 · Frieren');
    expect(l10n.numbered('Episode 12 Rising'), 'Episode 12 Rising');
  });
}
