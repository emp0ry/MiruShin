import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation/overlay_observer.dart';
import '../../../app/theme/app_animations.dart';
import '../../../app/theme/app_radius.dart';
import '../../../core/responsive/app_breakpoints.dart';
import '../application/playback_controller.dart';
import '../application/player_host.dart';
import '../application/player_settings.dart';
import '../data/pip_controller.dart';
import '../domain/player_models.dart';
import '../engine/player_engine.dart';
import 'playback_theme.dart';
import 'player_page.dart';

/// Opens the player from a page. Completes with what the user asked for next,
/// or null once the player is closed.
Future<Object?> openPlayer(
  BuildContext context,
  Object args, {
  Object? tag,
  PlayerHandoff? handoff,
}) => ProviderScope.containerOf(context, listen: false)
    .read(playerHostProvider.notifier)
    .open(args, router: GoRouter.of(context), tag: tag, handoff: handoff);

/// The route the full player stands over.
class PlayerAnchor extends ConsumerStatefulWidget {
  const PlayerAnchor({super.key});

  @override
  ConsumerState<PlayerAnchor> createState() => _PlayerAnchorState();
}

class _PlayerAnchorState extends ConsumerState<PlayerAnchor>
    implements PlayerHostAnchor {
  late final PlayerHost _host;
  bool? _current;

  @override
  void initState() {
    super.initState();
    _host = ref.read(playerHostProvider.notifier)..anchorReady(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool current = ModalRoute.isCurrentOf(context) ?? true;
    if (_current == current) return;
    _current = current;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _current == current) {
        _host.anchorChanged(this, current: current);
      }
    });
  }

  @override
  void dispose() {
    unawaited(Future<void>.microtask(() => _host.anchorGone(this)));
    super.dispose();
  }

  @override
  void leave() {
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      GoRouter.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: false,
    onPopInvokedWithResult: (bool didPop, _) {
      if (!didPop) _host.back();
    },
    child: const ColoredBox(color: Colors.black, child: SizedBox.expand()),
  );
}

/// Holds the one player of the app over all pages: the whole area, or a window
/// the user can move around while using the pages.
///
/// The player keeps its place in the tree either way. Moving a video to
/// another parent pauses it in browsers and restarts it elsewhere.
class PlayerHostLayer extends ConsumerStatefulWidget {
  const PlayerHostLayer({required this.router, super.key});

  final GoRouter router;

  @override
  ConsumerState<PlayerHostLayer> createState() => _PlayerHostLayerState();
}

class _PlayerHostLayerState extends ConsumerState<PlayerHostLayer>
    with TickerProviderStateMixin {
  static const double _magnet = 56;
  static const double _minWidth = 200;

  late final PlayerHost _host;

  // 0 is the full player, 1 the window.
  late final AnimationController _size;
  late final AnimationController _move;
  Alignment _place = Alignment.bottomRight;
  Alignment _from = Alignment.bottomRight;

  // Where the window returns once a menu that would be under it has closed.
  Alignment? _home;
  double _aspect = 16 / 9;
  PlayerEngine? _engine;

  // Set while the user changes the size, and kept in the settings afterwards.
  double? _width;
  Rect _held = Rect.zero;
  Offset _heldAt = Offset.zero;
  bool _byTrackpad = false;

  Alignment get _shown => _move.isAnimating
      ? Alignment.lerp(
          _from,
          _place,
          AppAnimations.standard.transform(_move.value),
        )!
      : _place;

  @override
  void initState() {
    super.initState();
    _size = AnimationController(vsync: this);
    _move = AnimationController(vsync: this, duration: AppAnimations.medium);
    _host = ref.read(playerHostProvider.notifier)
      ..attach(widget.router)
      ..onFailed = _tellFailed;
    OverlayObserver.anyOpen.addListener(_menuChanged);
    OverlayObserver.sheetOpen.addListener(_menuChanged);
  }

  @override
  void dispose() {
    OverlayObserver.anyOpen.removeListener(_menuChanged);
    OverlayObserver.sheetOpen.removeListener(_menuChanged);
    _engine?.state.removeListener(_readAspect);
    _host
      ..detach(widget.router)
      ..onFailed = null;
    _size.dispose();
    _move.dispose();
    super.dispose();
  }

  void _tellFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.t('Next episode failed'))));
  }

  void _stateChanged(PlayerHostState? before, PlayerHostState now) {
    if (ref.read(windowPipProvider) && (!now.active || now.small)) {
      // The pages need the whole window.
      unawaited(
        ref.read(pipControllerProvider).bringToForeground(fullscreen: false),
      );
    }
    if (!now.active) return;
    final double target = now.small ? 1 : 0;
    if (before == null || !before.active) {
      _home = null;
      _size.value = target;
      return;
    }
    if (before.small == now.small) return;
    unawaited(_resize(target));
  }

  Future<void> _resize(double target) async {
    final Duration duration = AppAnimations.duration(
      context,
      const Duration(milliseconds: 320),
    );
    if (duration == Duration.zero) {
      _size.value = target;
    } else {
      try {
        await _size
            .animateTo(
              target,
              duration: duration,
              curve: AppAnimations.standard,
            )
            .orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (mounted && target == 0) _host.expanded();
  }

  void _follow(PlayerEngine? engine) {
    if (identical(_engine, engine)) return;
    _engine?.state.removeListener(_readAspect);
    _engine = engine;
    engine?.state.addListener(_readAspect);
    final double? aspect = _aspectOf(engine);
    if (aspect != null) _aspect = aspect;
  }

  double? _aspectOf(PlayerEngine? engine) {
    final PlayerEngineState? state = engine?.state.value;
    // Taller or wider pictures get bars: the buttons need the room.
    return state == null || !state.isInitialized || state.aspectRatio <= 0
        ? null
        : state.aspectRatio.clamp(4 / 3, 1.9);
  }

  void _readAspect() {
    final double? aspect = _aspectOf(_engine);
    if (!mounted || aspect == null || (aspect - _aspect).abs() < .01) return;
    setState(() => _aspect = aspect);
  }

  /// Keeps the window off a menu that comes from the bottom, where the window
  /// usually is. A phone has no room beside other menus either.
  void _menuChanged() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !ref.read(playerHostProvider).small) return;
      final Alignment? home = _home;
      final bool inTheWay =
          OverlayObserver.sheetOpen.value ||
          (_compact(context) && OverlayObserver.anyOpen.value);
      if (!inTheWay) {
        _home = null;
        if (home != null) _moveTo(home);
      } else if (home == null) {
        final Alignment place = _place;
        _moveTo(Alignment(place.x, -1));
        _home = place;
      }
    });
  }

  bool _compact(BuildContext context) =>
      AppBreakpoints.classify(MediaQuery.sizeOf(context).width) ==
      WindowSizeClass.compact;

  void _moveTo(Alignment place) {
    setState(() {
      _from = _shown;
      _place = place;
    });
    if (AppAnimations.reduceMotion(context)) {
      _move.value = 1;
    } else {
      unawaited(_move.forward(from: 0));
    }
  }

  ({Rect room, Size size}) _measure(BuildContext context) {
    final MediaQueryData media = MediaQuery.of(context);
    final bool compact = _compact(context);
    final double margin = compact ? 10 : 20;
    final double navigation = compact
        ? media.padding.bottom + (NavigationBarTheme.of(context).height ?? 80)
        : media.padding.bottom;
    final Rect room = Rect.fromLTRB(
      media.padding.left + margin,
      media.padding.top + margin,
      media.size.width - media.padding.right - margin,
      media.size.height -
          math.max(navigation, media.viewInsets.bottom) -
          margin,
    );
    final double usual = compact
        ? (media.size.width * .58).clamp(_minWidth, 300)
        : (media.size.width * .27).clamp(300, 440);
    final double width =
        (_width ?? ref.read(playerSettingsProvider).value?.windowWidth ?? usual)
            .clamp(_minWidth, _maxWidth(room, compact: compact));
    return (room: room, size: Size(width, width / _aspect));
  }

  /// Leaves some of the page in sight.
  double _maxWidth(Rect room, {required bool compact}) => math.max(
    _minWidth,
    math.min(room.width * (compact ? 1 : .75), room.height * .8 * _aspect),
  );

  Rect _windowRect(BuildContext context) {
    final (:Rect room, :Size size) = _measure(context);
    return _shown.inscribe(
      size,
      // A small screen with a keyboard can have less room than the window.
      Rect.fromLTWH(
        room.left,
        room.top,
        math.max(room.width, size.width),
        math.max(room.height, size.height),
      ),
    );
  }

  /// Puts the window as close to [wanted] as the screen allows.
  void _put(Rect wanted) {
    final (:Rect room, size: _) = _measure(context);
    final double width = wanted.width.clamp(
      _minWidth,
      _maxWidth(room, compact: _compact(context)),
    );
    double at(double start, double free, double before) =>
        free <= 0 ? before : (2 * start / free - 1).clamp(-1, 1);
    final Alignment before = _shown;
    _move.stop();
    setState(() {
      _home = null;
      _width = width;
      _place = Alignment(
        at(wanted.left - room.left, room.width - width, before.x),
        at(wanted.top - room.top, room.height - width / _aspect, before.y),
      );
    });
  }

  void _hold(Offset at) {
    _held = _windowRect(context);
    _heldAt = at;
  }

  /// One finger or the mouse moves the window, two fingers also resize it.
  void _drag(ScaleUpdateDetails details) {
    final Rect held = _held;
    if (details.pointerCount < 2) {
      _put(held.shift(details.focalPoint - _heldAt));
      return;
    }
    final double width = _allowed(held.width * details.scale);
    _put(
      Rect.fromCenter(
        // Two fingers on a trackpad scroll. They do not hold the window.
        center:
            held.center +
            (_byTrackpad ? Offset.zero : details.focalPoint - _heldAt),
        width: width,
        height: width / _aspect,
      ),
    );
  }

  /// Pulls the side or the corner at [edge]; the opposite one stays in place.
  void _pull(Alignment edge, Offset at) {
    final Rect held = _held;
    final Offset by = at - _heldAt;
    final double across = by.dx * edge.x;
    final double down = by.dy * edge.y * _aspect;
    final double width = _allowed(
      held.width + (across.abs() > down.abs() ? across : down),
    );
    _put((-edge).inscribe(Size(width, width / _aspect), held));
  }

  double _allowed(double width) => width.clamp(
    _minWidth,
    _maxWidth(_measure(context).room, compact: _compact(context)),
  );

  void _drop([Offset speed = Offset.zero]) {
    final (:Rect room, :Size size) = _measure(context);
    double settle(double at, double speed, double free, {bool side = false}) {
      if (free <= 0) return at;
      final double target = (at + 2 * speed * .12 / free).clamp(-1, 1);
      final double near = 2 * _magnet / free;
      return side || target.abs() > 1 - near ? (target < 0 ? -1 : 1) : target;
    }

    _moveTo(
      Alignment(
        settle(
          _place.x,
          speed.dx,
          room.width - size.width,
          side: _compact(context),
        ),
        settle(_place.y, speed.dy, room.height - size.height),
      ),
    );
    final double? width = _width;
    if (width != null &&
        width != _held.width &&
        width != ref.read(playerSettingsProvider).value?.windowWidth) {
      unawaited(
        ref.read(playerSettingsProvider.notifier).setWindowWidth(width),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final PlayerHostState state = ref.watch(playerHostProvider);
    ref.listen(playerHostProvider, _stateChanged);
    _follow(ref.watch(playbackControllerProvider.select((s) => s.engine)));
    final bool pip = ref.watch(windowPipProvider);
    if (!state.active) return const SizedBox.shrink();

    final PlayerSession? session = state.session;
    final Rect window = _windowRect(context);
    final Rect full = Offset.zero & MediaQuery.sizeOf(context);
    return Offstage(
      offstage: state.closing,
      child: AnimatedBuilder(
        animation: Listenable.merge(<Listenable>[_size, _move]),
        child: session == null
            ? _Waiting(small: state.small || pip, onBack: _host.close)
            : _SessionView(
                key: ObjectKey(session),
                session: session,
                router: widget.router,
                window: state.compact ? window.size : null,
                pip: pip,
              ),
        builder: (BuildContext context, Widget? player) {
          final double t = _size.value;
          final BorderRadius corners = BorderRadius.circular(AppRadius.md * t);
          return Stack(
            children: <Widget>[
              Positioned.fromRect(
                rect: Rect.lerp(full, _windowRect(context), t)!,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: corners,
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: Colors.black.withValues(alpha: .45 * t),
                        blurRadius: 24,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: corners,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        player!,
                        if (pip)
                          _PipControls(
                            waiting: state.waiting,
                            onClose: _host.close,
                            onNext: () => session?.page?.playNext(),
                          )
                        else if (state.small)
                          Opacity(
                            opacity: t,
                            child: _WindowControls(
                              waiting: state.waiting,
                              onExpand: _host.expand,
                              onClose: _host.close,
                              onNext: () => session?.page?.playNext(),
                              grip: _compact(context) ? 14 : 10,
                              onHold: (details) {
                                _byTrackpad =
                                    details.kind == PointerDeviceKind.trackpad;
                                _hold(details.focalPoint);
                              },
                              onDrag: _drag,
                              onDrop: (details) =>
                                  _drop(details.velocity.pixelsPerSecond),
                              onGrip: _hold,
                              onPull: _pull,
                              onRelease: _drop,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Everything the player expects of a route: menus, messages and navigation.
class _SessionView extends StatefulWidget {
  const _SessionView({
    required this.session,
    required this.router,
    required this.window,
    required this.pip,
    super.key,
  });

  final PlayerSession session;
  final GoRouter router;
  final Size? window;

  /// The app's own window is the small one. It still has the keyboard.
  final bool pip;

  @override
  State<_SessionView> createState() => _SessionViewState();
}

class _SessionViewState extends State<_SessionView> {
  final OverlayObserver _menus = OverlayObserver();

  @override
  void deactivate() {
    final NavigatorState? navigator = widget.session.navigator.currentState;
    if (navigator != null) _menus.release(navigator);
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    final MediaQueryData media = MediaQuery.of(context);
    final Size? size = widget.window;
    final bool covered = size != null || widget.pip;
    return IgnorePointer(
      ignoring: covered,
      child: ExcludeSemantics(
        excluding: covered,
        child: ExcludeFocus(
          excluding: size != null,
          child: MediaQuery(
            data: size == null
                ? media
                : media.copyWith(
                    size: size,
                    padding: EdgeInsets.zero,
                    viewPadding: EdgeInsets.zero,
                    viewInsets: EdgeInsets.zero,
                  ),
            child: InheritedGoRouter(
              goRouter: widget.router,
              child: HeroControllerScope.none(
                // Back belongs to the route below, not to this navigator.
                child: NotificationListener<NavigationNotification>(
                  onNotification: (_) => true,
                  child: ScaffoldMessenger(
                    child: Navigator(
                      key: widget.session.navigator,
                      observers: <NavigatorObserver>[_menus],
                      onGenerateInitialRoutes: (_, _) => <Route<void>>[
                        PageRouteBuilder<void>(
                          transitionDuration: Duration.zero,
                          reverseTransitionDuration: Duration.zero,
                          pageBuilder: (_, _, _) =>
                              _SessionPlayer(widget.session),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SessionPlayer extends ConsumerWidget {
  const _SessionPlayer(this.session);

  final PlayerSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PlaybackTheme(
    child: PlayerPage(
      item: session.args.item,
      startInFullscreen: session.args.startInFullscreen,
      onPrepareNextEpisode: session.args.onPrepareNextEpisode,
      preferredPlaybackRoute: session.args.preferredPlaybackRoute,
      session: session,
      small: ref.watch(playerHostProvider.select((s) => s.compact)),
    ),
  );
}

class _Waiting extends StatelessWidget {
  const _Waiting({required this.small, required this.onBack});

  final bool small;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.black,
    child: small
        ? const SizedBox.expand()
        : SafeArea(
            child: Stack(
              children: <Widget>[
                const Center(
                  child: CircularProgressIndicator(color: Colors.white),
                ),
                Align(
                  alignment: Alignment.topLeft,
                  child: IconButton(
                    tooltip: context.t('Back'),
                    color: Colors.white,
                    onPressed: onBack,
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                ),
              ],
            ),
          ),
  );
}

/// The same controls while the app's own window is the small one. They move and
/// resize that window.
class _PipControls extends ConsumerStatefulWidget {
  const _PipControls({
    required this.waiting,
    required this.onClose,
    required this.onNext,
  });

  final PlayerHandoff? waiting;
  final VoidCallback onClose;
  final VoidCallback onNext;

  @override
  ConsumerState<_PipControls> createState() => _PipControlsState();
}

class _PipControlsState extends ConsumerState<_PipControls> {
  // All in pixels of the screen. The pointer is only known within the window,
  // which moves under it.
  Rect? _held;
  Offset _heldAt = Offset.zero;
  Offset _corner = Offset.zero;

  PipController get _pip => ref.read(pipControllerProvider);
  double get _scale => MediaQuery.devicePixelRatioOf(context);
  Offset _onScreen(Offset at) => _corner + at * _scale;

  void _start(ScaleStartDetails details) {
    _held = null;
    switch (details.kind) {
      // Two fingers on a trackpad scroll. They do not hold the window.
      case PointerDeviceKind.trackpad:
        break;
      case PointerDeviceKind.touch ||
          PointerDeviceKind.stylus ||
          PointerDeviceKind.invertedStylus:
        unawaited(_hold(details.focalPoint));
      case _:
        unawaited(_pip.startWindowMove());
    }
  }

  Future<void> _hold(Offset at) async {
    _held = null;
    final Rect? window = await _pip.windowPhysicalRect();
    if (!mounted || window == null) return;
    _corner = window.topLeft;
    _heldAt = _onScreen(at);
    _held = window;
  }

  void _drag(ScaleUpdateDetails details) {
    if (_held case final Rect held) {
      _put(held.shift(_onScreen(details.focalPoint) - _heldAt));
    }
  }

  /// Pulls the side or the corner at [edge]; the opposite one stays in place.
  void _pull(Alignment edge, Offset at) {
    final Rect? held = _held;
    if (held == null) return;
    final Offset by = _onScreen(at) - _heldAt;
    final double width = math.max(
      math.max(280, 224 * _scale),
      held.width +
          (edge.x == 0
              ? by.dy * edge.y * held.size.aspectRatio
              : by.dx * edge.x),
    );
    _put((-edge).inscribe(held.size * (width / held.width), held));
  }

  void _put(Rect window) {
    _corner = Offset(window.left.roundToDouble(), window.top.roundToDouble());
    unawaited(_pip.setWindowPhysicalRect(window));
  }

  void _release() => _held = null;

  @override
  Widget build(BuildContext context) => _WindowControls(
    waiting: widget.waiting,
    onExpand: () => unawaited(_pip.bringToForeground()),
    onClose: widget.onClose,
    onNext: widget.onNext,
    grip: 10,
    onHold: _start,
    onDrag: _drag,
    onDrop: (_) => _release(),
    onGrip: (Offset at) => unawaited(_hold(at)),
    onPull: _pull,
    onRelease: _release,
  );
}

/// Shown under the mouse, after a tap, and whenever nothing is playing.
class _WindowControls extends ConsumerStatefulWidget {
  const _WindowControls({
    required this.waiting,
    required this.onExpand,
    required this.onClose,
    required this.onNext,
    required this.grip,
    required this.onHold,
    required this.onDrag,
    required this.onDrop,
    required this.onGrip,
    required this.onPull,
    required this.onRelease,
  });

  final PlayerHandoff? waiting;
  final VoidCallback onExpand;
  final VoidCallback onClose;
  final VoidCallback onNext;

  /// How far from an edge the window can be taken to resize it.
  final double grip;
  final GestureScaleStartCallback onHold;
  final GestureScaleUpdateCallback onDrag;
  final GestureScaleEndCallback onDrop;
  final ValueChanged<Offset> onGrip;
  final void Function(Alignment edge, Offset at) onPull;
  final VoidCallback onRelease;

  @override
  ConsumerState<_WindowControls> createState() => _WindowControlsState();
}

class _WindowControlsState extends ConsumerState<_WindowControls> {
  static const double _timelineHeight = 22;

  late final TimelineInteractionTracker _timeline = TimelineInteractionTracker(
    _timelineChanged,
  );
  Timer? _hide;
  bool _hovered = false;
  bool _tapped = false;

  @override
  void dispose() {
    _hide?.cancel();
    _timeline.detach();
    super.dispose();
  }

  void _timelineChanged() {
    // The timeline also reports while it is leaving the tree.
    scheduleMicrotask(() {
      if (!mounted) return;
      if (_tapped) _timeline.isActive ? _hide?.cancel() : _show();
      setState(() {});
    });
  }

  void _tap(TapUpDetails details) {
    if (details.kind == PointerDeviceKind.mouse) return;
    _tapped ? _forget() : _show();
  }

  void _show() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 3), _forget);
    if (!_tapped) setState(() => _tapped = true);
  }

  void _forget() {
    _hide?.cancel();
    if (mounted && _tapped) setState(() => _tapped = false);
  }

  void _press(VoidCallback action) {
    if (_tapped) _show();
    action();
  }

  @override
  Widget build(BuildContext context) {
    final PlaybackState state = ref.watch(playbackControllerProvider);
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );
    final PlayerSettings settings =
        ref.watch(playerSettingsProvider).value ?? const PlayerSettings();
    final bool waiting = widget.waiting != null;
    final bool failed = !waiting && state.error != null;
    final bool next =
        !waiting &&
        state.confirmedEnded &&
        state.autoNextVisible &&
        playback.allowsEpisodeNavigation;
    final bool busy =
        waiting || state.loading || (next && settings.autoplayNext);
    final bool playing = state.desiredPlaying && !state.confirmedEnded;
    final bool seeking = _timeline.isActive;
    final bool pointed = _hovered || _tapped || seeking;
    final bool visible = pointed || failed || (!busy && !playing);
    final int seconds = settings.seekInterval.inSeconds;
    final String title = widget.waiting?.title ?? state.item?.title ?? '';

    return Semantics(
      container: true,
      label: '${context.t('Small player')} $title'.trim(),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Material(
          type: MaterialType.transparency,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: _tap,
                onScaleStart: widget.onHold,
                onScaleUpdate: widget.onDrag,
                onScaleEnd: widget.onDrop,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    if (busy)
                      const Center(
                        child: SizedBox.square(
                          dimension: 28,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    IgnorePointer(
                      ignoring: !visible,
                      child: AnimatedOpacity(
                        opacity: visible ? 1 : 0,
                        duration: AppAnimations.duration(
                          context,
                          AppAnimations.quick,
                        ),
                        child: ColoredBox(
                          color: const Color(0x73000000),
                          child: Stack(
                            children: <Widget>[
                              Align(
                                alignment: Alignment.topLeft,
                                child: _WindowButton(
                                  icon: Icons.close_rounded,
                                  label: context.t('Close player'),
                                  onPressed: widget.onClose,
                                ),
                              ),
                              Align(
                                alignment: Alignment.topRight,
                                child: _WindowButton(
                                  icon: Icons.open_in_full_rounded,
                                  label: context.t('Back to player'),
                                  onPressed: widget.onExpand,
                                ),
                              ),
                              if (failed)
                                Center(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    child: Text(
                                      context.t(state.error!.title),
                                      textAlign: TextAlign.center,
                                      maxLines: 2,
                                      style: const TextStyle(
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                )
                              else if (!busy)
                                Center(
                                  child: _AwayWhile(
                                    seeking,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        _WindowButton(
                                          icon: _seekIcon(seconds, back: true),
                                          label: context.tf('Back {count} s', {
                                            'count': seconds,
                                          }),
                                          onPressed: () => _press(
                                            () => playback.seekBy(
                                              -settings.seekInterval,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        if (next)
                                          _WindowButton(
                                            icon: Icons.skip_next_rounded,
                                            size: 36,
                                            label: context.t('Next Episode'),
                                            onPressed: () =>
                                                _press(widget.onNext),
                                          )
                                        else
                                          _WindowButton(
                                            icon: playing
                                                ? Icons.pause_rounded
                                                : Icons.play_arrow_rounded,
                                            size: 36,
                                            label: context.t(
                                              playing ? 'Pause' : 'Play',
                                            ),
                                            onPressed: () =>
                                                _press(playback.togglePlay),
                                          ),
                                        const SizedBox(width: 10),
                                        _WindowButton(
                                          icon: _seekIcon(seconds, back: false),
                                          label: context.tf(
                                            'Forward {count} s',
                                            {'count': seconds},
                                          ),
                                          onPressed: () => _press(
                                            () => playback.seekBy(
                                              settings.seekInterval,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // Beside the window's own gestures: a seek never moves it.
              if (!busy && !failed && state.engine != null)
                Positioned(
                  left: widget.grip * 2 - 10,
                  right: widget.grip * 2 - 10,
                  bottom: _WindowGrip.bottom,
                  child: IgnorePointer(
                    ignoring: !pointed,
                    child: AnimatedOpacity(
                      opacity: pointed ? 1 : 0,
                      duration: AppAnimations.duration(
                        context,
                        AppAnimations.quick,
                      ),
                      child: ExcludeFocus(
                        child: LayoutBuilder(
                          builder: (_, constraints) => PlayerTimeline(
                            engine: state.engine!,
                            interactions: _timeline,
                            height: _timelineHeight,
                            previewWidth: math.min(
                              240,
                              constraints.maxWidth * .48,
                            ),
                            timeSize: (constraints.maxWidth * .042).clamp(
                              10,
                              14,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              for (final Alignment edge in _WindowGrip.edges)
                _WindowGrip(
                  edge: edge,
                  size: widget.grip,
                  onStart: widget.onGrip,
                  onUpdate: (Offset at) => widget.onPull(edge, at),
                  onEnd: widget.onRelease,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Gives its place to the frame shown above the timeline.
class _AwayWhile extends StatelessWidget {
  const _AwayWhile(this.away, {required this.child});

  final bool away;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: away,
    child: AnimatedOpacity(
      opacity: away ? 0 : 1,
      duration: AppAnimations.duration(context, AppAnimations.quick),
      child: child,
    ),
  );
}

/// A side or a corner the window is resized by.
class _WindowGrip extends StatelessWidget {
  const _WindowGrip({
    required this.edge,
    required this.size,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
  });

  /// Corners last: they lie over the sides.
  static const List<Alignment> edges = <Alignment>[
    Alignment.centerLeft,
    Alignment.centerRight,
    Alignment.topCenter,
    Alignment.bottomCenter,
    Alignment.topLeft,
    Alignment.topRight,
    Alignment.bottomLeft,
    Alignment.bottomRight,
  ];

  /// Thinner than the other sides: the timeline lies right above it.
  static const double bottom = 8;

  final Alignment edge;
  final double size;
  final ValueChanged<Offset> onStart;
  final ValueChanged<Offset> onUpdate;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final bool corner = edge.x != 0 && edge.y != 0;
    // The buttons in the upper corners stay within reach, while the timeline
    // must not move along with a lower corner.
    final HitTestBehavior behavior = edge.y > 0
        ? HitTestBehavior.opaque
        : HitTestBehavior.translucent;
    return Align(
      alignment: edge,
      child: SizedBox(
        width: corner ? size * 2 : (edge.x == 0 ? double.infinity : size),
        height: corner
            ? size * 2
            : switch (edge.y) {
                0 => double.infinity,
                > 0 => bottom,
                _ => size,
              },
        child: MouseRegion(
          hitTestBehavior: behavior,
          opaque: false,
          cursor: switch ((edge.x, edge.y)) {
            (0, _) => SystemMouseCursors.resizeUpDown,
            (_, 0) => SystemMouseCursors.resizeLeftRight,
            (final double x, final double y) when x == y =>
              SystemMouseCursors.resizeUpLeftDownRight,
            _ => SystemMouseCursors.resizeUpRightDownLeft,
          },
          child: GestureDetector(
            behavior: behavior,
            excludeFromSemantics: true,
            supportedDevices: const <PointerDeviceKind>{
              PointerDeviceKind.mouse,
              PointerDeviceKind.touch,
              PointerDeviceKind.stylus,
              PointerDeviceKind.invertedStylus,
              PointerDeviceKind.unknown,
            },
            onPanStart: (details) => onStart(details.globalPosition),
            onPanUpdate: (details) => onUpdate(details.globalPosition),
            onPanEnd: (_) => onEnd(),
          ),
        ),
      ),
    );
  }
}

IconData _seekIcon(int seconds, {required bool back}) => switch (seconds) {
  5 => back ? Icons.replay_5_rounded : Icons.forward_5_rounded,
  10 => back ? Icons.replay_10_rounded : Icons.forward_10_rounded,
  30 => back ? Icons.replay_30_rounded : Icons.forward_30_rounded,
  _ => back ? Icons.fast_rewind_rounded : Icons.fast_forward_rounded,
};

class _WindowButton extends StatelessWidget {
  const _WindowButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.size = 24,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    child: Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onPressed,
      child: InkWell(
        canRequestFocus: false,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        hoverColor: Colors.white24,
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(icon, size: size, color: Colors.white),
        ),
      ),
    ),
  );
}
