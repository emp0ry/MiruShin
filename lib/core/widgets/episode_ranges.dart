import 'package:flutter/material.dart';

import '../../app/localization/app_localizations.dart';
import '../../app/theme/app_spacing.dart';

/// Every row holds a picture and several texts. Building all rows of a series
/// with over a thousand episodes takes hundreds of megabytes, enough for a
/// phone browser to reload the page.
const int episodePageSize = 40;

/// The range to show: the one the user [chosen], else the one with the
/// [current] episode, which is an index or -1.
int episodePage({required int count, required int current, int? chosen}) =>
    (chosen ?? (current < 0 ? 0 : current ~/ episodePageSize)).clamp(
      0,
      count == 0 ? 0 : (count - 1) ~/ episodePageSize,
    );

class EpisodeRangeBar extends StatelessWidget {
  const EpisodeRangeBar({
    super.key,
    required this.count,
    required this.page,
    required this.labelAt,
    required this.onChanged,
  });

  final int count;
  final int page;

  /// The number of the episode at an index.
  final String Function(int index) labelAt;
  final ValueChanged<int>? onChanged;

  String _range(int page) {
    final start = labelAt(page * episodePageSize);
    final end = labelAt(((page + 1) * episodePageSize - 1).clamp(0, count - 1));
    return start == end ? start : '$start–$end';
  }

  @override
  Widget build(BuildContext context) {
    final change = onChanged;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IconButton(
          tooltip: context.t('Previous'),
          onPressed: change == null || page == 0
              ? null
              : () => change(page - 1),
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        PopupMenuButton<int>(
          enabled: change != null,
          tooltip: context.t('Choose Episode'),
          initialValue: page,
          onSelected: change,
          itemBuilder: (_) => [
            for (var index = 0; index * episodePageSize < count; index++)
              PopupMenuItem(value: index, child: Text(_range(index))),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.md,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_range(page)),
                const Icon(Icons.arrow_drop_down_rounded),
              ],
            ),
          ),
        ),
        IconButton(
          tooltip: context.t('Next'),
          onPressed: change == null || (page + 1) * episodePageSize >= count
              ? null
              : () => change(page + 1),
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }
}
