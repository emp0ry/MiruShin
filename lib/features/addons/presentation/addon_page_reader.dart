import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/localization/app_localizations.dart';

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
    this.autoFinish = false,
    this.previousChapter,
    this.nextChapter,
  });

  final String title;
  final int count;
  final Future<Uint8List> Function(int index) read;
  final bool rtl;
  final int initialPage;
  final Future<void> Function(int index) onPage;
  final Future<bool> Function(bool automatic)? onFinish;
  final bool autoFinish;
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
  late Future<Uint8List> _image = widget.read(_index);
  int? _seen;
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
    if (match != null && mounted) setState(() => _direction = match);
  }

  Future<void> _setDirection(_ReadingDirection value) async {
    setState(() => _direction = value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_directionKey, value.name);
  }

  void _move(int index) {
    if (index < 0 || index >= widget.count) return;
    setState(() {
      _index = index;
      _image = widget.read(index);
      _seen = null;
    });
  }

  void _rendered(int index) {
    if (!mounted || _index != index || _seen == index) return;
    setState(() => _seen = index);
    widget.onPage(index).ignore();
    if (widget.autoFinish && index == widget.count - 1) {
      _finish(automatic: true).ignore();
    }
  }

  Future<void> _finish({required bool automatic}) async {
    final finish = widget.onFinish;
    if (finish == null || _finishing || _markedRead) return;
    setState(() => _finishing = true);
    try {
      final saved = await finish(automatic);
      if (mounted && saved) setState(() => _markedRead = true);
    } finally {
      if (mounted) setState(() => _finishing = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title),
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
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: GestureDetector(
              onHorizontalDragEnd: (details) {
                final velocity = details.primaryVelocity ?? 0;
                if (velocity.abs() >= 100) {
                  _move(
                    _index + (velocity < 0 ? (_rtl ? -1 : 1) : (_rtl ? 1 : -1)),
                  );
                }
              },
              child: FutureBuilder<Uint8List>(
                key: ValueKey(_index),
                future: _image,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(context.t('Could not load this page.')),
                          TextButton(
                            onPressed: () => _move(_index),
                            child: Text(context.t('Retry')),
                          ),
                        ],
                      ),
                    );
                  }
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final index = _index;
                  return Center(
                    child: InteractiveViewer(
                      child: Image.memory(
                        snapshot.data!,
                        cacheWidth: 1800,
                        fit: BoxFit.contain,
                        errorBuilder: (context, _, _) =>
                            Text(context.t('Could not load this page.')),
                        frameBuilder: (context, child, frame, _) {
                          if (frame != null && _seen != index) {
                            WidgetsBinding.instance.addPostFrameCallback(
                              (_) => _rendered(index),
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
              onPressed: _finishing ? null : () => _finish(automatic: false),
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
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: context.t('Previous page'),
                onPressed: _index == 0 ? null : () => _move(_index - 1),
                icon: Icon(_rtl ? Icons.chevron_right : Icons.chevron_left),
              ),
              Text('${_index + 1} / ${widget.count}'),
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
  );
}
