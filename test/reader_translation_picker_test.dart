import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/features/reader/reader_translation_picker.dart';

const first = (language: 'ru', team: 'Alpha');
const second = (language: 'ru', team: 'Beta');
const english = (language: 'en', team: '');
const allRussian = (language: 'ru', team: '*');
const all = (language: '*', team: '*');
const choices = {first: 3, second: 1, english: 5};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final locale in AppLocalizations.supportedLocales) {
      await AppLocalizations.load(locale);
    }
  });

  Future<ReaderTranslation?>? pending;
  Future<void> open(
    WidgetTester t, {
    ReaderTranslation? current,
    Map<ReaderTranslation, int> options = choices,
    String locale = 'en',
    double scale = 1,
  }) async {
    pending = null;
    await t.pumpWidget(
      MaterialApp(
        locale: Locale(locale),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => ReaderTranslationButton(
                current: current,
                onPressed: () => pending = chooseReaderTranslation(
                  context,
                  options: options,
                  current: current,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byType(ReaderTranslationButton));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String label) async {
    final target = find.text(label);
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  testWidgets(
    'language changes teams and count, Apply returns only the selected team',
    (t) async {
      await open(t);
      expect(find.text('9 chapters'), findsOneWidget);
      expect(find.text('Alpha'), findsNothing);
      await tap(t, 'Russian');
      expect(find.text('4 chapters'), findsOneWidget);
      await tap(t, 'Beta');
      expect(find.text('1 chapter'), findsOneWidget);
      await tap(t, 'English');
      expect(find.text('5 chapters'), findsOneWidget);
      expect(find.text('Translation'), findsNothing);
      expect(find.text('Beta'), findsNothing);
      await tap(t, 'Russian');
      await tap(t, 'Alpha');
      await tap(t, 'Apply');
      expect(await pending, first);
    },
  );

  testWidgets(
    'all filters preserve shared chapter totals and close discards edits',
    (t) async {
      await open(
        t,
        current: first,
        options: {...choices, allRussian: 3, all: 5},
      );
      expect(find.text('Russian · Alpha'), findsOneWidget);
      await tap(t, 'All translations');
      expect(find.text('3 chapters'), findsOneWidget);
      await tap(t, 'Apply');
      expect(await pending, allRussian);
      await open(t, current: allRussian);
      await tap(t, 'All languages');
      await tap(t, 'Apply');
      expect(await pending, all);
      await open(t, current: first);
      await tap(t, 'Beta');
      await t.tap(find.byIcon(Icons.close_rounded));
      await t.pumpAndSettle();
      expect(await pending, isNull);
      expect(find.text('Russian · Alpha'), findsOneWidget);
    },
  );

  testWidgets(
    'unnamed teams show only languages with localized regional variants',
    (t) async {
      const brazil = (language: 'pt-BR', team: '');
      const mexico = (language: 'es-MX', team: '');
      await open(
        t,
        locale: 'ru',
        options: const {brazil: 2, mexico: 6, english: 4},
      );
      expect(find.text('Язык и перевод'), findsWidgets);
      expect(find.text('Португальский (Бразилия)'), findsOneWidget);
      await tap(t, 'Испанский (Мексика)');
      expect(find.text('Перевод'), findsNothing);
      expect(find.text('Главы · 6'), findsOneWidget);
      await tap(t, 'Применить');
      expect(await pending, mexico);
      final context = t.element(find.byType(ReaderTranslationButton));
      expect(
        readerTranslationLabel(context, (language: 'und-XX', team: '')),
        'und-XX',
      );
      expect(
        readerTranslationLabel(context, (language: '', team: 'Team')),
        'Team',
      );
    },
  );

  testWidgets('narrow viewport, long teams and Japanese text remain usable', (
    t,
  ) async {
    t.view.physicalSize = const Size(300, 340);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final long = (language: 'ja', team: '長いチーム名' * 30);
    const unnamed = (language: 'ja', team: '');
    await open(
      t,
      locale: 'ja',
      current: long,
      options: {long: 2, unnamed: 1},
      scale: 1.5,
    );
    expect(find.text('日本語'), findsOneWidget);
    expect(t.takeException(), isNull);
    await tap(t, '未指定');
    await tap(t, '適用');
    expect(await pending, unnamed);
    expect(t.takeException(), isNull);
  });

  testWidgets('empty sources dismiss without a modal', (t) async {
    await open(t, options: const {});
    expect(await pending, isNull);
    expect(find.byType(BottomSheet), findsNothing);
  });
}
