import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Image chapters use horizontal drags at the edge to turn pages. Text chapters
/// and all non-gesture ways of leaving the route retain normal navigation.
class ReaderPageRoute<T> extends MaterialPageRoute<T> {
  ReaderPageRoute({required super.builder});

  VoidCallback? onLeftSwipe;
  late final _edge = _ReaderEdgeGesture(this);

  @override
  bool get popGestureEnabled {
    if (_edge.paging) return false;
    final context = navigator?.context;
    if (onLeftSwipe != null &&
        context != null &&
        Theme.of(context).platform == TargetPlatform.iOS) {
      return false;
    }
    return super.popGestureEnabled;
  }

  @override
  void install() {
    super.install();
    // Observe before Material's predictive transition checks popGestureEnabled.
    WidgetsBinding.instance.addObserver(_edge);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(_edge);
    super.dispose();
  }
}

// Android can still deliver a predictive gesture outside the area it lets
// an app reserve. Only claim touch gestures coming from the left.
class _ReaderEdgeGesture with WidgetsBindingObserver {
  _ReaderEdgeGesture(this.route);

  final ReaderPageRoute<Object?> route;
  bool paging = false;

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    paging =
        route.isCurrent &&
        route.onLeftSwipe != null &&
        !backEvent.isButtonEvent &&
        backEvent.swipeEdge == SwipeEdge.left;
    return paging;
  }

  @override
  void handleCancelBackGesture() => paging = false;

  @override
  void handleCommitBackGesture() {
    if (paging && route.isCurrent) route.onLeftSwipe?.call();
    paging = false;
  }
}
