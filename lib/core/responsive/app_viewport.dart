import 'dart:math' as math;
import 'package:flutter/material.dart';

import 'viewport_stub.dart'
    if (dart.library.js_interop) 'viewport_web.dart'
    as browser;

MediaQueryData withBrowserInsets(MediaQueryData data, EdgeInsets safe) {
  final original = data.viewPadding;
  final view = EdgeInsets.fromLTRB(
    math.max(original.left, safe.left),
    math.max(original.top, safe.top),
    math.max(original.right, safe.right),
    math.max(original.bottom, safe.bottom),
  );
  final padding = EdgeInsets.fromLTRB(
    (view.left - data.viewInsets.left).clamp(0.0, view.left),
    (view.top - data.viewInsets.top).clamp(0.0, view.top),
    (view.right - data.viewInsets.right).clamp(0.0, view.right),
    (view.bottom - data.viewInsets.bottom).clamp(0.0, view.bottom),
  );
  return data.copyWith(viewPadding: view, padding: padding);
}

class AppViewport extends StatefulWidget {
  const AppViewport({required this.child, super.key});
  final Widget child;
  @override
  State<AppViewport> createState() => _AppViewportState();
}

class _AppViewportState extends State<AppViewport> {
  EdgeInsets _safe = EdgeInsets.zero;
  late final VoidCallback _close;
  Color? _painted;

  @override
  void initState() {
    super.initState();
    _close = browser.observe((safe) {
      if (mounted && safe != _safe) setState(() => _safe = safe);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = Theme.of(context);
    final color = theme.scaffoldBackgroundColor;
    if (_painted != color) {
      _painted = color;
      browser.paint(color, theme.brightness == Brightness.dark);
    }
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MediaQuery(
    data: withBrowserInsets(MediaQuery.of(context), _safe),
    child: widget.child,
  );
}
