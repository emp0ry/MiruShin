part of '../player_page.dart';

bool _isPositionBuffered(PlayerEngine controller, Duration position) {
  final Duration duration = controller.value.duration;
  final int totalMs = duration.inMilliseconds;
  if (totalMs <= 0) return false;

  final int positionMs = position.inMilliseconds.clamp(0, totalMs).toInt();
  final int toleranceMs = const Duration(milliseconds: 850).inMilliseconds;
  for (final PlayerBufferedRange range in controller.value.buffered) {
    final int startMs = range.start.inMilliseconds.clamp(0, totalMs).toInt();
    final int endMs = range.end.inMilliseconds.clamp(0, totalMs).toInt();
    if (endMs <= startMs) continue;
    if (positionMs >= startMs - toleranceMs &&
        positionMs <= endMs + toleranceMs) {
      return true;
    }
  }
  return false;
}

/// The player's timeline, and the time above it, for the small window.
class PlayerTimeline extends ConsumerWidget {
  const PlayerTimeline({
    required this.engine,
    required this.interactions,
    required this.height,
    required this.previewWidth,
    required this.timeSize,
    super.key,
  });

  final PlayerEngine engine;
  final TimelineInteractionTracker interactions;
  final double height;
  final double previewWidth;
  final double timeSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Stack(
    clipBehavior: Clip.none,
    children: <Widget>[
      Positioned(
        left: 10,
        bottom: height / 2 + 8,
        child: IgnorePointer(
          child: AnimatedOpacity(
            // The frame above the timeline tells its own time.
            opacity: interactions.isActive ? 0 : 1,
            duration: AppAnimations.duration(context, AppAnimations.quick),
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.2,
              child: _PositionLabel(
                controller: engine,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: timeSize,
                  height: 1,
                  letterSpacing: 0,
                ),
              ),
            ),
          ),
        ),
      ),
      _PositionBar(
        controller: engine,
        interactions: interactions,
        hoverRegionKey: ObjectKey(engine),
        height: height,
        previewWidth: previewWidth,
        skipMarkers: _effectiveSkipMarkers(
          ref.watch(skipMarkersProvider).asData?.value,
          ref.watch(
                playbackControllerProvider.select((s) => s.item?.skipMarkers),
              ) ??
              const SkipMarkers(),
        ),
      ),
    ],
  );
}

class _PositionBar extends ConsumerStatefulWidget {
  const _PositionBar({
    required this.controller,
    required this.interactions,
    required this.hoverRegionKey,
    this.skipMarkers,
    this.height = 10,
    this.previewWidth = 240,
  });

  final PlayerEngine controller;
  final SkipMarkers? skipMarkers;
  final TimelineInteractionTracker interactions;
  final Key hoverRegionKey;

  /// How tall the area that takes the pointer is.
  final double height;

  /// The width of the frame shown above the timeline.
  final double previewWidth;

  @override
  ConsumerState<_PositionBar> createState() => _PositionBarState();
}

class _PositionBarState extends ConsumerState<_PositionBar> {
  final Object _dragOwner = Object();
  double? _dragValue;
  double? _hoverValue;
  Duration? _lastDragPosition;

  Duration _positionFromValue(Duration duration, double value) {
    return Duration(milliseconds: (duration.inMilliseconds * value).round());
  }

  @override
  void initState() {
    super.initState();
    unawaited(AppWakelock.reassert());
    widget.controller.addListener(_tick);
  }

  @override
  void didUpdateWidget(covariant _PositionBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.interactions != widget.interactions) {
      final bool wasDragging = _dragValue != null;
      oldWidget.interactions.release(_dragOwner);
      widget.interactions.setDragging(_dragOwner, wasDragging);
    }
    if (oldWidget.hoverRegionKey != widget.hoverRegionKey) {
      widget.interactions.setDragging(_dragOwner, false);
      _dragValue = null;
      _hoverValue = null;
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_tick);
      widget.controller.addListener(_tick);
      widget.interactions.setDragging(_dragOwner, false);
      _dragValue = null;
      _hoverValue = null;
    }
  }

  @override
  void dispose() {
    widget.interactions.release(_dragOwner);
    widget.controller.removeListener(_tick);
    super.dispose();
  }

  void _handleHoverExit() {
    if (_dragValue != null) return;
    setState(() {
      // Hide the preview, but keep its last anchor until the opacity animation
      // finishes so it does not jump to the real playback thumb while fading.
      _hoverValue = null;
    });
    ref.read(playbackControllerProvider.notifier).cancelSeekPreview();
  }

  void _cancelDrag() {
    if (_dragValue == null) return;
    setState(() {
      _dragValue = null;
      _hoverValue = null;
    });
    widget.interactions.setDragging(_dragOwner, false);
    ref.read(playbackControllerProvider.notifier).cancelSeekPreview();
  }

  void _tick() => mounted ? setState(() {}) : null;

  double _bufferedValue(
    List<PlayerBufferedRange> ranges,
    Duration duration,
    Duration position,
  ) {
    final int totalMs = duration.inMilliseconds;
    if (totalMs <= 0 || ranges.isEmpty) return 0;

    final int positionMs = position.inMilliseconds.clamp(0, totalMs).toInt();
    final int beforeToleranceMs = const Duration(seconds: 1).inMilliseconds;
    final int afterToleranceMs = const Duration(seconds: 4).inMilliseconds;
    int bufferedEndMs = positionMs;
    for (final PlayerBufferedRange range in ranges) {
      final int startMs = range.start.inMilliseconds.clamp(0, totalMs).toInt();
      final int endMs = range.end.inMilliseconds.clamp(0, totalMs).toInt();
      if (endMs <= startMs) continue;
      final bool isCurrentRange =
          startMs <= positionMs + afterToleranceMs &&
          endMs >= positionMs - beforeToleranceMs;
      if (isCurrentRange && endMs > bufferedEndMs) {
        bufferedEndMs = endMs;
      }
    }

    return (bufferedEndMs / totalMs).clamp(0, 1).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final PlaybackState playback = ref.watch(playbackControllerProvider);
    final Duration duration = widget.controller.value.duration;
    final bool seekPreviewActive =
        playback.engine == widget.controller &&
        playback.seekPreviewPosition != null;
    // Keep the real timeline position separate from the hover seek preview.
    // Hovering may update the preview thumbnail/time, but must not move the
    // actual Slider thumb or played-progress position.
    final Duration enginePosition = widget.controller.value.position;
    final Duration previewPosition = seekPreviewActive
        ? playback.seekPreviewPosition!
        : enginePosition;
    final double engineValue = duration.inMilliseconds <= 0
        ? 0
        : (enginePosition.inMilliseconds / duration.inMilliseconds)
              .clamp(0, 1)
              .toDouble();
    final double value = _dragValue ?? engineValue;

    // Keep the preview anchored at the last mouse/drag position while its
    // fade-out animation is running. Otherwise clearing _hoverValue on exit
    // makes the still-visible bubble jump back to the current playback thumb.
    final double lastPreviewValue =
        duration.inMilliseconds <= 0 || _lastDragPosition == null
        ? engineValue
        : (_lastDragPosition!.inMilliseconds / duration.inMilliseconds)
              .clamp(0, 1)
              .toDouble();
    final double previewValue = _dragValue ?? _hoverValue ?? lastPreviewValue;
    final bool isInteracting =
        _dragValue != null || _hoverValue != null || seekPreviewActive;
    final double bufferedValue =
        seekPreviewActive && playback.seekPreviewBufferedEnd != null
        ? _bufferedValueFromEnd(duration, playback.seekPreviewBufferedEnd!)
        : _bufferedValue(
            widget.controller.value.buffered,
            duration,
            enginePosition,
          );
    final SliderThemeData sliderTheme = SliderTheme.of(context).copyWith(
      trackHeight: 4,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
      activeTrackColor: Colors.white.withValues(alpha: 0.9),
      secondaryActiveTrackColor: Colors.white.withValues(alpha: 0.45),
      inactiveTrackColor: Colors.white.withValues(alpha: 0.25),
      thumbColor: Colors.white,
      overlayColor: Colors.white.withValues(alpha: 0.12),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
    );
    final bool showBubble = _dragValue != null || _hoverValue != null;
    final Duration bubblePosition = _lastDragPosition ?? previewPosition;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // Flutter Slider internal horizontal padding = max(overlayRadius, thumbRadius) = max(10, 6) = 10
        const double thumbHPad = 10.0;
        final double trackWidth = (constraints.maxWidth - 2 * thumbHPad).clamp(
          0.0,
          double.infinity,
        );
        final double previewCenterX = thumbHPad + previewValue * trackWidth;
        final double bubbleWidth = _SeekPreviewBubble.widthFor(
          context,
          bubblePosition,
          imageSurface: playback.seekPreviewImageSurface,
          imageWidth: widget.previewWidth,
        );
        final double bubbleLeft = (previewCenterX - bubbleWidth / 2).clamp(
          0.0,
          (constraints.maxWidth - bubbleWidth).clamp(0.0, double.infinity),
        );
        final double bubbleArrowX = (previewCenterX - bubbleLeft).clamp(
          8.0,
          bubbleWidth - 8.0,
        );
        return _TimelineHoverRegion(
          key: ValueKey<(Key, bool)>((
            widget.hoverRegionKey,
            duration > Duration.zero,
          )),
          interactions: widget.interactions,
          enabled:
              !browserTouch &&
              !TvPlatform.isAndroidTv &&
              duration > Duration.zero,
          // Entering the timeline should keep the chrome visible immediately,
          // but do NOT start seek preview yet. Starting preview before the first
          // hover coordinate is known would flash the current playback time.
          onHover: (PointerHoverEvent event) {
            if (_dragValue != null || trackWidth <= 0) return;
            final double hover =
                ((event.localPosition.dx - thumbHPad) / trackWidth)
                    .clamp(0.0, 1.0)
                    .toDouble();
            final Duration pos = _positionFromValue(duration, hover);
            final bool startingHover = _hoverValue == null;

            // Store the mouse position first, before notifying the
            // playback controller. That way every rebuild already knows
            // where the preview bubble belongs.
            setState(() {
              _hoverValue = hover;
              _lastDragPosition = pos;
            });

            final PlaybackController notifier = ref.read(
              playbackControllerProvider.notifier,
            );
            if (startingHover) {
              notifier.beginSeekPreview();
            }
            notifier.previewSeekTo(pos);
          },
          onExit: _handleHoverExit,
          onPointerCancel: _cancelDrag,
          child: SizedBox(
            height: widget.height,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: <Widget>[
                if (widget.skipMarkers != null && duration.inMilliseconds > 0)
                  Positioned.fill(
                    child: Padding(
                      // Slider internal track padding = max(overlayRadius, thumbRadius) = max(10, 6) = 10
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: CustomPaint(
                        painter: _SkipMarkerPainter(
                          markers: widget.skipMarkers!,
                          totalMs: duration.inMilliseconds,
                          secondary: Theme.of(context).colorScheme.secondary,
                        ),
                      ),
                    ),
                  ),
                // On TV the timeline is driven with Left/Right seek on the
                // playback surface; a focused Slider would swallow every arrow
                // key and strand the D-pad, so keep it out of traversal there.
                ExcludeFocus(
                  excluding: TvPlatform.isAndroidTv,
                  child: SliderTheme(
                    data: sliderTheme,
                    child: TweenAnimationBuilder<double>(
                      tween: Tween<double>(end: value),
                      duration: isInteracting
                          ? Duration.zero
                          : const Duration(milliseconds: 140),
                      curve: Curves.linear,
                      builder:
                          (
                            BuildContext context,
                            double animatedValue,
                            Widget? child,
                          ) {
                            final double displayedValue = isInteracting
                                ? value
                                : animatedValue.clamp(0, 1).toDouble();
                            return TweenAnimationBuilder<double>(
                              tween: Tween<double>(end: bufferedValue),
                              duration: isInteracting
                                  ? Duration.zero
                                  : const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              builder:
                                  (
                                    BuildContext context,
                                    double animatedBufferedValue,
                                    Widget? child,
                                  ) {
                                    final double displayedBufferedValue =
                                        animatedBufferedValue
                                            .clamp(0, 1)
                                            .toDouble();
                                    return Slider(
                                      value: displayedValue,
                                      secondaryTrackValue:
                                          displayedBufferedValue >
                                              displayedValue
                                          ? displayedBufferedValue
                                          : null,
                                      onChangeStart:
                                          duration.inMilliseconds <= 0
                                          ? null
                                          : (double startValue) {
                                              widget.interactions.setDragging(
                                                _dragOwner,
                                                true,
                                              );
                                              final Duration pos =
                                                  _positionFromValue(
                                                    duration,
                                                    startValue,
                                                  );
                                              setState(() {
                                                _dragValue = startValue;
                                                _lastDragPosition = pos;
                                              });
                                              final PlaybackController
                                              notifier = ref.read(
                                                playbackControllerProvider
                                                    .notifier,
                                              );
                                              notifier.beginSeekPreview();
                                              notifier.previewSeekTo(pos);
                                            },
                                      onChanged: duration.inMilliseconds <= 0
                                          ? null
                                          : (double v) {
                                              if (_dragValue == null) return;
                                              final Duration pos =
                                                  _positionFromValue(
                                                    duration,
                                                    v,
                                                  );
                                              setState(() {
                                                _dragValue = v;
                                                _lastDragPosition = pos;
                                              });
                                              ref
                                                  .read(
                                                    playbackControllerProvider
                                                        .notifier,
                                                  )
                                                  .previewSeekTo(pos);
                                            },
                                      onChangeEnd: duration.inMilliseconds <= 0
                                          ? null
                                          : (double v) {
                                              if (_dragValue == null) return;
                                              final Duration pos =
                                                  _positionFromValue(
                                                    duration,
                                                    v,
                                                  );
                                              setState(() {
                                                _dragValue = null;
                                                _hoverValue = null;
                                                _lastDragPosition = pos;
                                              });
                                              final PlaybackController
                                              notifier = ref.read(
                                                playbackControllerProvider
                                                    .notifier,
                                              );
                                              notifier.seekTo(pos);
                                              notifier.endSeekPreview();
                                              widget.interactions.setDragging(
                                                _dragOwner,
                                                false,
                                              );
                                            },
                                    );
                                  },
                            );
                          },
                    ),
                  ),
                ),
                Positioned(
                  bottom: widget.height / 2 + 11,
                  left: bubbleLeft,
                  child: IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: showBubble ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 160),
                      curve: Curves.easeInOut,
                      child: AnimatedScale(
                        scale: showBubble ? 1.0 : 0.82,
                        duration: const Duration(milliseconds: 160),
                        curve: Curves.easeInOut,
                        alignment: Alignment.bottomCenter,
                        child: _SeekPreviewBubble(
                          position: bubblePosition,
                          thumbnail: playback.seekPreviewThumbnail,
                          loading: playback.seekPreviewLoading,
                          imageSurface: playback.seekPreviewImageSurface,
                          width: bubbleWidth,
                          arrowX: bubbleArrowX,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  double _bufferedValueFromEnd(Duration duration, Duration bufferedEnd) {
    final int totalMs = duration.inMilliseconds;
    if (totalMs <= 0) return 0;
    return (bufferedEnd.inMilliseconds / totalMs).clamp(0, 1).toDouble();
  }
}

class _TimelineHoverRegion extends StatefulWidget {
  const _TimelineHoverRegion({
    required this.interactions,
    required this.enabled,
    required this.onHover,
    required this.onExit,
    required this.onPointerCancel,
    required this.child,
    super.key,
  });

  final TimelineInteractionTracker interactions;
  final bool enabled;
  final ValueChanged<PointerHoverEvent> onHover;
  final VoidCallback onExit;
  final VoidCallback onPointerCancel;
  final Widget child;

  @override
  State<_TimelineHoverRegion> createState() => _TimelineHoverRegionState();
}

class _TimelineHoverRegionState extends State<_TimelineHoverRegion> {
  final Object _hoverOwner = Object();
  bool _pointerInside = false;

  @override
  void didUpdateWidget(covariant _TimelineHoverRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.interactions != widget.interactions) {
      oldWidget.interactions.release(_hoverOwner);
      widget.interactions.setHovered(
        _hoverOwner,
        _pointerInside && widget.enabled,
      );
    }
    if (oldWidget.enabled && !widget.enabled) {
      _pointerInside = false;
      widget.interactions.setHovered(_hoverOwner, false);
    }
  }

  @override
  void dispose() {
    // MouseRegion does not promise an onExit when its render object disappears.
    // Releasing this token makes the region's lifetime the hover lifetime.
    widget.interactions.release(_hoverOwner);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: widget.enabled
          ? (_) {
              _pointerInside = true;
              widget.interactions.setHovered(_hoverOwner, true);
            }
          : null,
      onHover: widget.enabled
          ? (PointerHoverEvent event) {
              // Reassert on movement so an ancestor/window exit that cleared a
              // stale hover token can establish ownership again without a
              // synthetic enter event.
              _pointerInside = true;
              widget.interactions.setHovered(_hoverOwner, true);
              widget.onHover(event);
            }
          : null,
      onExit: (_) {
        _pointerInside = false;
        widget.interactions.setHovered(_hoverOwner, false);
        widget.onExit();
      },
      child: Listener(
        onPointerCancel: (_) => widget.onPointerCancel(),
        child: widget.child,
      ),
    );
  }
}

class _SkipMarkerPainter extends CustomPainter {
  const _SkipMarkerPainter({
    required this.markers,
    required this.totalMs,
    required this.secondary,
  });
  final SkipMarkers markers;
  final int totalMs;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    final double cy = size.height / 2;

    void drawTicks(Duration start, Duration end, Color color) {
      final int startMs = start.inMilliseconds.clamp(0, totalMs).toInt();
      final int endMs = end.inMilliseconds.clamp(0, totalMs).toInt();
      if (endMs <= startMs) return;

      final double x1 = (startMs / totalMs) * size.width;
      final double x2 = (endMs / totalMs * size.width)
          .clamp(0, size.width)
          .toDouble();
      final Paint tickPaint = Paint()
        ..color = color.withValues(alpha: 0.92)
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round;

      canvas.drawLine(Offset(x1, cy - 1), Offset(x1, cy + 1), tickPaint);
      canvas.drawLine(Offset(x2, cy - 1), Offset(x2, cy + 1), tickPaint);
    }

    for (final segment in markers.otherSegments) {
      drawTicks(segment.start, segment.end, secondary);
    }

    if (markers.hasOpening) {
      drawTicks(
        markers.openingStart!,
        markers.openingEnd!,
        const Color(0xFFFFAB00),
      );
    }
    if (markers.hasEnding) {
      drawTicks(
        markers.endingStart!,
        markers.endingEnd!,
        const Color(0xFFBB44FF),
      );
    }
  }

  @override
  bool shouldRepaint(_SkipMarkerPainter old) =>
      old.markers != markers ||
      old.totalMs != totalMs ||
      old.secondary != secondary;
}

class _SeekPreviewBubble extends StatelessWidget {
  const _SeekPreviewBubble({
    required this.position,
    required this.thumbnail,
    required this.loading,
    required this.imageSurface,
    required this.width,
    required this.arrowX,
  });

  final Duration position;
  final SeekThumbnail? thumbnail;
  final bool loading;
  final bool imageSurface;
  final double width;
  final double arrowX;

  static const EdgeInsets _timecodePadding = EdgeInsets.symmetric(
    horizontal: 8,
    vertical: 6,
  );
  static const TextStyle _timecodeStyle = TextStyle(
    fontFamily: AppFonts.mono,
    color: Colors.white,
    fontSize: 12,
    fontWeight: FontWeight.w800,
    height: 1,
  );

  static double widthFor(
    BuildContext context,
    Duration position, {
    required bool imageSurface,
    required double imageWidth,
  }) {
    if (imageSurface) return imageWidth;
    final TextPainter painter = TextPainter(
      text: TextSpan(text: _format(position), style: _timecodeStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return (painter.width + _timecodePadding.horizontal + 8).ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    if (!imageSurface) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: width,
            padding: _timecodePadding,
            decoration: _decoration(),
            child: Text(
              _format(position),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              textAlign: TextAlign.center,
              style: _timecodeStyle,
            ),
          ),
          SizedBox(
            width: width,
            height: 5,
            child: CustomPaint(
              painter: _SeekBubbleArrowPainter(arrowCenterX: arrowX),
            ),
          ),
        ],
      );
    }

    final SeekThumbnail? frame = thumbnail;
    final double aspectRatio =
        frame != null && frame.width > 0 && frame.height > 0
        ? frame.width / frame.height
        : 16 / 9;
    final double previewHeight = (width / aspectRatio).clamp(
      width / 3,
      width * .75,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: width,
          height: previewHeight,
          clipBehavior: Clip.hardEdge,
          decoration: _decoration(),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              if (frame == null)
                _SeekPreviewPlaceholder(loading: loading)
              else
                Image.memory(
                  frame.bytes,
                  fit: BoxFit.contain,
                  gaplessPlayback: false,
                  filterQuality: FilterQuality.medium,
                  errorBuilder: (_, _, _) =>
                      const _SeekPreviewPlaceholder(loading: false),
                ),
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(6, 12, 6, 6),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: <Color>[Color(0xD9000000), Colors.transparent],
                    ),
                  ),
                  child: Text(
                    _format(position),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontFamily: AppFonts.mono,
                      fontWeight: FontWeight.w500,
                      letterSpacing: 0,
                      height: 1,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          width: width,
          height: 5,
          child: CustomPaint(
            painter: _SeekBubbleArrowPainter(
              arrowCenterX: arrowX.clamp(8, width - 8),
            ),
          ),
        ),
      ],
    );
  }

  static BoxDecoration _decoration() {
    return BoxDecoration(
      color: const Color(0xE8111111),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(
        color: Colors.white.withValues(alpha: 0.18),
        width: 0.5,
      ),
      boxShadow: const <BoxShadow>[
        BoxShadow(
          color: Color(0x60000000),
          blurRadius: 12,
          offset: Offset(0, 4),
        ),
      ],
    );
  }

  static String _format(Duration d) {
    final int h = d.inHours;
    final int m = d.inMinutes.remainder(60);
    final int s = d.inSeconds.remainder(60);
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:'
          '${s.toString().padLeft(2, '0')}';
    }
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

class _SeekPreviewPlaceholder extends StatelessWidget {
  const _SeekPreviewPlaceholder({required this.loading});

  final bool loading;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFF080808),
      child: Center(
        child: loading
            ? const SizedBox.shrink()
            : const Icon(
                Icons.movie_filter_outlined,
                size: 22,
                color: Colors.white38,
              ),
      ),
    );
  }
}

class _SeekBubbleArrowPainter extends CustomPainter {
  const _SeekBubbleArrowPainter({required this.arrowCenterX});

  final double arrowCenterX;

  @override
  void paint(Canvas canvas, Size size) {
    final double centerX = arrowCenterX.clamp(5.0, size.width - 5.0);
    final Path path = Path()
      ..moveTo(centerX - 5, 0)
      ..lineTo(centerX + 5, 0)
      ..lineTo(centerX, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0xE8111111));
  }

  @override
  bool shouldRepaint(_SeekBubbleArrowPainter old) =>
      old.arrowCenterX != arrowCenterX;
}
