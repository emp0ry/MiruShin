import 'package:flutter/material.dart';

class PageBackButton extends StatelessWidget {
  const PageBackButton({
    required this.onPressed,
    this.onArtwork = false,
    super.key,
  });

  final VoidCallback onPressed;
  final bool onArtwork;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        foregroundColor: onArtwork
            ? Colors.white
            : Theme.of(context).colorScheme.onSurface,
        backgroundColor: onArtwork ? Colors.black45 : Colors.transparent,
      ),
      icon: const Icon(Icons.arrow_back_rounded),
    );
  }
}
