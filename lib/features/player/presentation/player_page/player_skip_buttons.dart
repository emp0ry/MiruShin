part of '../player_page.dart';

const Duration _transientOverlayAmbientDelay = Duration(seconds: 5);

SkipMarkers _effectiveSkipMarkers(SkipMarkers? resolved, SkipMarkers fallback) {
  return resolved ?? fallback;
}

class _AutoSkipWorker extends ConsumerStatefulWidget {
  const _AutoSkipWorker({
    required this.state,
    required this.settings,
    required this.markers,
  });

  final PlaybackState state;
  final PlayerSettings settings;
  final SkipMarkers markers;

  @override
  ConsumerState<_AutoSkipWorker> createState() => _AutoSkipWorkerState();
}

class _AutoSkipWorkerState extends ConsumerState<_AutoSkipWorker> {
  PlayerEngine? _attached;
  final Set<String> _skippedRanges = <String>{};
  String _itemKey = '';
  bool _skipInFlight = false;

  @override
  void initState() {
    super.initState();
    unawaited(AppWakelock.reassert());
    _syncItemKey();
    _attachController(widget.state.engine);
    WidgetsBinding.instance.addPostFrameCallback((_) => _evaluate());
  }

  @override
  void didUpdateWidget(covariant _AutoSkipWorker oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncItemKey();
    _attachController(widget.state.engine);
    WidgetsBinding.instance.addPostFrameCallback((_) => _evaluate());
  }

  @override
  void dispose() {
    _attached?.removeListener(_evaluate);
    super.dispose();
  }

  void _syncItemKey() {
    final MediaPlaybackItem? item = widget.state.item;
    final String next =
        '${item?.id ?? ''}|${item?.seasonNumber ?? 0}|'
        '${item?.episodeNumber ?? 0}|${item?.currentEpisodeId ?? ''}|'
        '${widget.state.server?.timing == null ? '' : widget.state.server?.id}';
    if (next != _itemKey) {
      _itemKey = next;
      _skippedRanges.clear();
      _skipInFlight = false;
    }
  }

  void _attachController(PlayerEngine? next) {
    if (_attached == next) return;
    _attached?.removeListener(_evaluate);
    next?.addListener(_evaluate);
    _attached = next;
  }

  void _evaluate() {
    if (!mounted || _skipInFlight) return;
    final PlayerEngine? controller = widget.state.engine;
    if (controller == null || !controller.value.isInitialized) return;
    if (!controller.initialPositionSettled) return;
    if (!controller.value.isPlaying) return;

    final Duration position = controller.value.position;
    if (position <= Duration.zero) return;
    final Duration duration = controller.value.duration;
    if (duration <= Duration.zero) return;

    final SkipMarkers markers = widget.markers;
    final PlayerSettings settings = widget.settings;
    if (_maybeSkip(
      kind: 'op',
      enabled: settings.autoSkipOpening,
      start: markers.openingStart,
      end: markers.openingEnd,
      position: position,
      duration: duration,
    )) {
      return;
    }
    _maybeSkip(
      kind: 'ed',
      enabled: settings.autoSkipEnding,
      start: markers.endingStart,
      end: markers.endingEnd,
      position: position,
      duration: duration,
    );
  }

  bool _maybeSkip({
    required String kind,
    required bool enabled,
    required Duration? start,
    required Duration? end,
    required Duration position,
    required Duration duration,
  }) {
    final Duration? target = autoSkipTarget(
      enabled: enabled,
      start: start,
      end: end,
      position: position,
      duration: duration,
    );
    if (target == null) return false;
    final Duration rangeStart = start!;
    final Duration rangeEnd = end!;

    final String key =
        '$_itemKey|$kind|${rangeStart.inMilliseconds}|${rangeEnd.inMilliseconds}';
    if (_skippedRanges.contains(key)) return false;
    // A marker is single-shot for this episode. If a native backend rejects
    // it, repeatedly seeking on every position event traps playback inside the
    // marker range and can starve decoding. A failed automatic skip therefore
    // degrades to ordinary playback; the user can still seek manually.
    _skippedRanges.add(key);
    _skipInFlight = true;
    debugPrint(
      '[DEBUG] auto-skip ($kind): position=$position -> target=$target range=$rangeStart-$rangeEnd',
    );
    unawaited(_skipTo(target));
    return true;
  }

  Future<void> _skipTo(Duration target) async {
    try {
      await ref.read(playbackControllerProvider.notifier).skipTo(target);
    } finally {
      if (mounted) {
        _skipInFlight = false;
        WidgetsBinding.instance.addPostFrameCallback((_) => _evaluate());
      }
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _SkipButtons extends ConsumerStatefulWidget {
  const _SkipButtons({required this.item, required this.controlsVisible});

  final MediaPlaybackItem item;
  final bool controlsVisible;

  @override
  ConsumerState<_SkipButtons> createState() => _SkipButtonsState();
}

class _SkipButtonsState extends ConsumerState<_SkipButtons> {
  PlayerEngine? _attached;
  DateTime? _opWindowStart;
  DateTime? _edWindowStart;
  Timer? _opHideTimer;
  Timer? _edHideTimer;
  bool _lastInOp = false;
  bool _lastInEd = false;

  void _tick() {
    if (!mounted) return;
    final _SkipWindowFlags flags = _currentWindowFlags();
    _updateWindowState(flags);
    setState(() {});
  }

  void _attachController(PlayerEngine? next) {
    if (_attached == next) return;
    _attached?.removeListener(_tick);
    next?.addListener(_tick);
    _attached = next;
  }

  @override
  void dispose() {
    _attached?.removeListener(_tick);
    _opHideTimer?.cancel();
    _edHideTimer?.cancel();
    super.dispose();
  }

  _SkipWindowFlags _currentWindowFlags() {
    final PlaybackState state = ref.read(playbackControllerProvider);
    final PlayerSettings settings =
        ref.read(playerSettingsProvider).value ?? const PlayerSettings();
    final SkipMarkers markers = _effectiveSkipMarkers(
      ref.read(skipMarkersProvider).asData?.value,
      widget.item.skipMarkers,
    );
    final PlayerEngine? controller = state.engine;
    if (controller == null) {
      return const _SkipWindowFlags(inOp: false, inEd: false);
    }
    final Duration p = controller.value.position;
    final bool inOp =
        settings.showSkipOpeningButton &&
        !settings.autoSkipOpening &&
        markers.hasOpening &&
        p >= markers.openingStart! &&
        p < markers.openingEnd!;
    final bool inEd =
        settings.showSkipEndingButton &&
        !settings.autoSkipEnding &&
        markers.hasEnding &&
        p >= markers.endingStart! &&
        p < markers.endingEnd!;
    return _SkipWindowFlags(inOp: inOp, inEd: inEd);
  }

  void _updateWindowState(_SkipWindowFlags flags) {
    final DateTime now = DateTime.now();
    if (flags.inOp && !_lastInOp) {
      _opWindowStart = now;
      _opHideTimer?.cancel();
      _opHideTimer = Timer(const Duration(seconds: 5), () {
        if (!mounted) return;
        setState(() {});
      });
    } else if (!flags.inOp) {
      _opWindowStart = null;
      _opHideTimer?.cancel();
      _opHideTimer = null;
    }

    if (flags.inEd && !_lastInEd) {
      _edWindowStart = now;
      _edHideTimer?.cancel();
      _edHideTimer = Timer(const Duration(seconds: 5), () {
        if (!mounted) return;
        setState(() {});
      });
    } else if (!flags.inEd) {
      _edWindowStart = null;
      _edHideTimer?.cancel();
      _edHideTimer = null;
    }

    _lastInOp = flags.inOp;
    _lastInEd = flags.inEd;
  }

  @override
  Widget build(BuildContext context) {
    final PlaybackState state = ref.watch(playbackControllerProvider);
    final PlayerSettings settings =
        ref.watch(playerSettingsProvider).value ?? const PlayerSettings();
    final SkipMarkers markers = _effectiveSkipMarkers(
      ref.watch(skipMarkersProvider).asData?.value,
      widget.item.skipMarkers,
    );

    _attachController(state.engine);

    final _SkipWindowFlags flags = _currentWindowFlags();
    if (flags.inOp != _lastInOp || flags.inEd != _lastInEd) {
      _updateWindowState(flags);
    }

    final PlayerEngine? controller = state.engine;
    if (controller == null) {
      return const SizedBox.shrink();
    }
    final DateTime now = DateTime.now();
    final Duration p = controller.value.position;
    Duration? target;
    String? label;

    final bool showOp =
        settings.showSkipOpeningButton &&
        !settings.autoSkipOpening &&
        markers.hasOpening &&
        p >= markers.openingStart! &&
        p < markers.openingEnd! &&
        _opWindowStart != null &&
        (widget.controlsVisible ||
            now.difference(_opWindowStart!) <= _transientOverlayAmbientDelay);
    final bool showEd =
        settings.showSkipEndingButton &&
        !settings.autoSkipEnding &&
        markers.hasEnding &&
        p >= markers.endingStart! &&
        p < markers.endingEnd! &&
        _edWindowStart != null &&
        (widget.controlsVisible ||
            now.difference(_edWindowStart!) <= _transientOverlayAmbientDelay);

    if (showOp) {
      target = markers.openingEnd;
      label = 'Skip Opening';
    } else if (showEd) {
      target = markers.endingEnd;
      label = 'Skip Ending';
    }
    if (target == null) return const SizedBox.shrink();
    return Positioned(
      right: 24,
      bottom: 116,
      child: FilledButton.icon(
        style: _overlayActionButtonStyle(),
        onPressed: () =>
            ref.read(playbackControllerProvider.notifier).skipTo(target!),
        icon: const Icon(Icons.skip_next_rounded),
        label: Text(label!),
      ),
    );
  }
}

class _SkipWindowFlags {
  const _SkipWindowFlags({required this.inOp, required this.inEd});

  final bool inOp;
  final bool inEd;
}
