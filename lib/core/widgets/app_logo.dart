import 'package:flutter/material.dart';

import '../../app/localization/app_localizations.dart';
import '../../app/theme/app_radius.dart';
import '../../app/theme/app_spacing.dart';
import '../icons/mingcute_icons.dart';

class AppLogo extends StatelessWidget {
  const AppLogo({
    this.compact = false,
    this.taglineOverride,
    this.onPressed,
    super.key,
  });

  final bool compact;
  final String? taglineOverride;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final Widget logo = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Center(
            child: Text(
              '新',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                color: colors.primary,
                fontSize: 24,
                fontWeight: FontWeight.w600,
                height: 1,
              ),
            ),
          ),
        ),
        if (!compact) ...<Widget>[
          const SizedBox(width: AppSpacing.md),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  context.t('app_name'),
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.65,
                  ),
                ),
                if (taglineOverride != null)
                  Text(
                    taglineOverride!,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w400,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (!compact && taglineOverride != null && onPressed != null)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 6),
            child: Icon(
              MingCuteIcons.chevronsUpDown,
              color: colors.onSurfaceVariant,
              size: 15,
            ),
          ),
      ],
    );
    if (onPressed == null) return logo;
    return Tooltip(
      message: context.t('Switch catalog mode'),
      child: InkWell(
        borderRadius: AppRadius.all(AppRadius.md),
        onTap: onPressed,
        child: Padding(padding: const EdgeInsets.all(2), child: logo),
      ),
    );
  }
}
