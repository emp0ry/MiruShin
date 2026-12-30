@TestOn('browser')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/settings/application/update_checker_provider.dart';
import 'package:mirushin/features/settings/presentation/settings_page.dart';
import 'package:mirushin/features/settings/presentation/startup_update_popup.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _English extends LocalizationsDelegate<AppLocalizations> {
  const _English();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture(AppLocalizations(locale, const {}, const {}));

  @override
  bool shouldReload(_English old) => false;
}

void main() {
  test('the web build ignores native releases', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(supportsNativeUpdates, isFalse);
    expect(await container.read(updateCheckerProvider.future), isNull);
  });

  testWidgets('startup and app information never start a release check', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    var checks = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          updateCheckerProvider.overrideWith((ref) async {
            checks++;
            return const UpdateInfo(
              tagName: 'v99.0.0',
              releaseUrl: 'https://example.invalid/download',
              hasUpdate: true,
            );
          }),
        ],
        child: MaterialApp(
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          localizationsDelegates: const [_English()],
          home: const Scaffold(
            body: Stack(children: [SettingsPage(), StartupUpdatePopup()]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(checks, 0);
    await tester.tap(find.text('App information'));
    await tester.pumpAndSettle();
    expect(find.text('App version'), findsOneWidget);
    expect(find.text('Check for updates'), findsNothing);
    expect(find.text('New version available'), findsNothing);
    expect(find.text('Download'), findsNothing);
    expect(checks, 0);
  });
}
