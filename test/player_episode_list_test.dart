import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/presentation/widgets/player_episode_list.dart';

import 'support/library_test_labels.dart';

Season _season(int number, String title) => Season(
  number: number,
  title: title,
  episodes: <Episode>[
    for (final int episode in const <int>[1, 2])
      Episode(
        id: 's$number-e$episode',
        number: episode,
        title: 'S$number part $episode',
      ),
  ],
);

void main() {
  Future<List<String>> pump(WidgetTester tester, List<Season> seasons) async {
    final List<String> selected = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          LibraryTestLabels(),
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              PlayerEpisodeList(
                seasons: seasons,
                currentId: 's1-e1',
                onSelect: selected.add,
              ),
            ],
          ),
        ),
      ),
    );
    return selected;
  }

  testWidgets('a single season is a plain list that cannot be folded', (
    WidgetTester tester,
  ) async {
    final List<String> selected = await pump(tester, <Season>[
      _season(1, 'Episodes'),
    ]);
    expect(find.byType(ExpansionTile), findsNothing);
    expect(find.text('Episodes'), findsNothing);
    await tester.tap(find.text('S1 part 1'));
    await tester.tap(find.text('S1 part 2'));
    expect(selected, <String>['s1-e2']);
  });

  testWidgets('several seasons fold and open at the current episode', (
    WidgetTester tester,
  ) async {
    await pump(tester, <Season>[
      _season(1, 'Season 1'),
      _season(2, 'Season 2'),
    ]);
    expect(find.byType(ExpansionTile), findsNWidgets(2));
    expect(find.text('S1 part 1'), findsOneWidget);
    expect(find.text('S2 part 1'), findsNothing);
    await tester.tap(find.text('Season 2'));
    await tester.pumpAndSettle();
    expect(find.text('S2 part 1'), findsOneWidget);
  });
}
