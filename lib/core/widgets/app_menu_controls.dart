import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

import '../icons/mingcute_icons.dart';

/// The trailing icon for an [ExpansionTile]. Its owning tile still handles
/// pointer, keyboard, focus, and accessibility actions.
class AppExpansionChevron extends StatelessWidget {
  const AppExpansionChevron({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = ExpansibleController.of(context);
    return ListenableBuilder(
      listenable: controller,
      child: const Icon(MingCuteIcons.down),
      builder: (context, child) => AnimatedRotation(
        turns: controller.isExpanded ? .5 : 0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeIn,
        child: child,
      ),
    );
  }
}

/// A checked popup row with the same menu semantics as Flutter's built-in row.
class AppCheckedPopupMenuItem<T> extends CheckedPopupMenuItem<T> {
  const AppCheckedPopupMenuItem({
    required super.value,
    required super.checked,
    required super.child,
    super.key,
  });

  @override
  PopupMenuItemState<T, CheckedPopupMenuItem<T>> createState() =>
      _AppCheckedPopupMenuItemState<T>();
}

class _AppCheckedPopupMenuItemState<T>
    extends PopupMenuItemState<T, CheckedPopupMenuItem<T>> {
  @override
  Widget buildSemantics({required Widget child}) => Semantics(
    role: SemanticsRole.menuItemCheckbox,
    enabled: widget.enabled,
    checked: widget.checked,
    button: true,
    child: child,
  );

  @override
  Widget buildChild() => IgnorePointer(
    child: ListTile(
      contentPadding: EdgeInsets.zero,
      enabled: widget.enabled,
      leading: Icon(widget.checked ? MingCuteIcons.check : null),
      title: widget.child,
    ),
  );
}
