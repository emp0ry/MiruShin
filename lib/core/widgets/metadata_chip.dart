import 'package:flutter/material.dart';

import '../../app/theme/app_radius.dart';
import '../../app/theme/app_spacing.dart';
import '../../app/theme/app_theme_extension.dart';

class MetadataChip extends StatelessWidget {
  const MetadataChip({
    required this.label,
    this.icon,
    this.color,
    this.onImage = false,
    super.key,
  });

  final String label;
  final IconData? icon;
  final Color? color;
  final bool onImage;

  @override
  Widget build(BuildContext context) {
    final Color chipColor =
        color ??
        (onImage ? Colors.white : Theme.of(context).colorScheme.primary);
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final Color textColor = onImage ? Colors.white : palette.textPrimaryColor;
    final Color fillColor = onImage
        ? Colors.black.withValues(alpha: 0.57)
        : color?.withValues(alpha: 0.12) ?? palette.surfaceSoftColor;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: AppRadius.all(AppRadius.md),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 14, color: chipColor),
            const SizedBox(width: AppSpacing.xs),
          ],
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: textColor,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
