import 'package:flutter/material.dart';

import '../../core/platform/overlay_flag.dart';

/// Tells the web page when a menu, sheet or dialog is open, so that an HTML
/// box above the canvas does not cover it.
class OverlayObserver extends NavigatorObserver {
  OverlayObserver({this.onChanged = setOverlayFlag});

  // The root and shell navigators each have an observer.
  static final Set<Route<dynamic>> _open = <Route<dynamic>>{};

  /// Whether a menu or a dialog is over any page.
  static final ValueNotifier<bool> anyOpen = ValueNotifier<bool>(false);

  /// Whether one of them comes from the bottom of the screen.
  static final ValueNotifier<bool> sheetOpen = ValueNotifier<bool>(false);

  final void Function({required bool open}) onChanged;

  /// For a navigator that goes away with its routes still open.
  void release(NavigatorState navigator) {
    for (final Route<dynamic> route in _open.toList()) {
      if (identical(route.navigator, navigator)) _update(route, open: false);
    }
  }

  void _update(Route<dynamic>? route, {required bool open}) {
    if (route is! PopupRoute) return;
    final bool before = _open.isNotEmpty;
    open ? _open.add(route) : _open.remove(route);
    sheetOpen.value = _open.any((route) => route is ModalBottomSheetRoute);
    if (before == _open.isNotEmpty) return;
    onChanged(open: _open.isNotEmpty);
    anyOpen.value = _open.isNotEmpty;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _update(route, open: true);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _update(route, open: false);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _update(route, open: false);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _update(newRoute, open: true);
    _update(oldRoute, open: false);
  }
}
