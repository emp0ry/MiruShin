import 'package:flutter/material.dart';

import '../../app/localization/app_localizations.dart';
import '../../app/theme/app_spacing.dart';
import 'app_text.dart';

enum IncludeExcludeState { neutral, included, excluded }

IncludeExcludeState includeExcludeStateOf<T>(
  T value,
  Set<T> included,
  Set<T> excluded,
) {
  if (included.contains(value)) return IncludeExcludeState.included;
  if (excluded.contains(value)) return IncludeExcludeState.excluded;
  return IncludeExcludeState.neutral;
}

void setIncludeExcludeSelection<T>({
  required Set<T> included,
  required Set<T> excluded,
  required T value,
  required IncludeExcludeState state,
}) {
  switch (state) {
    case IncludeExcludeState.neutral:
      included.remove(value);
      excluded.remove(value);
    case IncludeExcludeState.included:
      excluded.remove(value);
      included.add(value);
    case IncludeExcludeState.excluded:
      included.remove(value);
      excluded.add(value);
  }
}

class IncludeExcludeFilterChip extends StatelessWidget {
  const IncludeExcludeFilterChip({
    required this.label,
    required this.state,
    required this.onInclude,
    required this.onExclude,
    required this.onClear,
    this.tooltip,
    super.key,
  });

  final String label;
  final IncludeExcludeState state;
  final VoidCallback onInclude;
  final VoidCallback onExclude;
  final VoidCallback onClear;
  final String? tooltip;

  void _toggleInclude() {
    if (state == IncludeExcludeState.included) {
      onClear();
    } else {
      onInclude();
    }
  }

  void _toggleExclude() {
    if (state == IncludeExcludeState.excluded) {
      onClear();
    } else {
      onExclude();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool included = state == IncludeExcludeState.included;
    final bool excluded = state == IncludeExcludeState.excluded;
    final Color? selectedColor = excluded
        ? cs.errorContainer
        : included
        ? cs.secondaryContainer
        : null;
    final Color? foreground = excluded
        ? cs.onErrorContainer
        : included
        ? cs.onSecondaryContainer
        : null;

    return Tooltip(
      message:
          tooltip ??
          context.t('Tap to include. Hold or right-click to exclude.'),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: _toggleExclude,
        onSecondaryTap: _toggleExclude,
        child: FilterChip(
          selected: included || excluded,
          showCheckmark: false,
          selectedColor: selectedColor,
          avatar: included
              ? Icon(Icons.check_rounded, size: 18, color: foreground)
              : excluded
              ? Icon(Icons.block_rounded, size: 18, color: foreground)
              : null,
          label: Text(label),
          labelStyle: foreground == null ? null : TextStyle(color: foreground),
          onSelected: (_) => _toggleInclude(),
        ),
      ),
    );
  }
}

class IncludeExcludeFilterGroup<T> extends StatelessWidget {
  const IncludeExcludeFilterGroup({
    required this.options,
    required this.included,
    required this.excluded,
    required this.onChanged,
    this.runSpacing = AppSpacing.sm,
    super.key,
  });

  final List<({T value, String label})> options;
  final double runSpacing;
  final Set<T> included;
  final Set<T> excluded;
  final void Function(Set<T> included, Set<T> excluded) onChanged;

  void _update(T value, IncludeExcludeState state) {
    final Set<T> nextIncluded = Set<T>.from(included);
    final Set<T> nextExcluded = Set<T>.from(excluded);
    setIncludeExcludeSelection<T>(
      included: nextIncluded,
      excluded: nextExcluded,
      value: value,
      state: state,
    );
    onChanged(nextIncluded, nextExcluded);
  }

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: runSpacing,
      children: options
          .map(
            (({T value, String label}) option) => IncludeExcludeFilterChip(
              label: context.t(option.label),
              state: includeExcludeStateOf<T>(option.value, included, excluded),
              onInclude: () =>
                  _update(option.value, IncludeExcludeState.included),
              onExclude: () =>
                  _update(option.value, IncludeExcludeState.excluded),
              onClear: () => _update(option.value, IncludeExcludeState.neutral),
            ),
          )
          .toList(),
    );
  }
}

class CatalogFilterSectionHeader extends StatelessWidget {
  const CatalogFilterSectionHeader(this.title, {super.key});
  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: AppText(
        title,
        style: Theme.of(
          context,
        ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }
}
