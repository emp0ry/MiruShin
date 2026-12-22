import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/localization/app_localizations.dart';
import '../../application/playback_controller.dart';

/// Lets non-pointer controls reuse the gesture overlay's accumulated seek
/// feedback without duplicating its timer or presentation state.
class GestureOverlayController {
  _GestureOverlayState? _state;

  void showSeekFeedback(Duration delta) {
    _state?._showSeekText(delta, backward: delta.isNegative);
  }

  void _attach(_GestureOverlayState state) => _state = state;

  void _detach(_GestureOverlayState state) {
    if (identical(_state, state)) _state = null;
  }
}

class GestureOverlay extends ConsumerStatefulWidget {
  const GestureOverlay({
    required this.child,
    required this.onTap,
    required this.onActivity,
    required this.seekInterval,
    required this.isMobile,
    required this.isZoomed,
    required this.horizontalSwipeSeekEnabled,
    required this.onToggleFullscreen,
    required this.onTogglePlay,
    required this.onZoomChanged,
    this.controller,
    this.enableGestures = true,
    super.key,
  });

  final Widget child;
  final VoidCallback onTap;
  final VoidCallback onActivity;
  final Duration seekInterval;
  final bool isMobile;
  final bool isZoomed;
  final bool horizontalSwipeSeekEnabled;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onTogglePlay;
  final ValueChanged<bool> onZoomChanged;
  final GestureOverlayController? controller;

  /// When false (e.g. Windows mini-player PiP) all tap/drag/double-tap/seek/
  /// gestures are disabled so the surface can be used purely to drag and resize
  /// the small window.
  final bool enableGestures;

  @override
  ConsumerState<GestureOverlay> createState() => _GestureOverlayState();
}

class _GestureOverlayState extends ConsumerState<GestureOverlay> {
  static const Duration _singleTapDelay = Duration(milliseconds: 220);
  static const Duration _multiTapSeekWindow = Duration(milliseconds: 900);
  static const Duration _pinchSuppressDelay = Duration(milliseconds: 120);
  static const double _pinchActivationScale = 1.14;

  String? _chip;
  String? _seekText;
  Alignment _seekAlignment = Alignment.centerRight;
  Timer? _chipTimer;
  Timer? _singleTapTimer;
  Timer? _pinchSuppressTimer;
  Duration _seekChipAccum = Duration.zero;
  double _hAccum = 0;
  bool _temporarySpeedActive = false;
  bool _temporarySpeedPressing = false;
  bool _pinchActive = false;
  bool _pinchHandled = false;
  bool _suppressPointerGestures = false;
  bool? _pendingTapBackward;
  DateTime? _pendingTapAt;
  bool? _lastSeekBackward;
  DateTime? _lastSeekTapAt;
  double? _pinchStartDistance;
  double _trackpadPinchScale = 1.0;
  final Map<int, Offset> _activePinchPointers = <int, Offset>{};

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
  }

  @override
  void didUpdateWidget(covariant GestureOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    _chipTimer?.cancel();
    _singleTapTimer?.cancel();
    _pinchSuppressTimer?.cancel();
    if (_temporarySpeedActive) {
      unawaited(
        ref.read(playbackControllerProvider.notifier).endTemporarySpeed(),
      );
    }
    super.dispose();
  }

  bool _isTouchPointer(PointerDeviceKind kind) =>
      kind == PointerDeviceKind.touch ||
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus ||
      kind == PointerDeviceKind.unknown;

  void _notifyActivityIfControlsVisible() {
    if (ref.read(playbackControllerProvider).controlsVisible) {
      widget.onActivity();
    }
  }

  void _cancelPendingTap() {
    _singleTapTimer?.cancel();
    _pendingTapBackward = null;
    _pendingTapAt = null;
    _lastSeekBackward = null;
    _lastSeekTapAt = null;
  }

  void _showChip(String text) {
    _chipTimer?.cancel();
    _seekChipAccum = Duration.zero;
    setState(() {
      _chip = text;
      _seekText = null;
    });
    _chipTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _chip = null);
    });
  }

  void _showSeekText(Duration delta, {required bool backward}) {
    _chipTimer?.cancel();
    _seekChipAccum += delta;
    final int seconds = _seekChipAccum.inSeconds.abs();
    final String sign;
    if (seconds == 0) {
      sign = '';
    } else {
      sign = _seekChipAccum.isNegative ? '-' : '+';
    }
    setState(() {
      _chip = null;
      _seekText = '$sign${context.tf('{count}s', {'count': seconds})}';
      _seekAlignment = backward
          ? const Alignment(-0.88, 0)
          : const Alignment(0.88, 0);
    });
    _chipTimer = Timer(const Duration(milliseconds: 900), () {
      _seekChipAccum = Duration.zero;
      if (mounted) setState(() => _seekText = null);
    });
  }

  void _startTemporarySpeed() {
    if (_temporarySpeedActive || _temporarySpeedPressing) return;
    _temporarySpeedPressing = true;
    unawaited(
      ref.read(playbackControllerProvider.notifier).beginTemporarySpeed().then((
        bool started,
      ) {
        if (!mounted || !started || !_temporarySpeedPressing) {
          if (started) {
            unawaited(
              ref.read(playbackControllerProvider.notifier).endTemporarySpeed(),
            );
          }
          return;
        }
        _temporarySpeedActive = true;
      }),
    );
  }

  void _endTemporarySpeed() {
    _temporarySpeedPressing = false;
    if (!_temporarySpeedActive) return;
    _temporarySpeedActive = false;
    unawaited(
      ref.read(playbackControllerProvider.notifier).endTemporarySpeed(),
    );
  }

  void _beginPinchGesture() {
    _pinchSuppressTimer?.cancel();
    _pinchActive = true;
    _pinchHandled = false;
    _suppressPointerGestures = true;
    _cancelPendingTap();
    _endTemporarySpeed();
  }

  void _endPinchGesture() {
    _pinchActive = false;
    _pinchHandled = false;
    _pinchStartDistance = null;
    _trackpadPinchScale = 1.0;
    _pinchSuppressTimer?.cancel();
    _pinchSuppressTimer = Timer(_pinchSuppressDelay, () {
      if (mounted) {
        _suppressPointerGestures = false;
      }
    });
  }

  double? _currentTouchPinchDistance() {
    if (_activePinchPointers.length < 2) return null;
    final Iterator<Offset> points = _activePinchPointers.values.iterator;
    points.moveNext();
    final Offset first = points.current;
    points.moveNext();
    return (points.current - first).distance;
  }

  void _handlePinchScale(double scale) {
    if (_pinchHandled) return;
    if (scale >= _pinchActivationScale) {
      _applyZoomGesture(zoomed: true);
    } else if (scale <= 1 / _pinchActivationScale) {
      _applyZoomGesture(zoomed: false);
    }
  }

  void _applyZoomGesture({required bool zoomed}) {
    _pinchHandled = true;
    if (widget.isZoomed != zoomed) {
      widget.onZoomChanged(zoomed);
    }
    _showChip(zoomed ? 'Zoom' : 'Normal');
  }

  void _handlePointerDown(PointerDownEvent event) {
    _notifyActivityIfControlsVisible();
    if (!_isTouchPointer(event.kind)) return;
    _activePinchPointers[event.pointer] = event.localPosition;
    if (_activePinchPointers.length == 2) {
      _pinchStartDistance = _currentTouchPinchDistance();
      _beginPinchGesture();
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    _notifyActivityIfControlsVisible();
    if (!_activePinchPointers.containsKey(event.pointer)) return;
    _activePinchPointers[event.pointer] = event.localPosition;
    final double? startDistance = _pinchStartDistance;
    final double? currentDistance = _currentTouchPinchDistance();
    if (startDistance == null ||
        currentDistance == null ||
        startDistance < 16) {
      return;
    }
    _handlePinchScale(currentDistance / startDistance);
  }

  void _handlePointerEnd(PointerEvent event) {
    _notifyActivityIfControlsVisible();
    if (!_activePinchPointers.containsKey(event.pointer)) return;
    _activePinchPointers.remove(event.pointer);
    if (_activePinchPointers.length >= 2) {
      _pinchStartDistance = _currentTouchPinchDistance();
      _pinchHandled = false;
      return;
    }
    if (_pinchActive) {
      _endPinchGesture();
    }
  }

  void _handlePointerPanZoomStart(PointerPanZoomStartEvent event) {
    _notifyActivityIfControlsVisible();
    _trackpadPinchScale = 1.0;
    _beginPinchGesture();
  }

  void _handlePointerPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    _notifyActivityIfControlsVisible();
    _trackpadPinchScale = event.scale;
    _handlePinchScale(_trackpadPinchScale);
  }

  void _handlePointerPanZoomEnd(PointerPanZoomEndEvent event) {
    _notifyActivityIfControlsVisible();
    if (_pinchActive) {
      _endPinchGesture();
    }
  }

  void _performMobileSeek({required bool backward}) {
    final Duration delta = backward
        ? -widget.seekInterval
        : widget.seekInterval;
    ref
        .read(playbackControllerProvider.notifier)
        .seekBy(delta, flushDelay: Duration.zero);
    _lastSeekBackward = backward;
    _lastSeekTapAt = DateTime.now();
    _pendingTapBackward = null;
    _pendingTapAt = null;
    _showSeekText(delta, backward: backward);
  }

  void _handleMobileTap(TapUpDetails details) {
    if (_suppressPointerGestures) return;
    final double width = MediaQuery.sizeOf(context).width;
    final bool backward = details.localPosition.dx < width / 2;
    final DateTime now = DateTime.now();
    final DateTime? lastSeekAt = _lastSeekTapAt;
    final bool continuesSeek =
        _lastSeekBackward == backward &&
        lastSeekAt != null &&
        now.difference(lastSeekAt) <= _multiTapSeekWindow;
    if (continuesSeek) {
      _singleTapTimer?.cancel();
      _performMobileSeek(backward: backward);
      return;
    }

    final DateTime? pendingAt = _pendingTapAt;
    final bool completesDoubleTap =
        _pendingTapBackward == backward &&
        pendingAt != null &&
        now.difference(pendingAt) <= _singleTapDelay;
    if (completesDoubleTap) {
      _singleTapTimer?.cancel();
      _performMobileSeek(backward: backward);
      return;
    }

    _singleTapTimer?.cancel();
    _pendingTapBackward = backward;
    _pendingTapAt = now;
    _singleTapTimer = Timer(_singleTapDelay, () {
      _pendingTapBackward = null;
      _pendingTapAt = null;
      _lastSeekBackward = null;
      _lastSeekTapAt = null;
      if (mounted) widget.onTap();
    });
  }

  void _handleDesktopTap() {
    if (_suppressPointerGestures) return;
    widget.onTogglePlay();
  }

  void _handleDesktopDoubleTap() {
    if (_suppressPointerGestures) return;
    widget.onToggleFullscreen();
  }

  @override
  Widget build(BuildContext context) {
    // Long press is disabled when controls are visible so the gesture recognizer
    // doesn't enter the arena against the seek slider's drag recognizer (which
    // would cancel the slider drag after 500 ms hold).
    final bool controlsVisible = ref
        .watch(playbackControllerProvider)
        .controlsVisible;
    if (!widget.enableGestures) {
      // The PiP child layer owns dragging and resizing, so player gestures are disabled.
      return widget.child;
    }
    return Listener(
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerEnd,
      onPointerCancel: _handlePointerEnd,
      onPointerSignal: (_) => _notifyActivityIfControlsVisible(),
      onPointerPanZoomStart: _handlePointerPanZoomStart,
      onPointerPanZoomUpdate: _handlePointerPanZoomUpdate,
      onPointerPanZoomEnd: _handlePointerPanZoomEnd,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.isMobile ? null : _handleDesktopTap,
        onTapUp: widget.isMobile ? _handleMobileTap : null,
        onLongPressStart: controlsVisible
            ? null
            : (_) {
                if (!_suppressPointerGestures) {
                  _startTemporarySpeed();
                }
              },
        onLongPressEnd: controlsVisible ? null : (_) => _endTemporarySpeed(),
        onLongPressCancel: controlsVisible ? null : _endTemporarySpeed,
        onDoubleTap: widget.isMobile ? null : _handleDesktopDoubleTap,
        onHorizontalDragStart: widget.horizontalSwipeSeekEnabled
            ? (_) {
                if (_suppressPointerGestures) return;
                _hAccum = 0;
              }
            : null,
        onHorizontalDragUpdate: widget.horizontalSwipeSeekEnabled
            ? (DragUpdateDetails d) {
                if (_suppressPointerGestures) return;
                _hAccum += d.delta.dx;
                final int secs = (_hAccum / 8).round() * 2;
                _showChip(
                  '${secs >= 0 ? '+' : ''}${context.tf('{count}s', {'count': secs})}',
                );
              }
            : null,
        onHorizontalDragEnd: widget.horizontalSwipeSeekEnabled
            ? (_) {
                if (_suppressPointerGestures) {
                  _hAccum = 0;
                  return;
                }
                final int secs = (_hAccum / 8).round() * 2;
                if (secs != 0) {
                  ref
                      .read(playbackControllerProvider.notifier)
                      .seekBy(Duration(seconds: secs));
                }
                _hAccum = 0;
              }
            : null,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            widget.child,
            if (_chip != null)
              Center(
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: .72),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      _chip!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            if (_seekText != null)
              Positioned.fill(
                child: Align(
                  alignment: _seekAlignment,
                  child: IgnorePointer(
                    child: Text(
                      _seekText!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
