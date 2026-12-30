import 'package:flutter/material.dart';

import '../core/responsive/app_navigation_item.dart';
import '../features/catalog/application/catalog_mode.dart';
import '../features/tracking/domain/anilist_connections.dart';
import '../shared/models/media_item.dart';

enum WidgetLaunch { resume }

abstract final class AppRoutes {
  static const String welcome = '/welcome';
  static const String board = '/board';
  static const String discovery = '/discovery';
  static const String discoveryRandom = '/discovery/random';
  static const String discoverySearch = '/discovery?focus=search';
  static const String library = '/library';
  static const String calendar = '/calendar';
  static const String addons = '/addons';
  static const String addonCatalog = '/addons/catalog/:key';
  static const String addonsSources = '/addons/sources';
  static const String profile = '/profile';
  static const String notifications = '/profile/notifications';
  static const String profileHistory = '/profile/history';
  static const String profileActivities = '/profile/activities';
  static const String profileFavourites = '/profile/favourites';
  static const String profileFeed = '/profile/feed';
  static const String profileSocial = '/profile/social';
  static const String profileStatistics = '/profile/statistics';
  static const String profileReviews = '/profile/reviews';
  static const String profileSettings = '/profile/settings';
  static const String profileUser = '/profile/user/:id';
  static const String profileUserSection = '/profile/user/:id/:section';
  static const String settings = '/settings';
  static const String homeWidgets = '/settings/home-widgets';
  static const String widgetDownloads = '/library/downloaded';
  static const String widgetHistory = '/library/history';
  static const String settingsData = '$settings?section=data';
  static const String settingsConnections = '$settings?section=connections';
  static const String settingsApp = '$settings?section=app';
  static const String appLog = '/settings/app-log';
  static const String licenses = '/settings/licenses';
  static const String account = '/settings/account';
  static const String librarySync = '/settings/library-sync';
  static const String libraryImport = '/settings/library-import';
  static const String credits = '/anilist/:kind/:id/credits/:section';
  static const String entity = '/anilist/:kind/:id';
  static const String mediaDetails = '/media/:id';
  static const String watch = '/watch/:id';
  static const String watchPlay = '/watch/play';
  static const String watchParty = '/watch-party';
  static const String watchPartyCreate = '/watch-party/create';
  static const String watchPartyJoin = '/watch-party/join';
  static const String offlineTitle = '/downloads/:id';

  /// Only used when a deep link opened without an existing page to pop.
  static String parentOf(Uri uri) {
    final parts = uri.pathSegments;
    return switch (uri.path) {
      discoveryRandom => discovery,
      homeWidgets => settings,
      widgetDownloads || widgetHistory => library,
      librarySync || libraryImport || appLog => settingsData,
      licenses =>
        uri.queryParameters.containsKey('package') ? licenses : settingsApp,
      account => settingsConnections,
      addonsSources =>
        uri.queryParameters.containsKey('source') ? addonsSources : addons,
      _ when uri.path.startsWith('/addons/catalog/') =>
        switch (uri.queryParameters['title']) {
          final id? when isCatalogTitle(id) => watchPath(id),
          _ => addons,
        },
      _ when parts.length == 4 && parts[0] == 'profile' && parts[1] == 'user' =>
        '$profile/user/${Uri.encodeComponent(parts[2])}',
      _ when uri.path.startsWith('$profile/') => profile,
      _ when uri.path.startsWith('/downloads/') => library,
      _ when parts.length == 2 && parts.first == 'watch' => mediaDetailsPath(
        parts.last,
      ),
      _
          when parts.length == 5 &&
              parts.first == 'anilist' &&
              parts[3] == 'credits' =>
        parts[1] == 'media'
            ? mediaDetailsPath(
                uri.queryParameters['type'] == 'manga'
                    ? 'anilist:manga:${parts[2]}'
                    : 'anilist:${parts[2]}',
              )
            : Uri(pathSegments: ['', ...parts.take(3)]).toString(),
      _
          when uri.path.startsWith('/media/') ||
              uri.path.startsWith('/anilist/') =>
        discovery,
      _ => board,
    };
  }

  static String discoveryPath({
    MediaType? type,
    String? filter,
    String? anilistKind,
  }) {
    final Map<String, String> queryParameters = <String, String>{
      if (type != null) 'type': type.name,
      if (filter != null && filter.trim().isNotEmpty) 'filter': filter,
      if (anilistKind != null && anilistKind.trim().isNotEmpty)
        'kind': anilistKind,
    };
    return Uri(
      path: discovery,
      queryParameters: queryParameters.isEmpty ? null : queryParameters,
    ).toString();
  }

  static String mediaDetailsPath(String id) {
    final entity = parseEntityKey(id);
    if (entity != null) return entityPath(entity);
    return '/media/${Uri.encodeComponent(id)}';
  }

  static String entityPath(EntityKey key) =>
      '/anilist/${key.kind.name}/${key.id}';

  static String profileUserPath(int id) {
    return '/profile/user/$id';
  }

  static String profileUserSectionPath(int id, String section) =>
      '${profileUserPath(id)}/$section';

  static bool isCatalogTitle(String id) => RegExp(
    r'^(?:(?:anilist|mal|shikimori):(?:(?:manga|anime):)?|tmdb:(?:movie|tv):)\d+$',
  ).hasMatch(id);

  static String playbackPath(String? id) => id != null && isCatalogTitle(id)
      ? Uri(path: watchPlay, queryParameters: {'title': id}).toString()
      : watchPlay;

  static String watchPath(String id) {
    return '/watch/${Uri.encodeComponent(id)}';
  }

  static String offlineTitlePath(String id, {String? addonId}) {
    final String path = '/downloads/${Uri.encodeComponent(id)}';
    if (addonId == null || addonId.trim().isEmpty) return path;
    return '$path?addon=${Uri.encodeQueryComponent(addonId)}';
  }
}

List<AppNavigationItem> appNavigationItemsForMode(CatalogMode mode) {
  final List<AppNavigationItem> items = <AppNavigationItem>[
    const AppNavigationItem(
      path: AppRoutes.board,
      labelKey: 'Board',
      icon: Icons.dashboard_outlined,
      selectedIcon: Icons.dashboard_rounded,
    ),
    const AppNavigationItem(
      path: AppRoutes.discovery,
      labelKey: 'Discovery',
      icon: Icons.explore_outlined,
      selectedIcon: Icons.explore_rounded,
    ),
    const AppNavigationItem(
      path: AppRoutes.library,
      labelKey: 'Library',
      icon: Icons.video_library_outlined,
      selectedIcon: Icons.video_library_rounded,
    ),
    const AppNavigationItem(
      path: AppRoutes.calendar,
      labelKey: 'Calendar',
      icon: Icons.calendar_month_outlined,
      selectedIcon: Icons.calendar_month_rounded,
    ),
    const AppNavigationItem(
      path: AppRoutes.addons,
      labelKey: 'Addons',
      icon: Icons.extension_outlined,
      selectedIcon: Icons.extension_rounded,
    ),
    if (mode == CatalogMode.anilist)
      const AppNavigationItem(
        path: AppRoutes.profile,
        labelKey: 'Profile',
        icon: Icons.person_outline_rounded,
        selectedIcon: Icons.person_rounded,
      ),
    const AppNavigationItem(
      path: AppRoutes.settings,
      labelKey: 'Settings',
      icon: Icons.settings_outlined,
      selectedIcon: Icons.settings_rounded,
    ),
  ];
  return List<AppNavigationItem>.unmodifiable(items);
}
