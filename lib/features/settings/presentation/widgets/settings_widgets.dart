import 'package:flutter/material.dart';

import '../../../../app/localization/app_localizations.dart';
import '../../../../app/theme/app_spacing.dart';

class SettingsSection extends StatelessWidget {
  const SettingsSection({
    required this.title,
    required this.icon,
    required this.children,
    super.key,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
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
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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
    this.labelFlex = 1,
    this.trailingFlex = 1,
    this.stackBreakpoint = 560,
    super.key,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool fullWidthTrailing;
  final int labelFlex;
  final int trailingFlex;
  final double stackBreakpoint;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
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

          if (trailing is Switch && !fullWidthTrailing) {
            return Row(
              children: [
                Expanded(child: label),
                const SizedBox(width: 12),
                trailing!,
              ],
            );
          }
          if (fullWidthTrailing || constraints.maxWidth < stackBreakpoint) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                label,
                const SizedBox(height: AppSpacing.md),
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
