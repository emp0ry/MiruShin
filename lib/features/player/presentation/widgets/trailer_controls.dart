import 'package:flutter/material.dart';

import '../../../../app/localization/app_localizations.dart';

/// Keep navigation outside the embedded player, including on
/// desktops where a native WebView can sit above the Flutter canvas.
class TrailerViewport extends StatelessWidget {
  const TrailerViewport({
    super.key,
    required this.child,
    required this.onExit,
    this.onToggleFullscreen,
    this.isFullscreen = false,
  });

  final Widget child;
  final VoidCallback onExit;
  final VoidCallback? onToggleFullscreen;
  final bool isFullscreen;

  static const _toolbarHeight = 52.0;
  static const _minimumPlayerSize = 200.0;

  @override
  Widget build(BuildContext context) {
    final style = TextButton.styleFrom(
      foregroundColor: Colors.white,
      textStyle: Theme.of(context).textTheme.titleSmall,
      minimumSize: const Size(0, 44),
    );

    return ColoredBox(
      color: Colors.black,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, bounds) {
            final height = bounds.maxHeight - _toolbarHeight;
            final showPlayer =
                bounds.maxWidth >= _minimumPlayerSize &&
                height >= _minimumPlayerSize;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: _toolbarHeight.clamp(0, bounds.maxHeight),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: onExit,
                              style: style,
                              icon: const Icon(
                                Icons.arrow_back_rounded,
                                size: 22,
                              ),
                              label: Text(
                                context.t('Back'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                        if (onToggleFullscreen != null)
                          IconButton(
                            onPressed: onToggleFullscreen,
                            tooltip: context.t(
                              isFullscreen ? 'Exit fullscreen' : 'Fullscreen',
                            ),
                            color: Colors.white,
                            icon: Icon(
                              isFullscreen
                                  ? Icons.fullscreen_exit_rounded
                                  : Icons.fullscreen_rounded,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Expanded(child: showPlayer ? child : const SizedBox.shrink()),
              ],
            );
          },
        ),
      ),
    );
  }
}
