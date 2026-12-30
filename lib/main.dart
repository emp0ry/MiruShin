import 'dart:async';
import 'dart:ui';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart'
    show
        LicenseEntryWithLineBreaks,
        LicenseRegistry,
        defaultTargetPlatform,
        kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app/app.dart';
import 'app/app_routes.dart';
import 'app/deep_links/mirushin_deep_link_service.dart';
import 'app/mac_credentials_gate.dart';
import 'app/theme/deferred_fonts.dart';
import 'bootstrap/mirushin_fvp_bootstrap.dart';
import 'bootstrap/mirushin_media_kit_bootstrap.dart';
import 'core/cache/artwork_cache_manager.dart';
import 'core/constants/app_constants.dart';
import 'core/content/distribution_profile.dart';
import 'core/diagnostics/app_log.dart';
import 'core/persistence/indexed_preferences_stub.dart'
    if (dart.library.js_interop) 'core/persistence/indexed_preferences_web.dart';
import 'core/persistence/shared_preferences_recovery.dart';
import 'core/platform/private_qa.dart';
import 'core/platform/single_instance_guard.dart';
import 'core/platform/tv_platform.dart';
import 'core/security/app_secure_storage.dart';
import 'core/utils/settings_preferences.dart';
import 'features/home_widgets/widget_background.dart';
import 'features/home_widgets/widget_kind.dart';
import 'features/mirushin_id/data/legacy_js_pairing_stub.dart'
    if (dart.library.js_interop) 'features/mirushin_id/data/legacy_js_pairing_web.dart';
import 'features/notifications/airing_notification_scheduler.dart';
import 'features/notifications/inbox_refresh.dart';
import 'features/player/data/discord_mobile_presence.dart';
import 'features/settings/application/content_safety_preferences.dart';
import 'features/settings/application/settings_state.dart';
import 'features/welcome/application/welcome_prompt.dart';

@pragma('vm:entry-point')
Future<void> refreshHomeWidgets() async {
  WidgetsFlutterBinding.ensureInitialized();
  var saved = false;
  try {
    configurePreferences();
    DistributionProfile.releaseConfiguration.validateTarget(
      web: kIsWeb,
      platform: defaultTargetPlatform.name,
    );
    saved = await refreshSavedWidgets().timeout(const Duration(seconds: 7));
  } on Object {
    // Keep the previous snapshot if storage or the network is unavailable.
  }
  await homeWidgetChannel.invokeMethod<void>('complete', saved);
}

@pragma('vm:entry-point')
Future<void> refreshAniListInbox() async {
  WidgetsFlutterBinding.ensureInitialized();
  var outcome = 'retry';
  try {
    outcome = await refreshSavedInbox().timeout(const Duration(seconds: 20));
  } on Object {
    // Keep the cursor on transport or keychain failures.
  }
  await AiringNotificationScheduler.iosNotifications.invokeMethod<void>(
    'complete',
    outcome,
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final log = AppLog.instance..capturePrints();
  configurePreferences();
  DistributionProfile.releaseConfiguration.validateTarget(
    web: kIsWeb,
    platform: defaultTargetPlatform.name,
  );
  LicenseRegistry.addLicense(() async* {
    for (final (names, file) in const [
      (['M PLUS Rounded 1c', 'Noto Sans', 'JetBrains Mono'], 'Fonts-OFL.txt'),
      (['Rubik'], 'Rubik-OFL.txt'),
      (['Twemoji'], 'Twemoji-CC-BY.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks(
        names,
        await rootBundle.loadString('assets/fonts/licenses/$file'),
      );
    }
    if (DiscordMobilePresence.isSupported) {
      yield LicenseEntryWithLineBreaks(const [
        'Discord Social SDK',
      ], await rootBundle.loadString('assets/licenses/Discord-Social-SDK.txt'));
    }
  });
  // MiruShin intentionally opens one Drift database per AniList workspace.
  // They use separate files and are shared through providers by database name.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  MiruShinDeepLinkService.instance.initialize();
  final bool isPrimaryInstance = await acquireMiruShinSingleInstanceLock();
  if (!isPrimaryInstance) {
    debugPrint('MiruShin is already running; exiting duplicate instance.');
    return;
  }
  await AppConstants.init();
  log.add(
    'MiruShin ${AppConstants.appVersion} started '
    '(${DistributionProfile.current.name}, ${kIsWeb ? 'web' : defaultTargetPlatform.name})',
  );
  unawaited(log.openFile());
  await TvPlatform.ensureInitialized();
  await HomeWidgetPlatform.ensureInitialized();
  final legacyJsReady = initializeLegacyJsPairing();
  final SharedPreferences prefs = await MiruShinPreferences.initialize();
  await legacyJsReady;
  final fonts = kIsWeb
      ? DeferredFonts.instance.start(japanese: _startsInJapanese(prefs))
      : null;
  final String initialRoute = await _loadInitialRoute(prefs);
  final defaultFlutterError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    final String message = details.exceptionAsString();
    if (message.contains('A KeyDownEvent is dispatched') &&
        message.contains('physical key is already pressed')) {
      debugPrint('Suppressed duplicate hardware key-down event from macOS.');
      return;
    }
    if (message.contains('A KeyUpEvent is dispatched') &&
        message.contains('physical key is not pressed')) {
      debugPrint('Suppressed duplicate hardware key-up event from macOS.');
      return;
    }
    log.error(details.exception, details.stack);
    log.muted(
      () => (defaultFlutterError ?? FlutterError.presentError)(details),
    );
  };
  final bool Function(Object, StackTrace)? previousPlatformError =
      PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    if (_isRecoverableEmbeddedBrowserStartupError(error)) {
      debugPrint('Embedded browser startup failed safely: $error');
      return true;
    }
    log.error(error, stack);
    return previousPlatformError?.call(error, stack) ?? false;
  };

  configureMiruShinMediaKit();
  configureMiruShinFvp();
  configureMiruShinArtworkCache();
  if (fonts != null && _startsInJapanese(prefs)) {
    // The Japanese interface is unreadable without its primary face.
    await fonts.timeout(const Duration(seconds: 20), onTimeout: () {});
  }
  final app = ProviderScope(
    overrides: [contentPreferencesStoreProvider.overrideWithValue(prefs)],
    child: MiruShinApp(initialRoute: initialRoute),
  );
  // Do not start account restoration or sync while a login Keychain dialog
  // is pending. All providers see the same, fully opened snapshot.
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
    runApp(
      MacCredentialsGate(
        credentials: AppSecureStorage.prepareMacCredentials(prefs),
        child: app,
      ),
    );
  } else {
    runApp(app);
  }
}

bool _isRecoverableEmbeddedBrowserStartupError(Object error) {
  if (error is! PlatformException) return false;
  final String message = '${error.code} ${error.message ?? ''} $error'
      .toLowerCase();
  return message.contains('cannot create the inappwebview instance') ||
      message.contains('coinitialize has not been called');
}

bool _startsInJapanese(SharedPreferences preferences) {
  final stored = preferences.get(SettingsPreferences.appLanguageKey);
  if (stored is String && stored.isNotEmpty) return stored.startsWith('ja');
  return PlatformDispatcher.instance.locales
          .map((locale) => locale.languageCode)
          .where(const {'en', 'ru', 'ja'}.contains)
          .firstOrNull ==
      'ja';
}

Future<String> _loadInitialRoute(SharedPreferences preferences) async {
  if (!PrivateQa.isolated && await claimWelcome(preferences)) {
    return AppRoutes.welcome;
  }
  final Object? storedRoute = preferences.get(
    SettingsPreferences.startupPageKey,
  );
  if (storedRoute != null && storedRoute is! String) {
    debugPrint(
      'Ignoring invalid startup-page preference of type '
      '${storedRoute.runtimeType}.',
    );
    await preferences.remove(SettingsPreferences.startupPageKey);
  }
  return AppStartupPage.fromName(
    storedRoute is String ? storedRoute : null,
  ).route;
}
