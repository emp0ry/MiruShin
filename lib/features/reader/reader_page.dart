import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app/localization/app_localizations.dart';
import '../../app/theme/deferred_fonts.dart';
import '../../core/utils/app_wakelock.dart';
import '../../core/utils/serial_async_executor.dart';
import '../../core/widgets/compact_switch.dart';
import '../../core/widgets/overlay_action_button.dart';
import '../../core/widgets/sheet_drag_handle.dart';
import '../player/data/browser_display.dart';
import 'novel_layout.dart';
import 'reader_actions.dart';
import 'reader_browser_stub.dart'
    if (dart.library.js_interop) 'reader_browser_web.dart';
import 'reader_discord.dart';
import 'reader_document.dart';
import 'reader_repository.dart';
import 'reader_resources.dart';
import 'reader_route.dart';
import 'reader_session.dart';
import 'reader_sync_setting.dart';
import 'reader_translation_picker.dart';

part 'reader_window.dart';
part 'reader_surface.dart';
part 'reader_controls.dart';
part 'reader_settings.dart';

class AddonPageReader extends StatefulWidget {
  const AddonPageReader({
    super.key,
    required this.title,
    required this.count,
    required this.read,
    required this.rtl,
    required this.initialPage,
    required this.onPage,
    this.onPosition,
    this.onFinish,
    this.progressControl,
    this.discord,
    this.asText = false,
    this.autoFinish = false,
    this.prefetch = true,
    this.previousChapter,
    this.nextChapter,
    this.source,
    this.repository,
    this.document = const ReaderDocument(),
    this.load,
  }) : assert(count > 0);
  final String title;
  final int count, initialPage;
  final Future<Uint8List> Function(int) read;
  final ReaderLoad? load;
  final bool rtl, asText, autoFinish, prefetch;
  final Future<void> Function(int) onPage;

  /// The page and how much of the chapter is behind, 1 at its very end.
  final void Function(int page, double progress)? onPosition;
  final Future<bool> Function(bool)? onFinish;
  final Widget? progressControl;
  final ReaderDiscord? discord;
  final ReaderChapterTurn? previousChapter, nextChapter;
  final ReaderSourceAdapter? source;
  final ReaderRepository? repository;
  final ReaderDocument document;
  @override
  State<AddonPageReader> createState() => _ReaderState();
}

typedef _ZoomAnchor = ({int page, Offset fraction});

class _ReaderState extends State<AddonPageReader>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        RebuildOnFonts {
  final prefs = ReaderPreferences();
  final actions = ReaderBindings();
  final _focus = FocusNode(debugLabel: 'Reader');
  final _writes = SerialAsyncExecutor();
  final _discord = ReaderDiscordSession();
  ReaderPageRoute<void>? _readerRoute;
  bool _onScreen = false;
  final scroll = _ReaderScrollController();
  final cross = _ReaderScrollController();
  late final _ReaderWindow display;
  late final bool ownsDisplay;
  bool get fullscreen => display.value;
  bool get originalFullscreen => display.original;
  bool get _fullscreenChangedByUser =>
      !display.automaticFullscreen && fullscreen != originalFullscreen;
  final _settingsFocus = FocusNode(debugLabel: 'Reader settings');
  late final session = ReaderSessionController(
    widget.count,
    prefs,
    widget.document,
    widget.initialPage.clamp(0, widget.count - 1),
  );
  late final resources = ReaderResourceManager(
    widget.load ?? (i, token) => widget.read(i),
    _measured,
  );
  late final Ticker ticker;
  final rendered = <int>{};
  final _visibleBands = <int, int>{};
  final failed = <int>{};
  final bookmarks = <ReaderMap>[];
  final history = <ReaderMap>[];
  final readChapters = <String>{};
  final busyPages = <int, Future<Uint8List>>{};
  final _prefetchTargets = <int>{};
  bool _resizeOnScroll = false;
  final _pointers = <int, Offset>{};
  VelocityTracker? _panTracker;
  bool _stoppedFling = false;
  double? _backPull;
  Timer? _wheelEnd;
  final _pinchWidths = <int, double>{};
  Timer? hideTimer, saveTimer, turnTimer;
  Duration elapsed = Duration.zero;
  ReaderPosition? restore, checkpoint, awaitingSize;

  /// The page and progress that were not reported yet.
  (int, double)? _reached;
  NovelLayout? layout;
  Object? geometry;
  int fonts = 0;
  bool loaded = false, visible = true;
  bool _cursorOnly = false, _scrubbing = false, _barPressed = false;
  bool moving = false,
      finishing = false,
      completed = false,
      personal = false,
      auto = false,
      preloaded = false;
  bool menu = false, hasAdvanced = false, active = true, held = false;
  int lastSaved = -1, epoch = 0, panelId = 0;
  double? preview;
  final _surfaceKey = GlobalKey();
  VoidCallback? _stopBrowserZoom;
  double pinch = 0, initialScale = 1;
  double _trackpadStart = 1;
  _ZoomAnchor? _pinchAnchor, _trackpadAnchor;
  ({_ZoomAnchor anchor, Offset focal})? _pendingZoom;
  bool _trackpadZooming = false;
  bool _turnOnRelease = false;
  bool _pendingTurn = false;
  int _turnGeneration = 0;
  String search = '';
  Timer? _maxSaveDelay;
  bool _hasInteraction = false;
  bool _autoAttempted = false;
  Offset? _tap;
  ReaderRepository? get repo => widget.repository;
  ReaderSourceAdapter? get source => widget.source;
  String get book => source?.book ?? '';
  String get chapter => source?.chapter.id ?? '';
  int get index => session.index;
  bool get novel => widget.document.blocks.isNotEmpty;
  bool get paged => novel && prefs.has(ReaderOption.paged);
  bool get horizontal => !novel && session.horizontal;
  bool get rtl =>
      !widget.asText &&
      (prefs[ReaderOption.direction] == 0 ? widget.rtl : session.rtl);
  bool get reverse => horizontal && rtl;
  double get pixels => scroll.hasClients ? scroll.offset : 0;
  double get maximum =>
      scroll.hasClients && scroll.position.hasContentDimensions
      ? scroll.position.maxScrollExtent
      : 0;
  bool get last =>
      index == widget.count - 1 ||
      (!novel &&
          !session.continuous &&
          session.shown.contains(widget.count - 1));
  bool get atEnd =>
      pixels >= maximum - 1 && (novel || session.continuous || last);
  bool get usePageTimer => paged || maximum == 0;
  // The settings panel lives in a separate route. Its speed control follows
  // the actual scroll extent after mode, fit and viewport changes.
  final _pageTimer = ValueNotifier(true);
  bool get canOfferNext =>
      !yes(ReaderOption.autoNext) &&
      widget.nextChapter != null &&
      atEnd &&
      !moving &&
      !auto &&
      pinch == 0 &&
      awaitingSize == null &&
      failed.isEmpty &&
      _isReady(index) &&
      (!image || _isReady(widget.count - 1));
  bool get image => !widget.asText;
  List<int> get _nextImages =>
      widget.prefetch && image ? session.nextImages : const [];

  Future<void> _preparePage(int page) async {
    final bytes = await resources.request(page);
    // Share the normal image cache with ReaderImage. Large scans stay
    // compressed until visible so the lookahead cannot allocate two full scans.
    if (!mounted ||
        !_prefetchTargets.contains(page) ||
        resources.cache[page] != bytes ||
        session.mode != ReadingMode.spread) {
      return;
    }
    final next = session.nextImages;
    if (!next.contains(page)) return;
    final size = resources.dimensions[page]!;
    if (size.height > 4096) return;
    final fit = session.fittedSize(page, pair: next.length == 2);
    final width = readerDecodeWidth(
      size,
      fit.width,
      MediaQuery.devicePixelRatioOf(context),
    );
    if (width * width / size.aspectRatio > 2 * 1024 * 1024) return;
    final provider = resources.provider(
      page,
      bytes,
      width,
      maxHeight: yes(ReaderOption.crop) ? 4096 : 8192,
    );
    await precacheImage(provider, context, onError: (_, _) {});
  }

  bool get pinned => prefs.panelMode == ReaderPanelMode.pinned;
  bool get autoHide => prefs.panelMode == ReaderPanelMode.autoHide;
  int opt(ReaderOption k) => prefs[k];
  bool yes(ReaderOption k) => prefs.has(k);

  /// A novel is measured in advance, so its pages follow the new fonts.
  @override
  void fontsChanged() {
    if (mounted && novel) setState(() => fonts++);
  }

  @override
  void initState() {
    super.initState();
    ticker = createTicker(_tick);
    WidgetsBinding.instance.addObserver(this);
    scroll.addListener(_scrolled);
    cross.addListener(_scrolled);
    final host = context.findAncestorStateOfType<_ReaderHostState>();
    ownsDisplay = host == null;
    display = host?.display ?? _ReaderWindow();
    display.setContent(image: image);
    display.addListener(_displayChanged);
    if (image && kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
      _stopBrowserZoom = listenReaderZoom(_browserZoom);
    }
    _load();
  }

  @override
  void didUpdateWidget(AddonPageReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.discord != oldWidget.discord) _syncDiscord();
  }

  void _syncDiscord() {
    final state = WidgetsBinding.instance.lifecycleState;
    // A desktop window can remain visible while another app has focus.
    final visible =
        state == AppLifecycleState.resumed ||
        (state == AppLifecycleState.inactive && !display.mobile);
    _discord.update(
      _onScreen ? widget.discord : null,
      visible && lastSaved >= 0 ? lastSaved : null,
      widget.count,
    );
  }

  void _displayChanged() => _rebuild(() {});
  Future<void> _full(bool value) async {
    if (!await display.change(value) && mounted) {
      _message('Fullscreen unavailable');
    }
  }

  void _rebuild(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  void _message(String key) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.t(key))));
  }

  Future<void> _load() async {
    final store = await SharedPreferences.getInstance();
    if (!mounted) return;
    prefs[ReaderOption.direction] =
        const ['source', 'leftToRight', 'rightToLeft']
            .indexOf(store.getString('addons.reader.direction.v1') ?? 'source')
            .clamp(0, 2);
    actions.restore(store.getString('reader.keys.v1'));
    if (repo != null && source != null) {
      final storage = repo!;
      if (!loaded && storage.supported && !source!.offline) {
        await storage.prepareForReading(book);
        if (!mounted) return;
      }
      try {
        final values = await Future.wait([
          repo!.read('', 'options'),
          repo!.read(book, 'options'),
          repo!.read(book, 'position', chapter),
          repo!.list(book, 'bookmark'),
          repo!.list(book, 'history'),
          repo!.list(book, 'done'),
        ]);
        if (!mounted) return;
        bookmarks.clear();
        history.clear();
        readChapters.clear();
        final dir = prefs[ReaderOption.direction];
        prefs.reset();
        prefs[ReaderOption.direction] = dir;
        personal = values[1] != null;
        prefs.apply((values[1] ?? values[0] ?? {}) as Map);
        restore = ReaderPosition.parse(values[2]);
        bookmarks.addAll(values[3] as List<ReaderMap>);
        history.addAll(values[4] as List<ReaderMap>);
        readChapters.addAll(
          (values[5] as List<ReaderMap>).map((r) => r['slot'] as String),
        );
        completed = readChapters.contains(chapter);
      } on Object {
        if (mounted) _message('Could not restore reading position.');
      }
    }
    if (!mounted) return;
    final edits = display.chapterOptions;
    if (loaded) {
      // An explicit sync reloads the settings from storage.
      display.chapterOptions = null;
    } else if (edits != null &&
        edits.book == book &&
        identical(edits.repo, repo)) {
      personal = edits.personal;
      prefs.apply(edits.options);
    }
    if (!loaded && image) {
      switch (source?.entry ?? ReaderChapterEntry.resume) {
        case ReaderChapterEntry.resume:
          break;
        case ReaderChapterEntry.start:
          restore = const ReaderPosition(0);
        case ReaderChapterEntry.end:
          restore = ReaderPosition(
            widget.count - 1,
            x: horizontal ? 1 : 0,
            y: horizontal ? 0 : 1,
          );
      }
    }
    restore ??= ReaderPosition(index);
    session.index = widget.document.restore(restore!, widget.count);
    session.zoom = restore!.zoom;
    if (!novel && session.sizes[index] != null) {
      session.measure(index, session.sizes[index]!);
    }
    _awake();
    final openImmersive =
        !loaded &&
        (prefs.panelMode == ReaderPanelMode.tapOnly || (paged && !pinned));
    setState(() {
      loaded = true;
      if (openImmersive) visible = false;
    });
    if (!openImmersive) _show();
    if (repo?.conflict(book) == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _message('Reading data changed on another device.');
      });
    }
  }

  void _awake() {
    final value = active && yes(ReaderOption.awake);
    if (held == value) return;
    held = value;
    (value ? AppWakelock.acquire(this) : AppWakelock.release(this)).ignore();
  }

  void _scheduleHide() {
    hideTimer?.cancel();
    if ((!_cursorOnly && (!autoHide || !visible)) ||
        menu ||
        preview != null ||
        _barPressed) {
      return;
    }
    hideTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted || menu || preview != null || _barPressed) return;
      if (_cursorOnly) setState(() => _cursorOnly = false);
      if (autoHide && _focus.hasPrimaryFocus) _hide();
    });
  }

  void _hide() {
    hideTimer?.cancel();
    setState(() {
      visible = false;
      _cursorOnly = false;
    });
    _focus.requestFocus();
  }

  Widget _mouseControls(Widget child) {
    // Mobile WebKit can synthesize hover events for ordinary finger taps.
    if (!image ||
        kIsWeb &&
            (defaultTargetPlatform == TargetPlatform.iOS ||
                defaultTargetPlatform == TargetPlatform.android)) {
      return child;
    }
    return MouseRegion(
      cursor: visible || pinned || _cursorOnly || menu
          ? SystemMouseCursors.basic
          : SystemMouseCursors.none,
      onHover: (event) {
        if (event.kind != PointerDeviceKind.mouse ||
            menu ||
            !active ||
            pinned) {
          return;
        }
        if (autoHide) {
          _show();
        } else if (!visible) {
          if (!_cursorOnly) setState(() => _cursorOnly = true);
          _scheduleHide();
        }
      },
      onExit: (_) {
        if (menu || _barPressed || _scrubbing || !active) return;
        if (preview != null) setState(() => preview = null);
        if (autoHide && visible && _focus.hasPrimaryFocus) _hide();
      },
      child: child,
    );
  }

  void _show({bool explicit = false}) {
    if (!mounted ||
        (!explicit && !visible && prefs.panelMode == ReaderPanelMode.tapOnly)) {
      return;
    }
    if (!visible) {
      setState(() {
        visible = true;
        _cursorOnly = false;
      });
    }
    _scheduleHide();
  }

  void _toggle() {
    if (!visible || pinned) {
      _show(explicit: true);
      return;
    }
    _hide();
  }

  void _measured(int i, Size size) {
    if (!mounted) return;
    if (i != index && !busyPages.containsKey(i)) {
      // Only prefetched. Pick up the real dimensions on the next scroll
      // without interrupting scrolling or writing another checkpoint.
      if (session.sizes[i] != size) {
        session.measure(i, size);
        if (session.continuous) _resizeOnScroll = true;
      }
      return;
    }
    if (session.sizes[i] == size) {
      if (session.shown.contains(i)) setState(() {});
      return;
    }
    if (index == i && awaitingSize != null) {
      restore = awaitingSize;
      awaitingSize = null;
    } else if (!session.continuous) {
      // Measuring a page can switch automatic mode to a strip. For an
      // existing strip let _layout anchor after the latest drag or fling.
      _anchor();
    }
    setState(() {
      session.measure(i, size);
      geometry = null;
    });
  }

  bool _isReady(int page) {
    if (!rendered.contains(page)) return false;
    final band = _visibleBands[page];
    if (band == null) return true;
    final r = session.rects[page];
    final size = session.sizes[page];
    if (size == null || r.isEmpty) return false;
    final top = math.max(0.0, screen.top - r.top);
    return (top * size.height / r.height / 2048).floor() == band;
  }

  void _seen(int page, [int? band]) {
    if (!mounted) return;
    if (band != _visibleBands[page]) {
      rendered.remove(page);
      if (band == null) {
        _visibleBands.remove(page);
      } else {
        _visibleBands[page] = band;
      }
    }
    if (!rendered.add(page)) return;
    if (page != index) {
      failed.remove(page);
      if (page == widget.count - 1) setState(() {});
      if (image && session.isPair && last && session.shown.contains(page)) {
        // The other page can finish after our first position was saved.
        _savePage();
      } else {
        _checkAutoProgress();
      }
      _resumeChapterTurn();
      return;
    }
    setState(() {
      failed.remove(page);
    });
    _savePage();
    _resumeChapterTurn();
  }

  void _savePage() {
    if (!mounted ||
        moving ||
        !loaded ||
        awaitingSize != null ||
        !_isReady(index)) {
      return;
    }
    final i = index;
    if (lastSaved != i) {
      lastSaved = i;
      _syncDiscord();
      final callback = widget.onPage;
      _writes.run(() => callback(i)).ignore();
    }
    // A strip can scroll onto a page that was already rendered. Advance the
    // lookahead with the reading position, never with a background response.
    final next = _nextImages;
    _prefetchTargets.removeWhere((page) => !next.contains(page));
    for (final page in next) {
      if (!busyPages.containsKey(page) && _prefetchTargets.add(page)) {
        _preparePage(page).ignore();
      }
    }
    _checkAutoProgress();
    checkpoint = _position();
    // Keep the bookmark, but never publish the end of a half-loaded spread.
    final waitingForPartner =
        image && session.isPair && last && !session.shown.every(_isReady);
    _reached = waitingForPartner ? null : (i, _lastPageShown ? 1 : _progress());
    saveTimer?.cancel();
    saveTimer = Timer(const Duration(milliseconds: 350), _flush);
    _maxSaveDelay ??= Timer(const Duration(seconds: 5), _flush);
    if (display.resumeAuto) {
      display.resumeAuto = false;
      if (!_hasInteraction && !menu && yes(ReaderOption.autoNext)) _play();
    }
    if (!preloaded && _progress() >= 0.87 && yes(ReaderOption.autoNext)) {
      preloaded = true;
      source?.preload?.call();
    }
  }

  void _flush() {
    saveTimer?.cancel();
    _maxSaveDelay?.cancel();
    _maxSaveDelay = null;
    if (_reached case (final page, final progress)?) {
      _reached = null;
      widget.onPosition?.call(page, progress);
    }
    final point = checkpoint;
    if (point == null || repo == null || source == null) return;
    checkpoint = null;
    final target = source!, storage = repo!;
    if (_hasInteraction) {
      history.removeWhere((entry) => entry['slot'] == chapter);
      history.insert(0, {'slot': chapter, ...point.json()});
    }
    storage.save(target, point, recordVisit: _hasInteraction).catchError((
      Object _,
    ) {
      if (mounted) _message('Could not save reading position.');
    });
  }

  /// Whole pages do not scroll, so their end is the last page itself.
  bool get _lastPageShown =>
      image &&
      !session.continuous &&
      maximum <= 0 &&
      session.shown.isNotEmpty &&
      session.shown.last + 1 >= widget.count;

  bool get _reachedReadThreshold {
    if (!active ||
        menu ||
        moving ||
        !loaded ||
        !hasAdvanced ||
        awaitingSize != null ||
        failed.isNotEmpty ||
        !_isReady(index)) {
      return false;
    }
    if (image && !session.continuous && maximum <= 0) {
      // Count a spread only after both pages have actually rendered.
      return session.shown.isNotEmpty &&
          session.shown.every(_isReady) &&
          (session.shown.last + 1) / widget.count >= .85;
    }
    if (atEnd) return !image || _isReady(widget.count - 1);
    return _progress() >= .85;
  }

  void _checkAutoProgress() {
    if (widget.onFinish == null ||
        !widget.autoFinish ||
        _autoAttempted ||
        finishing ||
        !_reachedReadThreshold) {
      return;
    }
    // Scroll notifications can arrive during layout. Recheck after it settles.
    scheduleMicrotask(() {
      if (mounted) unawaited(_finish(true));
    });
  }

  Future<void> _finish(bool automatic) async {
    final tracking = automatic && widget.onFinish != null;
    if (finishing || (completed && !tracking) || !_isReady(index)) return;
    if (automatic) {
      if (tracking) {
        if (!widget.autoFinish ||
            _autoAttempted ||
            !_reachedReadThreshold ||
            ModalRoute.of(context)?.isCurrent == false) {
          return;
        }
        _autoAttempted = true;
      } else if (!hasAdvanced ||
          !atEnd ||
          failed.isNotEmpty ||
          (image && !_isReady(widget.count - 1))) {
        return;
      }
    }
    setState(() => finishing = true);
    final finish = widget.onFinish;
    try {
      final saved =
          finish == null || await _writes.run(() => finish(automatic));
      if (saved && mounted) {
        _autoAttempted = true;
        if (repo != null && source != null) {
          await repo!.put(book, 'done', chapter, {});
        }
        if (mounted) {
          setState(() {
            completed = true;
            readChapters.add(chapter);
          });
        }
      }
    } on Object {
      _message('Could not save reading position.');
    } finally {
      if (mounted) {
        setState(() => finishing = false);
        _resumeChapterTurn();
      }
    }
  }

  void _pause() {
    if (image) {
      scroll.stopMotion();
      cross.stopMotion();
    }
    if (!auto) return;
    ticker.stop();
    elapsed = Duration.zero;
    if (mounted) setState(() => auto = false);
  }

  void _play() {
    if (auto) {
      _pause();
      return;
    }
    if (!active || !_isReady(index)) return;
    setState(() => auto = true);
    elapsed = Duration.zero;
    ticker.start();
  }

  void _tick(Duration time) {
    if (!active ||
        menu ||
        failed.contains(index) ||
        (image && session.isPair && session.shown.any(failed.contains))) {
      _pause();
      return;
    }
    if (moving ||
        !_isReady(index) ||
        (image && session.isPair && !session.shown.every(_isReady))) {
      elapsed = time;
      return;
    }
    if (!paged && pixels < maximum - 0.1) {
      final dt = (time - elapsed).inMicroseconds.clamp(0, 50000) / 1e6;
      elapsed = time;
      _jumpScroll(pixels + dt * opt(ReaderOption.speed));
      hasAdvanced = true;
    } else if (time - elapsed >=
        Duration(seconds: usePageTimer ? opt(ReaderOption.seconds) : 1)) {
      elapsed = time;
      _step(1, automatic: true);
    }
  }

  Future<void> _nextAtEnd() async {
    if (!canOfferNext || finishing) return;
    _cancelChapterTurn();
    // An unlinked source has no tracker. Keep the completion in this book
    // only. Linked chapters still follow the user's Auto Progress setting.
    if (widget.onFinish == null && source != null && repo != null) {
      await _finish(false);
    }
    if (mounted && active && !menu && canOfferNext) {
      _turnChapter(forward: true);
    }
  }

  void _turnChapter({required bool forward}) {
    final turn = forward ? widget.nextChapter : widget.previousChapter;
    if (turn == null) return;
    _chapter(
      () => turn(
        entry: !image
            ? ReaderChapterEntry.resume
            : forward
            ? ReaderChapterEntry.start
            : ReaderChapterEntry.end,
      ),
    );
  }

  void _chapter(VoidCallback? action) {
    if (action == null || finishing) return;
    _cancelChapterTurn();
    _pause();
    _flush();
    action();
  }

  @override
  void didHaveMemoryPressure() {
    _prefetchTargets.clear();
    resources.trim();
  }

  void _leftSwipe() {
    if (mounted &&
        loaded &&
        active &&
        !menu &&
        pinch == 0 &&
        session.zoom == 1) {
      _step(rtl ? 1 : -1);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is ReaderPageRoute<void> && image) {
      _readerRoute = route;
      route.onLeftSwipe = _leftSwipe;
    }
    // A dialog leaves the pages visible, a new full-screen route does not.
    _onScreen = TickerMode.valuesOf(context).enabled;
    _syncDiscord();
    if (display.automaticFullscreen &&
        defaultTargetPlatform == TargetPlatform.android) {
      display.keyboardChanged(MediaQuery.viewInsetsOf(context).bottom > 0);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    active = state == AppLifecycleState.resumed;
    _syncDiscord();
    if (active && display.automaticFullscreen) {
      unawaited(display.change(true));
    }
    if (!active) {
      _pause();
      _panTracker = null;
      _cancelChapterTurn();
      _flush();
    }
    _awake();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_readerRoute?.onLeftSwipe == _leftSwipe) {
      _readerRoute?.onLeftSwipe = null;
    }
    _discord.dispose();
    _stopBrowserZoom?.call();
    _wheelEnd?.cancel();
    hideTimer?.cancel();
    _cancelChapterTurn();
    _flush();
    if (held) AppWakelock.release(this).ignore();
    display.removeListener(_displayChanged);
    if (ownsDisplay) display.dispose();
    _settingsFocus.dispose();
    _pageTimer.dispose();
    resources.dispose();
    layout?.dispose();
    _focus.dispose();
    scroll.dispose();
    cross.dispose();
    ticker.dispose();
    if (source?.offline == false) repo?.schedule(book, now: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return PopScope(
      canPop: !fullscreen || !_fullscreenChangedByUser,
      onPopInvokedWithResult: (popped, _) {
        // The parent can reload its Continue button before route disposal.
        if (popped) _flush();
        if (!popped && _fullscreenChangedByUser) _full(originalFullscreen);
      },
      child: Scaffold(
        backgroundColor: _paper(context),
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _key,
          onFocusChange: (focused) {
            if (!focused) _pause();
          },
          child: LayoutBuilder(
            builder: (context, c) {
              final inset = MediaQuery.paddingOf(context);
              final width = c.maxWidth - inset.horizontal;
              final narrow = width < (image ? 760 : 620);
              final top = 60.0 + inset.top,
                  bottom = (narrow && image ? 128.0 : 84.0) + inset.bottom;
              final fix = pinned && c.maxHeight > top + bottom + 96;
              final content = Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    top: fix ? top : 0,
                    bottom: fix ? bottom : 0,
                    child: SafeArea(
                      top: !fix,
                      bottom: !fix,
                      child: _surface(context),
                    ),
                  ),
                  _bar(true, top, _top(narrow)),
                  _bar(false, bottom, _bottom(narrow, width)),
                  if (preview == null)
                    PositionedDirectional(
                      start: 12 + inset.left,
                      end: 12 + inset.right,
                      bottom: (visible || pinned ? bottom : inset.bottom) + 10,
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          if (widget.onFinish != null &&
                              visible &&
                              last &&
                              !completed &&
                              _isReady(index))
                            FilledButton(
                              style: overlayActionButtonStyle(),
                              onPressed: finishing
                                  ? null
                                  : () => _finish(false),
                              child: Text(context.t('Mark chapter read')),
                            ),
                          if (canOfferNext)
                            FilledButton.icon(
                              key: const ValueKey('reader-next-chapter'),
                              style: overlayActionButtonStyle(),
                              onPressed: finishing ? null : _nextAtEnd,
                              icon: Icon(
                                rtl
                                    ? Icons.skip_previous_rounded
                                    : Icons.skip_next_rounded,
                              ),
                              label: Text(context.t('Next chapter')),
                            ),
                        ],
                      ),
                    ),
                  if (visible && preview != null)
                    Positioned(
                      bottom: bottom + 6,
                      left: 16,
                      right: 16,
                      child: Center(child: _preview(preview!)),
                    ),
                ],
              );
              return _mouseControls(content);
            },
          ),
        ),
      ),
    );
  }
}
