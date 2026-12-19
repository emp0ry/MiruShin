import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

const _backOffset = Offset(30, 16);
const _buttonSize = 36.0;

class TrailerCircleButton extends StatelessWidget {
  const TrailerCircleButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  static Widget back(
    BuildContext context,
    String tooltip,
    VoidCallback onExit,
  ) {
    final padding = MediaQuery.paddingOf(context);
    return Positioned(
      top: padding.top + _backOffset.dy,
      left: padding.left + _backOffset.dx,
      child: TrailerCircleButton(
        tooltip: tooltip,
        icon: Icons.arrow_back_rounded,
        onPressed: onExit,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final circle = Container(
      width: _buttonSize,
      height: _buttonSize,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Icon(icon, color: Colors.white, size: 26),
    );
    if (kIsWeb) {
      return SizedBox.square(
        dimension: _buttonSize,
        child: IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          padding: EdgeInsets.zero,
          icon: circle,
        ),
      );
    }
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPressed,
          child: circle,
        ),
      ),
    );
  }
}

/// Keep Back accessible outside the iframe even when YouTube captures pointer
/// events. In short windows put the player beside it without remounting it.
class BrowserTrailerViewport extends StatelessWidget {
  const BrowserTrailerViewport({
    super.key,
    required this.child,
    required this.backTooltip,
    required this.onExit,
  });

  final Widget child;
  final String backTooltip;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        SafeArea(
          child: LayoutBuilder(
            builder: (context, size) {
              const minimum = 200.0;
              const gap = 8.0;
              final top = _backOffset.dy + _buttonSize + gap;
              final left = _backOffset.dx + _buttonSize + gap;
              final above = size.maxHeight >= minimum + top;
              if (size.maxHeight < minimum ||
                  size.maxWidth < minimum + (above ? 0 : left)) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: above
                    ? EdgeInsets.only(top: top)
                    : EdgeInsets.only(left: left),
                child: child,
              );
            },
          ),
        ),
        TrailerCircleButton.back(context, backTooltip, onExit),
      ],
    );
  }
}
