import 'package:flutter/material.dart';

import '../../app/theme/app_spacing.dart';
import 'app_text.dart';
import 'page_back_button.dart';

/// Primary heading for a workspace, with room for an optional immediate action.
class PageHeading extends StatelessWidget {
  const PageHeading(
    this.title, {
    this.action,
    this.compact = false,
    this.showBackIfPushed = false,
    super.key,
  });

  final String title;
  final Widget? action;
  final bool compact;
  final bool showBackIfPushed;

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
    final back = showBackIfPushed && ModalRoute.canPopOf(context) == true;
    if (action == null && !back) return heading;

    return Row(
      children: <Widget>[
        if (back) ...[
          PageBackButton(onPressed: () => Navigator.of(context).maybePop()),
          const SizedBox(width: AppSpacing.sm),
        ],
        Expanded(child: heading),
        if (action != null) ...[const SizedBox(width: AppSpacing.md), action!],
      ],
    );
  }
}
