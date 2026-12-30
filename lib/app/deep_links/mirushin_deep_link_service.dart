import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../features/catalog/application/catalog_mode.dart';
import '../app_routes.dart';
import 'browser_links_stub.dart'
    if (dart.library.js_interop) 'browser_links_web.dart';
import 'mirushin_deep_link.dart';
import 'mirushin_deep_link_queue.dart';

typedef MiruShinCatalogModeSetter = Future<void> Function(CatalogMode mode);
typedef WidgetResumeAuthorizer =
    Future<bool> Function(String mediaId, String token);

class MiruShinDeepLinkService {
  MiruShinDeepLinkService._();

  static final MiruShinDeepLinkService instance = MiruShinDeepLinkService._();

  static const MethodChannel _windowChannel = MethodChannel('mirushin/window');

  late final MiruShinDeepLinkQueue _queue = MiruShinDeepLinkQueue(
    dispatch: _dispatch,
  );
  StreamSubscription<String>? _subscription;
  GoRouter? _router;
  MiruShinCatalogModeSetter? _setCatalogMode;
  WidgetResumeAuthorizer? _authorizeWidgetResume;
  VoidCallback? _refreshWidgets;
  int _activation = 0;

  // A configured URL may contain credentials. Keep it out of routes and extras.
  final ValueNotifier<Uri?> pendingAddonInstall = ValueNotifier<Uri?>(null);

  void initialize() {
    if (kIsWeb) {
      registerBrowserLinks((raw) {
        openSharedLink(raw);
      });
      return;
    }
    _subscription ??= AppLinks().stringLinkStream.listen(
      accept,
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('A platform deep-link activation could not be read.');
      },
    );
  }

  // Pasted URLs and the public launcher cannot issue native widget actions
  // or trigger addon installs.
  bool openSharedLink(String raw) {
    final link = MiruShinDeepLink.tryParse(raw);
    if (link == null ||
        link is MiruShinAddonDeepLink ||
        link is MiruShinWidgetDeepLink) {
      return false;
    }
    _queue.acceptLink(link);
    return true;
  }

  @visibleForTesting
  void accept(String raw) => _queue.accept(raw);

  void attachRouter(
    GoRouter router, {
    required MiruShinCatalogModeSetter setCatalogMode,
    WidgetResumeAuthorizer? authorizeWidgetResume,
    VoidCallback? refreshWidgets,
  }) {
    _queue.markNotReady();
    _activation++;
    _router = router;
    _setCatalogMode = setCatalogMode;
    _authorizeWidgetResume = authorizeWidgetResume;
    _refreshWidgets = refreshWidgets;
  }

  void markNavigationReady(GoRouter router) {
    if (!identical(_router, router)) return;
    _queue.markReady();
  }

  void detachRouter(GoRouter router) {
    if (!identical(_router, router)) return;
    _router = null;
    _setCatalogMode = null;
    _authorizeWidgetResume = null;
    _refreshWidgets = null;
    _queue.markNotReady();
  }

  void _dispatch(MiruShinDeepLink link) {
    final GoRouter? router = _router;
    if (router == null) return;
    _activation++;
    switch (link) {
      case MiruShinWidgetDeepLink():
        final mediaId = link.mediaId;
        if (link.action == 'refresh') {
          _refreshWidgets?.call();
        } else if (mediaId != null) {
          unawaited(_openWidgetTitle(router, mediaId, link.token));
        } else {
          router.go(switch (link.action) {
            'search' => AppRoutes.discoverySearch,
            'library' => AppRoutes.library,
            'downloads' => AppRoutes.widgetDownloads,
            'history' => AppRoutes.profileHistory,
            'profile' => AppRoutes.profile,
            'calendar' => AppRoutes.calendar,
            'feed' => '${AppRoutes.profileFeed}?tab=following',
            'favourites' => AppRoutes.profileFavourites,
            _ => AppRoutes.homeWidgets,
          });
        }
      case MiruShinInboxDeepLink():
        router.go(AppRoutes.notifications);
      case MiruShinAddonDeepLink():
        pendingAddonInstall.value = link.url;
        router.go(AppRoutes.addons);
      case MiruShinMediaDeepLink():
        final MiruShinCatalogModeSetter? setCatalogMode = _setCatalogMode;
        if (setCatalogMode != null) {
          unawaited(setCatalogMode(catalogModeForMediaDeepLink(link)));
        }
        router.go(AppRoutes.mediaDetailsPath(link.internalMediaId));
      case MiruShinWatchPartyDeepLink():
        router.go(
          '${AppRoutes.watchPartyJoin}?activation=$_activation',
          extra: link.invite,
        );
    }
    unawaited(_foregroundWindow());
  }

  Future<void> _openWidgetTitle(
    GoRouter router,
    String mediaId,
    String? token,
  ) async {
    var resume = false;
    final authorize = _authorizeWidgetResume;
    // Only resume links may carry a token. A custom scheme alone proves
    // nothing about the caller, even when it arrived via a native event.
    if (token != null && authorize != null) {
      final activation = _activation;
      final location = router.routeInformationProvider.value.uri;
      try {
        resume = await authorize(mediaId, token);
      } on Object {
        // Unavailable preferences leave the normal title page accessible.
      }
      if (!identical(_router, router) ||
          _activation != activation ||
          router.routeInformationProvider.value.uri != location) {
        return;
      }
    }
    final mode = catalogModeForMediaId(mediaId);
    if (mode != null) unawaited(_setCatalogMode?.call(mode));
    if (resume) {
      router.go(AppRoutes.watchPath(mediaId), extra: WidgetLaunch.resume);
    } else {
      router.go(AppRoutes.mediaDetailsPath(mediaId));
    }
  }

  Future<void> _foregroundWindow() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.windows &&
            defaultTargetPlatform != TargetPlatform.linux &&
            defaultTargetPlatform != TargetPlatform.macOS)) {
      return;
    }
    try {
      await _windowChannel.invokeMethod<void>('foreground');
    } on MissingPluginException {
      // Older portable builds can still route the activation.
    } on PlatformException {
      // Foregrounding is best-effort; never discard an otherwise valid link.
    }
  }
}

CatalogMode catalogModeForMediaDeepLink(MiruShinMediaDeepLink link) =>
    switch (link.provider) {
      MiruShinMediaProvider.tmdb => CatalogMode.tmdb,
      MiruShinMediaProvider.anilist => CatalogMode.anilist,
    };
