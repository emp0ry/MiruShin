import 'package:flutter/material.dart';

import '../../app/theme/app_radius.dart';
import '../../app/theme/app_spacing.dart';
import '../../app/theme/app_theme_extension.dart';

class GlassCard extends StatelessWidget {
  const GlassCard({
    required this.child,
    this.padding = const EdgeInsets.all(AppSpacing.lg),
    this.onTap,
    this.radius = AppRadius.lg,
    this.borderColor,
    this.canRequestFocus = true,
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final double radius;
  final Color? borderColor;

  /// Whether the tappable card takes D-pad/keyboard focus itself. Set to false
  /// when an outer [TvFocusable] owns the focus, to avoid a duplicate stop.
  final bool canRequestFocus;

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final BorderRadius corners = AppRadius.all(radius);
    final BoxDecoration decoration = BoxDecoration(
      color: palette.surfaceColor,
      borderRadius: corners,
      border: borderColor == null ? null : Border.all(color: borderColor!),
    );
    final Widget content = Padding(padding: padding, child: child);
    if (onTap == null) {
      return DecoratedBox(decoration: decoration, child: content);
    }

    return Material(
      color: Colors.transparent,
      borderRadius: corners,
      child: Ink(
        decoration: decoration,
        child: InkWell(
          borderRadius: corners,
          onTap: onTap,
          canRequestFocus: canRequestFocus,
          child: content,
        ),
      ),
    );
  }
}
