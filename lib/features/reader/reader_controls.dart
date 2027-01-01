part of 'reader_page.dart';

extension _ReaderControls on _ReaderState {
  void _update(VoidCallback fn) => _rebuild(fn);
  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (menu ||
        e is KeyUpEvent ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null) {
      return KeyEventResult.ignored;
    }
    final key = e.logicalKey;
    if (e is KeyDownEvent &&
        _focus.hasPrimaryFocus &&
        (key == LogicalKeyboardKey.gameButtonA ||
            key == LogicalKeyboardKey.select)) {
      _pause();
      _show(explicit: true);
      _settingsFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (!_focus.hasPrimaryFocus &&
        (key == LogicalKeyboardKey.gameButtonB ||
            key == LogicalKeyboardKey.goBack)) {
      _focus.requestFocus();
      if (!pinned) _update(() => visible = false);
      return KeyEventResult.handled;
    }
    if (!_focus.hasPrimaryFocus && key != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    final command = switch (key) {
      LogicalKeyboardKey.gameButtonA ||
      LogicalKeyboardKey.select ||
      LogicalKeyboardKey.enter => ReaderAction.controls,
      LogicalKeyboardKey.gameButtonB ||
      LogicalKeyboardKey.goBack => ReaderAction.exit,
      LogicalKeyboardKey.gameButtonLeft1 => ReaderAction.previous,
      LogicalKeyboardKey.gameButtonRight1 => ReaderAction.next,
      _ => actions.lookup(readerChord(e) ?? ''),
    };
    if (command == null ||
        (command == ReaderAction.search && !novel) ||
        (command == ReaderAction.fullscreen && display.automaticFullscreen)) {
      return KeyEventResult.ignored;
    }
    if (e is KeyRepeatEvent && !command.repeat) return KeyEventResult.handled;
    if (command != ReaderAction.faster &&
        command != ReaderAction.slower &&
        command != ReaderAction.auto) {
      _pause();
    }
    if (command != ReaderAction.controls &&
        !const [
          ReaderAction.left,
          ReaderAction.right,
          ReaderAction.forward,
          ReaderAction.back,
          ReaderAction.up,
          ReaderAction.down,
        ].contains(command)) {
      _show();
    }
    switch (command) {
      case ReaderAction.left:
        _step(rtl ? 1 : -1);
      case ReaderAction.right:
        _step(rtl ? -1 : 1);
      case ReaderAction.up:
        paged ? _step(-1) : _scrollBy(-80);
      case ReaderAction.down:
        paged ? _step(1) : _scrollBy(80);
      case ReaderAction.forward:
        _step(1);
      case ReaderAction.back:
        _step(-1);
      case ReaderAction.first:
        _jumpFraction(0);
      case ReaderAction.last:
        _jumpFraction(1);
      case ReaderAction.jump:
        _choosePage();
      case ReaderAction.previous:
        _chapter(widget.previousChapter);
      case ReaderAction.next:
        _chapter(widget.nextChapter);
      case ReaderAction.plus:
        _adjust(1);
      case ReaderAction.minus:
        _adjust(-1);
      case ReaderAction.reset:
        _adjust(0);
      case ReaderAction.mode:
        if (novel) {
          _change(ReaderOption.paged, paged ? 0 : 1);
        } else {
          _change(
            ReaderOption.mode,
            (opt(ReaderOption.mode) + 1) % ReadingMode.values.length,
          );
        }
      case ReaderAction.width:
        final key = novel ? ReaderOption.novelWidth : ReaderOption.width;
        final presets = novel
            ? [520, 640, 720, 880, 1080]
            : [640, 800, 960, 1200, 1600];
        _change(
          key,
          presets.where((v) => v > opt(key)).firstOrNull ?? presets.first,
        );
      case ReaderAction.fit:
        _change(ReaderOption.fit, (opt(ReaderOption.fit) + 1) % 5);
      case ReaderAction.fullscreen:
        _full(!fullscreen);
      case ReaderAction.auto:
        _play();
      case ReaderAction.slower:
        _speed(-1);
      case ReaderAction.faster:
        _speed(1);
      case ReaderAction.bookmark:
        _bookmark();
      case ReaderAction.bookmarks:
        _marks();
      case ReaderAction.chapters:
        _chapters();
      case ReaderAction.overview:
        _overview();
      case ReaderAction.settings:
        _settings();
      case ReaderAction.search:
        _overview(find: true);
      case ReaderAction.appearance:
        _change(ReaderOption.paper, (opt(ReaderOption.paper) + 1) % 5);
      case ReaderAction.controls:
        _toggle();
      case ReaderAction.help:
        _shortcuts();
      case ReaderAction.exit:
        _exit();
    }
    return KeyEventResult.handled;
  }

  void _exit() {
    if (_fullscreenChangedByUser) {
      _full(originalFullscreen);
      return;
    }
    _flush();
    Navigator.maybePop(context);
  }

  void _adjust(int sign) {
    if (image) {
      _zoom(sign == 0 ? 1 : session.zoom + sign * .25);
    } else {
      _change(
        ReaderOption.size,
        sign == 0 ? 19 : opt(ReaderOption.size) + sign,
      );
    }
  }

  void _speed(int sign) {
    final timer = usePageTimer;
    final key = timer ? ReaderOption.seconds : ReaderOption.speed;
    _change(key, opt(key) + sign * (timer ? -1 : 5));
  }

  Widget _bar(bool top, double height, Widget child) {
    final display = visible || pinned;
    final edge = top ? Alignment.topCenter : Alignment.bottomCenter;
    final theme = Theme.of(context);
    final controls = Theme(
      data: theme.copyWith(
        iconTheme: const IconThemeData(color: Colors.white, size: 22),
        iconButtonTheme: const IconButtonThemeData(
          style: ButtonStyle(
            foregroundColor: WidgetStatePropertyAll(Colors.white),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(foregroundColor: Colors.white),
        ),
      ),
      child: SafeArea(
        top: top,
        bottom: !top,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: MediaQuery.sizeOf(context).width < 620 ? 6 : 14,
          ),
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.3,
            child: child,
          ),
        ),
      ),
    );
    return Positioned(
      top: top ? 0 : null,
      bottom: top ? null : 0,
      left: 0,
      right: 0,
      height:
          height +
          (pinned
              ? 0
              : top
              ? 36
              : 48),
      child: IgnorePointer(
        ignoring: !display,
        child: AnimatedOpacity(
          opacity: display ? 1 : 0,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Let taps through the transparent tail of each gradient.
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: pinned ? const Color(0xff17181c) : null,
                    gradient: pinned
                        ? null
                        : LinearGradient(
                            begin: edge,
                            end: -edge,
                            colors: const [
                              Colors.black87,
                              Colors.black54,
                              Colors.transparent,
                            ],
                            stops: const [0, .52, 1],
                          ),
                  ),
                ),
              ),
              Align(
                alignment: edge,
                child: SizedBox(
                  height: height,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (_) {
                      _barPressed = true;
                      hideTimer?.cancel();
                    },
                    onPointerUp: (_) {
                      _barPressed = false;
                      _focus.requestFocus();
                      _scheduleHide();
                    },
                    onPointerCancel: (_) {
                      _barPressed = false;
                      _scheduleHide();
                    },
                    child: ExcludeFocusTraversal(
                      excluding: !display,
                      child: controls,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _icon(String label, IconData icon, VoidCallback? tap) => IconButton(
    focusNode: label == 'Reader settings' ? _settingsFocus : null,
    tooltip: context.t(label),
    icon: Icon(
      icon,
      size: 22,
      color: tap == null ? Colors.white38 : Colors.white,
    ),
    onPressed: tap,
  );
  Widget _top(bool small) => Row(
    children: [
      _icon('Back', Icons.arrow_back_rounded, _exit),
      Expanded(
        child: InkWell(
          onTap: source == null ? null : _chapters,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                source?.title ?? widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: small ? 15 : 17,
                  fontWeight: FontWeight.w700,
                  height: 1.25,
                ),
              ),
              if (source != null)
                Text(
                  widget.title,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Colors.white70,
                    height: 1.3,
                  ),
                ),
            ],
          ),
        ),
      ),
      if (!small && source != null)
        _icon('Chapters', Icons.format_list_bulleted_rounded, _chapters),
      if (!small && novel)
        _icon('Search', Icons.search_rounded, () => _overview(find: true)),
      if (!small)
        _icon('Keyboard shortcuts', Icons.keyboard_alt_outlined, _shortcuts),
      if (repo != null)
        _icon(
          'Bookmark',
          _currentMark() != null
              ? Icons.bookmark_rounded
              : Icons.bookmark_border_rounded,
          _bookmark,
        ),
      if (!display.automaticFullscreen)
        _icon(
          'Fullscreen',
          fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
          () => _full(!fullscreen),
        ),
      _icon('Reader settings', Icons.tune_rounded, _settings),
    ],
  );

  String get _count => paged && layout != null
      ? '${layout!.page(pixels) + 1} / ${layout!.stops.length}'
      : novel
      ? '${(_progress() * 100).floor()}%'
      : '${index + 1} / ${widget.count}';

  Widget _bottom(bool small, double w) {
    final previous = widget.previousChapter;
    final hideNext =
        (atEnd && yes(ReaderOption.autoNext)) ||
        (canOfferNext && preview == null);
    final next = hideNext ? null : widget.nextChapter;
    final remaining = novel && layout != null
        ? ((1 - _progress()) * layout!.lengths.last / 1000).ceil()
        : 0;
    Widget chapters(bool forward) {
      final action = forward ? next : previous;
      final name = forward ? 'Next chapter' : 'Previous chapter';
      final icon = forward != rtl
          ? Icons.skip_next_rounded
          : Icons.skip_previous_rounded;
      if (action == null) return const SizedBox.shrink();
      final showLabel =
          (!auto &&
          (w >= 1020 || w >= 780 && (previous == null || next == null)));
      if (showLabel) {
        return Flexible(
          child: TextButton.icon(
            onPressed: () => _chapter(action),
            icon: Icon(icon),
            label: Text(
              context.t(name),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        );
      }
      return _icon(name, icon, () => _chapter(action));
    }

    final arrows =
        image || !small || w >= 352 || previous == null || next == null;
    final center = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
      children: [
        if (arrows)
          _icon(
            'Previous page',
            rtl ? Icons.chevron_right : Icons.chevron_left,
            () => _step(-1),
          ),
        Flexible(
          child: TextButton(
            onPressed: _choosePage,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(48, 40),
            ),
            child: FittedBox(
              child: Text(
                _count,
                maxLines: 1,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ),
        if (arrows)
          _icon(
            'Next page',
            rtl ? Icons.chevron_left : Icons.chevron_right,
            () => _step(1),
          ),
      ],
    );
    final playback = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (auto) ...[
          _icon('Slower', Icons.remove, () => _speed(-1)),
          Text(
            usePageTimer
                ? context.tf('{count}s', {'count': opt(ReaderOption.seconds)})
                : context.tf('{count} px/s', {
                    'count': opt(ReaderOption.speed),
                  }),
            style: const TextStyle(color: Colors.white, fontSize: 12),
          ),
          _icon('Faster', Icons.add, () => _speed(1)),
        ],
        _icon(
          'Automatic scrolling',
          auto
              ? Icons.pause_circle_filled_rounded
              : Icons.play_circle_outline_rounded,
          _play,
        ),
        if (!auto && !small)
          _icon(
            'Reading mode',
            novel ? Icons.text_fields_rounded : Icons.auto_stories_outlined,
            _settings,
          ),
      ],
    );
    final zoom = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _icon(
          'Zoom out',
          Icons.remove_rounded,
          (image
                  ? session.zoom <= 1
                  : opt(ReaderOption.size) <= ReaderOption.size.min)
              ? null
              : () => _adjust(-1),
        ),
        Tooltip(
          message: context.t('Reset zoom'),
          child: TextButton(
            onPressed: () => _adjust(0),
            style: TextButton.styleFrom(
              minimumSize: const Size(60, 44),
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
            child: Text(
              image
                  ? '${(session.zoom * 100).round()}%'
                  : '${opt(ReaderOption.size)}',
              style: const TextStyle(
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
        _icon(
          'Zoom in',
          Icons.add_rounded,
          (image
                  ? session.zoom >= 5
                  : opt(ReaderOption.size) >= ReaderOption.size.max)
              ? null
              : () => _adjust(1),
        ),
      ],
    );
    final left = Row(
      children: [
        chapters(rtl),
        if (novel && remaining > 0 && w >= 850)
          Flexible(
            child: Text(
              '≈ $remaining ${context.t('min')}',
              maxLines: 1,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ),
        if (image && w >= 910)
          _icon('Page overview', Icons.grid_view_rounded, _overview),
        if (image || w >= 840) zoom,
      ],
    );
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: _timeline(),
        ),
        if (small && image)
          SizedBox(
            height: 48,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _icon('Page overview', Icons.grid_view_rounded, _overview),
                if (!auto) zoom,
                playback,
              ],
            ),
          ),
        SizedBox(
          height: 48,
          child: small && image
              ? Row(
                  children: [
                    SizedBox(width: 48, child: chapters(rtl)),
                    Expanded(child: center),
                    SizedBox(width: 48, child: chapters(!rtl)),
                  ],
                )
              : small
              ? Row(
                  children: [
                    if (!auto || w >= 370) chapters(rtl),
                    if (auto) const Spacer() else Expanded(child: center),
                    playback,
                    if (auto) const Spacer(),
                    if (!auto || w >= 370) chapters(!rtl),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: left),
                    SizedBox(width: 184, child: center),
                    Expanded(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (auto && w < 730)
                            Flexible(child: FittedBox(child: playback))
                          else
                            playback,
                          chapters(!rtl),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _timeline() => LayoutBuilder(
    builder: (context, c) {
      final value = preview ?? _progress();
      double fraction(Offset p) =>
          (rtl ? 1 - p.dx / c.maxWidth : p.dx / c.maxWidth).clamp(0, 1);
      void scrub(Offset offset) {
        _pause();
        _update(() => preview = fraction(offset));
      }

      void done() {
        _scrubbing = false;
        final p = preview;
        _update(() => preview = null);
        if (p != null) _jumpFraction(p);
      }

      return Semantics(
        label: context.t('Reading progress'),
        value: '${(value * 100).round()}%',
        increasedValue: context.t('Next page'),
        decreasedValue: context.t('Previous page'),
        excludeSemantics: true,
        onIncrease: () => _step(1),
        onDecrease: () => _step(-1),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onHover: (e) => _update(() => preview = fraction(e.localPosition)),
          onExit: (_) {
            if (_scrubbing) return;
            _update(() => preview = null);
            _scheduleHide();
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (e) {
              scrub(e.localPosition);
              done();
            },
            onHorizontalDragStart: (e) {
              _scrubbing = true;
              scrub(e.localPosition);
            },
            onHorizontalDragUpdate: (e) => scrub(e.localPosition),
            onHorizontalDragEnd: (_) => done(),
            onHorizontalDragCancel: () {
              _scrubbing = false;
              _update(() => preview = null);
              _scheduleHide();
            },
            child: SizedBox(
              height: 30,
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Directionality(
                      textDirection: rtl
                          ? TextDirection.rtl
                          : TextDirection.ltr,
                      child: LinearProgressIndicator(
                        value: value,
                        minHeight: preview == null ? 4 : 6,
                        backgroundColor: Colors.white24,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  for (final mark in bookmarks.where(
                    (m) => m['chapter'] == chapter && m['fraction'] is num,
                  ))
                    Positioned(
                      left:
                          (rtl
                                  ? 1 - (mark['fraction'] as num)
                                  : (mark['fraction'] as num)) *
                              c.maxWidth -
                          2,
                      child: const SizedBox(
                        width: 4,
                        height: 10,
                        child: ColoredBox(color: Colors.amber),
                      ),
                    ),
                  Positioned(
                    left: (rtl ? 1 - value : value) * c.maxWidth - 6,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white,
                        boxShadow: [
                          BoxShadow(blurRadius: 6, color: Colors.black45),
                        ],
                      ),
                      child: const SizedBox.square(dimension: 12),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
  Widget _preview(double f) {
    final i = novel
        ? layout!.lengths
              .lastIndexWhere((n) => n <= f * layout!.lengths.last)
              .clamp(0, widget.count - 1)
        : session.continuous || maximum > 0
        ? (f * widget.count).floor().clamp(0, widget.count - 1)
        : (f * (widget.count - 1)).round();
    final data = resources.cache[i];
    return Material(
      borderRadius: BorderRadius.circular(14),
      color: const Color(0xf51f2026),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (data != null && image)
              SizedBox(
                width: 104,
                height: 120,
                child: Image.memory(
                  data,
                  cacheHeight: 240,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            if (novel)
              SizedBox(
                width: 270,
                child: Text(
                  widget.document.blocks[i].text,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70),
                ),
              ),
            Text(
              novel ? '${(f * 100).round()}%' : '${i + 1} / ${widget.count}',
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _choosePage() async {
    _pause();
    final count = paged
        ? layout!.stops.length
        : novel
        ? 101
        : widget.count;
    if (count < 2) return;
    var target = paged
        ? layout!.page(pixels)
        : novel
        ? (_progress() * 100).round()
        : index;
    final controller = TextEditingController();
    menu = true;
    final route = DialogRoute<int>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          scrollable: true,
          title: Text(context.t('Go to page')),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  novel && !paged ? '$target%' : '${target + 1} / $count',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                Directionality(
                  textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
                  child: Slider(
                    autofocus: true,
                    min: 0,
                    max: count - 1.0,
                    divisions: count - 1,
                    value: target.toDouble(),
                    onChanged: (v) => update(() {
                      controller.clear();
                      target = v.round();
                    }),
                  ),
                ),
                TextField(
                  controller: controller,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InputDecoration(
                    hintText: novel && !paged ? '%' : context.t('Page'),
                  ),
                  onSubmitted: (_) => Navigator.pop(dialog, target),
                  onChanged: (value) {
                    final p = int.tryParse(value);
                    if (p != null) {
                      update(
                        () => target = (p - (novel && !paged ? 0 : 1)).clamp(
                          0,
                          count - 1,
                        ),
                      );
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(context.t('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, target),
              child: Text(context.t('Open')),
            ),
          ],
        ),
      ),
    );
    route.completed.whenComplete(controller.dispose).ignore();
    final choice = await Navigator.of(context, rootNavigator: true).push(route);
    menu = false;
    if (!mounted) return;
    _focus.requestFocus();
    _show();
    if (choice == null) return;
    if (paged) {
      hasAdvanced = false;
      moving = true;
      _jumpScroll(layout!.stops[choice.clamp(0, layout!.stops.length - 1)]);
      moving = false;
      _scrolled();
      _show();
    } else if (novel) {
      _jumpFraction(choice / 100);
    } else if (choice != index) {
      _move(choice, direct: false);
    }
  }
}
