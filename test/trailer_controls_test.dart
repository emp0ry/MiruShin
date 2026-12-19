import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/features/player/presentation/widgets/trailer_controls.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await AppLocalizations.load(const Locale('ru'));
    await AppLocalizations.load(const Locale('ja'));
  });

  const frame = ValueKey('video');
  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(375, 580),
    Locale locale = const Locale('en'),
    VoidCallback? fullscreen,
    VoidCallback? onExit,
    double scale = 1,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: SizedBox.fromSize(
              size: size,
              child: TrailerViewport(
                onExit: onExit ?? () {},
                onToggleFullscreen: fullscreen,
                child: const ColoredBox(key: frame, color: Colors.blue),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('compact toolbar keeps only Back above the trailer', (
    tester,
  ) async {
    var exits = 0;
    await pump(tester, locale: const Locale('ru'), onExit: () => exits++);
    final back = find.text('Назад');
    expect(find.byIcon(Icons.copy_rounded), findsNothing);
    expect(find.byTooltip('Копировать ссылку'), findsNothing);
    expect(
      tester.getBottomLeft(back).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byKey(frame)).dy),
    );
    await tester.tap(back);
    expect(exits, 1);
  });

  testWidgets('desktop keeps Back and fullscreen without a copy action', (
    tester,
  ) async {
    var exits = 0;
    var toggles = 0;
    await pump(
      tester,
      size: const Size(710, 400),
      fullscreen: () => toggles++,
      onExit: () => exits++,
    );
    expect(find.text('Copy link'), findsNothing);
    expect(find.byIcon(Icons.copy_rounded), findsNothing);
    await tester.tap(find.byIcon(Icons.fullscreen_rounded));
    expect(toggles, 1);
    await tester.tap(find.text('Back'));
    expect(exits, 1);
  });

  testWidgets('compact windows keep at least 200 pixels for the player', (
    tester,
  ) async {
    await pump(
      tester,
      size: const Size(390, 260),
      locale: const Locale('ja'),
      scale: 1.5,
    );
    expect(tester.getSize(find.byKey(frame)).height, greaterThanOrEqualTo(200));
    expect(tester.takeException(), isNull);
  });
}
