import 'package:flutter/material.dart';

import '../../../../app/localization/app_localizations.dart';
import '../../../../app/theme/app_spacing.dart';
import '../../../../core/widgets/compact_switch.dart';

class SettingsSection extends StatelessWidget {
  const SettingsSection({
    required this.title,
    required this.icon,
    required this.children,
    this.topSpacing = AppSpacing.lg,
    this.contentPadding = const EdgeInsets.symmetric(
      horizontal: AppSpacing.lg,
      vertical: AppSpacing.md,
    ),
    super.key,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;
  final double topSpacing;
  final EdgeInsetsGeometry contentPadding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(top: topSpacing),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 9),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    context.t(title),
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          DecoratedBox(
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: contentPadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class SettingsRow extends StatelessWidget {
  const SettingsRow({
    required this.title,
    this.subtitle,
    this.trailing,
    this.fullWidthTrailing = false,
    this.compact = false,
    this.labelFlex = 1,
    this.trailingFlex = 1,
    this.stackBreakpoint = 560,
    super.key,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool fullWidthTrailing;
  final bool compact;
  final int labelFlex;
  final int trailingFlex;
  final double stackBreakpoint;

  @override
  Widget build(BuildContext context) {
    final hasSwitch = trailing is CompactSwitch && !fullWidthTrailing;
    return Padding(
      padding: EdgeInsets.symmetric(
        vertical: compact
            ? 0
            : hasSwitch && subtitle == null
            ? 2
            : AppSpacing.sm,
      ),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final Widget label = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                context.t(title),
                style: Theme.of(
                  context,
                ).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500),
              ),
              if (subtitle != null) ...<Widget>[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  context.t(subtitle!),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ],
          );

          if (trailing == null) {
            return label;
          }

          if (hasSwitch) {
            return MergeSemantics(
              child: Row(
                children: [
                  Expanded(child: label),
                  const SizedBox(width: 12),
                  trailing!,
                ],
              ),
            );
          }
          if (fullWidthTrailing || constraints.maxWidth < stackBreakpoint) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                label,
                SizedBox(height: compact ? AppSpacing.xs : AppSpacing.md),
                trailing!,
              ],
            );
          }

          return Row(
            children: <Widget>[
              Expanded(flex: labelFlex, child: label),
              const SizedBox(width: AppSpacing.lg),
              Expanded(
                flex: trailingFlex,
                child: Align(alignment: Alignment.centerRight, child: trailing),
              ),
            ],
          );
        },
      ),
    );
  }
}
