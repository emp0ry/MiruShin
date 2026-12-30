import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/deep_links/mirushin_deep_link.dart';
import 'package:mirushin/app/deep_links/mirushin_deep_link_service.dart';
import 'package:mirushin/app/router.dart';
import 'package:mirushin/core/utils/mirushin_web_opener.dart';
import 'package:mirushin/features/catalog/application/catalog_mode.dart';

const _base = 'mirushin://widget';
final _token = 'a' * 32;
final _stale = 'b' * 32;
final _links = MiruShinDeepLinkService.instance;

GoRouter _attach({
  WidgetResumeAuthorizer? authorize,
  void Function()? refresh,
  List<CatalogMode>? modes,
}) {
  final router = buildAppRouter(AppRoutes.board);
  _links.attachRouter(
    router,
    setCatalogMode: (mode) async => modes?.add(mode),
    authorizeWidgetResume: authorize,
    refreshWidgets: refresh,
  );
  addTearDown(() {
    _links.detachRouter(router);
    router.dispose();
  });
  return router;
}

void _expectGo(GoRouter router, String path, {Object? extra}) {
  final route = router.routeInformationProvider.value;
  expect(route.uri.toString(), path);
  expect(router.configuration.findMatch(route.uri).isError, isFalse);
  expect((route.state! as RouteInformationState).extra, extra);
}

void main() {
  test('only fixed actions, catalogue ids and resume tokens are accepted', () {
    for (final raw in [
      'mirushin://user@widget/search',
      'mirushin://widget:8080/calendar',
      '$_base/search?focus=other',
      '$_base/refresh?kind=feed',
      '$_base/refresh/all',
      '$_base/library#history',
      '$_base/select/../settings',
      '$_base/profile/user/1',
      '$_base/media/anilist:0',
      '$_base/media/anilist:2147483648',
      '$_base/media/tmdb:person:7',
      '$_base/media/anilist:123/$_token',
      '$_base/resume/anilist:character:1/$_token',
      '$_base/resume/anilist:123?token=$_token',
      '$_base/resume/anilist:123/$_token?resume=true',
      '$_base/resume/anilist:123/short',
      '$_base/resume/anilist:123/${_token.toUpperCase()}',
      '$_base/resume/anilist:123/$_token/extra',
      '$_base/resume/https%3A%2F%2Fexample.org/$_token',
    ]) {
      expect(MiruShinDeepLink.tryParse(raw), isNull, reason: raw);
    }
    final link =
        MiruShinDeepLink.tryParse('$_base/resume/anilist:123/$_token')!
            as MiruShinWidgetDeepLink;
    expect(link.mediaId, 'anilist:123');
    expect(link.token, _token);
    expect(link.deduplicationKey, isNot(contains(_token)));
  });

  test('paste and the web launcher cannot trigger any widget action', () {
    for (final raw in [
      '$_base/settings',
      '$_base/refresh',
      '$_base/media/anilist:12',
      '$_base/resume/anilist:12/$_token',
    ]) {
      expect(_links.openSharedLink(raw), isFalse);
      final wrapped = mirushinWebOpenUri(Uri.parse(raw)).toString();
      expect(MiruShinDeepLink.tryParse(wrapped), isNull);
      expect(_links.openSharedLink(wrapped), isFalse);
    }
  });

  test('widget refresh waits for startup and leaves navigation intact', () {
    var refreshes = 0;
    final router = _attach(refresh: () => refreshes++);
    _links.accept('$_base/refresh');
    expect(refreshes, 0);
    _links.markNavigationReady(router);
    _expectGo(router, AppRoutes.board);
    expect(refreshes, 1);
    _links.accept('$_base/calendar');
    _links.accept('$_base/refresh');
    _links.accept('$_base/refresh');
    _expectGo(router, AppRoutes.calendar);
    expect(refreshes, 2);
  });

  testWidgets(
    'cold and warm links go to registered routes with fixed queries',
    (tester) async {
      final router = _attach();
      _links.accept('$_base/history');
      _expectGo(router, AppRoutes.board);
      _links.markNavigationReady(router);
      _expectGo(router, AppRoutes.profileHistory);
      expect(
        AppRoutes.parentOf(Uri.parse(AppRoutes.profileHistory)),
        AppRoutes.profile,
      );
      for (final entry in {
        'downloads': '/library/downloaded',
        'search': '/discovery?focus=search',
        'feed': '/profile/feed?tab=following',
        'profile': AppRoutes.profile,
        'favourites': AppRoutes.profileFavourites,
        'calendar': AppRoutes.calendar,
        'settings': AppRoutes.homeWidgets,
        'library': AppRoutes.library,
        'media/anilist:character:14': '/anilist/character/14',
        'media/tmdb:movie:123': AppRoutes.mediaDetailsPath('tmdb:movie:123'),
      }.entries) {
        _links.accept('$_base/${entry.key}');
        _expectGo(router, entry.value);
      }
      expect(
        AppRoutes.parentOf(Uri.parse('/library/history')),
        AppRoutes.library,
      );
      expect(
        AppRoutes.parentOf(Uri.parse('/library/downloaded')),
        AppRoutes.library,
      );
      expect(
        AppRoutes.parentOf(Uri.parse(AppRoutes.homeWidgets)),
        AppRoutes.settings,
      );
    },
  );

  testWidgets('only matching media and token grant ephemeral resume', (
    tester,
  ) async {
    const id = 'anilist:manga:321';
    final modes = <CatalogMode>[];
    final router = _attach(
      modes: modes,
      authorize: (media, token) async {
        if (media == 'anilist:20') throw StateError('Preferences unavailable');
        return media == id && token == _token;
      },
    );
    _links.markNavigationReady(router);
    for (final target in ['tmdb:tv:21', 'anilist:20', id]) {
      final token = target == id ? _stale : _token;
      _links.accept('$_base/resume/$target/$token');
      await tester.pump();
      _expectGo(router, AppRoutes.mediaDetailsPath(target));
    }
    _links.accept('$_base/resume/$id/$_token');
    await tester.pump();
    _expectGo(router, AppRoutes.watchPath(id), extra: WidgetLaunch.resume);
    expect(modes.first, CatalogMode.tmdb);
    expect(modes.last, CatalogMode.anilist);
    _links.accept('$_base/resume/$id');
    _expectGo(router, AppRoutes.mediaDetailsPath(id));
  });

  testWidgets('no verifier leaves the title accessible without autoplay', (
    tester,
  ) async {
    final router = _attach();
    _links.markNavigationReady(router);
    _links.accept('$_base/resume/anilist:42/$_token');
    _expectGo(router, AppRoutes.mediaDetailsPath('anilist:42'));
  });

  testWidgets(
    'late verification cannot supersede a new activation, route or session',
    (tester) async {
      final modes = <CatalogMode>[];
      var pending = Completer<bool>();
      final router = _attach(modes: modes, authorize: (_, _) => pending.future);
      _links.markNavigationReady(router);
      _links.accept('$_base/resume/tmdb:movie:1/$_token');
      _links.accept('$_base/search');
      pending.complete(true);
      await tester.pump();
      _expectGo(router, AppRoutes.discoverySearch);

      pending = Completer<bool>();
      _links.accept('$_base/resume/tmdb:movie:2/$_token');
      router.go(AppRoutes.settings);
      pending.complete(true);
      await tester.pump();
      _expectGo(router, AppRoutes.settings);

      pending = Completer<bool>();
      _links.accept('$_base/resume/tmdb:movie:3/$_token');
      _links.detachRouter(router);
      _links.attachRouter(
        router,
        setCatalogMode: (mode) async => modes.add(mode),
      );
      _links.markNavigationReady(router);
      pending.complete(true);
      await tester.pump();
      _expectGo(router, AppRoutes.settings);
      expect(modes, isEmpty);
    },
  );
}
