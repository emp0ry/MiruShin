@TestOn('vm')
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/security/app_secure_storage.dart';
import 'package:mirushin/features/home_widgets/widget_bridge.dart';
import 'package:mirushin/features/home_widgets/widget_kind.dart';
import 'package:mirushin/features/home_widgets/widget_settings.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);
  const vaultChannel = MethodChannel('mirushin/mac_credentials');
  const flutterStorage = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  final methods = <String>[];
  var installed = <String>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    methods.clear();
    installed = [];
    messenger.setMockMethodCallHandler(homeWidgetChannel, (call) async {
      methods.add(call.method);
      return switch (call.method) {
        'supported' => true,
        'active' => installed,
        'update' => true,
        _ => throw MissingPluginException(),
      };
    });
    messenger.setMockMethodCallHandler(flutterStorage, (call) async => null);
    messenger.setMockMethodCallHandler(vaultChannel, (call) async {
      if (call.method == 'inspect') {
        return {'vault': false, 'legacy': <String>[], 'build': 'test'};
      }
      throw MissingPluginException();
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(homeWidgetChannel, null);
    messenger.setMockMethodCallHandler(flutterStorage, null);
    messenger.setMockMethodCallHandler(vaultChannel, null);
    AppSecureStorage.resetMacLoginKeychainAccessForTesting();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'macOS preflight is bounded and tolerates old or missing hosts',
    (tester) async {
      messenger.setMockMethodCallHandler(
        homeWidgetChannel,
        (call) async => false,
      );
      await HomeWidgetPlatform.ensureInitialized();
      expect(supportsHomeWidgets, isFalse);
      messenger.setMockMethodCallHandler(
        homeWidgetChannel,
        (call) async => throw MissingPluginException(),
      );
      await HomeWidgetPlatform.ensureInitialized();
      expect(supportsHomeWidgets, isFalse);
      final pending = Completer<Object?>();
      messenger.setMockMethodCallHandler(
        homeWidgetChannel,
        (call) => pending.future,
      );
      final probe = HomeWidgetPlatform.ensureInitialized();
      Timer(const Duration(seconds: 2), () => pending.complete(true));
      await tester.pump(const Duration(seconds: 3));
      await probe;
      await tester.pump();
      expect(supportsHomeWidgets, isFalse);
    },
    variant: macOS,
  );

  testWidgets('a temporary login never reads or overwrites pinned widgets', (
    tester,
  ) async {
    await HomeWidgetPlatform.ensureInitialized();
    expect(supportsHomeWidgets, isTrue);
    final storage = AppSecureStorage.prepareMacCredentials(
      await SharedPreferences.getInstance(),
    );
    await storage.continueTemporarily();
    expect(supportsHomeWidgets, isFalse);
    final container = ProviderContainer();

    expect(await container.read(activeWidgetsProvider.future), isEmpty);
    expect(methods, ['supported']);
    container.dispose();
    await tester.pump();
  }, variant: macOS);

  testWidgets(
    'manual updates are opt-in when WidgetKit cannot list installed kinds',
    (tester) async {
      await HomeWidgetPlatform.ensureInitialized();
      final prefs = await SharedPreferences.getInstance();
      final storage = AppSecureStorage.prepareMacCredentials(prefs);
      await storage.open();
      messenger.setMockMethodCallHandler(homeWidgetChannel, (call) async {
        throw PlatformException(code: 'widgets_unavailable');
      });
      final container = ProviderContainer();
      await container.read(settingsProvider.notifier).ready;
      final sub = container.listen(widgetTargetsProvider, (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            localizationsDelegates: [LibraryTestLabels()],
            home: Scaffold(body: HomeWidgetSettingsPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(container.read(widgetTargetsProvider).hasError, isTrue);
      await tester.tap(find.text('Continue watching'));
      await tester.pumpAndSettle();
      final always = find.text('Always update this widget');
      await tester.ensureVisible(always);
      await tester.pumpAndSettle();
      await tester.tap(always);
      await tester.pumpAndSettle();
      expect(container.read(widgetTargetsProvider).requireValue, {
        HomeKind.watch,
      });
      expect(prefs.getStringList('mac.widgets.manual.v1'), ['watch']);
      expect(container.read(activeWidgetsProvider).hasError, isTrue);
      await tester.tap(always);
      await tester.pumpAndSettle();
      expect(container.read(widgetTargetsProvider).hasError, isTrue);
      expect(prefs.getStringList('mac.widgets.manual.v1'), isEmpty);
      sub.close();
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.pump();
    },
    variant: macOS,
  );

  testWidgets(
    'the reload button can refresh a manual widget during a gallery error',
    (tester) async {
      await HomeWidgetPlatform.ensureInitialized();
      final prefs = await SharedPreferences.getInstance();
      await AppSecureStorage.prepareMacCredentials(prefs).open();
      await prefs.setStringList('mac.widgets.manual.v1', ['feed']);
      await prefs.setString(
        'home_widgets.options.v1',
        '{"feed":{"private":true}}',
      );
      final container = ProviderContainer();
      await container.read(settingsProvider.notifier).ready;
      final writes = <String>[];
      messenger.setMockMethodCallHandler(homeWidgetChannel, (call) async {
        if (call.method == 'active') {
          throw PlatformException(code: 'widgets_unavailable');
        }
        if (call.method != 'update') throw MissingPluginException();
        writes.add(call.arguments['json'] as String);
        return true;
      });
      final refresh = container
          .read(widgetRefreshProvider.notifier)
          .refreshInPlace(russian: false);
      await tester.pump(const Duration(milliseconds: 200));
      expect(await refresh, true);
      expect(writes.single, contains('Hidden for privacy'));
      container.dispose();
      await tester.pump();
    },
    variant: macOS,
  );

  testWidgets(
    'temporary discovery failure does not drop other widgets when manual updates are on',
    (tester) async {
      await HomeWidgetPlatform.ensureInitialized();
      final storage = AppSecureStorage.prepareMacCredentials(
        await SharedPreferences.getInstance(),
      );
      await storage.open();
      final container = ProviderContainer();
      await container.read(settingsProvider.notifier).ready;
      installed = ['feed'];
      final sub = container.listen(widgetTargetsProvider, (_, _) {});
      await tester.pump();
      await container
          .read(macWidgetUpdatesProvider.notifier)
          .setEnabled(HomeKind.library, true);
      await tester.pump();
      expect(sub.read().requireValue, {HomeKind.feed, HomeKind.library});
      messenger.setMockMethodCallHandler(homeWidgetChannel, (call) async {
        throw PlatformException(code: 'widgets_unavailable');
      });
      container.invalidate(activeWidgetsProvider);
      await expectLater(
        container.read(activeWidgetsProvider.future),
        throwsA(isA<PlatformException>()),
      );
      expect(container.read(activeWidgetsProvider).hasError, isTrue);
      expect(sub.read().requireValue, {HomeKind.feed, HomeKind.library});
      messenger.setMockMethodCallHandler(
        homeWidgetChannel,
        (_) async => <String>[],
      );
      container.invalidate(activeWidgetsProvider);
      await container.read(activeWidgetsProvider.future);
      expect(sub.read().requireValue, {HomeKind.library});
      sub.close();
      container.dispose();
      await tester.pump();
    },
    variant: macOS,
  );

  testWidgets(
    'desktop settings find all 20 kinds, refresh and save transparency',
    (tester) async {
      await HomeWidgetPlatform.ensureInitialized();
      final storage = AppSecureStorage.prepareMacCredentials(
        await SharedPreferences.getInstance(),
      );
      await storage.open();
      final container = ProviderContainer();

      await container.read(settingsProvider.notifier).ready;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            localizationsDelegates: [LibraryTestLabels()],
            home: Scaffold(body: HomeWidgetSettingsPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Desktop widgets'), findsOneWidget);
      expect(find.text('On this Mac · 0'), findsOneWidget);
      expect(find.textContaining('SideStore'), findsNothing);
      expect(find.textContaining('Right-click the desktop'), findsOneWidget);
      installed = [
        ...HomeKind.values.map((k) => k.name),
        'future-kind',
        'read',
      ];
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(find.text('On this Mac · 20'), findsOneWidget);
      expect(methods, ['supported', 'active', 'active']);
      installed = ['watch'];
      await tester.tap(find.byIcon(Icons.refresh_rounded));
      await tester.pumpAndSettle();
      expect(find.text('On this Mac · 1'), findsOneWidget);
      await tester.tap(find.text('Continue watching'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Automatic'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Automatic'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Transparent').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('final background opacity'), findsOneWidget);
      expect(
        container
            .read(widgetPrefsProvider)
            .requireValue[HomeKind.watch]
            ?.background,
        WidgetBackground.transparent,
      );
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.pump();
    },
    variant: macOS,
  );
}
