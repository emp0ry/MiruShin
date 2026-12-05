import 'package:flutter/cupertino.dart' show CupertinoRouteTransitionMixin;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/app_animations.dart';

enum AppPageMotion { destination, drillIn, immersive }

/// Keeps the route opaque even when its content is moving or has no Scaffold.
class AppPage<T> extends Page<T> {
  const AppPage({
    required this.child,
    this.motion = AppPageMotion.drillIn,
    super.key,
  });

  final Widget child;
  final AppPageMotion motion;

  @override
  Route<T> createRoute(BuildContext context) =>
      _AppPageRoute<T>(settings: this);
}

/// The same route policy for screens opened directly through a Navigator.
Route<T> appPageRoute<T>(WidgetBuilder builder) =>
    _AppPageRoute<T>(builder: builder);

bool usesInteractiveAppBack(BuildContext context) =>
    !kIsWeb &&
    Theme.of(context).platform == TargetPlatform.iOS &&
    !AppAnimations.reduceMotion(context);

class _AppPageRoute<T> extends PageRoute<T> {
  _AppPageRoute({super.settings, this.builder});

  final WidgetBuilder? builder;

  AppPageMotion get _motion => switch (settings) {
    final AppPage<T> page => page.motion,
    _ => AppPageMotion.drillIn,
  };

  @override
  bool get maintainState => true;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration {
    final context = navigator?.context;
    if (context == null ||
        AppAnimations.reduceMotion(context) ||
        _motion != AppPageMotion.drillIn) {
      return Duration.zero;
    }
    return usesInteractiveAppBack(context)
        ? const Duration(milliseconds: 280)
        : AppAnimations.quick;
  }

  @override
  Duration get reverseTransitionDuration {
    final context = navigator?.context;
    return context != null &&
            usesInteractiveAppBack(context) &&
            _motion == AppPageMotion.drillIn
        ? const Duration(milliseconds: 240)
        : Duration.zero;
  }

  @override
  TickerFuture didPush() {
    controller?.duration = transitionDuration;
    return super.didPush();
  }

  @override
  bool didPop(T? result) {
    controller?.reverseDuration = reverseTransitionDuration;
    return super.didPop(result);
  }

  @override
  bool get popGestureEnabled {
    final context = navigator?.context;
    return context != null &&
        _motion != AppPageMotion.immersive &&
        usesInteractiveAppBack(context) &&
        super.popGestureEnabled;
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final child = builder?.call(context) ?? (settings as AppPage<T>).child;
    return Semantics(scopesRoute: true, explicitChildNodes: true, child: child);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final background = _motion == AppPageMotion.immersive
        ? Colors.black
        : Theme.of(context).scaffoldBackgroundColor;
    if (_motion != AppPageMotion.immersive && usesInteractiveAppBack(context)) {
      // Move the incoming iOS page and its surface as one opaque layer.
      // Keeping the covered page stationary also keeps the shell stationary.
      return ClipRect(
        child: CupertinoRouteTransitionMixin.buildPageTransitions<T>(
          this,
          context,
          animation,
          kAlwaysDismissedAnimation,
          ColoredBox(color: background, child: child),
        ),
      );
    }

    if (_motion == AppPageMotion.drillIn &&
        !AppAnimations.reduceMotion(context)) {
      // On other platforms only the new content shifts. Its background covers
      // the entire viewport from the first frame, including during a rapid go().
      final direction = Directionality.of(context) == TextDirection.rtl
          ? -1.0
          : 1.0;
      return ColoredBox(
        color: background,
        child: ClipRect(
          child: AnimatedBuilder(
            animation: animation,
            child: child,
            builder: (context, child) => Transform.translate(
              offset: Offset(
                6 *
                    direction *
                    (1 - AppAnimations.standard.transform(animation.value)),
                0,
              ),
              child: child,
            ),
          ),
        ),
      );
    }

    return ColoredBox(color: background, child: child);
  }
}

/// Artwork takes over the window while retaining the viewer's dialog behavior.
Future<void> showImmersiveArtwork(
  BuildContext context,
  WidgetBuilder content,
) => showGeneralDialog<void>(
  context: context,
  barrierDismissible: true,
  barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
  barrierColor: Colors.black,
  transitionDuration: Duration.zero,
  pageBuilder: (context, _, _) =>
      Material(color: Colors.black, child: content(context)),
);
