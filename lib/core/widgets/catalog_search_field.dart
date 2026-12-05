import 'package:flutter/material.dart';

import '../../app/localization/app_localizations.dart';
import 'tv_text_field_focus.dart';

class CatalogSearchField extends StatelessWidget {
  const CatalogSearchField({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    this.onSubmitted,
    this.compact = false,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return TvTextFieldFocus(
      releaseHorizontal: true,
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, value, _) => TextField(
          controller: controller,
          focusNode: focusNode,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            isDense: compact,
            hintText: context.t('Search titles'),
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: value.text.isEmpty
                ? null
                : IconButton(
                    tooltip: context.t('Clear search'),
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
