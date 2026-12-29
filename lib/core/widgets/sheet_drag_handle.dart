import 'package:flutter/material.dart';

/// Keep this outside the scrollable so the modal route owns vertical drags.
class SheetDragHandle extends StatelessWidget {
  const SheetDragHandle({super.key});

  static const double height = 28;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      button: true,
      onTap: () => Navigator.of(context).maybePop(),
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: SizedBox(
          width: double.infinity,
          height: height,
          child: Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(2),
                color:
                    theme.bottomSheetTheme.dragHandleColor ??
                    theme.colorScheme.onSurfaceVariant.withValues(alpha: .6),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
