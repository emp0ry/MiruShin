import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/utils/serial_async_executor.dart';

class AddonPageReader extends StatefulWidget {
  const AddonPageReader({
    super.key,
    required this.title,
    required this.count,
    required this.read,
    required this.rtl,
    required this.initialPage,
    required this.onPage,
    this.onFinish,
    this.asText = false,
    this.autoFinish = false,
    this.prefetch = false,
    this.previousChapter,
    this.nextChapter,
  }) : assert(count > 0);

  final String title;
  final int count;
  final Future<Uint8List> Function(int index) read;
  final bool rtl;
  final int initialPage;
  final Future<void> Function(int index) onPage;
  final Future<bool> Function(bool automatic)? onFinish;
  final bool asText;
  final bool autoFinish;
  final bool prefetch;
  final VoidCallback? previousChapter;
  final VoidCallback? nextChapter;

  @override
  State<AddonPageReader> createState() => _AddonPageReaderState();
}

enum _ReadingDirection {
  source('Use addon direction'),
  leftToRight('Left to right'),
  rightToLeft('Right to left');

  const _ReadingDirection(this.label);
  final String label;
}

class _AddonPageReaderState extends State<AddonPageReader> {
  late int _index = widget.initialPage.clamp(0, widget.count - 1);
  late Future<Uint8List> _image = _loadPage(_index);

  Future<Uint8List> _loadPage(int index) {
    // A local failure may complete before the next frame attaches FutureBuilder.
    // Observe it immediately while preserving the original result for retry UI.
    final image = Future<Uint8List>.sync(() => widget.read(index));
    image.ignore();
    return image;
  }

  final _writes = SerialAsyncExecutor();
  int? _seen;
  int? _aheadIndex;
  Future<Uint8List>? _ahead;
  bool _loadingAhead = false;
  int _generation = 0;
  bool _directionChanged = false;

  // One encoded neighbour, only after a successful render. A stale or
  // failed speculative load never advances the journal or poisons retries.
  void _prefetch(int index) {
    final next = index + 1;
    if (!widget.prefetch || _loadingAhead || next >= widget.count) return;
    _loadingAhead = true;
    _aheadIndex = next;
    final future = _ahead = _loadPage(next);
    future
        .then<void>(
          (bytes) {
            if (identical(future, _ahead) && bytes.length > 4 * 1024 * 1024) {
              _ahead = null;
              _aheadIndex = null;
            }
          },
          onError: (Object error) {
            if (identical(future, _ahead)) {
              _ahead = null;
              _aheadIndex = null;
            }
          },
        )
        .whenComplete(() {
          _loadingAhead = false;
        });
  }

  @override
  void didUpdateWidget(AddonPageReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title || oldWidget.count != widget.count) {
      _generation++;
      _seen = null;
      _markedRead = false;
      _finishing = false;
      _ahead = null;
      _aheadIndex = null;
      _index = widget.initialPage.clamp(0, widget.count - 1);
      _image = _loadPage(_index);
    }
  }

  bool _finishing = false;
  bool _markedRead = false;
  static const _directionKey = 'addons.reader.direction.v1';
  _ReadingDirection _direction = _ReadingDirection.source;
  bool get _rtl => switch (_direction) {
    _ReadingDirection.source => widget.rtl,
    _ReadingDirection.leftToRight => false,
    _ReadingDirection.rightToLeft => true,
  };

  @override
  void initState() {
    super.initState();
    _loadDirection();
  }

  Future<void> _loadDirection() async {
    final prefs = await SharedPreferences.getInstance();
    final match = _ReadingDirection.values
        .where((value) => value.name == prefs.getString(_directionKey))
        .firstOrNull;
    if (match != null && mounted && !_directionChanged) {
      setState(() => _direction = match);
    }
  }

  Future<void> _setDirection(_ReadingDirection value) async {
    _directionChanged = true;
    setState(() => _direction = value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_directionKey, value.name);
  }

  Future<void> _choosePage() async {
    final generation = _generation;
    final count = widget.count;
    var target = _index;
    final choice = await showDialog<int>(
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
                  '${target + 1} / $count',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                Directionality(
                  textDirection: _rtl ? TextDirection.rtl : TextDirection.ltr,
                  child: Slider(
                    autofocus: true,
                    min: 1,
                    max: count.toDouble(),
                    divisions: count - 1,
                    value: (target + 1).toDouble(),
                    semanticFormatterCallback: (value) =>
                        '${context.t('Page')} ${value.round()}',
                    onChanged: (value) =>
                        update(() => target = value.round() - 1),
                  ),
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
    // Scrubbing is a preview. Only the confirmed destination is fetched,
    // and only if this is still the chapter where the picker was opened.
    if (!mounted ||
        generation != _generation ||
        choice == null ||
        choice == _index) {
      return;
    }
    _move(choice);
  }

  void _move(int index) {
    if (index < 0 || index >= widget.count) return;
    setState(() {
      _index = index;
      _image = index == _aheadIndex && _ahead != null
          ? _ahead!
          : _loadPage(index);
      _aheadIndex = null;
      _ahead = null;
      _seen = null;
    });
  }

  void _rendered(int index, Future<Uint8List> request) {
    if (!identical(_image, request)) return;
    if (!mounted || _index != index || _seen == index) return;
    setState(() => _seen = index);
    final save = widget.onPage;
    _writes.run(() => save(index)).ignore();
    _prefetch(index);
    if (widget.autoFinish && index == widget.count - 1) {
      _finish(automatic: true).ignore();
    }
  }

  Future<void> _finish({required bool automatic}) async {
    final finish = widget.onFinish;
    if (finish == null || _finishing || _markedRead) return;
    final generation = _generation;
    setState(() => _finishing = true);
    try {
      final saved = await _writes.run(() => finish(automatic));
      if (mounted && generation == _generation && saved) {
        setState(() => _markedRead = true);
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _finishing = false);
      }
    }
  }

  Widget _pageError(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.broken_image_outlined,
            size: 32,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 10),
          Semantics(
            liveRegion: true,
            child: Text(
              context.t('Could not load this page.'),
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            autofocus: true,
            onPressed: () => _move(_index),
            icon: const Icon(Icons.refresh_rounded),
            label: Text(context.t('Retry')),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      actions: [
        PopupMenuButton<_ReadingDirection>(
          tooltip: context.t('Reading direction'),
          onSelected: _setDirection,
          itemBuilder: (_) => [
            for (final direction in _ReadingDirection.values)
              CheckedPopupMenuItem(
                value: direction,
                checked: direction == _direction,
                child: Text(context.t(direction.label)),
              ),
          ],
        ),
      ],
    ),
    body: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _move(_index + (_rtl ? -1 : 1)),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _move(_index + (_rtl ? 1 : -1)),
        const SingleActivator(
          LogicalKeyboardKey.home,
          includeRepeats: false,
        ): () {
          if (_index > 0) _move(0);
        },
        const SingleActivator(
          LogicalKeyboardKey.end,
          includeRepeats: false,
        ): () {
          if (_index < widget.count - 1) _move(widget.count - 1);
        },
        if (widget.count > 1)
          const SingleActivator(LogicalKeyboardKey.keyG, includeRepeats: false):
              _choosePage,
        const SingleActivator(LogicalKeyboardKey.pageDown): () =>
            _move(_index + 1),
        const SingleActivator(LogicalKeyboardKey.pageUp): () =>
            _move(_index - 1),
      },
      child: Focus(
        autofocus: true,
        child: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: GestureDetector(
                  onHorizontalDragEnd: (details) {
                    final velocity = details.primaryVelocity ?? 0;
                    if (velocity.abs() >= 100) {
                      _move(
                        _index +
                            (velocity < 0 ? (_rtl ? -1 : 1) : (_rtl ? 1 : -1)),
                      );
                    }
                  },
                  child: FutureBuilder<Uint8List>(
                    key: ObjectKey(_image),
                    future: _image,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return _pageError(context);
                      }
                      if (!snapshot.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final index = _index;
                      final request = _image;
                      if (widget.asText) {
                        if (_seen != index) {
                          WidgetsBinding.instance.addPostFrameCallback(
                            (_) => _rendered(index, request),
                          );
                        }
                        return Align(
                          alignment: Alignment.topCenter,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 720),
                            child: SingleChildScrollView(
                              key: ValueKey(index),
                              padding: const EdgeInsets.all(20),
                              child: SelectableText(
                                utf8.decode(snapshot.data!),
                                style: Theme.of(
                                  context,
                                ).textTheme.bodyLarge?.copyWith(height: 1.65),
                              ),
                            ),
                          ),
                        );
                      }
                      return Center(
                        child: InteractiveViewer(
                          child: Image(
                            image: ResizeImage(
                              MemoryImage(snapshot.data!),
                              width: 1800,
                              height: 5400,
                              policy: ResizeImagePolicy.fit,
                            ),
                            semanticLabel:
                                "${context.t('Page')} ${index + 1} / ${widget.count}",
                            fit: BoxFit.contain,
                            errorBuilder: (context, _, _) =>
                                _pageError(context),
                            frameBuilder: (context, child, frame, _) {
                              if (frame != null && _seen != index) {
                                WidgetsBinding.instance.addPostFrameCallback(
                                  (_) => _rendered(index, request),
                                );
                              }
                              return child;
                            },
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              if (widget.onFinish != null &&
                  _index == widget.count - 1 &&
                  _seen == _index &&
                  !_markedRead)
                TextButton(
                  onPressed: _finishing
                      ? null
                      : () => _finish(automatic: false),
                  child: Text(context.t('Mark chapter read')),
                ),
              if (widget.previousChapter != null || widget.nextChapter != null)
                Wrap(
                  alignment: WrapAlignment.center,
                  children: [
                    if (widget.previousChapter != null)
                      TextButton(
                        onPressed: _finishing ? null : widget.previousChapter,
                        child: Text(context.t('Previous chapter')),
                      ),
                    if (widget.nextChapter != null)
                      TextButton(
                        onPressed: _finishing ? null : widget.nextChapter,
                        child: Text(context.t('Next chapter')),
                      ),
                  ],
                ),
              Directionality(
                textDirection: _rtl ? TextDirection.rtl : TextDirection.ltr,
                child: LinearProgressIndicator(
                  value: (_index + 1) / widget.count,
                  minHeight: 3,
                  semanticsLabel: widget.title,
                ),
              ),
              Row(
                textDirection: _rtl ? TextDirection.rtl : TextDirection.ltr,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: context.t('Previous page'),
                    onPressed: _index == 0 ? null : () => _move(_index - 1),
                    icon: Icon(_rtl ? Icons.chevron_right : Icons.chevron_left),
                  ),
                  Flexible(
                    child: widget.count == 1
                        ? const Text('1 / 1')
                        : Tooltip(
                            message: context.t('Go to page'),
                            child: TextButton.icon(
                              onPressed: _choosePage,
                              icon: const Icon(
                                Icons.unfold_more_rounded,
                                size: 18,
                              ),
                              label: Text(
                                '${_index + 1} / ${widget.count}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                  ),
                  IconButton(
                    tooltip: context.t('Next page'),
                    onPressed: _index == widget.count - 1
                        ? null
                        : () => _move(_index + 1),
                    icon: Icon(_rtl ? Icons.chevron_left : Icons.chevron_right),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
