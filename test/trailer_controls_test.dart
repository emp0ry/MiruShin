import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    String? videoId = 'AbCdEf_1234',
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
                videoId: videoId,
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

  void clipboard(
    WidgetTester tester,
    Future<void> Function(String text) write,
  ) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        await write(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  }

  testWidgets(
    'copies a public URL and confirms below the same player only after success',
    (tester) async {
      final pending = Completer<void>();
      final writes = <String>[];
      clipboard(tester, (text) {
        writes.add(text);
        return pending.future;
      });
      await pump(tester, locale: const Locale('ru'));
      final player = tester.element(find.byKey(frame));
      expect(find.text('Назад'), findsOneWidget);
      await tester.tap(find.byTooltip('Копировать ссылку'));
      await tester.pump();
      expect(writes, ['https://www.youtube.com/watch?v=AbCdEf_1234']);
      expect(find.text('Ссылка скопирована'), findsNothing);
      pending.complete();
      await tester.pumpAndSettle();
      final notice = find.text('Ссылка скопирована');
      expect(notice, findsOneWidget);
      expect(
        tester.getTopLeft(notice).dy,
        greaterThan(tester.getBottomLeft(find.byKey(frame)).dy),
      );
      expect(tester.element(find.byKey(frame)), same(player));
      await tester.pump(const Duration(seconds: 2));
      expect(notice, findsNothing);
      expect(tester.element(find.byKey(frame)), same(player));
    },
  );

  testWidgets(
    'desktop actions stay accessible and denied clipboard writes show an error',
    (tester) async {
      var exits = 0;
      var toggles = 0;
      clipboard(tester, (_) async => throw PlatformException(code: 'denied'));
      await pump(
        tester,
        size: const Size(710, 400),
        fullscreen: () => toggles++,
        onExit: () => exits++,
      );
      await tester.tap(find.byIcon(Icons.fullscreen_rounded));
      expect(toggles, 1);
      await tester.tap(find.text('Copy link'));
      await tester.pumpAndSettle();
      expect(find.text('Could not copy link'), findsOneWidget);
      expect(find.text('Link copied'), findsNothing);
      await tester.tap(find.text('Back'));
      expect(exits, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'compact windows never shrink the active player below 200 pixels',
    (tester) async {
      clipboard(tester, (_) async {});
      await pump(
        tester,
        size: const Size(390, 260),
        locale: const Locale('ja'),
        scale: 1.5,
      );
      final video = tester.element(find.byKey(frame));
      await tester.tap(find.byIcon(Icons.copy_rounded));
      await tester.pumpAndSettle();
      expect(find.text('リンクをコピーしました'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(frame)).height,
        greaterThanOrEqualTo(200),
      );
      expect(tester.element(find.byKey(frame)), same(video));
      await tester.pump(const Duration(seconds: 2));
    },
  );

  testWidgets('invalid IDs cannot reach the clipboard', (tester) async {
    final writes = <String>[];
    clipboard(tester, (text) async => writes.add(text));
    await pump(tester, videoId: 'AbCdEf_1234?origin=private');
    await tester.tap(find.byIcon(Icons.copy_rounded));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(find.text('Link copied'), findsNothing);
  });
}
