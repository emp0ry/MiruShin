import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/platform/tv_platform.dart';
import 'package:mirushin/core/responsive/app_viewport.dart';
import 'package:mirushin/core/responsive/responsive_scaffold.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

const _page = ValueKey('shell-test-page');

Future<void> _pumpShell(
  WidgetTester tester, {
  required TargetPlatform platform,
  bool isTv = false,
  EdgeInsets insets = EdgeInsets.zero,
  ValueChanged<String>? onDestinationSelected,
}) async {
  SharedPreferences.setMockInitialValues({});
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => ResponsiveScaffold(
          currentLocation: AppRoutes.library,
          onDestinationSelected: onDestinationSelected ?? (_) {},
          topOverlay: const SizedBox.shrink(),
          child: const SizedBox.expand(key: _page),
        ),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [isAndroidTvProvider.overrideWithValue(isTv)],
      child: MaterialApp.router(
        routerConfig: router,
        theme: EditorialTheme.fromLegacy(
          AppTheme.dark(),
        ).copyWith(platform: platform),
        localizationsDelegates: const [LibraryTestLabels()],
        builder: (context, child) => MediaQuery(
          data: withBrowserInsets(MediaQuery.of(context), insets),
          child: child!,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final (platform, landscape) in [
    (TargetPlatform.iOS, const Size(956, 440)),
    (TargetPlatform.android, const Size(800, 320)),
  ]) {
    testWidgets('$platform keeps navigation at the bottom after rotation', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 3;
      void setScreen(Size logical) {
        tester.view.display.size = logical * 3;
        tester.view.physicalSize = logical * 3;
      }

      setScreen(landscape.flipped);
      addTearDown(tester.view.reset);
      addTearDown(tester.view.display.reset);
      const insets = EdgeInsets.fromLTRB(60, 0, 60, 21);
      final selections = <String>[];
      await _pumpShell(
        tester,
        platform: platform,
        insets: insets,
        onDestinationSelected: selections.add,
      );
      final bar = find.byType(NavigationBar);
      expect(bar, findsOneWidget);

      setScreen(landscape);
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsNothing);
      expect(tester.widget<NavigationBar>(bar).selectedIndex, 2);
      expect(tester.getBottomLeft(bar).dy, landscape.height);
      expect(
        tester.getBottomLeft(find.byKey(_page)).dy,
        tester.getTopLeft(bar).dy,
      );

      for (final destination in find.byType(NavigationDestination).evaluate()) {
        final rect = tester.getRect(
          find.byElementPredicate((e) => e == destination),
        );
        expect(rect.left, greaterThanOrEqualTo(insets.left));
        expect(rect.right, lessThanOrEqualTo(landscape.width - insets.right));
        expect(
          rect.bottom,
          lessThanOrEqualTo(landscape.height - insets.bottom),
        );
      }

      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();
      final settings = find.widgetWithText(ListTile, 'Settings');
      await tester.ensureVisible(settings);
      await tester.pumpAndSettle();
      expect(
        tester.getBottomLeft(settings).dy,
        lessThanOrEqualTo(landscape.height - insets.bottom),
      );
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(selections, [AppRoutes.settings]);
      expect(tester.takeException(), isNull);
    }, skip: kIsWeb);
  }

  for (final (platform, isTv, display, window) in [
    (TargetPlatform.iOS, false, const Size(1180, 820), const Size(956, 440)),
    (
      TargetPlatform.android,
      false,
      const Size(1180, 820),
      const Size(956, 440),
    ),
    (TargetPlatform.macOS, false, const Size(956, 440), const Size(956, 440)),
    (TargetPlatform.android, true, const Size(956, 440), const Size(956, 440)),
  ]) {
    testWidgets(
      '$platform side navigation remains for non-phone displays (TV=$isTv)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.display.size = display;
        tester.view.physicalSize = window;
        addTearDown(tester.view.reset);
        addTearDown(tester.view.display.reset);
        await _pumpShell(tester, platform: platform, isTv: isTv);
        expect(find.byType(NavigationBar), findsNothing);
        expect(
          find.byType(NavigationRail),
          isTv ? findsNothing : findsOneWidget,
        );
        expect(
          tester.getTopLeft(find.byKey(_page)).dx,
          isTv ? greaterThan(200) : 76,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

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
