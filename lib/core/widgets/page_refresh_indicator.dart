import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Pull to refresh, including wheel and trackpad scroll signals that Flutter
/// clamps at the edge without sending drag notifications.
class PageRefreshIndicator extends StatefulWidget {
  const PageRefreshIndicator({
    required this.onRefresh,
    required this.child,
    super.key,
  });

  final RefreshCallback onRefresh;
  final Widget child;

  @override
  State<PageRefreshIndicator> createState() => _PageRefreshIndicatorState();
}

class _PageRefreshIndicatorState extends State<PageRefreshIndicator> {
  static const _gestureGap = Duration(milliseconds: 250);
  static const _threshold = 140.0;

  final _indicator = GlobalKey<RefreshIndicatorState>();
  bool _atTop = false;
  Duration? _lastSignal;
  double _distance = 0;
  bool _blocked = false;

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final previous = _lastSignal;
    _lastSignal = event.timeStamp;
    if (previous == null || event.timeStamp - previous > _gestureGap) {
      _distance = 0;
      _blocked = false;
    }

    // Momentum from scrolling up the page must not count as a new pull.
    final delta = event.scrollDelta;
    final keyboard = HardwareKeyboard.instance;
    if (!_atTop ||
        -delta.dy <= delta.dx.abs() ||
        keyboard.isShiftPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed) {
      _blocked = true;
    }
    if (_blocked) return;

    // Let inner scrollables consume the event first.
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      _distance -= delta.dy;
      if (_distance >= _threshold) {
        _blocked = true;
        _indicator.currentState?.show();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerSignal: _onSignal,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 &&
              notification.metrics.axis == Axis.vertical) {
            _atTop = notification.metrics.extentBefore == 0;
          }
          return false;
        },
        child: RefreshIndicator(
          key: _indicator,
          onRefresh: widget.onRefresh,
          notificationPredicate: (notification) {
            if (notification.depth != 0 ||
                notification.metrics.axis != Axis.vertical) {
              return false;
            }
            _atTop = notification.metrics.extentBefore == 0;
            return true;
          },
          child: widget.child,
        ),
      ),
    );
  }
}
