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

  testWidgets('a very long season opens at the current range only', (
    WidgetTester tester,
  ) async {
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
          body: SingleChildScrollView(
            child: PlayerEpisodeList(
              seasons: <Season>[
                Season(
                  number: 1,
                  title: 'Episodes',
                  episodes: <Episode>[
                    for (int n = 1; n <= 1200; n++)
                      Episode(id: 'e$n', number: n, title: 'Part $n'),
                  ],
                ),
              ],
              currentId: 'e1105',
              onSelect: selected.add,
            ),
          ),
        ),
      ),
    );
    expect(find.byType(ListTile), findsNWidgets(40));
    expect(find.text('1081–1120'), findsOneWidget);
    expect(find.text('Part 1105'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.chevron_right_rounded));
    await tester.pump();
    expect(find.text('1121–1160'), findsOneWidget);
    await tester.tap(find.text('Part 1121'));
    expect(selected, <String>['e1121']);
    await tester.tap(find.text('1121–1160'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('1–40').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('1–40').last);
    await tester.pumpAndSettle();
    expect(find.text('Part 1'), findsOneWidget);
    expect(find.byType(ListTile), findsNWidgets(40));
  });
}
