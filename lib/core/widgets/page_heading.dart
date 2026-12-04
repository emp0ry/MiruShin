import 'package:flutter/material.dart';

import '../../app/theme/app_spacing.dart';
import 'app_text.dart';

/// Primary heading for a workspace, with room for an optional immediate action.
class PageHeading extends StatelessWidget {
  const PageHeading(this.title, {this.action, super.key});

  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final Widget heading = Semantics(
      header: true,
      child: AppText(
        title,
        style: Theme.of(context).textTheme.headlineLarge?.copyWith(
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
