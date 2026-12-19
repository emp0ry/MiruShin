import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme/app_spacing.dart';
import '../../features/settings/application/settings_state.dart';
import '../responsive/app_breakpoints.dart';
import 'page_refresh_indicator.dart';

class AdaptivePage extends ConsumerWidget {
  const AdaptivePage({
    required this.child,
    this.maxWidth = 1504,
    this.bottomPadding,
    this.onRefresh,
    super.key,
  });

  final Widget child;
  final double maxWidth;
  final double? bottomPadding;
  final RefreshCallback? onRefresh;

  // A bouncing viewport absorbs most of a mouse drag at the leading edge.
  // Forward the full overscroll to RefreshIndicator, including on short lists.
  static const ScrollPhysics refreshPhysics = AlwaysScrollableScrollPhysics(
    parent: kIsWeb ? ClampingScrollPhysics() : null,
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool forceCompact = ref.watch(
      settingsProvider.select((SettingsState settings) => settings.compactMode),
    );
    // Derive the size class from the window width (MediaQuery) instead of a
    // LayoutBuilder. Nesting a LayoutBuilder at every page root inside the
    // shell's outer LayoutBuilder collides with OverlayPortal reactivation
    // during route transitions, throwing the debug-only assert
    // "_RenderLayoutBuilder was mutated in _RenderLayoutBuilder.performLayout".
    // The padding is unchanged: medium and expanded use the same padding, and a
    // compact window has no side rail, so window width and content width
    // classify identically.
    final double width = MediaQuery.sizeOf(context).width;
    final WindowSizeClass sizeClass = AppBreakpoints.classify(
      width,
      forceCompact: forceCompact,
    );
    final bool hasBottomHomebar =
        AppBreakpoints.classify(width) == WindowSizeClass.compact;
    final EdgeInsets padding = switch (sizeClass) {
      WindowSizeClass.compact => EdgeInsets.fromLTRB(
        AppSpacing.lg,
        hasBottomHomebar ? AppSpacing.sm : AppSpacing.lg,
        AppSpacing.lg,
        hasBottomHomebar ? 0 : AppSpacing.lg,
      ),
      WindowSizeClass.medium => const EdgeInsets.all(AppSpacing.lg),
      WindowSizeClass.expanded => EdgeInsets.symmetric(
        horizontal: (16 + (width - 1100) * 0.035).clamp(16.0, 28.0),
        vertical: 20,
      ),
    };

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Padding(
          padding: padding.copyWith(bottom: bottomPadding),
          child: onRefresh != null
              ? PageRefreshIndicator(onRefresh: onRefresh!, child: child)
              : child,
        ),
      ),
    );
  }
}
