import 'package:flutter/material.dart';

import 'sheet_drag_handle.dart';

/// The modal owns drags on the grip and heading. Only the list scrolls.
class SheetList extends StatelessWidget {
  const SheetList({
    super.key,
    this.showDragHandle = true,
    this.header,
    this.footer,
    this.padding = EdgeInsets.zero,
    required this.children,
  });

  final bool showDragHandle;
  final Widget? header;
  final Widget? footer;
  final EdgeInsetsGeometry padding;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // In landscape the keyboard can leave just a few lines. Keep a slot
      // for the header so the focused field keeps its list index.
      final space = constraints.maxHeight;
      final titleSpace = MediaQuery.textScalerOf(context).scale(20) * 3;
      final gripSpace = showDragHandle ? SheetDragHandle.height : 0;
      final listSpace = space - gripSpace - titleSpace;
      final pinHeader = listSpace >= kMinInteractiveDimension;
      // A single action row can stay visible if the list still has room.
      final pinFooter =
          footer != null && listSpace >= 2.5 * kMinInteractiveDimension;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Even floating cards need a fixed grip if the title must scroll.
          if ((showDragHandle || !pinHeader) &&
              space >= kMinInteractiveDimension)
            const SheetDragHandle(),
          if (header != null && pinHeader) header!,
          Flexible(
            child: ListView(
              padding: padding,
              shrinkWrap: true,
              children: [
                if (header != null)
                  pinHeader ? const SizedBox.shrink() : header!,
                ...children,
                if (footer != null && !pinFooter) footer!,
              ],
            ),
          ),
          if (pinFooter) footer!,
        ],
      );
    },
  );
}
