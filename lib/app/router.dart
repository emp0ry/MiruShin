import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/responsive/responsive_scaffold.dart';
import '../features/addons/presentation/addons_page.dart';
import '../features/addons/presentation/sources_page.dart';
import '../features/board/presentation/board_page.dart';
import '../features/calendar/presentation/calendar_page.dart';
import '../features/discovery/presentation/discovery_page.dart';
import '../features/downloads/application/downloads_provider.dart';
import '../features/downloads/presentation/offline_title_page.dart';
import '../features/library/presentation/library_page.dart';
import '../features/library/presentation/library_sync_page.dart';
import '../features/media_details/presentation/anilist_connections.dart';
import '../features/media_details/presentation/media_details_page.dart';
import '../features/player/domain/player_models.dart';
import '../features/player/presentation/player_page.dart';
import '../features/profile/presentation/notification_inbox.dart';
import '../features/profile/presentation/profile_page.dart';
import '../features/settings/application/settings_state.dart';
import '../features/settings/presentation/settings_page.dart';
import '../features/settings/presentation/startup_update_popup.dart';
import '../features/tracking/domain/anilist_connections.dart';
import '../features/watch/domain/normalized_models.dart';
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
import 'theme/app_theme.dart';

/// Root navigator key, so context-less services (e.g. the Cloudflare challenge
/// solver) can push full-screen pages over the whole app.
final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>(
  debugLabel: 'root',
);

GoRouter buildAppRouter(String initialLocation) => GoRouter(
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
            topOverlay: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const StartupUpdatePopup(),
                LastResumePopup(location: currentLocation),
              ],
            ),
            onDestinationSelected: (String location) {
              if (currentLocation != location) {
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
            const CalendarPage(),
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
          path: AppRoutes.addonsSources,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              _appPage(state, const SourcesPage()),
        ),
        GoRoute(
          path: AppRoutes.settings,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            SettingsPage(
              openConnections:
                  state.uri.queryParameters['section'] == 'connections',
            ),
            motion: AppPageMotion.destination,
          ),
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
          path: AppRoutes.profileActivities,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              _appPage(state, const ProfileActivitiesPage()),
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
          pageBuilder: (BuildContext context, GoRouterState state) =>
              _appPage(state, const ProfileFeedPage()),
        ),
        GoRoute(
          path: AppRoutes.profileSocial,
          pageBuilder: (BuildContext context, GoRouterState state) => _appPage(
            state,
            ProfileSocialPage(
              followers: state.uri.queryParameters['tab'] == 'followers',
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.profileStatistics,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              _appPage(state, const ProfileStatisticsPage()),
        ),
        GoRoute(
          path: AppRoutes.profileReviews,
          pageBuilder: (BuildContext context, GoRouterState state) =>
              _appPage(state, const ProfileReviewsPage()),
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
                    'activities' => ProfileActivitiesPage(userId: userId),
                    'favourites' => ProfileFavouritesPage(
                      userId: userId,
                      initialCategory: params['category'],
                    ),
                    'social' => ProfileSocialPage(
                      userId: userId,
                      followers: params['tab'] == 'followers',
                    ),
                    'statistics' => ProfileStatisticsPage(userId: userId),
                    'reviews' => ProfileReviewsPage(userId: userId),
                    'anime-list' || 'manga-list' => ProfileMediaListPage(
                      userId: userId,
                      anime: section == 'anime-list',
                    ),
                    _ => ProfileUserPage(userId: userId),
                  };
            return _appPage(
              state,
              KeyedSubtree(
                key: ValueKey((
                  userId,
                  section,
                  params['tab'],
                  params['category'],
                )),
                child: page,
              ),
            );
          },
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
            final String id = Uri.decodeComponent(
              state.pathParameters['id'] ?? '',
            );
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
            final String id = Uri.decodeComponent(
              state.pathParameters['id'] ?? '',
            );
            return _appPage(
              state,
              WatchPage(
                id: id,
                initialItem: switch (state.extra) {
                  final MediaItem item => item,
                  final ContinueRouteArgs args => args.item,
                  _ => null,
                },
                resume: state.extra is ContinueRouteArgs,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.offlineTitle,
          redirect: (context, state) =>
              offlineDownloadsAvailable ? null : AppRoutes.library,
          pageBuilder: (BuildContext context, GoRouterState state) {
            final String id = Uri.decodeComponent(
              state.pathParameters['id'] ?? '',
            );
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

Page<void> _playerPage(GoRouterState state) {
  if (state.extra is DirectPlayerRouteArgs) {
    final DirectPlayerRouteArgs args = state.extra! as DirectPlayerRouteArgs;
    return _appPage(
      state,
      _PlaybackTheme(
        child: PlayerPage(
          item: args.item,
          startInFullscreen: args.startInFullscreen,
        ),
      ),
      motion: AppPageMotion.immersive,
    );
  }
  if (state.extra is MediaPlaybackItem) {
    return _appPage(
      state,
      _PlaybackTheme(
        child: PlayerPage(item: state.extra! as MediaPlaybackItem),
      ),
      motion: AppPageMotion.immersive,
    );
  }
  final PlayerRouteArgs? args = state.extra is PlayerRouteArgs
      ? state.extra! as PlayerRouteArgs
      : null;
  if (args == null) {
    return _appPage(
      state,
      const SizedBox.shrink(),
      motion: AppPageMotion.immersive,
    );
  }
  final MediaPlaybackItem item = MediaPlaybackItem.fromBundle(
    args.bundle,
    args.item,
    args.seasonNumber,
    startPosition: args.startPosition,
    startPolicy: args.startPolicy,
    ignoreProgress: args.ignoreProgress,
    seasons: args.episodeSeasons,
    initialQualityId: args.initialQualityId,
  );
  return _appPage(
    state,
    _PlaybackTheme(
      child: PlayerPage(
        item: item,
        startInFullscreen: args.startInFullscreen,
        onPrepareNextEpisode: args.onPrepareNextEpisode,
        preferredPlaybackRoute: args.preferredPlaybackRoute,
      ),
    ),
    motion: AppPageMotion.immersive,
  );
}

class _PlaybackTheme extends ConsumerWidget {
  const _PlaybackTheme({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (AppThemeMode mode, Color accent) = ref.watch(
      settingsProvider.select(
        (SettingsState settings) => (settings.themeMode, settings.accentColor),
      ),
    );
    final locale =
        ref.watch(settingsProvider.select((s) => s.appLocale)) ??
        View.of(context).platformDispatcher.locale;
    final ThemeData theme = switch ((Theme.brightnessOf(context), mode)) {
      (Brightness.light, _) => AppTheme.light(accent: accent, locale: locale),
      (_, AppThemeMode.oled) => AppTheme.oled(accent: accent, locale: locale),
      _ => AppTheme.dark(accent: accent, locale: locale),
    };
    return Theme(data: theme, child: child);
  }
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

class PlayerRouteArgs {
  const PlayerRouteArgs({
    required this.bundle,
    required this.item,
    required this.seasonNumber,
    this.startInFullscreen = false,
    this.startPosition = Duration.zero,
    this.startPolicy = PlaybackStartPolicy.resumeSaved,
    this.ignoreProgress = false,
    this.episodeSeasons = const <Season>[],
    this.initialQualityId,
    this.onPrepareNextEpisode,
    this.preferredPlaybackRoute,
  });

  final NormalizedStreamBundle bundle;
  final MediaItem item;
  final int seasonNumber;
  final bool startInFullscreen;
  final Duration startPosition;
  final PlaybackStartPolicy startPolicy;
  final bool ignoreProgress;

  /// Quality the user explicitly chose in the stream sheet, honored over the
  /// saved global preference. Null for auto-play / auto-next.
  final String? initialQualityId;
  final ValueChanged<PlayerNextEpisodeResult>? onPrepareNextEpisode;
  final PlaybackRouteHint? preferredPlaybackRoute;

  /// Full episode list (grouped into seasons) for the in-player Episodes sheet,
  /// so the user can jump to any episode without leaving the player.
  final List<Season> episodeSeasons;
}
