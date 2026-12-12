import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/features/mirushin_id/application/mirushin_id_controller.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';
import 'package:mirushin/features/mirushin_id/presentation/mirushin_id_section.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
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

  test('only publishable API keys configure an account connection', () {
    expect(
      const MirushinIdConfig(
        url: 'https://account.example.test',
        publishableKey: 'sb_publishable_fixture',
      ).isConfigured,
      isTrue,
    );
    expect(
      const MirushinIdConfig(
        url: 'https://account.example.test',
        publishableKey: 'fixture_private_key',
      ).isConfigured,
      isFalse,
    );
    expect(
      const MirushinIdConfig(
        url: 'http://account.example.test',
        publishableKey: 'sb_publishable_fixture',
      ).isConfigured,
      isFalse,
    );
  });

  test('hosted account profiles require public HTTPS and a challenge', () {
    const url = 'https://accounts.fixture.example.com';
    const challenge = 'https://challenge.fixture.example.com/account.html';
    bool accepts(String environment, String endpoint, String captchaPage) =>
        MirushinIdConfig(
          url: endpoint,
          publishableKey: 'sb_publishable_fixture',
          environment: environment,
          captchaPage: captchaPage,
        ).isConfigured;

    expect(accepts('production', url, challenge), isTrue);
    expect(accepts('staging', url, challenge), isTrue);
    expect(accepts('qa', url, challenge), isFalse);
    expect(accepts('production', url, ''), isFalse);
    expect(
      accepts('production', 'https://127.0.0.1:54321', challenge),
      isFalse,
    );
    expect(
      accepts('staging', 'https://accounts.example.test', challenge),
      isFalse,
    );
    expect(accepts('production', url, '$challenge?overlay=1'), isFalse);
    expect(
      accepts(
        'production',
        url,
        'https://user@fixture.example.com/account.html',
      ),
      isFalse,
    );
    expect(accepts('production', url, 'https://fixture.example.com'), isFalse);
    expect(accepts('development', 'http://127.0.0.1:54321', ''), isTrue);
    expect(
      accepts('development', 'http://accounts.fixture.example.com', ''),
      isFalse,
    );
  });

  test(
    'Google callback parses a single code from the exact callback route',
    () {
      expect(
        MirushinIdClient.codeFromCallback(
          Uri.parse('mirushin://id-auth/callback?code=fixture-code'),
        ),
        'fixture-code',
      );
      expect(
        MirushinIdClient.codeFromCallback(
          Uri.parse('mirushin://watch-party/callback?code=fixture-code'),
        ),
        isNull,
      );
      expect(
        MirushinIdClient.codeFromCallback(
          Uri.parse(
            'mirushin://id-auth/callback?code=fixture-code&code=abcdefghi',
          ),
        ),
        isNull,
      );
    },
  );

  test(
    'portable settings omit defaults and delta preserves independent fields',
    () {
      expect(portableSettings(const SettingsState()), isEmpty);
      final previous = portableSettings(
        const SettingsState(themeMode: AppThemeMode.dark, compactCards: true),
      );
      final current = portableSettings(
        const SettingsState(themeMode: AppThemeMode.dark, compactMode: true),
      );
      expect(preferenceDelta(previous, current), {
        'cards': null,
        'compact': true,
      });
    },
  );

  test('content safety honors restrictions across addon editions', () {
    const full = ContentSafetyPolicy(adultEligible: true);
    const store = ContentSafetyPolicy(storeEdition: true);
    expect(full.allowsAddonClaim(ContentRating.mature), isTrue);
    expect(full.allowsAddonClaim(ContentRating.explicit), isFalse);
    expect(store.allowsAddonClaim(ContentRating.teen), isTrue);
    expect(store.allowsAddonClaim(ContentRating.unknown), isFalse);
    expect(store.allowsAniListAdultPreference, isFalse);
  });

  for (final variant in [
    (name: 'light', width: 900.0, locale: const Locale('en')),
    (name: 'dark', width: 900.0, locale: const Locale('en')),
    (name: 'oled', width: 440.0, locale: const Locale('ru')),
    (name: 'custom-accent', width: 440.0, locale: const Locale('ja')),
  ]) {
    testWidgets('guest account form renders in ${variant.name}', (
      tester,
    ) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(Size(variant.width, 525));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final key = GlobalKey();
      final accent = variant.name == 'custom-accent'
          ? const Color(0xff128c78)
          : const Color(0xff9057b6);
      final theme = switch (variant.name) {
        'oled' => AppTheme.oled(accent: accent, locale: variant.locale),
        'dark' || 'custom-accent' => AppTheme.dark(
          accent: accent,
          locale: variant.locale,
        ),
        _ => AppTheme.light(accent: accent, locale: variant.locale),
      };
      final strings = await tester.runAsync(
        () => AppLocalizations.load(variant.locale),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mirushinIdConfigProvider.overrideWithValue(
              const MirushinIdConfig(
                url: 'https://fixture.example.test',
                publishableKey: 'sb_publishable_fixture',
              ),
            ),
          ],
          child: MaterialApp(
            theme: EditorialTheme.fromLegacy(theme),
            locale: variant.locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: RepaintBoundary(
              key: key,
              child: const Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 680,
                    child: SingleChildScrollView(
                      padding: EdgeInsets.all(20),
                      child: MirushinIdSection(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('MiruShin ID'), findsOneWidget);
      expect(find.text(strings!.t('Sign in')), findsOneWidget);
      expect(find.text(strings.t('Create account')), findsOneWidget);
      expect(find.bySemanticsIdentifier('mirushin-id-email'), findsOneWidget);
      expect(
        find.bySemanticsIdentifier('mirushin-id-password'),
        findsOneWidget,
      );
      expect(
        find.bySemanticsIdentifier('mirushin-id-submit-signIn'),
        findsOneWidget,
      );

      const destination = String.fromEnvironment('MIRUSHIN_ID_SCREENSHOTS');
      if (destination.isNotEmpty) {
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1.25);
          try {
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            await File(
              '$destination/mirushin-id-${variant.name}.png',
            ).writeAsBytes(bytes.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }

      await tester.tap(find.text(strings.t('Create account')));
      await tester.pumpAndSettle();
      expect(find.text(strings.t('Back to sign in')), findsOneWidget);
      await tester.tap(find.text(strings.t('Back to sign in')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.t('Forgot password?')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.t('I have a recovery code')));
      await tester.pumpAndSettle();
      expect(find.text(strings.t('Email code')), findsOneWidget);
      expect(find.text(strings.t('Verify recovery code')), findsOneWidget);
      expect(find.bySemanticsIdentifier('mirushin-id-code'), findsOneWidget);
      expect(
        find.bySemanticsIdentifier('mirushin-id-submit-recoveryCode'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
