import 'package:flutter/material.dart';

import '../../app/localization/app_localizations.dart';
import '../../app/theme/app_animations.dart';
import '../../app/theme/deferred_fonts.dart';
import 'app_text.dart';

class ExpandableDescription extends StatefulWidget {
  const ExpandableDescription({required this.text, super.key});

  final String text;

  @override
  State<ExpandableDescription> createState() => _ExpandableDescriptionState();
}

class _ExpandableDescriptionState extends State<ExpandableDescription>
    with RebuildOnFonts {
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant ExpandableDescription oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) _expanded = false;
  }

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyLarge;
    final text = widget.text;
    return LayoutBuilder(
      builder: (context, box) {
        final maxLines = box.maxWidth < 480 ? 5 : 4;
        final spans = emojiPresentationSpans(text);
        final painter = TextPainter(
          text: TextSpan(
            style: DefaultTextStyle.of(context).style.merge(style),
            text: spans == null ? text : null,
            children: spans,
          ),
          maxLines: maxLines,
          ellipsis: '…',
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.localeOf(context),
        )..layout(maxWidth: box.maxWidth);
        final canExpand = painter.didExceedMaxLines;
        painter.dispose();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedSize(
              alignment: AlignmentDirectional.topStart,
              duration: AppAnimations.duration(context, AppAnimations.medium),
              curve: Curves.easeOutCubic,
              child: AppText(
                text,
                style: style,
                maxLines: _expanded || !canExpand ? null : maxLines,
                overflow: _expanded || !canExpand
                    ? null
                    : TextOverflow.ellipsis,
              ),
            ),
            if (canExpand)
              Semantics(
                expanded: _expanded,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsetsDirectional.only(end: 10),
                    alignment: AlignmentDirectional.centerStart,
                  ),
                  iconAlignment: IconAlignment.end,
                  onPressed: () => setState(() => _expanded = !_expanded),
                  icon: Icon(
                    _expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 17,
                  ),
                  label: Text(context.t(_expanded ? 'Show less' : 'Show more')),
                ),
              ),
          ],
        );
      },
    );
  }
}
