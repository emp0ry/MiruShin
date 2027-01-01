part of 'reader_page.dart';

/// Keep the viewport inside the chapter and give a swipe a short glide.
class _ImageScrollPhysics extends ClampingScrollPhysics {
  const _ImageScrollPhysics({super.parent});

  @override
  double get minFlingVelocity => 120;

  @override
  double get maxFlingVelocity => 3600;

  @override
  _ImageScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _ImageScrollPhysics(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (position.outOfRange) {
      return super.createBallisticSimulation(position, velocity);
    }
    final tolerance = toleranceFor(position);
    if (velocity.abs() < tolerance.velocity ||
        velocity > 0 && position.pixels >= position.maxScrollExtent ||
        velocity < 0 && position.pixels <= position.minScrollExtent) {
      return null;
    }
    // Exponential decay at 8/s gives about 125 logical pixels of travel
    // for a 1000 px/s release. Re-measuring a scan keeps the current speed.
    return FrictionSimulation(
      math.exp(-8),
      position.pixels,
      velocity.clamp(-maxFlingVelocity, maxFlingVelocity),
      tolerance: tolerance,
    );
  }
}

/// Pinch updates project onto the *next* canvas. A normal jumpTo would start
/// a spring back towards the old bounds before the viewport is laid out.
class _ReaderScrollController extends ScrollController {
  _ReaderScrollController() : super(keepScrollOffset: false);

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _ReaderScrollPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );

  void project(double offset) =>
      (position as _ReaderScrollPosition).project(offset);

  bool get gliding => hasClients && (position as _ReaderScrollPosition).gliding;

  void stopMotion() {
    if (hasClients) (position as _ReaderScrollPosition).stopMotion();
  }

  void fling(double velocity) {
    if (!hasClients || !position.hasContentDimensions) return;
    final p = position as _ReaderScrollPosition;
    if (velocity.abs() < p.physics.minFlingVelocity) return;
    final limit = p.physics.maxFlingVelocity;
    p.goBallistic(velocity.clamp(-limit, limit));
  }

  void reanchor(double target) {
    if ((target - offset).abs() <= precisionErrorTolerance) return;
    (position as _ReaderScrollPosition).reanchor(target);
  }
}

class _ReaderScrollPosition extends ScrollPositionWithSingleContext {
  _ReaderScrollPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
  }) : super(keepScrollOffset: false);

  // A native drag recognizer can put the position on hold before the outer
  // pointer listener sees the touch that stopped the fling.
  bool _heldFling = false;
  bool get gliding =>
      activity is BallisticScrollActivity ||
      activity is HoldScrollActivity && _heldFling;

  @override
  ScrollHoldController hold(VoidCallback holdCancelCallback) {
    _heldFling = activity is BallisticScrollActivity;
    return super.hold(holdCancelCallback);
  }

  void stopMotion() {
    if (activity is BallisticScrollActivity ||
        activity is DrivenScrollActivity) {
      goIdle();
    }
  }

  // Replacing estimated scan sizes must not cancel an active finger or fling.
  void reanchor(double target) {
    final current = activity;
    if (current is BallisticScrollActivity || current is DragScrollActivity) {
      forcePixels(target);
      if (current is BallisticScrollActivity) goBallistic(current.velocity);
    } else {
      jumpTo(target);
    }
  }

  void project(double offset) {
    goIdle();
    if (pixels != offset) forcePixels(offset);
  }
}

extension _ReadingSurface on _ReaderState {
  Color _paper(BuildContext context) => switch (opt(ReaderOption.paper)) {
    1 => const Color(0xfffcfcfa),
    2 => const Color(0xff18191c),
    3 => Colors.black,
    4 => const Color(0xfff4e7cb),
    5 => Color(opt(ReaderOption.color)),
    _ => image ? Colors.black : Theme.of(context).colorScheme.surface,
  };
  Color get ink => _paper(context).computeLuminance() > .35
      ? const Color(0xff24211d)
      : const Color(0xffe3e2e5);
  double get side => cross.hasClients ? cross.offset : 0;
  Rect get screen {
    final s = session;
    final x = horizontal
        ? (reverse ? s.canvas.width - s.viewport.width - pixels : pixels)
        : side;
    return Offset(x, horizontal ? side : pixels) & s.viewport;
  }

  double _progress() {
    if (novel && layout != null) {
      final l = layout!;
      if (maximum <= 0) return 0;
      if (atEnd) return 1;
      final p = _position();
      return ((l.lengths[index] + p.character) / l.lengths.last).clamp(0, 1);
    }
    if (!image || session.rects.isEmpty) {
      return index / math.max(1, widget.count - 1);
    }
    if (!session.continuous && maximum <= 0) {
      return index / math.max(1, widget.count - 1);
    }
    if (atEnd && maximum > 0) return 1;
    final p = _position();
    return ((index + (horizontal ? p.x : p.y)) / widget.count).clamp(0, 1);
  }

  ReaderPosition _position() {
    if (session.rects.isEmpty || index >= session.rects.length) {
      return ReaderPosition(index);
    }
    final r = session.positionBounds;
    if (r.isEmpty) return ReaderPosition(index, zoom: session.zoom);
    if (novel && layout != null) {
      final l = layout!;
      final y = (pixels + l.rects.first.top - r.top).clamp(
        0.0,
        math.max(0.0, r.height - 1),
      );
      return ReaderPosition(
        index,
        character: l.position(index, y.toDouble()),
        contextHash: l.blocks[index].fingerprint,
      );
    }
    if (!image) return ReaderPosition(index);
    final v = screen;
    return ReaderPosition(
      index,
      x: ((reverse ? r.right - v.right : v.left - r.left) / r.width).clamp(
        0,
        1,
      ),
      y: ((v.top - r.top) / r.height).clamp(0, 1),
      zoom: session.zoom,
    );
  }

  void _anchor() {
    if (restore == null && loaded && session.rects.isNotEmpty) {
      restore = _position();
    }
  }

  void _jumpScroll(double value) {
    if (scroll.hasClients) scroll.jumpTo(value.clamp(0, maximum));
  }

  void _restore(ReaderPosition point) {
    final id = ++epoch;
    // Preserve the original fractional offset through the provisional layout
    // of old addons that do not supply pixel dimensions.
    if (image && session.sizes[index] == null) awaitingSize ??= point;
    moving = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          id != epoch ||
          !scroll.hasClients ||
          session.rects.isEmpty) {
        return;
      }
      final r = session.positionBounds;
      double main, across;
      if (novel) {
        final l = layout!;
        main = (l.offset(index, point.character) - l.rects.first.top).clamp(
          0,
          maximum,
        );
        if (paged) main = l.stops[l.page(main)];
        across = 0;
      } else {
        final y = r.top + r.height * point.y;
        final x =
            (reverse ? session.canvas.width - r.right : r.left) +
            r.width * point.x;
        main = horizontal ? x : y;
        across = horizontal ? y : x;
      }
      // Even a no-op jump cancels a drag or fling. Measuring the following
      // page normally changes the extent without moving our anchor.
      scroll.reanchor(main.clamp(0.0, maximum));
      if (cross.hasClients) {
        cross.reanchor(across.clamp(0.0, cross.position.maxScrollExtent));
      }
      moving = false;
      _pageTimer.value = usePageTimer;
      restore = null;
      if (novel) {
        session.index = session.at(pixels + layout!.rects.first.top, false);
        rendered.add(index);
      }
      _savePage();
      _rebuild(() {});
      _resumeChapterTurn();
    });
  }

  // A zoomed spread can pan entirely onto its other page. Keep the
  // bookmark and the page used after rotating to portrait on that page.
  int _pageInView() {
    if (image && !session.continuous && session.shown.length == 2) {
      final v = screen;
      if (!session.rects[index].overlaps(v)) {
        return session.shown
                .where((i) => session.rects[i].overlaps(v))
                .firstOrNull ??
            index;
      }
      return index;
    }
    final start = pixels + (novel ? layout!.rects.first.top : 0);
    return session.at(start, reverse);
  }

  void _scrolled() {
    if (moving || !mounted || session.rects.isEmpty) return;
    if (_resizeOnScroll) geometry = null;
    awaitingSize = null;
    final next = _pageInView();
    _hasInteraction = true;
    if (autoHide &&
        visible &&
        preview == null &&
        !menu &&
        _focus.hasPrimaryFocus &&
        !auto) {
      visible = false;
    }
    if (index != next) {
      session.index = next;
      if (novel) rendered.add(index);
    }
    if (WidgetsBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      _rebuild(() {});
    }
    _savePage();
  }

  void _go(ReaderPosition p, {bool direct = false}) {
    if (p.page < 0 || p.page >= widget.count) return;
    _cancelChapterTurn();
    _hasInteraction = true;
    if (!direct) {
      hasAdvanced = false;
      _pause();
    }
    _flush();
    _rebuild(() {
      _pendingZoom = null;
      session.index = widget.document.restore(p, widget.count);
      session.zoom = p.zoom;
      if (session.sizes[index] != null) {
        session.measure(index, session.sizes[index]!);
      }
      awaitingSize = null;
      restore = p;
      geometry = null;
      if (image) rendered.remove(index);
    });
    _focus.requestFocus();
    if (!direct) _show();
  }

  void _move(int target, {bool direct = true}) {
    if (target < 0 || target >= widget.count) return;
    if (direct && target > index && _isReady(index)) {
      hasAdvanced = true;
    }
    _go(ReaderPosition(target), direct: direct);
  }

  void _scrollBy(double amount) {
    if (!scroll.hasClients) return;
    if (amount > 0 && _isReady(index)) hasAdvanced = true;
    final value = (pixels + amount).clamp(0.0, maximum);
    if (MediaQuery.disableAnimationsOf(context)) {
      _jumpScroll(value);
      return;
    }
    scroll.animateTo(
      value,
      duration: const Duration(milliseconds: 190),
      curve: Curves.easeOutCubic,
    );
  }

  void _step(int sign, {bool automatic = false}) {
    if (moving || finishing) return;
    if (yes(ReaderOption.haptics) && !automatic) {
      HapticFeedback.selectionClick().ignore();
    }
    if (!automatic) _pause();
    if (paged) {
      final l = layout!;
      final target = l.page(pixels) + sign;
      if (target >= 0 && target < l.stops.length) {
        if (sign > 0) hasAdvanced = true;
        _jumpScroll(l.stops[target]);
        return;
      }
    } else if ((sign > 0 && pixels < maximum - 1) || (sign < 0 && pixels > 1)) {
      _scrollBy(
        sign *
            (horizontal ? session.viewport.width : session.viewport.height) *
            .88,
      );
      return;
    }
    if (!novel && !session.continuous) {
      final base = session.shown.length == 2
          ? (sign < 0 ? session.shown.first : session.shown.last)
          : index;
      if (base + sign >= 0 && base + sign < widget.count) {
        if (image && sign < 0) {
          _go(ReaderPosition(base - 1, y: 1), direct: true);
        } else {
          _move(base + sign);
        }
        return;
      }
    }
    if (image &&
        sign < 0 &&
        !automatic &&
        session.zoom == 1 &&
        widget.previousChapter != null &&
        active &&
        !menu) {
      _turnChapter(forward: false);
      return;
    }
    if (sign > 0 && atEnd) {
      _pause();
      // A chapter may open on its last page. A deliberate page turn still
      // works there, while _finish(true) requires actual reading progress.
      if ((hasAdvanced || !automatic) &&
          _isReady(index) &&
          (!image || _isReady(widget.count - 1)) &&
          failed.isEmpty) {
        final turn = _turnGeneration;
        _finish(true).then((_) {
          if (mounted &&
              turn == _turnGeneration &&
              atEnd &&
              active &&
              !menu &&
              widget.nextChapter != null &&
              yes(ReaderOption.autoNext)) {
            display.resumeAuto = automatic;
            _turnChapter(forward: true);
          }
        });
      }
    }
    _show();
  }

  void _jumpFraction(double value) {
    if (novel && layout != null) {
      final l = layout!;
      final target = (value * l.lengths.last).round();
      final i = (l.lengths.lastIndexWhere(
        (e) => e <= target,
      )).clamp(0, widget.count - 1);
      _go(ReaderPosition(i, character: target - l.lengths[i]));
    } else if (session.continuous || maximum > 0) {
      final t = value * widget.count;
      final i = t.floor().clamp(0, widget.count - 1);
      _go(
        ReaderPosition(i, x: horizontal ? t - i : 0, y: horizontal ? 0 : t - i),
      );
    } else {
      _move((value * (widget.count - 1)).round(), direct: false);
    }
  }

  bool _browserZoom(double scale, Offset? position) {
    if (!mounted ||
        !loaded ||
        menu ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final box = _surfaceKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return false;
    final focal = position == null
        ? box.size.center(Offset.zero)
        : box.globalToLocal(position);
    if (!box.size.contains(focal)) return false;
    _zoom(session.zoom * scale, focal: focal);
    return true;
  }

  _ZoomAnchor? _anchorAt(Offset focal) {
    if (session.rects.isEmpty) return null;
    final point = screen.topLeft + focal;
    final page = session.continuous
        ? session.at(
            horizontal
                ? (reverse ? session.canvas.width - point.dx : point.dx)
                : point.dy,
            reverse,
          )
        : index;
    // The gutter and both pages are one zoom target, independent of which
    // page currently owns the bookmark.
    final r = session.zoomBounds(page);
    if (r.isEmpty) return null;
    return (
      page: page,
      fraction: Offset(
        (point.dx - r.left) / r.width,
        (point.dy - r.top) / r.height,
      ),
    );
  }

  void _zoom(double value, {Offset? focal, _ZoomAnchor? anchor}) {
    if (!image || !value.isFinite) return;
    _cancelChapterTurn();
    _pause();
    value = value.clamp(1, 5);
    if (value == session.zoom && anchor == null) return;
    final f = focal ?? session.viewport.center(Offset.zero);
    final focus = anchor ?? _anchorAt(f);
    if (focus == null) return;
    // Combine both fingers' moves into a single projection before paint.
    if (_pendingZoom == null) {
      SchedulerBinding.instance.scheduleFrameCallback((_) => _applyZoom());
    }
    _pendingZoom = (anchor: focus, focal: f);
    session.zoom = value;
  }

  void _applyZoom() {
    final zoom = _pendingZoom;
    _pendingZoom = null;
    if (!mounted || zoom == null || !scroll.hasClients || !cross.hasClients) {
      return;
    }
    final s = session;
    final anchor = zoom.anchor;
    // Do not let a provisional size or an older restore overwrite this gesture.
    epoch++;
    restore = null;
    awaitingSize = null;
    moving = true;
    s.index = anchor.page;
    s.layoutImages(s.viewport, rtl);
    final r = s.zoomBounds(anchor.page);
    final dx = r.left + r.width * anchor.fraction.dx - zoom.focal.dx;
    final dy = r.top + r.height * anchor.fraction.dy - zoom.focal.dy;
    final maxX = s.canvas.width - s.viewport.width;
    final maxY = s.canvas.height - s.viewport.height;
    final targetX = reverse ? maxX - dx : dx;
    final x = targetX.clamp(0.0, maxX);
    final y = dy.clamp(0.0, maxY);
    scroll.project(horizontal ? x : y);
    cross.project(horizontal ? y : x);
    s.index = _pageInView();
    // After hitting a boundary, reversing direction must move immediately.
    if (x != targetX || y != dy) {
      if (_pointers.length == 2) _pinchAnchor = _anchorAt(zoom.focal);
      if (_trackpadZooming) _trackpadAnchor = _anchorAt(zoom.focal);
    }
    _rebuild(() {});
    final id = epoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || id != epoch) return;
      moving = false;
      _pageTimer.value = usePageTimer;
      _savePage();
      if (pinch == 0) _rebuild(() {});
    });
  }

  void _layout(BuildContext context, Size view) {
    final theme = Theme.of(context);
    final key = (
      view,
      MediaQuery.textScalerOf(context),
      Localizations.localeOf(context),
      theme.brightness,
      search,
      fonts,
    );
    if (geometry != key) {
      _resizeOnScroll = false;
      _anchor();
      geometry = key;
      if (novel) {
        layout?.dispose();
        final l = layout = NovelLayout(
          widget.document.blocks,
          prefs,
          view,
          theme.textTheme.bodyLarge!.copyWith(color: ink),
          MediaQuery.textScalerOf(context),
          Localizations.localeOf(context),
          theme.colorScheme.primary,
          _link,
          search,
        );
        session
          ..viewport = view
          ..canvas = Size(view.width, l.height)
          ..rects = l.rects
          ..shown = List.generate(widget.count, (i) => i);
      } else {
        session.layoutImages(view, rtl);
      }
      _restore(restore ?? ReaderPosition(index));
    }
  }

  Widget _surface(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      if (!image && !novel) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          child: _legacy(),
        );
      }
      if (c.maxHeight < 1 || c.maxWidth < 1) return const SizedBox.shrink();
      _layout(context, c.biggest);
      final s = session;
      final v = screen;
      final main = horizontal ? s.viewport.width : s.viewport.height;
      final start = s.at(math.max(0, pixels - main * .35), reverse);
      final end = s.at(pixels + main * 1.35, reverse);
      final live = (!novel && !s.continuous)
          ? s.shown
          : <int>[for (int i = start; i <= end; i++) i];
      if (!live.contains(index)) live.add(index);
      if (moving && s.continuous && !novel && !s.rects[index].overlaps(v)) {
        live
          ..clear()
          ..add(index);
      }
      if (novel) busyPages.removeWhere((i, _) => !live.contains(i));
      if (image) {
        final next = _nextImages;
        final keep = {...live, ...next};
        _prefetchTargets.removeWhere((i) => !next.contains(i));
        resources.retain(keep);
        busyPages.removeWhere((k, _) => !keep.contains(k));
        rendered.removeWhere((k) => !keep.contains(k));
      }
      Widget page = SizedBox(
        width: s.canvas.width,
        height: s.canvas.height,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (final i in live)
              Positioned.fromRect(
                key: ValueKey(i),
                rect: s.rects[i],
                child: RepaintBoundary(
                  child: novel
                      ? _block(i)
                      : _page(
                          i,
                          v.intersect(s.rects[i]).shift(-s.rects[i].topLeft),
                        ),
                ),
              ),
          ],
        ),
      );
      if (image) {
        if (yes(ReaderOption.gray)) {
          page = ColorFiltered(
            colorFilter: const ColorFilter.matrix([
              .2126,
              .7152,
              .0722,
              0,
              0,
              .2126,
              .7152,
              .0722,
              0,
              0,
              .2126,
              .7152,
              .0722,
              0,
              0,
              0,
              0,
              0,
              1,
              0,
            ]),
            child: page,
          );
        }
        if (yes(ReaderOption.invert)) {
          page = ColorFiltered(
            colorFilter: const ColorFilter.matrix([
              -1,
              0,
              0,
              0,
              255,
              0,
              -1,
              0,
              0,
              255,
              0,
              0,
              -1,
              0,
              255,
              0,
              0,
              0,
              1,
              0,
            ]),
            child: page,
          );
        }
      }
      final physics = paged || pinch > 0
          ? const NeverScrollableScrollPhysics()
          : image
          ? const _ImageScrollPhysics()
          : const ClampingScrollPhysics();
      page = SingleChildScrollView(
        controller: cross,
        scrollDirection: horizontal ? Axis.vertical : Axis.horizontal,
        physics: physics,
        child: page,
      );
      page = SingleChildScrollView(
        controller: scroll,
        reverse: reverse,
        scrollDirection: horizontal ? Axis.horizontal : Axis.vertical,
        physics: physics,
        child: page,
      );
      // A zoomed page follows one pointer in two dimensions. Keep the
      // scrollables for layout, wheel signals and native trackpad scrolling.
      if (image) {
        final behavior = ScrollConfiguration.of(context);
        page = ScrollConfiguration(
          behavior: s.zoom > 1
              ? behavior.copyWith(
                  dragDevices: const {PointerDeviceKind.trackpad},
                )
              : behavior,
          child: page,
        );
      }
      if (paged) {
        final l = layout!,
            n = layout!.page(pixels),
            pad = layout!.rects.first.top;
        page = ClipRect(
          clipper: _PageClip(
            pad,
            n + 1 < l.stops.length ? l.stops[n + 1] - pixels : l.pageHeight,
          ),
          child: page,
        );
      }
      return NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n is ScrollStartNotification && n.dragDetails != null) {
            _pause();
            _focus.requestFocus();
          }
          if (n.depth == 0 && _backPull != null) {
            if (n is OverscrollNotification &&
                n.dragDetails != null &&
                n.overscroll < 0) {
              _backPull = _backPull! - n.overscroll;
            } else if (n is ScrollUpdateNotification && pixels > 1) {
              _backPull = null;
            }
          }
          if (n is ScrollUpdateNotification &&
              n.depth == 0 &&
              (n.scrollDelta ?? 0) > 0 &&
              !moving &&
              _isReady(index)) {
            hasAdvanced = true;
            _checkAutoProgress();
          }
          if (n is ScrollEndNotification && !moving) {
            // A diagonal pan can finish on one axis long before the other.
            if (n.depth == 0 ? cross.gliding : scroll.gliding) return false;
            // jumpTo ends a scroll on every pan update, even mid-gesture.
            _turnOnRelease = _pointers.isNotEmpty && atEnd;
            if (!_turnOnRelease) _scheduleChapterTurn();
          }
          return false;
        },
        child: _gestures(
          Stack(
            fit: StackFit.expand,
            children: [
              page,
              if (opt(ReaderOption.light) < 100)
                IgnorePointer(
                  child: ColoredBox(
                    color: Colors.black.withValues(
                      alpha: 1 - opt(ReaderOption.light) / 100,
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );

  Widget _block(int i) {
    final l = layout!, b = l.blocks[i];
    if (b.image != null && widget.document.illustration != null) {
      return FutureBuilder<Uint8List>(
        future: busyPages.putIfAbsent(
          i,
          () => widget.document.illustration!(b.image!),
        ),
        builder: (context, s) {
          if (s.hasError) return _error(i);
          if (!s.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          return GestureDetector(
            onTap: () => showDialog<void>(
              context: context,
              builder: (context) => Dialog.fullscreen(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: InteractiveViewer(
                        maxScale: 5,
                        child: Image.memory(
                          s.requireData,
                          fit: BoxFit.contain,
                          cacheWidth: 2048,
                        ),
                      ),
                    ),
                    const SafeArea(child: CloseButton()),
                  ],
                ),
              ),
            ),
            child: Image.memory(
              s.requireData,
              cacheWidth: 1280,
              semanticLabel: b.text,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => _error(i),
            ),
          );
        },
      );
    }
    final span = l.spans[i];
    return span.children == null
        ? SelectableText(
            span.text!,
            style: span.style,
            textAlign: l.align,
            textDirection: l.directions[i],
            textScaler: l.scaler,
            onTap: _textTap,
            onSelectionChanged: (_, _) => _pause(),
          )
        : SelectableText.rich(
            span,
            textAlign: l.align,
            textDirection: l.directions[i],
            textScaler: l.scaler,
            onTap: _textTap,
            onSelectionChanged: (_, _) => _pause(),
          );
  }

  Widget _legacy() => FutureBuilder<Uint8List>(
    key: ValueKey(index),
    future: busyPages.putIfAbsent(index, () => widget.read(index)),
    builder: (context, s) {
      if (s.hasError) return _error(index);
      if (!s.hasData) return const Center(child: CircularProgressIndicator());
      final i = index;
      WidgetsBinding.instance.addPostFrameCallback((_) => _seen(i));
      return SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: SelectableText(
          utf8.decode(s.requireData),
          onTap: _toggle,
          style: TextStyle(color: ink, fontSize: 19, height: 1.65),
        ),
      );
    },
  );
  Widget _page(int i, Rect area) {
    final request = busyPages.putIfAbsent(i, () => resources.request(i));
    Widget centered(Widget child) {
      if (area.isEmpty) return const SizedBox.shrink();
      return Stack(
        children: [
          Positioned.fromRect(
            rect: area,
            child: Center(child: child),
          ),
        ],
      );
    }

    return FutureBuilder<Uint8List>(
      key: ObjectKey(request),
      future: request,
      // A completed lookahead should paint immediately, without a frame
      // of loading indicators while Future.value delivers the same bytes.
      initialData: resources.cache[i],
      builder: (context, s) {
        if (s.hasError) return centered(_error(i));
        if (!s.hasData) return centered(const CircularProgressIndicator());
        return ReaderImage(
          crop: yes(ReaderOption.crop) && !session.continuous,
          index: i,
          bytes: s.requireData,
          resources: resources,
          visible: area,
          decodeWidth: _pinchWidths[i],
          spreadWidth: session.isPair
              ? session.rects[i].width / session.zoom
              : null,
          rendered: (band) {
            if (busyPages[i] == request) _seen(i, band);
          },
          error: () => centered(_error(i)),
          label: "${context.t('Page')} ${i + 1} / ${widget.count}",
        );
      },
    );
  }

  Widget _error(int i) {
    failed.add(i);
    rendered.remove(i);
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.broken_image_outlined, color: ink, size: 32),
          const SizedBox(height: 12),
          Semantics(
            liveRegion: true,
            child: Text(
              context.t('Could not load this page.'),
              style: TextStyle(color: ink),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            onPressed: () => _rebuild(() {
              resources.discard(i);
              failed.remove(i);
              busyPages.remove(i);
              rendered.remove(i);
            }),
            icon: const Icon(Icons.refresh),
            label: Text(context.t('Retry')),
          ),
        ],
      ),
    );
  }

  void _textTap() {
    if (_tap == null || !mounted) return;
    _tapAction(_tap!);
    _tap = null;
  }

  void _tapAction(Offset point) {
    _focus.requestFocus();
    final x = point.dx / session.viewport.width;
    if (yes(ReaderOption.taps) && (x < .25 || x > .75)) {
      _step(
        (x > .5 ? 1 : -1) *
            (rtl ? -1 : 1) *
            (opt(ReaderOption.taps) == 2 ? -1 : 1),
      );
    } else {
      _toggle();
    }
  }

  void _cancelChapterTurn() {
    _turnGeneration++;
    turnTimer?.cancel();
    _turnOnRelease = false;
    _pendingTurn = false;
  }

  bool get _canAutoTurn =>
      active &&
      !menu &&
      !auto &&
      atEnd &&
      hasAdvanced &&
      yes(ReaderOption.autoNext);

  void _scheduleChapterTurn() {
    _cancelChapterTurn();
    if (moving || !_canAutoTurn) return;
    turnTimer = Timer(const Duration(milliseconds: 750), () {
      _pendingTurn = true;
      _resumeChapterTurn();
    });
  }

  // The last frame or the progress write can finish after the timer.
  // Resume from those events instead of polling while the reader is idle.
  void _resumeChapterTurn() {
    if (!_pendingTurn || !mounted || moving || finishing) return;
    if (scroll.gliding || cross.gliding) return;
    if (!_canAutoTurn || failed.isNotEmpty) {
      _pendingTurn = false;
      return;
    }
    if (!_isReady(index) || (image && !_isReady(widget.count - 1))) return;
    _pendingTurn = false;
    _step(1);
  }

  // One continuous gesture may reach the edge. Only a new gesture starting
  // there can turn back, so natural deceleration never changes chapters.
  void _beginBackPull() {
    _wheelEnd?.cancel();
    _backPull =
        image &&
            _pointers.isEmpty &&
            !scroll.gliding &&
            !cross.gliding &&
            session.zoom == 1 &&
            pixels <= 1 &&
            maximum > 0 &&
            (widget.previousChapter != null || !session.continuous && index > 0)
        ? 0
        : null;
  }

  bool _endBackPull() {
    final distance = _backPull;
    _backPull = null;
    if (distance == null ||
        distance < 64 ||
        pixels > 1 ||
        session.zoom != 1 ||
        pinch > 0 ||
        !active ||
        menu ||
        !mounted) {
      return false;
    }
    _step(-1);
    return true;
  }

  void _wheelPull(double delta) {
    if (_wheelEnd?.isActive != true) _beginBackPull();
    _wheelEnd?.cancel();
    if (_backPull != null && delta < 0) {
      _backPull = _backPull! - delta;
    } else {
      _backPull = null;
    }
    // Trackpad momentum can arrive as a stream of wheel events. Wait for
    // the last event so it cannot also scroll the incoming chapter.
    _wheelEnd = Timer(const Duration(milliseconds: 160), _endBackPull);
  }

  void _panZoomedPage(PointerMoveEvent event) {
    var delta = event.localDelta;
    if (_tap case final start?) {
      delta = event.localPosition - start;
      if (delta.distance <=
          computeHitSlop(
            event.kind,
            MediaQuery.maybeGestureSettingsOf(context),
          )) {
        return;
      }
      _tap = null;
      _focus.requestFocus();
    }
    // The last pinch update and the remaining finger can move in one frame.
    if (_pendingZoom case final zoom?) {
      _pendingZoom = (anchor: zoom.anchor, focal: zoom.focal + delta);
      return;
    }
    final main = horizontal ? delta.dx : delta.dy;
    final across = horizontal ? delta.dy : delta.dx;
    if (main != 0) _jumpScroll(pixels + (reverse ? main : -main));
    if (across != 0 && cross.hasClients) {
      cross.jumpTo((side - across).clamp(0, cross.position.maxScrollExtent));
    }
  }

  void _flingPage(Velocity release) {
    if (!active || menu || pinch > 0 || _pendingZoom != null) return;
    // Cap the vector before splitting the axes so even a fast diagonal pan
    // stays within 150 logical pixels of the detail the user was inspecting.
    final velocity = release.clampMagnitude(0, 1600).pixelsPerSecond * .75;
    final main = horizontal ? velocity.dx : velocity.dy;
    final across = horizontal ? velocity.dy : velocity.dx;
    scroll.fling(reverse ? main : -main);
    cross.fling(-across);
  }

  Widget _gestures(Widget child) {
    void swipe(DragEndDetails details, Axis axis) {
      final vertical = axis == Axis.vertical;
      final velocity = details.primaryVelocity ?? 0;
      final start = _tap;
      if (image && (start == null || pinch > 0 || session.zoom != 1)) return;
      final int direction;
      if (velocity.abs() >= 100) {
        direction = velocity < 0 ? 1 : -1;
      } else {
        if (!image || start == null) return;
        // A deliberate swipe may finish at rest. Use the full displacement
        // from pointer down, including movement before the drag was accepted.
        final delta = details.localPosition - start;
        final distance = vertical ? delta.dy : delta.dx;
        final view = session.viewport;
        final threshold = ((vertical ? view.height : view.width) * .12).clamp(
          36.0,
          72.0,
        );
        if (distance.abs() < threshold) return;
        direction = distance < 0 ? 1 : -1;
      }
      _step(!vertical && rtl ? -direction : direction);
    }

    void beginPinch() {
      _tap = null;
      initialScale = session.zoom;
      final a = _pointers.values.first, b = _pointers.values.last;
      _pinchAnchor = _anchorAt((a + b) / 2);
      // Reuse the decoded pages throughout the gesture. Request a sharper
      // image once at release instead of on every intermediate zoom step.
      if (!session.continuous && _pinchWidths.isEmpty) {
        for (final i in session.shown) {
          _pinchWidths[i] = session.rects[i].width;
        }
      }
      _rebuild(() => pinch = math.max(1, (a - b).distance));
    }

    void down(PointerDownEvent e) {
      _stoppedFling = image && (scroll.gliding || cross.gliding);
      _beginBackPull();
      _tap = e.localPosition;
      if (e.buttons != kMiddleMouseButton || opt(ReaderOption.mouse) != 1) {
        _pause();
      }
      _cancelChapterTurn();
      if (e.buttons == kMiddleMouseButton) {
        switch (opt(ReaderOption.mouse)) {
          case 0:
            _toggle();
          case 1:
            _play();
          case 2:
            _bookmark();
        }
      }
      _pointers[e.pointer] = e.localPosition;
      _panTracker =
          image &&
              session.zoom > 1 &&
              _pointers.length == 1 &&
              e.kind != PointerDeviceKind.mouse
          ? (ScrollConfiguration.of(context).velocityTrackerBuilder(context)(e)
              ..addPosition(e.timeStamp, e.localPosition))
          : null;
      if (image && _pointers.length == 2) beginPinch();
    }

    void end(PointerEvent e) {
      _pointers.remove(e.pointer);
      if (e is PointerCancelEvent) {
        _backPull = null;
        _tap = null;
      }
      final tracker = _panTracker;
      _panTracker = null;
      if (pinch > 0 && _pointers.length == 1) {
        // Fingers rarely lift together. Ignore release jitter and allow the
        // remaining finger to pan, but only a fresh touch can start a fling.
        _tap = _pointers.values.single;
      }
      if (_pointers.length < 2) {
        _pinchAnchor = null;
        _pinchWidths.clear();
      } else if (image && _pointers.length == 2) {
        beginPinch();
      }
      // Keep page turns suspended until the last finger is lifted.
      if (_pointers.isEmpty) {
        if (_endBackPull()) return;
        if (e is PointerUpEvent && tracker != null && _tap == null) {
          _flingPage(tracker.getVelocity());
        }
        if (pinch > 0) {
          _tap = null;
          _rebuild(() => pinch = 0);
        }
        if (e is PointerUpEvent &&
            _turnOnRelease &&
            !scroll.gliding &&
            !cross.gliding) {
          _scheduleChapterTurn();
        }
      }
    }

    return Listener(
      key: _surfaceKey,
      onPointerPanZoomStart: (e) {
        _beginBackPull();
        _cancelChapterTurn();
        if (image) _tap = e.localPosition;
        _trackpadAnchor = _anchorAt(e.localPosition);
        _trackpadStart = session.zoom;
        _trackpadZooming = false;
      },
      onPointerPanZoomUpdate: (e) {
        // Native trackpads report cumulative scale, including 1 for plain pans.
        if (e.scale == 1 && !_trackpadZooming) return;
        _backPull = null;
        _tap = null;
        _trackpadZooming = true;
        _zoom(
          _trackpadStart * e.scale,
          focal: e.localPosition + e.localPan,
          anchor: _trackpadAnchor,
        );
      },
      onPointerPanZoomEnd: (_) {
        _endBackPull();
        _trackpadZooming = false;
        _trackpadAnchor = null;
      },
      onPointerDown: down,
      onPointerCancel: end,
      onPointerUp: end,
      onPointerMove: (e) {
        if (!_pointers.containsKey(e.pointer)) return;
        _pointers[e.pointer] = e.localPosition;
        if (_pointers.length == 2 && pinch > 0) {
          final a = _pointers.values.first, b = _pointers.values.last;
          _zoom(
            initialScale * (a - b).distance / pinch,
            focal: (a + b) / 2,
            anchor: _pinchAnchor,
          );
        } else if (image &&
            (session.zoom > 1 || pinch > 0) &&
            _pointers.length == 1) {
          _panTracker?.addPosition(e.timeStamp, e.localPosition);
          _panZoomedPage(e);
        }
      },
      onPointerSignal: (e) {
        if (e is PointerScaleEvent) {
          // Browser pinch signals are relative to the preceding event.
          _zoom(session.zoom * e.scale, focal: e.localPosition);
          return;
        }
        if (e is! PointerScrollEvent) return;
        _pause();
        final dy = e.scrollDelta.dy;
        if (HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed) {
          if (dy == 0) return;
          _zoom(session.zoom - dy.sign * .2, focal: e.localPosition);
          return;
        }
        if (image && maximum > 0 && session.zoom == 1) {
          final dx = e.scrollDelta.dx;
          _wheelPull(horizontal && dx != 0 ? (reverse ? -dx : dx) : dy);
        }
        if (dy == 0) return;
        if (horizontal && e.scrollDelta.dx == 0) {
          _scrollBy(dy);
        } else if ((paged || (!novel && !session.continuous && maximum <= 0)) &&
            turnTimer?.isActive != true) {
          _step(dy.sign.toInt());
          turnTimer = Timer(const Duration(milliseconds: 250), () {});
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapUp: pinch > 0
            ? null
            : (d) {
                if (!_stoppedFling) _tapAction(d.localPosition);
              },
        onDoubleTapDown: image && pinch == 0
            ? (d) => _zoom(session.zoom > 1 ? 1 : 2, focal: d.localPosition)
            : null,
        onDoubleTap: image && pinch == 0 ? () {} : null,
        onHorizontalDragEnd:
            pinch == 0 && (!horizontal || maximum == 0) && session.zoom == 1
            ? (e) => swipe(e, Axis.horizontal)
            : null,
        onVerticalDragEnd:
            pinch == 0 &&
                (paged ||
                    session.zoom == 1 &&
                        (session.mode == ReadingMode.verticalPage ||
                            image && session.continuous && !horizontal) &&
                        maximum == 0)
            ? (e) => swipe(e, Axis.vertical)
            : null,
        child: child,
      ),
    );
  }
}

class _PageClip extends CustomClipper<Rect> {
  _PageClip(this.pad, this.height);
  final double pad, height;
  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, pad - .1, size.width, height + .2);
  @override
  bool shouldReclip(_PageClip old) => pad != old.pad || height != old.height;
}
