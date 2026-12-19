import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../app/localization/app_localizations.dart';
import '../../../../app/theme/app_radius.dart';

/// Keep navigation and feedback outside the embedded player, including on
/// desktops where a native WebView can sit above the Flutter canvas.
class TrailerViewport extends StatefulWidget {
  const TrailerViewport({
    super.key,
    required this.videoId,
    required this.child,
    required this.onExit,
    this.onToggleFullscreen,
    this.isFullscreen = false,
  });

  final String? videoId;
  final Widget child;
  final VoidCallback onExit;
  final VoidCallback? onToggleFullscreen;
  final bool isFullscreen;

  @override
  State<TrailerViewport> createState() => _TrailerViewportState();
}

class _TrailerViewportState extends State<TrailerViewport> {
  static const _toolbarHeight = 52.0;
  static const _noticeHeight = 56.0;
  static const _minimumPlayerSize = 200.0;
  static final _validId = RegExp(r'^[a-zA-Z0-9_-]{11}$');

  Timer? _hideNotice;
  bool? _copied;
  bool _copying = false;

  Future<void> _copyLink() async {
    final id = widget.videoId;
    if (_copying || id == null || !_validId.hasMatch(id)) return;
    _copying = true;
    final url = Uri.https('www.youtube.com', '/watch', {'v': id});
    bool copied;
    try {
      await Clipboard.setData(ClipboardData(text: url.toString()));
      copied = true;
    } on Object {
      copied = false;
    } finally {
      _copying = false;
    }
    if (!mounted || widget.videoId != id) return;
    _hideNotice?.cancel();
    setState(() => _copied = copied);
    _hideNotice = Timer(const Duration(seconds: 2), () {
      setState(() => _copied = null);
    });
  }

  @override
  void dispose() {
    _hideNotice?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copyLabel = context.t('Copy link');
    final copy = _validId.hasMatch(widget.videoId ?? '') ? _copyLink : null;
    final notice = _copied == null ? null : _CopyNotice(copied: _copied!);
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
            // A notice must never unmount an already playing WebView.
            final compactNotice =
                notice != null &&
                (height < _noticeHeight ||
                    (showPlayer &&
                        height < _minimumPlayerSize + _noticeHeight));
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
                              onPressed: widget.onExit,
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
                        if (compactNotice)
                          Flexible(flex: 2, child: notice)
                        else ...[
                          if (widget.onToggleFullscreen != null)
                            IconButton(
                              onPressed: widget.onToggleFullscreen,
                              tooltip: context.t(
                                widget.isFullscreen
                                    ? 'Exit fullscreen'
                                    : 'Fullscreen',
                              ),
                              color: Colors.white,
                              icon: Icon(
                                widget.isFullscreen
                                    ? Icons.fullscreen_exit_rounded
                                    : Icons.fullscreen_rounded,
                              ),
                            ),
                          if (bounds.maxWidth >= 520)
                            TextButton.icon(
                              onPressed: copy,
                              style: style,
                              icon: const Icon(Icons.copy_rounded, size: 20),
                              label: Text(copyLabel),
                            )
                          else
                            IconButton(
                              onPressed: copy,
                              tooltip: copyLabel,
                              color: Colors.white,
                              icon: const Icon(Icons.copy_rounded, size: 21),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: showPlayer ? widget.child : const SizedBox.shrink(),
                ),
                if (notice != null && !compactNotice)
                  SizedBox(
                    height: _noticeHeight,
                    child: Center(child: notice),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _CopyNotice extends StatelessWidget {
  const _CopyNotice({required this.copied});
  final bool copied;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: AppRadius.all(AppRadius.md),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                copied ? Icons.check_rounded : Icons.error_outline_rounded,
                size: 19,
                color: Colors.black,
              ),
              const SizedBox(width: 8),
              Text(
                context.t(copied ? 'Link copied' : 'Could not copy link'),
                style: Theme.of(
                  context,
                ).textTheme.labelLarge?.copyWith(color: Colors.black),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
