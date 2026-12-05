import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/localization/app_localizations.dart';
import '../../app/theme/app_spacing.dart';
import 'tv_text_field_focus.dart';

class CatalogSearchField extends StatelessWidget {
  const CatalogSearchField({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    this.onSubmitted,
    this.hintText = 'Search titles',
    this.compact = false,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool compact;
  final String hintText;

  static double compactHeightOf(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium;
    final fontSize = MediaQuery.textScalerOf(
      context,
    ).scale(style?.fontSize ?? 14);
    return math.max(
      36,
      (fontSize * (style?.height ?? 1.2)).ceilToDouble() + 2 * AppSpacing.xs,
    );
  }

  @override
  Widget build(BuildContext context) {
    final height = compact ? compactHeightOf(context) : null;
    final iconConstraints = height == null
        ? null
        : BoxConstraints(minWidth: height, minHeight: height);
    return TvTextFieldFocus(
      releaseHorizontal: true,
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, value, _) => TextField(
          controller: controller,
          focusNode: focusNode,
          style: compact ? Theme.of(context).textTheme.bodyMedium : null,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            isDense: compact,
            constraints: height == null
                ? null
                : BoxConstraints(minHeight: height),
            contentPadding: compact
                ? const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: AppSpacing.xs,
                  )
                : null,
            hintText: context.t(hintText),
            prefixIcon: Icon(Icons.search_rounded, size: compact ? 16 : null),
            prefixIconConstraints: iconConstraints,
            suffixIconConstraints: iconConstraints,
            suffixIcon: value.text.isEmpty
                ? null
                : IconButton(
                    tooltip: context.t('Clear search'),
                    iconSize: compact ? 16 : null,
                    style: height == null
                        ? null
                        : IconButton.styleFrom(
                            minimumSize: Size.square(height),
                            padding: EdgeInsets.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.standard,
                          ),
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () {
                      controller.clear();
                      onChanged('');
                      focusNode.requestFocus();
                    },
                  ),
          ),
        ),
      ),
    );
  }
}
