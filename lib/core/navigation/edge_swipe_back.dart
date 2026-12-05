import 'package:flutter/material.dart';

/// Adds an iOS-style "swipe from the left edge to go back" gesture on top of
/// [child].
///
/// This is the shell's fallback for top-level destinations and routes with
/// motion disabled. Native iOS routes handle their own interactive back swipe.
/// Only drags that start within [edgeWidth] of the leading edge are captured.
class EdgeSwipeBack extends StatefulWidget {
  const EdgeSwipeBack({
    required this.child,
    required this.onBack,
    this.enabled = true,
    this.edgeWidth = 24,
    super.key,
  });

  final Widget child;

  /// Invoked once when a completed edge swipe should navigate back.
  final VoidCallback onBack;

  /// When false the gesture strip is not installed and [child] is returned
  /// as-is (e.g. on desktop/TV where pointers aren't touch).
  final bool enabled;

  /// Width of the left-edge region in which a back swipe may begin.
  final double edgeWidth;

  @override
  State<EdgeSwipeBack> createState() => _EdgeSwipeBackState();
}

class _EdgeSwipeBackState extends State<EdgeSwipeBack> {
  // Distance (logical px) the swipe must travel rightwards to count as a back.
  static const double _distanceThreshold = 80;
  // ...or this much horizontal velocity for a quick flick to count.
  static const double _velocityThreshold = 700;

  double _dragExtent = 0;
  double _direction = 1;
  bool _tracking = false;

  void _onStart(DragStartDetails details) {
    _tracking = true;
    _dragExtent = 0;
    _direction = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
  }

  void _onUpdate(DragUpdateDetails details) {
    if (_tracking) _dragExtent += _direction * details.delta.dx;
  }

  void _onEnd(DragEndDetails details) {
    if (!_tracking) return;
    _tracking = false;
    final double velocity = _direction * details.velocity.pixelsPerSecond.dx;
    final bool farEnough = _dragExtent >= _distanceThreshold;
    final bool fastEnough = velocity >= _velocityThreshold && _dragExtent > 0;
    if (farEnough || fastEnough) {
      widget.onBack();
    }
    _dragExtent = 0;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return Stack(
      children: <Widget>[
        widget.child,
        PositionedDirectional(
          start: 0,
          top: 0,
          bottom: 0,
          width: widget.edgeWidth,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: _onStart,
            onHorizontalDragUpdate: _onUpdate,
            onHorizontalDragEnd: _onEnd,
            onHorizontalDragCancel: () => _tracking = false,
          ),
        ),
      ],
    );
  }
}
