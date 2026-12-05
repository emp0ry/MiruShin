import 'package:flutter/material.dart';

import '../../app/theme/app_spacing.dart';
import 'app_text.dart';

/// Primary heading for a workspace, with room for an optional immediate action.
class PageHeading extends StatelessWidget {
  const PageHeading(this.title, {this.action, this.compact = false, super.key});

  final String title;
  final Widget? action;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final Widget heading = Semantics(
      header: true,
      child: AppText(
        title,
        style: compact
            ? Theme.of(
                context,
              ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)
            : Theme.of(context).textTheme.headlineLarge?.copyWith(
                fontSize: MediaQuery.sizeOf(context).width < 700 ? 27 : 31,
              ),
      ),
    );
    if (action == null) return heading;

    return Row(
      children: <Widget>[
        Expanded(child: heading),
        const SizedBox(width: AppSpacing.md),
        action!,
      ],
    );
  }
}
