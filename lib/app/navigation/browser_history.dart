import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

/// A local Navigator.pop must unwind the browser entry for the page it
/// dismissed. Reporting the parent's URL as a new visit would make the next
/// browser Back reopen the page we just closed.
RouterConfig<RouteMatchList> browserRouterConfig(
  GoRouter router,
  void Function(int) move,
) => RouterConfig(
  routeInformationProvider: _BrowserHistory(router, move),
  routeInformationParser: router.routeInformationParser,
  routerDelegate: router.routerDelegate,
  backButtonDispatcher: router.backButtonDispatcher,
);

typedef _Visit = ({ValueKey<String> page, Uri uri});

class _BrowserHistory extends RouteInformationProvider {
  _BrowserHistory(this.router, this.move);

  final GoRouter router;
  final void Function(int) move;
  GoRouteInformationProvider get _provider => router.routeInformationProvider;

  @override
  RouteInformation get value => _provider.value;

  @override
  void addListener(VoidCallback listener) => _provider.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _provider.removeListener(listener);

  // Only track the current run of drill-ins. Never traverse an unknown
  // history entry (e.g. an external referrer or a freshly loaded deep link).
  final _visits = <_Visit>[];
  int _index = -1;
  RouteInformation? _reported;

  @override
  void routerReportsNewRouteInformation(
    RouteInformation info, {
    RouteInformationReportingType type = RouteInformationReportingType.none,
  }) {
    final leaf = router.routerDelegate.currentConfiguration.lastOrNull;
    if (leaf == null) {
      _visits.clear();
      _index = -1;
    } else {
      final visit = (page: leaf.pageKey, uri: info.uri);
      final incoming = value.state;
      if (incoming is! RouteInformationState && !identical(value, _reported)) {
        // Back/Forward from the browser has already moved the history cursor.
        // A local pop has already selected the correct occurrence, even if
        // the user visited the same tab several times on this page.
        if (_index < 0 || _visits[_index] != visit) {
          _index = _visits.indexOf(visit);
          if (_index < 0 || _visits.lastIndexOf(visit) != _index) {
            _reset(visit);
          }
        }
      } else if (_index < 0 || visit != _visits[_index]) {
        final localPop =
            incoming is! RouteInformationState ||
            incoming.type == NavigatingType.restore;
        if (localPop && _index > 0) {
          var parent = _index - 1;
          while (parent >= 0 && _visits[parent].page == _visits[_index].page) {
            parent--;
          }
          if (parent >= 0 && _visits[parent] == visit) {
            final delta = parent - _index;
            _index = parent;
            move(delta);
            return;
          }
        }
        if (leaf is ImperativeRouteMatch &&
            _index >= 0 &&
            type != RouteInformationReportingType.neglect) {
          _visits.removeRange(_index + 1, _visits.length);
          _visits.add(visit);
          _index++;
        } else {
          _reset(visit);
        }
      }
    }
    _provider.routerReportsNewRouteInformation(info, type: type);
    _reported = value;
  }

  void _reset(_Visit visit) {
    _visits
      ..clear()
      ..add(visit);
    _index = 0;
  }
}
