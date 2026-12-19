import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/widgets/page_refresh_indicator.dart';

void main() {
  late ScrollController scroll;
  late int refreshes;

  Future<void> showPage(
    WidgetTester tester, {
    double height = 1800,
    Future<void>? pending,
  }) async {
    scroll = ScrollController();
    addTearDown(scroll.dispose);
    refreshes = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageRefreshIndicator(
            onRefresh: () async {
              refreshes++;
              await pending;
            },
            child: SingleChildScrollView(
              controller: scroll,
              physics: const AlwaysScrollableScrollPhysics(
                parent: ClampingScrollPhysics(),
              ),
              child: SizedBox(height: height, width: double.infinity),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> wheel(
    WidgetTester tester,
    int ms,
    double dy, {
    double dx = 0,
  }) async {
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byType(PageRefreshIndicator)),
        timeStamp: Duration(milliseconds: ms),
        scrollDelta: Offset(dx, dy),
      ),
    );
    await tester.pump();
  }

  testWidgets('wheel refreshes a short page once per deliberate pull', (
    tester,
  ) async {
    await showPage(tester, height: 30);
    await wheel(tester, 0, -80);
    await tester.pumpAndSettle();
    expect(refreshes, 0);
    await wheel(tester, 100, -80);
    await tester.pumpAndSettle();
    expect(refreshes, 1);
    await wheel(tester, 200, -200);
    await tester.pumpAndSettle();
    expect(refreshes, 1);
    await wheel(tester, 700, -200);
    await tester.pumpAndSettle();
    expect(refreshes, 2);
  });

  testWidgets('reaching the top and momentum do not refresh a long page', (
    tester,
  ) async {
    await showPage(tester);
    await wheel(tester, 0, 320);
    expect(scroll.offset, 320);
    await wheel(tester, 500, -500);
    expect(scroll.offset, 0);
    await wheel(tester, 550, -220);
    await tester.pumpAndSettle();
    expect(refreshes, 0);
    await wheel(tester, 900, -200);
    await tester.pumpAndSettle();
    expect(refreshes, 1);
  });

  testWidgets(
    'horizontal scrolling and keyboard modifiers do not trigger refresh',
    (tester) async {
      await showPage(tester);
      await wheel(tester, 0, -200, dx: 300);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await wheel(tester, 500, -200);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(refreshes, 0);
    },
  );

  testWidgets('a second gesture does not overlap an active refresh', (
    tester,
  ) async {
    final pending = Completer<void>();
    await showPage(tester, pending: pending.future);
    await wheel(tester, 0, -200);
    await tester.pump(const Duration(milliseconds: 300));
    expect(refreshes, 1);
    await wheel(tester, 500, -200);
    await tester.pump(const Duration(milliseconds: 300));
    pending.complete();
    await tester.pumpAndSettle();
    expect(refreshes, 1);
  });

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.trackpad]) {
    testWidgets('native $kind pull still refreshes', (tester) async {
      await showPage(tester);
      final gesture = await tester.startGesture(
        const Offset(300, 50),
        kind: kind,
      );
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump();
      await gesture.moveBy(const Offset(0, 400));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(refreshes, 1);
    });
  }
}
