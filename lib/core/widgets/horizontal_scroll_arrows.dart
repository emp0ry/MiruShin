import 'package:flutter/material.dart';

class HorizontalScrollArrows extends StatelessWidget {
  const HorizontalScrollArrows({required this.controller, super.key});

  final ScrollController controller;

  void _move(int direction) {
    if (!controller.hasClients) return;
    final position = controller.position;
    if (!position.hasContentDimensions) return;
    final target =
        position.pixels + direction * position.viewportDimension * .85;
    controller.animateTo(
      target
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble(),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final labels = MaterialLocalizations.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final position = controller.hasClients ? controller.position : null;
        final ready = position != null && position.hasContentDimensions;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: labels.previousPageTooltip,
              onPressed: ready && position.extentBefore > 0
                  ? () => _move(-1)
                  : null,
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            IconButton(
              tooltip: labels.nextPageTooltip,
              onPressed: !ready || position.extentAfter > 0
                  ? () => _move(1)
                  : null,
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ],
        );
      },
    );
  }
}
