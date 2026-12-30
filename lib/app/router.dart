import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/responsive/responsive_scaffold.dart';
import '../features/addons/presentation/addon_catalog_page.dart';
import '../features/addons/presentation/addons_page.dart';
import '../features/addons/presentation/sources_page.dart';
import '../features/board/presentation/board_page.dart';
import '../features/calendar/presentation/calendar_page.dart';
import '../features/discovery/presentation/discovery_page.dart';
import '../features/downloads/application/downloads_provider.dart';
import '../features/downloads/presentation/offline_title_page.dart';
import '../features/home_widgets/widget_kind.dart';
import '../features/home_widgets/widget_settings.dart';
import '../features/library/presentation/library_page.dart';
import '../features/library/presentation/library_sync_page.dart';
import '../features/media_details/presentation/anilist_connections.dart';
import '../features/media_details/presentation/media_details_page.dart';
import '../features/mirushin_id/presentation/mirushin_id_section.dart';
import '../features/player/application/player_host.dart';
import '../features/player/domain/player_models.dart';
import '../features/player/presentation/playback_theme.dart';
import '../features/player/presentation/player_host_layer.dart';
import '../features/player/presentation/player_page.dart';
import '../features/profile/presentation/notification_inbox.dart';
import '../features/profile/presentation/profile_page.dart';
import '../features/settings/presentation/app_log_page.dart';
import '../features/settings/presentation/settings_page.dart';
import '../features/settings/presentation/startup_update_popup.dart';
import '../features/settings/presentation/third_party_licenses.dart';
import '../features/tracking/domain/anilist_connections.dart';
import '../features/watch/presentation/last_resume_popup.dart';
import '../features/watch/presentation/watch_page.dart';
import '../features/watch_party/domain/watch_party_qr.dart';
import '../features/watch_party/presentation/create_room_screen.dart';
import '../features/watch_party/presentation/join_room_screen.dart';
import '../features/watch_party/presentation/watch_party_screen.dart';
import '../features/welcome/presentation/welcome_page.dart';
import '../shared/models/media_item.dart';
import 'app_routes.dart';
import 'navigation/app_page_transition.dart';
import 'navigation/overlay_observer.dart';

/// Root navigator key, so context-less services (e.g. the Cloudflare challenge
/// solver) can push full-screen pages over the whole app.
final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>(
  debugLabel: 'root',
);

GoRouter buildAppRouter(String initialLocation) {
  // The address bar should follow pages opened with push as well as go.
  GoRouter.optionURLReflectsImperativeAPIs = true;
  return _createRouter(initialLocation);
}

GoRouter _createRouter(String initialLocation) => GoRouter(
  navigatorKey: rootNavigatorKey,
  observers: <NavigatorObserver>[OverlayObserver()],
  initialLocation: initialLocation,
  routes: <RouteBase>[
    GoRoute(
      path: '/',
      redirect: (BuildContext context, GoRouterState state) => AppRoutes.board,
    ),
    GoRoute(
      path: AppRoutes.welcome,
      pageBuilder: (context, state) => _appPage(state, const WelcomePage()),
    ),
    GoRoute(
      path: AppRoutes.watchPlay,
      redirect: (context, state) =>
          state.extra == null ? _playbackFallback(state) : null,
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _playerPage(state),
    ),
    GoRoute(
      path: AppRoutes.watchParty,
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _appPage(state, const WatchPartyScreen()),
    ),
    GoRoute(
      path: AppRoutes.watchPartyCreate,
      pageBuilder: (BuildContext context, GoRouterState state) =>
          _appPage(state, const CreateRoomScreen()),
    ),
    GoRoute(
      path: AppRoutes.watchPartyJoin,
      pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
        state,
        JoinRoomScreen(
          key: ValueKey(state.uri.queryParameters['activation']),
          invite: state.extra is WatchPartyInvite
              ? state.extra! as WatchPartyInvite
              : WatchPartyInvite.tryParse(state.uri.toString()),
        ),
      ),
    ),
    ShellRoute(
      observers: <NavigatorObserver>[OverlayObserver()],
      pageBuilder: (BuildContext context, GoRouterState state, Widget child) {
        final String currentLocation = state.uri.path;
        return AppPage<void>(
          key: state.pageKey,
          motion: AppPageMotion.destination,
          child: ResponsiveScaffold(
            currentLocation: currentLocation,
            backLocation: AppRoutes.parentOf(state.uri),
            topOverlay: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const StartupUpdatePopup(),
                LastResumePopup(location: currentLocation),
              ],
            ),
            onDestinationSelected: (String location) {
              if (state.uri.toString() != location) {
                context.go(location);
              }
            },
            child: child,
          ),
        );
      },
      routes: <RouteBase>[
        GoRoute(
          path: AppRoutes.board,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            const BoardPage(),
            motion: AppPageMotion.destination,
          ),
        ),
        GoRoute(
          path: AppRoutes.discovery,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            DiscoveryPage(
              initialType: _mediaTypeFromQuery(
                state.uri.queryParameters['type'],
              ),
              initialFilter: state.uri.queryParameters['filter'],
              focusSearch: state.uri.queryParameters['focus'] == 'search',
              initialAniListKind: state.uri.queryParameters['kind'],
            ),
            motion: AppPageMotion.destination,
          ),
        ),
        GoRoute(
          path: AppRoutes.discoveryRandom,
          pageBuilder: (context, state) => _appPage(
            state,
            DiscoveryRandomPage(
              initialType: _mediaTypeFromQuery(
                state.uri.queryParameters['type'],
              ),
              initialManga: state.uri.queryParameters['kind'] == 'manga',
              initialFilters: state.extra is DiscoveryRandomFilters
                  ? state.extra! as DiscoveryRandomFilters
                  : null,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.library,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            LibraryPage(
              initialManga: switch (state.uri.queryParameters['type']) {
                'anime' => false,
                'manga' => true,
                _ => null,
              },
            ),
            motion: AppPageMotion.destination,
          ),
        ),
        GoRoute(
          path: AppRoutes.calendar,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            CalendarPage(
              initialView: state.uri.queryParameters['view'],
              initialDate: state.uri.queryParameters['date'],
            ),
            motion: AppPageMotion.destination,
          ),
        ),
        GoRoute(
          path: AppRoutes.addons,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            const AddonsPage(),
            motion: AppPageMotion.destination,
          ),
        ),
        GoRoute(
          path: AppRoutes.addonCatalog,
          pageBuilder: (context, state) => _appPage(
            state,
            InstalledCatalogPage(
              addonKey: state.pathParameters['key']!,
              titleId: state.uri.queryParameters['title'],
              reading: state.uri.queryParameters['reading'] == '1',
              initialItem: state.extra is MediaItem
                  ? state.extra! as MediaItem
                  : null,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.addonsSources,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            SourcesPage(sourceId: state.uri.queryParameters['source']),
          ),
        ),
        GoRoute(
          path: AppRoutes.homeWidgets,
          redirect: (context, state) =>
              supportsHomeWidgets ? null : AppRoutes.settings,
          pageBuilder: (context, state) =>
              _appPage(state, const HomeWidgetSettingsPage()),
        ),
        GoRoute(
          path: AppRoutes.widgetDownloads,
          pageBuilder: (context, state) =>
              _appPage(state, const WidgetDownloadsPage()),
        ),
        GoRoute(
          path: AppRoutes.widgetHistory,
          redirect: (_, _) => AppRoutes.profileHistory,
        ),
        GoRoute(
          path: AppRoutes.settings,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            SettingsPage(section: state.uri.queryParameters['section']),
            motion: AppPageMotion.destination,
          ),
        ),
        GoRoute(
          path: AppRoutes.appLog,
          pageBuilder: (context, state) => _appPage(state, const AppLogPage()),
        ),
        GoRoute(
          path: AppRoutes.licenses,
          pageBuilder: (context, state) => _appPage(
            state,
            ThirdPartyLicenses(package: state.uri.queryParameters['package']),
          ),
        ),
        GoRoute(
          path: AppRoutes.account,
          pageBuilder: (context, state) =>
              _appPage(state, const MirushinAccountPage()),
        ),
        GoRoute(
          path: AppRoutes.librarySync,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              _appPage(state, const LibrarySyncPage()),
        ),
        GoRoute(
          path: AppRoutes.libraryImport,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              _appPage(state, const LibrarySyncPage(accountReview: true)),
        ),
        GoRoute(
          path: AppRoutes.profile,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            const ProfilePage(),
            motion: AppPageMotion.destination,
          ),
        ),
        GoRoute(
          path: AppRoutes.notifications,
          pageBuilder: (context, state) =>
              _appPage(state, const NotificationInbox()),
        ),
        GoRoute(
          path: AppRoutes.profileHistory,
          pageBuilder: (context, state) => _appPage(
            state,
            ProfileHistoryPage(
              initialCategory: state.uri.queryParameters['category'],
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.profileActivities,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            ProfileActivitiesPage(
              initialCategory: state.uri.queryParameters['category'],
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.profileFavourites,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            ProfileFavouritesPage(
              initialCategory: state.uri.queryParameters['category'],
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.profileFeed,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            ProfileFeedPage(initialTab: state.uri.queryParameters['tab']),
          ),
        ),
        GoRoute(
          path: AppRoutes.profileSocial,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            ProfileSocialPage(initialTab: state.uri.queryParameters['tab']),
          ),
        ),
        GoRoute(
          path: AppRoutes.profileStatistics,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            ProfileStatisticsPage(
              initialType: state.uri.queryParameters['type'],
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.profileReviews,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            ProfileReviewsPage(
              initialType: state.uri.queryParameters['type'],
              initialSort: state.uri.queryParameters['sort'],
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.profileSettings,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              _appPage(state, const ProfileAniListSettingsPage()),
        ),
        GoRoute(
          path: AppRoutes.profileUser,
          pageBuilder: (BuildContext context, GoRouterState state) {
            final int userId =
                int.tryParse(state.pathParameters['id'] ?? '') ?? 0;
            return _appPage(state, ProfileUserPage(userId: userId));
          },
        ),
        GoRoute(
          path: AppRoutes.profileUserSection,
          pageBuilder: (context, state) {
            final userId = int.tryParse(state.pathParameters['id'] ?? '') ?? 0;
            final section = state.pathParameters['section'];
            final params = state.uri.queryParameters;
            final page = userId <= 0
                ? ProfileUserPage(userId: userId)
                : switch (section) {
                    'activities' => ProfileActivitiesPage(
                      userId: userId,
                      initialCategory: params['category'],
                    ),
                    'favourites' => ProfileFavouritesPage(
                      userId: userId,
                      initialCategory: params['category'],
                    ),
                    'social' => ProfileSocialPage(
                      userId: userId,
                      initialTab: params['tab'],
                    ),
                    'statistics' => ProfileStatisticsPage(
                      userId: userId,
                      initialType: params['type'],
                    ),
                    'reviews' => ProfileReviewsPage(
                      userId: userId,
                      initialType: params['type'],
                      initialSort: params['sort'],
                    ),
                    'anime-list' || 'manga-list' => ProfileMediaListPage(
                      userId: userId,
                      anime: section == 'anime-list',
                    ),
                    _ => ProfileUserPage(userId: userId),
                  };
            return _appPage(
              state,
              KeyedSubtree(key: ValueKey((userId, section)), child: page),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.credits,
          pageBuilder: (context, state) => _appPage(state, creditsPage(state)),
        ),
        GoRoute(
          path: AppRoutes.entity,
          pageBuilder: (context, state) {
            final key = parseEntityKey(
              'anilist:${state.pathParameters['kind']}:${state.pathParameters['id']}',
            );
            return _appPage(state, EntityProfilePage(entityKey: key));
          },
        ),
        GoRoute(
          path: AppRoutes.mediaDetails,
          pageBuilder: (BuildContext context, GoRouterState state) {
            final String id = state.pathParameters['id'] ?? '';
            final entity = parseEntityKey(id);
            if (entity != null) {
              return _appPage(state, EntityProfilePage(entityKey: entity));
            }
            return _appPage(
              state,
              MediaDetailsPage(
                id: id,
                initialItem: state.extra is MediaItem
                    ? state.extra! as MediaItem
                    : null,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.watch,
          pageBuilder: (BuildContext context, GoRouterState state) {
            final String id = state.pathParameters['id'] ?? '';
            return _appPage(
              state,
              WatchPage(
                // Reopen a title that already has an idle source picker.
                key: state.extra == WidgetLaunch.resume
                    ? const ValueKey(WidgetLaunch.resume)
                    : null,
                id: id,
                initialItem: switch (state.extra) {
                  final MediaItem item => item,
                  final ContinueRouteArgs args => args.item,
                  _ => null,
                },
                resume:
                    state.extra is ContinueRouteArgs ||
                    state.extra == WidgetLaunch.resume,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.offlineTitle,
          redirect: (context, state) =>
              offlineDownloadsAvailable ? null : AppRoutes.library,
          pageBuilder: (BuildContext context, GoRouterState state) {
            final String id = state.pathParameters['id'] ?? '';
            return _appPage(
              state,
              OfflineTitlePage(
                mediaId: id,
                initialAddonId: state.uri.queryParameters['addon'],
              ),
            );
          },
        ),
      ],
    ),
  ],
);

String _playbackFallback(GoRouterState state) {
  final id = state.uri.queryParameters['title'];
  return id != null && AppRoutes.isCatalogTitle(id)
      ? AppRoutes.watchPath(id)
      : AppRoutes.board;
}

// Browser history can restore the player route after the session has ended.
// Its ephemeral arguments are deliberately never encoded in a link.
class _ExpiredPlayer extends StatefulWidget {
  const _ExpiredPlayer(this.fallback);
  final String fallback;

  @override
  State<_ExpiredPlayer> createState() => _ExpiredPlayerState();
}

class _ExpiredPlayerState extends State<_ExpiredPlayer> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) != true) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      Router.neglect(context, () => context.replace(widget.fallback));
    });
  }

  @override
  Widget build(BuildContext context) =>
      const Center(child: CircularProgressIndicator());
}

Page<void> _playerPage(GoRouterState state) {
  final DirectPlayerRouteArgs? args = playerArgsFrom(state.extra);
  return _appPage(
    state,
    state.extra is PlayerAnchorArgs
        ? const PlayerAnchor()
        : args == null
        ? _ExpiredPlayer(_playbackFallback(state))
        : PlaybackTheme(
            child: PlayerPage(
              item: args.item,
              startInFullscreen: args.startInFullscreen,
              onPrepareNextEpisode: args.onPrepareNextEpisode,
              preferredPlaybackRoute: args.preferredPlaybackRoute,
            ),
          ),
    motion: AppPageMotion.immersive,
  );
}

MediaType? _mediaTypeFromQuery(String? value) {
  if (value == null || value.isEmpty) return null;
  for (final MediaType type in MediaType.values) {
    if (type.name == value) {
      return type;
    }
  }
  return null;
}

Page<void> _appPage(
  GoRouterState state,
  Widget child, {
  AppPageMotion motion = AppPageMotion.drillIn,
}) => AppPage<void>(key: state.pageKey, motion: motion, child: child);

/// Opens Watch and goes on where [item] was left, without asking again.
class ContinueRouteArgs {
  const ContinueRouteArgs(this.item);

  final MediaItem item;
}
