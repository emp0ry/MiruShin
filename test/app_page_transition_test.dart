import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart' show CupertinoPageTransition;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/navigation/app_page_transition.dart';

const _background = Color(0xffeeece6);
const _sidebar = Color(0xff183348);
const _outgoing = Color(0xffaa0000);
const _incoming = Color(0xff004abc);
const _incomingKey = ValueKey('incoming-content');

void main() {
  testWidgets('the incoming surface covers the outgoing page from frame one', (
    tester,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    final capture = GlobalKey();
    await tester.pumpWidget(_navigation(nav: nav, capture: capture));

    nav.currentState!.push<void>(appPageRoute<void>((_) => _nextPage));
    await tester.pump();
    final firstX = tester.getTopLeft(find.byKey(_incomingKey)).dx;
    await _expectPixels(tester, capture, background: _background);

    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.getTopLeft(find.byKey(_incomingKey)).dx, lessThan(firstX));
    await _expectPixels(tester, capture, background: _background);

    // A second push during the first animation must obscure both older pages.
    nav.currentState!.push<void>(appPageRoute<void>((_) => _nextPage));
    await tester.pump();
    await _expectPixels(tester, capture, background: _background);
    nav.currentState!.pop();
    await tester.pump();
    await _expectPixels(tester, capture, background: _background);
    await tester.pumpAndSettle();
    expect(find.byKey(_incomingKey), findsOneWidget);

    nav.currentState!.pop();
    await tester.pumpAndSettle();
    await _expectPixels(tester, capture, background: _outgoing);
  });

  testWidgets('destinations and immersive routes are immediately opaque', (
    tester,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    final capture = GlobalKey();
    await tester.pumpWidget(_navigation(nav: nav, capture: capture));

    for (final (motion, color) in [
      (AppPageMotion.destination, _background),
      (AppPageMotion.immersive, Colors.black),
    ]) {
      final route = const SizedBox.shrink();
      nav.currentState!.push<void>(
        AppPage<void>(
          motion: motion,
          child: route,
        ).createRoute(nav.currentContext!),
      );
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
      await _expectPixels(tester, capture, background: color);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('reduce motion keeps the screen and its position stable', (
    tester,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    final capture = GlobalKey();
    await tester.pumpWidget(
      _navigation(
        nav: nav,
        capture: capture,
        platform: TargetPlatform.iOS,
        reduceMotion: true,
      ),
    );

    nav.currentState!.push<void>(appPageRoute<void>((_) => _nextPage));
    await tester.pump();
    final position = tester.getTopLeft(find.byKey(_incomingKey));
    expect(tester.hasRunningAnimations, isFalse);
    expect(
      find.descendant(
        of: find.byKey(nav),
        matching: find.byType(CupertinoPageTransition),
      ),
      findsNothing,
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.getTopLeft(find.byKey(_incomingKey)), position);
    await _expectPixels(tester, capture, background: _background);
  });

  testWidgets('iOS edge swipes can cancel or complete an interactive pop', (
    tester,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      _navigation(
        nav: nav,
        capture: GlobalKey(),
        platform: TargetPlatform.iOS,
        sidebar: false,
      ),
    );
    final route = appPageRoute<void>((_) => _nextPage) as PageRoute<void>;
    nav.currentState!.push<void>(route);
    await tester.pumpAndSettle();
    expect(route.popGestureEnabled, isTrue);

    final start = tester.getTopLeft(find.byKey(_incomingKey));
    final cancel = await tester.startGesture(const Offset(3, 190));
    await cancel.moveBy(const Offset(28, 0));
    await cancel.moveBy(const Offset(85, 0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(route.popGestureInProgress, isTrue);
    expect(
      tester.getTopLeft(find.byKey(_incomingKey)).dx,
      greaterThan(start.dx),
    );
    await cancel.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(_incomingKey)), start);

    final complete = await tester.startGesture(const Offset(3, 190));
    await complete.moveBy(const Offset(28, 0));
    await complete.moveBy(const Offset(465, 0));
    await tester.pump(const Duration(milliseconds: 200));
    await complete.up();
    await tester.pumpAndSettle();
    expect(nav.currentState!.canPop(), isFalse);
    expect(find.byKey(_incomingKey), findsNothing);
  });
}

const _nextPage = Center(
  child: SizedBox(
    key: _incomingKey,
    width: 70,
    height: 50,
    child: ColoredBox(color: _incoming),
  ),
);

Widget _navigation({
  required GlobalKey<NavigatorState> nav,
  required GlobalKey capture,
  TargetPlatform platform = TargetPlatform.linux,
  bool reduceMotion = false,
  bool sidebar = true,
}) => MaterialApp(
  theme: ThemeData(platform: platform, scaffoldBackgroundColor: _background),
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
      child: RepaintBoundary(
        key: capture,
        child: Row(
          children: [
            if (sidebar)
              const SizedBox(
                width: 120,
                height: double.infinity,
                child: ColoredBox(color: _sidebar),
              ),
            Expanded(
              child: Navigator(
                key: nav,
                pages: const [
                  AppPage<void>(
                    key: ValueKey('initial-page'),
                    motion: AppPageMotion.destination,
                    child: ColoredBox(
                      color: _outgoing,
                      child: SizedBox.expand(),
                    ),
                  ),
                ],
                onDidRemovePage: (_) {},
              ),
            ),
          ],
        ),
      ),
    ),
  ),
);

Future<void> _expectPixels(
  WidgetTester tester,
  GlobalKey capture, {
  required Color background,
}) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(capture),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    int pixel(int x, int y) => bytes.getUint32((y * image.width + x) * 4);
    int rgba(Color color) => ((color.toARGB32() << 8) & 0xffffffff) | 0xff;
    expect(pixel(10, 200), rgba(_sidebar));
    expect(pixel(135, 210), rgba(background));
    image.dispose();
  });
}
