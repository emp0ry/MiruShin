import 'package:flutter/material.dart';

class PageBackButton extends StatelessWidget {
  const PageBackButton({
    required this.onPressed,
    this.onArtwork = false,
    this.compact = false,
    super.key,
  });

  final VoidCallback onPressed;
  final bool onArtwork;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
      onPressed: onPressed,
      iconSize: compact ? 20 : null,
      style: IconButton.styleFrom(
        minimumSize: compact ? const Size.square(36) : null,
        padding: compact ? EdgeInsets.zero : null,
        visualDensity: compact ? VisualDensity.standard : null,
        tapTargetSize: compact ? MaterialTapTargetSize.shrinkWrap : null,
        foregroundColor: onArtwork
            ? Colors.white
            : Theme.of(context).colorScheme.onSurface,
        backgroundColor: onArtwork ? Colors.black45 : Colors.transparent,
      ),
      icon: const Icon(Icons.arrow_back_rounded),
    );
  }
}
