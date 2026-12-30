import 'dart:async';
import 'dart:math' show min;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/cache/artwork_cache_manager.dart';
import '../core/constants/app_constants.dart';
import '../core/platform/native_exit_handshake.dart';
import '../core/platform/tv_platform.dart';
import '../core/responsive/app_viewport.dart';
import '../core/security/app_secure_storage.dart';
import '../features/addons/application/cloudflare_challenge_service.dart';
import '../features/addons/application/legacy_js_addons_provider.dart';
import '../features/addons/application/universal_addons.dart';
import '../features/addons/data/addon_transport.dart';
import '../features/addons/data/legacy_js_runtime.dart';
import '../features/addons/presentation/cloudflare_challenge_page.dart';
import '../features/catalog/application/catalog_mode.dart';
import '../features/downloads/application/downloads_provider.dart';
import '../features/home_widgets/widget_bridge.dart';
import '../features/home_widgets/widget_kind.dart';
import '../features/home_widgets/widget_resume.dart';
import '../features/library/application/canonical_library_repository.dart';
import '../features/metadata/application/metadata_cache_provider.dart';
import '../features/mirushin_id/application/mirushin_id_controller.dart';
import '../features/notifications/web_airing.dart';
import '../features/player/application/playback_controller.dart';
import '../features/player/presentation/player_host_layer.dart';
import '../features/settings/application/settings_state.dart';
import '../features/tracking/application/tracker_library_provider.dart';
import '../features/tracking/application/tracker_reconciliation_lifecycle.dart';
import '../features/tracking/application/tracker_sync_coordinator.dart';
import '../features/watch/application/stream_selection_preferences.dart';
import '../features/watch/presentation/last_resume_popup.dart';
import 'app_routes.dart';
import 'deep_links/browser_links_stub.dart'
    if (dart.library.js_interop) 'deep_links/browser_links_web.dart';
import 'deep_links/mirushin_deep_link_service.dart';
import 'localization/app_localizations.dart';
import 'mac_credentials_gate.dart';
import 'navigation/browser_history.dart';
import 'router.dart';
import 'theme/app_theme.dart';
import 'theme/editorial_theme.dart';

class MiruShinApp extends ConsumerStatefulWidget {
  const MiruShinApp({super.key, this.initialRoute = AppRoutes.board});

  final String initialRoute;

  @override
  ConsumerState<MiruShinApp> createState() => _MiruShinAppState();
}

class _MiruShinAppState extends ConsumerState<MiruShinApp>
    with WidgetsBindingObserver {
  static const Duration _exitWebViewCleanupTimeout = Duration(
    milliseconds: 700,
  );

  late final GoRouter _router;
  late final RouterConfig<RouteMatchList> _routerConfig = kIsWeb
      ? browserRouterConfig(_router, moveBrowserHistory)
      : _router;
  late final ProviderContainer _providerContainer;
  late final AppLifecycleListener _lifecycleListener;
  late final PlaybackController _playbackController;
  late final LegacyJsRuntime _legacyJsRuntime;
  late final AddonTransport _addonTransport;
  late final CanonicalLibraryDatabaseRegistry _libraryDatabaseRegistry;
  late final TrackerSyncCoordinatorRegistry _trackerCoordinatorRegistry;
  late final Future<void> Function() _stopTrackerReconciliation;

  /// Above every page. The player is in it, challenges go over the player.
  final GlobalKey<OverlayState> _topOverlayKey = GlobalKey<OverlayState>();
  late final OverlayEntry _playerEntry;
  final NativeExitHandshake _nativeExitHandshake = NativeExitHandshake();
  Future<void>? _exitCleanup;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _providerContainer = ProviderScope.containerOf(context, listen: false);
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
      _nativeExitHandshake.attach(_cleanupForExit);
    }
    _playbackController = ref.read(playbackControllerProvider.notifier);
    _legacyJsRuntime = ref.read(legacyJsRuntimeProvider);
    _addonTransport = ref.read(addonProtocolProvider).transport;
    _libraryDatabaseRegistry = ref.read(
      canonicalLibraryDatabaseRegistryProvider,
    );
    _trackerCoordinatorRegistry = ref.read(
      trackerSyncCoordinatorRegistryProvider,
    );
    unawaited(
      const AppSecureStorage().removeRetiredDriveSync().catchError((Object _) {
        debugPrint('Old sync data was not removed. MiruShin will try again.');
      }),
    );
    _stopTrackerReconciliation = ref.read(
      trackerReconciliationLifecycleProvider,
    );
    LastResumePopup.startLaunchWindow(ref);
    _router = buildAppRouter(widget.initialRoute);
    _playerEntry = OverlayEntry(
      builder: (_) => PlayerHostLayer(router: _router),
    );
    MiruShinDeepLinkService.instance.attachRouter(
      _router,
      authorizeWidgetResume: (id, token) =>
          authorizeWidgetResume(ref, id, token),
      refreshWidgets: () {
        if (supportsHomeWidgets) {
          ref.read(widgetRefreshProvider.notifier).refresh();
        }
      },
      setCatalogMode: (CatalogMode mode) =>
          ref.read(catalogModeProvider.notifier).setMode(mode),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      MiruShinDeepLinkService.instance.markNavigationReady(_router);
    });
    _lifecycleListener = AppLifecycleListener(
      onDetach: () => unawaited(_cleanupForExit()),
      onExitRequested: () async {
        await _cleanupForExit();
        return AppExitResponse.exit;
      },
    );
    if (_cloudflareWebViewSupported) {
      CloudflareChallengeService.instance.registerSolver(
        ({required Uri url, required String userAgent}) =>
            _solveCloudflareChallenge(
              overlay: _topOverlayKey.currentState,
              url: url,
              userAgent: userAgent,
            ),
      );
    }
  }

  @override
  void didChangeLocales(List<Locale>? locales) => setState(() {});

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    MiruShinDeepLinkService.instance.detachRouter(_router);
    _lifecycleListener.dispose();
    unawaited(_cleanupForExit().then((_) => _nativeExitHandshake.detach()));
    CloudflareChallengeService.instance.registerSolver(null);
    super.dispose();
    _playerEntry
      ..remove()
      ..dispose();
  }

  Future<void> _cleanupForExit() {
    final Future<void>? cleanup = _exitCleanup;
    if (cleanup != null) return cleanup;

    return _exitCleanup = () async {
      final elapsed = Stopwatch()..start();
      debugPrint('MiruShin shutdown: started.');
      Future<void> step(String name, Future<void> Function() work) async {
        final startedAt = elapsed.elapsedMilliseconds;
        debugPrint('MiruShin shutdown: $name started at ${startedAt}ms.');
        try {
          await work();
          debugPrint(
            'MiruShin shutdown: $name completed in '
            '${elapsed.elapsedMilliseconds - startedAt}ms.',
          );
        } on Object {
          debugPrint('MiruShin shutdown: $name failed.');
          rethrow;
        }
      }

      final downloads = step('download registry', () async {
        if (_providerContainer.exists(downloadsProvider)) {
          await _providerContainer
              .read(downloadsProvider.notifier)
              .prepareForExit();
        }
      });
      _addonTransport.close();
      final torrent = step('torrent companion', () async {
        if (_providerContainer.exists(managedTorrentEngineProvider)) {
          await _providerContainer.read(managedTorrentEngineProvider).close();
        }
      });
      final reconciliation = step(
        'tracker reconciliation',
        _stopTrackerReconciliation,
      );
      final legacyResources = step('addon WebViews', () async {
        try {
          await _legacyJsRuntime.shutdown().timeout(_exitWebViewCleanupTimeout);
        } on TimeoutException {
          debugPrint('MiruShin shutdown: addon WebViews reached the deadline.');
        } on Object {
          debugPrint(
            'MiruShin shutdown: addon WebViews could not be disposed.',
          );
        }
      });

      // The player checkpoints can enqueue a final durable tracker mutation.
      // Close that lane only after those checkpoints settle.
      final playerAndTracker = () async {
        await step('player and checkpoint', _playbackController.prepareForExit);
        await step(
          'tracker requests',
          _trackerCoordinatorRegistry.prepareForExit,
        );
      }();
      try {
        await Future.wait<void>([
          playerAndTracker,
          reconciliation,
          legacyResources,
          downloads,
          torrent,
        ]);
      } finally {
        // A background cleanup failure must not leave Drift alive when the
        // native exit handshake resumes.
        await step('library databases', _libraryDatabaseRegistry.closeAll);
      }
      debugPrint(
        'MiruShin shutdown: ready in ${elapsed.elapsedMilliseconds}ms.',
      );
    }();
  }

  @override
  Widget build(BuildContext context) {
    final SettingsState settings = ref.watch(settingsProvider);
    final metadataCache = ref.watch(metadataCacheStoreProvider);
    ref.watch(legacyJsAddonsProvider);
    ref.watch(mirushinIdProvider);
    ref.watch(trackerReconciliationLifecycleProvider);
    ref.watch(streamSelectionMigrationProvider);
    // Decoded posters compete with CanvasKit and addon VMs in WebKit.
    // Limit the in-memory LRU separately from the user's storage budget.
    final imageCacheMb = kIsWeb && defaultTargetPlatform == TargetPlatform.iOS
        ? min(settings.cacheLimitMb, 64)
        : settings.cacheLimitMb;
    PaintingBinding.instance.imageCache.maximumSizeBytes =
        imageCacheMb * 1024 * 1024;
    configureMiruShinArtworkCache(
      maxCacheBytes: settings.cacheLimitMb * 1024 * 1024,
      retention: settings.cacheRetention.duration,
      otherCacheSizeBytes: metadataCache.cacheSizeBytes,
    );
    final fontLocale =
        settings.appLocale ?? View.of(context).platformDispatcher.locale;
    return MaterialApp.router(
      title: AppConstants.appName,
      debugShowCheckedModeBanner: false,
      builder: (BuildContext context, Widget? child) {
        Widget content = Shortcuts(
          // Map the Android TV remote's centre/select key (and gamepad A) to
          // the standard "activate" action, so a D-pad press triggers the
          // focused button/card exactly like Enter does. Arrow-key directional
          // focus and Enter/Space activation already come from WidgetsApp
          // defaults; unmatched keys fall through to those.
          shortcuts: const <ShortcutActivator, Intent>{
            SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
          },
          child: Stack(
            children: <Widget>[
              child ?? const SizedBox.shrink(),
              const _AniListLibraryWarmup(),
              if (supportsHomeWidgets) const HomeWidgetBridge(),
              notificationListener((route) {
                if (_router.routerDelegate.currentConfiguration.isEmpty ||
                    _router.state.uri.toString() != route) {
                  _router.push(route);
                }
              }),
              Positioned.fill(
                child: Overlay(
                  key: _topOverlayKey,
                  initialEntries: <OverlayEntry>[_playerEntry],
                ),
              ),
            ],
          ),
        );
        if (TvPlatform.isAndroidTv) {
          // Some TVs apply a large system font scale that blows the 10-foot UI
          // up; pin text to 1.0x so layout stays predictable on television.
          content = MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.0,
            child: content,
          );
        }
        final mac = AppSecureStorage.macCredentials;
        if (mac != null) {
          return MacCredentialNotice(credentials: mac, child: content);
        }
        return kIsWeb ? AppViewport(child: content) : content;
      },
      theme: EditorialTheme.fromLegacy(
        AppTheme.light(accent: settings.accentColor, locale: fontLocale),
      ),
      darkTheme: EditorialTheme.fromLegacy(
        settings.themeMode == AppThemeMode.oled
            ? AppTheme.oled(accent: settings.accentColor, locale: fontLocale)
            : AppTheme.dark(accent: settings.accentColor, locale: fontLocale),
      ),
      themeMode: settings.themeMode.materialThemeMode,
      locale: settings.appLocale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      scrollBehavior: _MouseDragScrollBehavior(),
      routerConfig: _routerConfig,
    );
  }
}

/// Whether an interactive Cloudflare challenge WebView (flutter_inappwebview)
/// is available on this platform. Linux has no embedded WebView implementation
/// for the browser-context retry, so the solver is left unregistered there and
/// challenged fetches surface their error instead of opening a broken WebView.
bool get _cloudflareWebViewSupported {
  if (kIsWeb) return false;
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
    case TargetPlatform.iOS:
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
      return true;
    case TargetPlatform.linux:
    case TargetPlatform.fuchsia:
      return false;
  }
}

/// Shows the interactive challenge page in the top overlay and returns the
/// captured cookies. Registered into [CloudflareChallengeService] at app start.
///
/// An overlay entry (rather than a pushed route) is deliberate: an addon source
/// can fire many parallel fetches, and the flow that triggered them often pops
/// its own routes when it finishes. Popping those routes would tear down a
/// challenge page before the user solves it. An overlay sits outside the navigation stack,
/// so it survives until the user solves or cancels.
Future<CloudflareSolveResult?> _solveCloudflareChallenge({
  required OverlayState? overlay,
  required Uri url,
  required String userAgent,
}) {
  if (overlay == null) return Future<CloudflareSolveResult?>.value();

  final Completer<CloudflareSolveResult?> completer =
      Completer<CloudflareSolveResult?>();
  late final OverlayEntry entry;

  void close(CloudflareSolveResult? result) {
    if (completer.isCompleted) return;
    entry.remove();
    completer.complete(result);
  }

  entry = OverlayEntry(
    builder: (_) => CloudflareChallengePage(url: url, onResult: close),
  );
  overlay.insert(entry);
  return completer.future;
}

class _MouseDragScrollBehavior extends MaterialScrollBehavior {
  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
  };
}

class _AniListLibraryWarmup extends ConsumerStatefulWidget {
  const _AniListLibraryWarmup();

  @override
  ConsumerState<_AniListLibraryWarmup> createState() =>
      _AniListLibraryWarmupState();
}

class _AniListLibraryWarmupState extends ConsumerState<_AniListLibraryWarmup> {
  String? _warmupKey;
  int _warmupGeneration = 0;

  bool _isActiveGeneration(int generation, String key) {
    return mounted && _warmupGeneration == generation && _warmupKey == key;
  }

  Future<void> _settle(Future<Object?> future) async {
    try {
      await future;
    } catch (_) {}
  }

  void _scheduleWarmup(String key) {
    final int generation = ++_warmupGeneration;
    Future<void>.microtask(() async {
      if (!_isActiveGeneration(generation, key)) return;
      await Future.wait<void>(<Future<void>>[
        _settle(ref.read(trackerLocalAnimeLibraryProvider.future)),
        _settle(ref.read(trackerLocalMangaLibraryProvider.future)),
      ]);
    });
  }

  @override
  Widget build(BuildContext context) {
    final SettingsState settings = ref.watch(settingsProvider);
    final String nextKey =
        '${settings.anilistViewerId ?? 'local'}:${settings.malViewerId ?? '-'}:${settings.shikimoriViewerId ?? '-'}';
    if (_warmupKey != nextKey) {
      _warmupKey = nextKey;
      _scheduleWarmup(nextKey);
    }

    return const SizedBox.shrink();
  }
}
