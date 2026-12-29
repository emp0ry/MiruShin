import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/responsive/app_viewport.dart';
import 'package:mirushin/core/responsive/responsive_scaffold.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

void main() {
  for (final (layout, width, inset) in [
    ('sidebar', 1390.0, 12.0),
    ('rail', 900.0, 20.0),
    ('phone', 390.0, 34.0),
  ]) {
    testWidgets('$layout keeps its bottom spacing and fills the inset', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 844);
      addTearDown(tester.view.reset);
      final capture = GlobalKey();
      const page = ValueKey('page');
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => RepaintBoundary(
              key: capture,
              child: ResponsiveScaffold(
                currentLocation: '/library',
                onDestinationSelected: (_) {},
                topOverlay: const SizedBox.shrink(),
                child: const SizedBox.expand(key: page),
              ),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      final theme = EditorialTheme.fromLegacy(AppTheme.dark());
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(
            routerConfig: router,
            theme: theme,
            localizationsDelegates: const [LibraryTestLabels()],
            builder: (context, child) => MediaQuery(
              data: withBrowserInsets(
                MediaQuery.of(context),
                EdgeInsets.only(bottom: inset),
              ),
              child: child!,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final barHeight = layout == 'phone'
          ? theme.navigationBarTheme.height!
          : 0;
      expect(
        tester.getBottomLeft(find.byKey(page)).dy,
        844 - inset - barHeight,
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(capture),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final stride = image.width;
        final last = image.height - 1;
        image.dispose();
        int pixel(int x, int y) => bytes.getUint32((y * stride + x) * 4);
        final navigation = pixel(4, last - inset.toInt());
        expect(pixel(4, last), navigation);
        if (layout != 'phone') {
          expect(pixel(stride - 4, last), isNot(navigation));
        }
      });
    });
  }
}
