import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/platform/tv_platform.dart';

abstract class PipController {
  bool get isSupported;
  bool get isInPipMode;
  Stream<bool> get pipModeStream;

  Future<void> enter({
    double aspectRatio = 16 / 9,
    bool isPlaying = true,
    bool hasNext = false,
  });

  Future<void> updateParams({required bool isPlaying, required bool hasNext});

  /// Leaves PiP. A window that was full screen before becomes so again unless
  /// [fullscreen] is false.
  Future<void> bringToForeground({bool fullscreen = true});

  /// Begin an OS-driven move of the mini-player window (desktop PiP only).
  Future<void> startWindowMove() async {}

  /// Current window rect in physical pixels, or null if unavailable.
  Future<Rect?> windowPhysicalRect() async => null;

  /// Move + resize the mini-player window (physical pixels). Desktop PiP only.
  Future<void> setWindowPhysicalRect(Rect rect) async {}

  void dispose();
}

// Unsupported stub

class UnsupportedPipController implements PipController {
  const UnsupportedPipController();

  @override
  bool get isSupported => false;

  @override
  bool get isInPipMode => false;

  @override
  Stream<bool> get pipModeStream => const Stream<bool>.empty();

  @override
  Future<void> enter({
    double aspectRatio = 16 / 9,
    bool isPlaying = true,
    bool hasNext = false,
  }) async {}

  @override
  Future<void> updateParams({
    required bool isPlaying,
    required bool hasNext,
  }) async {}

  @override
  Future<void> bringToForeground({bool fullscreen = true}) async {}

  @override
  Future<void> startWindowMove() async {}

  @override
  Future<Rect?> windowPhysicalRect() async => null;

  @override
  Future<void> setWindowPhysicalRect(Rect rect) async {}

  @override
  void dispose() {}
}

// Android implementation

class AndroidPipController implements PipController {
  static const MethodChannel _ch = MethodChannel('mirushin/pip');

  final StreamController<bool> _pipModeCtrl =
      StreamController<bool>.broadcast();
  bool _inPip = false;

  AndroidPipController() {
    _ch.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'pipModeChanged') {
        _inPip = call.arguments == true;
        _pipModeCtrl.add(_inPip);
      }
    });
  }

  // Picture-in-Picture is intentionally disabled on Android TV: the leanback
  // experience is full-screen and a floating PiP window is undesirable there.
  // Regular Android phones/tablets keep PiP.
  @override
  bool get isSupported => !TvPlatform.isAndroidTv;

  @override
  bool get isInPipMode => _inPip;

  @override
  Stream<bool> get pipModeStream => _pipModeCtrl.stream;

  @override
  Future<void> enter({
    double aspectRatio = 16 / 9,
    bool isPlaying = true,
    bool hasNext = false,
  }) async {
    if (TvPlatform.isAndroidTv) return;
    // Clamp to Android's valid Rational range (1-239 for both w/h).
    // We express the ratio as (ratio*100 / 100) to get integer numerator/denom.
    final int w = (aspectRatio * 100).round().clamp(1, 23900);
    const int h = 100;
    try {
      await _ch.invokeMethod<void>('enter', <String, Object>{
        'ratioW': w,
        'ratioH': h,
        'isPlaying': isPlaying,
        'hasNext': hasNext,
      });
    } on PlatformException {
      // PiP is unavailable or permission was denied.
    }
  }

  @override
  Future<void> updateParams({
    required bool isPlaying,
    required bool hasNext,
  }) async {
    try {
      await _ch.invokeMethod<void>('updateParams', <String, Object>{
        'isPlaying': isPlaying,
        'hasNext': hasNext,
      });
    } on PlatformException {
      // PiP parameter updates are best effort after the window closes.
    }
  }

  @override
  Future<void> bringToForeground({bool fullscreen = true}) async {
    try {
      await _ch.invokeMethod<void>('bringToForeground');
    } on PlatformException {
      // The app may already be in the foreground.
    }
  }

  @override
  Future<void> startWindowMove() async {}

  @override
  Future<Rect?> windowPhysicalRect() async => null;

  @override
  Future<void> setWindowPhysicalRect(Rect rect) async {}

  @override
  void dispose() {
    _pipModeCtrl.close();
  }
}

// Desktop (Windows) implementation
//
// There is no OS-level PiP on Windows, so instead of spinning up a
// second video engine, we shrink the *main* application window into a small
// always-on-top "mini player". The current engine keeps decoding, just as OS
// PiP reuses one player. All window manipulation goes
// through the existing `mirushin/window` MethodChannel implemented natively.

class DesktopPipController implements PipController {
  static const MethodChannel _win = MethodChannel('mirushin/window');

  final StreamController<bool> _pipModeCtrl =
      StreamController<bool>.broadcast();
  bool _inPip = false;
  Future<void>? _entering;
  Future<void>? _leaving;

  // Kept for the next time. Height derives from the video.
  double? _width;

  // Saved window state to restore on exit.
  Map<String, int>? _savedRect;
  bool _wasFullscreen = false;

  @override
  bool get isSupported => true;

  @override
  bool get isInPipMode => _inPip;

  @override
  Stream<bool> get pipModeStream => _pipModeCtrl.stream;

  void _setInPip(bool inPip) {
    _inPip = inPip;
    if (!_pipModeCtrl.isClosed) _pipModeCtrl.add(inPip);
  }

  @override
  Future<void> enter({
    double aspectRatio = 16 / 9,
    bool isPlaying = true,
    bool hasNext = false,
  }) async {
    if (_inPip) return;
    // Told first: the small window has no room for the player's own controls.
    _setInPip(true);
    final Future<bool> entering = _shrink(aspectRatio);
    _entering = entering;
    if (!await entering) await bringToForeground();
  }

  Future<bool> _shrink(double aspectRatio) async {
    try {
      // Leave fullscreen first; a fullscreen window cannot be made small.
      _wasFullscreen = await _win.invokeMethod<bool>('isFullscreen') ?? false;
      if (_wasFullscreen) {
        await _win.invokeMethod<void>('setFullscreen', false);
      }

      // Remember where the window was so we can put it back.
      final Rect? rect = await windowPhysicalRect();
      if (rect != null) _savedRect = _rectArguments(rect);

      // Strip the title bar / window frame first so the mini-player is a clean
      // borderless video surface, then size it to the client area.
      await _win.invokeMethod<void>('setBorderless', true);

      final double scale =
          WidgetsBinding
              .instance
              .platformDispatcher
              .implicitView
              ?.devicePixelRatio ??
          1;
      final double width = _width ?? math.max(480, 360 * scale);
      // Much taller or wider pictures get bars: the buttons need the room.
      final double ratio = (aspectRatio > 0 ? aspectRatio : 16 / 9).clamp(
        4 / 3,
        2.4,
      );
      await _win.invokeMethod<void>('setWindowSize', <String, int>{
        'width': width.round(),
        'height': (width / ratio).round(),
      });
      await _win.invokeMethod<void>('moveToCorner');
      await _win.invokeMethod<void>('setAlwaysOnTop', true);
      return true;
    } on PlatformException {
      // Stay in normal mode when window manipulation is unavailable.
    } on MissingPluginException {
      // Channel not wired on this platform.
    }
    return false;
  }

  @override
  Future<void> updateParams({
    required bool isPlaying,
    required bool hasNext,
  }) async {
    // Desktop mini-player has no separate OS control surface to update.
  }

  @override
  Future<void> bringToForeground({bool fullscreen = true}) async {
    if (!_inPip) return;
    await (_leaving ??= _restore(
      fullscreen: fullscreen,
    ).whenComplete(() => _leaving = null));
  }

  Future<void> _restore({required bool fullscreen}) async {
    try {
      await _entering;
      await _win.invokeMethod<void>('setAlwaysOnTop', false);
      // Restore the title bar / window frame before putting the window back.
      await _win.invokeMethod<void>('setBorderless', false);
      final Map<String, int>? rect = _savedRect;
      if (rect != null) {
        await _win.invokeMethod<void>('setWindowRect', rect);
      }
      if (_wasFullscreen && fullscreen) {
        await _win.invokeMethod<void>('setFullscreen', true);
      }
    } on PlatformException {
      // Restoring the window is best effort.
    } on MissingPluginException {
      // Desktop PiP is unavailable on this platform build.
    } finally {
      _savedRect = null;
      _wasFullscreen = false;
      _entering = null;
      _setInPip(false);
    }
  }

  @override
  Future<void> startWindowMove() async {
    if (!_inPip) return;
    try {
      await _win.invokeMethod<void>('startWindowDrag');
    } on PlatformException {
      // Window dragging is best effort.
    } on MissingPluginException {
      // Desktop window dragging is unavailable on this platform build.
    }
  }

  @override
  Future<Rect?> windowPhysicalRect() async {
    try {
      final Map<Object?, Object?>? rect = await _win
          .invokeMethod<Map<Object?, Object?>>('getWindowRect');
      if (rect == null) return null;
      double at(String key) => (rect[key] as num?)?.toDouble() ?? 0;
      final Rect window = Rect.fromLTWH(
        at('x'),
        at('y'),
        at('width'),
        at('height'),
      );
      return window.isEmpty ? null : window;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> setWindowPhysicalRect(Rect rect) async {
    if (!_inPip || _leaving != null) return;
    _width = rect.width;
    try {
      await _win.invokeMethod<void>('setWindowRect', _rectArguments(rect));
    } on PlatformException {
      // The PiP window may have closed before the resize completed.
    } on MissingPluginException {
      // Desktop window resizing is unavailable on this platform build.
    }
  }

  Map<String, int> _rectArguments(Rect rect) => <String, int>{
    'x': rect.left.round(),
    'y': rect.top.round(),
    'width': rect.width.round(),
    'height': rect.height.round(),
  };

  @override
  void dispose() {
    _pipModeCtrl.close();
  }
}

// Provider

final Provider<PipController> pipControllerProvider = Provider<PipController>((
  Ref ref,
) {
  if (defaultTargetPlatform == TargetPlatform.android) {
    final AndroidPipController ctrl = AndroidPipController();
    ref.onDispose(ctrl.dispose);
    return ctrl;
  }
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    final DesktopPipController ctrl = DesktopPipController();
    ref.onDispose(ctrl.dispose);
    return ctrl;
  }
  return const UnsupportedPipController();
});

/// Whether the app's own window is the small player (Windows).
final NotifierProvider<WindowPip, bool> windowPipProvider =
    NotifierProvider<WindowPip, bool>(WindowPip.new);

class WindowPip extends Notifier<bool> {
  @override
  bool build() {
    final PipController pip = ref.watch(pipControllerProvider);
    if (pip is! DesktopPipController) return false;
    final StreamSubscription<bool> changes = pip.pipModeStream.listen(
      (bool inPip) => state = inPip,
    );
    ref.onDispose(changes.cancel);
    return pip.isInPipMode;
  }
}
