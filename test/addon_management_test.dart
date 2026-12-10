import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/core/widgets/compact_switch.dart';
import 'package:mirushin/features/addons/application/legacy_addon_access.dart';
import 'package:mirushin/features/addons/application/sora_addons_provider.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/data/sora_addon_store.dart';
import 'package:mirushin/features/addons/presentation/addons_page.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'install a configured addon and review Legacy Engine in addon settings',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final Directory support = Directory.systemTemp.createTempSync(
        'addon-ui-test',
      );
      addTearDown(() => support.deleteSync(recursive: true));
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
                        'types': ['movie'],
                        'resources': ['stream'],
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
          soraAddonStoreProvider.overrideWithValue(
            SoraAddonStore(supportDirectoryProvider: () async => support),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(
        () => container.read(soraAddonsProvider.notifier).load(),
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            locale: const Locale('en'),
            localizationsDelegates: const [_TestLocalizations()],
            home: const Scaffold(body: AddonsPage()),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add Addon'));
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
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      expect(find.text('Mock Video Library'), findsOneWidget);
      expect(find.text('Legacy Addons'), findsNothing);
      expect(find.text('Sources'), findsOneWidget);
      await tester.tap(find.byTooltip('Addon settings'));
      await tester.pumpAndSettle();
      final Finder legacy = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(CompactSwitch),
      );
      await tester.ensureVisible(legacy);
      await tester.tap(legacy);
      await tester.pumpAndSettle();
      expect(find.text('Legacy Addon — Security Warning'), findsOneWidget);
      expect(container.read(legacyAddonAccessProvider).value?.enabled, isFalse);
      await tester.tap(
        find.widgetWithText(FilledButton, 'Enable Legacy Engine'),
      );
      await tester.pumpAndSettle();
      expect(container.read(legacyAddonAccessProvider).value?.enabled, isTrue);
      await tester.tap(legacy);
      await tester.pumpAndSettle();
      expect(container.read(legacyAddonAccessProvider).value?.enabled, isFalse);
    },
  );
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
