import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/widgets/compact_switch.dart';
import 'package:mirushin/features/addons/application/legacy_addon_access.dart';
import 'package:mirushin/features/addons/application/legacy_js_addons_provider.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/data/legacy_js_addon_store.dart';
import 'package:mirushin/features/addons/presentation/addons_page.dart';
import 'package:mirushin/features/addons/presentation/legacy_warning.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final (family, resources) in [
      ('MaterialIcons', ['fonts/MaterialIcons-Regular.otf']),
      (
        'M PLUS Rounded 1c',
        [
          'assets/fonts/RoundedRegular.ttf',
          'assets/fonts/RoundedMedium.ttf',
          'assets/fonts/RoundedBold.ttf',
        ],
      ),
      ('Noto Sans', ['assets/fonts/NotoSans.ttf']),
      ('Noto Sans JP', ['assets/fonts/HanJP.otf']),
    ]) {
      final loader = FontLoader(family);
      for (final resource in resources) {
        loader.addFont(rootBundle.load(resource));
      }
      await loader.load();
    }
  });

  for (final (language, title, phrase, done) in [
    ('ru', 'Безопасность аддонов Legacy JS', 'сетевые запросы', 'Готово'),
    ('ja', 'Legacy JS のセキュリティ警告', '外部との通信', '完了'),
  ]) {
    testWidgets('Legacy JS warning uses the $language translation', (
      tester,
    ) async {
      final locale = Locale(language);
      final labels = await tester.runAsync(() => AppLocalizations.load(locale));
      expect(labels!.t('Done'), done);
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: const Scaffold(),
        ),
      );
      await tester.pumpAndSettle();
      final result = confirmLegacyAddon(
        tester.element(find.byType(Scaffold)),
        action: 'Enable Legacy Engine',
      );
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(find.textContaining(phrase), findsOneWidget);
      expect(find.text(labels.t('Enable Legacy Engine')), findsOneWidget);
      await tester.tap(find.text(labels.t('Cancel')));
      await tester.pumpAndSettle();
      expect(await result, isFalse);
    });
  }

  testWidgets('install a configured addon and review Legacy Engine in addon settings', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final Directory support = Directory.systemTemp.createTempSync(
      'addon-ui-test',
    );
    addTearDown(() => support.deleteSync(recursive: true));
    final key = GlobalKey();
    final List<Uri> requests = [];
    final AddonProtocol protocol = AddonProtocol(
      AddonTransport(
        fetch:
            (
              uri, {
              required allowLocal,
              required cancellation,
              required maxBytes,
              required accept,
            }) async {
              requests.add(uri);
              if (!uri.path.endsWith('/manifest.json')) {
                throw const AddonException(
                  'No extended resources.',
                  status: 400,
                );
              }
              return AddonPayload(
                Uint8List.fromList(
                  utf8.encode(
                    jsonEncode({
                      'id': 'org.example.widget',
                      'name': 'Mock Video Library',
                      'version': '1.0.0',
                      'description':
                          'A collection of independent films and documentaries with original soundtracks and subtitles.',
                      'types': ['movie', 'series', 'anime'],
                      'resources': ['stream', 'meta', 'subtitles'],
                      'catalogs': [],
                    }),
                  ),
                ),
              );
            },
      ),
    );
    final ProviderContainer container = ProviderContainer(
      overrides: [
        addonProtocolProvider.overrideWithValue(protocol),
        legacyJsAddonStoreProvider.overrideWithValue(
          LegacyJsAddonStore(supportDirectoryProvider: () async => support),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.runAsync(
      () => container.read(legacyJsAddonsProvider.notifier).load(),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: EditorialTheme.fromLegacy(AppTheme.light()),
          locale: const Locale('en'),
          localizationsDelegates: const [_TestLocalizations()],
          home: RepaintBoundary(
            key: key,
            child: const Scaffold(body: AddonsPage()),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.text('No addons installed'), findsOneWidget);
    expect(find.text('Search addons'), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    for (final (label, enabled) in [
      ('Sources', true),
      ('Update All', false),
      ('Import', true),
      ('Export', false),
      ('Addon settings', true),
    ]) {
      expect(
        tester
            .widget<PopupMenuItem<VoidCallback>>(
              find.widgetWithText(PopupMenuItem<VoidCallback>, label),
            )
            .enabled,
        enabled,
        reason: label,
      );
    }
    await tester.tapAt(const Offset(5, 800));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('add-addon')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Manifest URL or addon ID'),
      'stremio://video.example/language=russian%7Cprofile=a%2Fb/manifest.json?profile=av1',
    );
    expect(find.text('Local Network Access'), findsNothing);
    expect(requests, isEmpty);
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();
    expect(requests.map((uri) => uri.toString()), [
      'https://video.example/language=russian%7Cprofile=a%2Fb/manifest.json?profile=av1',
      'https://video.example/language=russian%7Cprofile=a%2Fb/mirushin/v1/capabilities.json?profile=av1',
    ]);
    expect(container.read(universalAddonsProvider).value, isEmpty);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Add'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Mock Video Library'), findsOneWidget);
    expect(find.text('Legacy Addons'), findsNothing);
    expect(find.byType(ChoiceChip), findsWidgets);
    const destination = String.fromEnvironment('ADDON_SCREENSHOTS');
    if (destination.isNotEmpty) {
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      for (final size in [const Size(390, 844), const Size(950, 680)]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1.25);
          try {
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            await File(
              '$destination/addons-${size.width.toInt()}.png',
            ).writeAsBytes(bytes.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpAndSettle();
    }
    expect(find.textContaining('Video streaming'), findsNothing);
    await tester.tap(find.text('Mock Video Library'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Video streaming'), findsOneWidget);
    expect(find.textContaining('A collection'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Search addons'),
      'missing',
    );
    await tester.pumpAndSettle();
    expect(find.text('No matching addons'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear search and filters'));
    await tester.pumpAndSettle();
    expect(find.text('Mock Video Library'), findsOneWidget);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Addon settings'));
    await tester.pumpAndSettle();
    final Finder legacy = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(CompactSwitch),
    );
    await tester.ensureVisible(legacy);
    await tester.tap(legacy);
    await tester.pumpAndSettle();
    expect(find.text('Legacy JS security warning'), findsOneWidget);
    expect(container.read(legacyAddonAccessProvider).value?.enabled, isFalse);
    await tester.tap(find.widgetWithText(FilledButton, 'Enable Legacy Engine'));
    await tester.pumpAndSettle();
    expect(container.read(legacyAddonAccessProvider).value?.enabled, isTrue);
    await tester.tap(legacy);
    await tester.pumpAndSettle();
    expect(container.read(legacyAddonAccessProvider).value?.enabled, isFalse);
  });
}

class _TestLocalizations extends LocalizationsDelegate<AppLocalizations> {
  const _TestLocalizations();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture(AppLocalizations(locale, const {}, const {}));

  @override
  bool shouldReload(_TestLocalizations old) => false;
}
