import 'dart:typed_data';

import 'package:flutter/material.dart';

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
  });

  final String title;
  final int count;
  final Future<Uint8List> Function(int index) read;
  final bool rtl;
  final int initialPage;
  final Future<void> Function(int index) onPage;
  final Future<void> Function()? onFinish;

  @override
  State<AddonPageReader> createState() => _AddonPageReaderState();
}

class _AddonPageReaderState extends State<AddonPageReader> {
  late int _index = widget.initialPage.clamp(0, widget.count - 1);
  late Future<Uint8List> _image = widget.read(_index);
  int? _seen;
  bool _finishing = false;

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
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: GestureDetector(
              onHorizontalDragEnd: (details) {
                final velocity = details.primaryVelocity ?? 0;
                if (velocity.abs() >= 100) {
                  _move(
                    _index +
                        (velocity < 0
                            ? (widget.rtl ? -1 : 1)
                            : (widget.rtl ? 1 : -1)),
                  );
                }
              },
              child: FutureBuilder<Uint8List>(
                key: ValueKey(_index),
                future: _image,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Center(
                      child: Text(context.t('Could not load this page.')),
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
              _seen == _index)
            TextButton(
              onPressed: _finishing
                  ? null
                  : () async {
                      setState(() => _finishing = true);
                      try {
                        await widget.onFinish!();
                      } finally {
                        if (mounted) setState(() => _finishing = false);
                      }
                    },
              child: Text(context.t('Mark chapter read')),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: context.t('Previous page'),
                onPressed: _index == 0 ? null : () => _move(_index - 1),
                icon: Icon(
                  widget.rtl ? Icons.chevron_right : Icons.chevron_left,
                ),
              ),
              Text('${_index + 1} / ${widget.count}'),
              IconButton(
                tooltip: context.t('Next page'),
                onPressed: _index == widget.count - 1
                    ? null
                    : () => _move(_index + 1),
                icon: Icon(
                  widget.rtl ? Icons.chevron_left : Icons.chevron_right,
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
