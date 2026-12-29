part of 'profile_page.dart';

class ProfileStatisticsPage extends ConsumerStatefulWidget {
  const ProfileStatisticsPage({this.userId, this.initialType, super.key});

  final int? userId;
  final String? initialType;

  @override
  ConsumerState<ProfileStatisticsPage> createState() =>
      _ProfileStatisticsPageState();
}

class _ProfileStatisticsPageState extends ConsumerState<ProfileStatisticsPage> {
  late bool _anime = widget.initialType != 'manga';

  @override
  void didUpdateWidget(ProfileStatisticsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialType != widget.initialType) {
      _anime = widget.initialType != 'manga';
    }
  }

  void _selectType(bool anime) {
    setState(() => _anime = anime);
    updatePageQuery(context, {'type': anime ? null : 'manga'});
  }

  @override
  Widget build(BuildContext context) {
    final userId = widget.userId;
    final provider = userId == null
        ? aniListViewerProfileProvider
        : aniListUserProfileProvider(userId);
    final profile = ref.watch(provider);
    return AdaptivePage(
      maxWidth: 1230,
      child: PageRefreshIndicator(
        onRefresh: () => ref
            .refresh(provider.future)
            .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _StatisticsHeader(
                anime: _anime,
                backTo: userId == null
                    ? AppRoutes.profile
                    : AppRoutes.profileUserPath(userId),
                onChanged: profile.asData?.value == null ? null : _selectType,
              ),
              const SizedBox(height: 20),
              profile.when(
                data: (value) => value == null
                    ? const _SignedOutBody()
                    : _StatisticsContent(
                        key: ValueKey(_anime),
                        stats: _anime ? value.animeStats : value.mangaStats,
                        anime: _anime,
                        accountFormat: value.scoreFormat,
                      ),
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, _) => _ProfileRetry(
                  label: 'Could not load statistics',
                  onRetry: () => ref.invalidate(provider),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatisticsHeader extends StatelessWidget {
  const _StatisticsHeader({
    required this.anime,
    required this.onChanged,
    required this.backTo,
  });

  final bool anime;
  final ValueChanged<bool>? onChanged;
  final String backTo;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final heading = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PageBackButton(onPressed: () => goBackOrGo(context, backTo)),
        const SizedBox(width: 6),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    context.t('Statistics'),
                    style: theme.textTheme.headlineLarge,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  context.t('Anime and manga totals from AniList.'),
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ),
          ),
        ),
      ],
    );
    final picker = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: SegmentedButton<bool>(
          key: const ValueKey('statistics-media-picker'),
          showSelectedIcon: false,
          style: ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            minimumSize: const WidgetStatePropertyAll(Size(74, 38)),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 12),
            ),
            shape: WidgetStatePropertyAll(
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            foregroundColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? colors.primary
                  : colors.onSurfaceVariant,
            ),
            backgroundColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? colors.surface
                  : Colors.transparent,
            ),
          ),
          segments: [
            ButtonSegment(
              value: true,
              icon: const Icon(Icons.live_tv_rounded, size: 17),
              label: Text(context.t('Anime')),
            ),
            ButtonSegment(
              value: false,
              icon: const Icon(Icons.menu_book_rounded, size: 17),
              label: Text(context.t('Manga')),
            ),
          ],
          selected: {anime},
          onSelectionChanged: onChanged == null
              ? null
              : (selection) => onChanged!(selection.first),
        ),
      ),
    );
    if (onChanged == null) return heading;
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 610 * _statisticsTextScale(context);
        return wide
            ? Row(
                children: [
                  Expanded(child: heading),
                  const SizedBox(width: 16),
                  picker,
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [heading, const SizedBox(height: 12), picker],
              );
      },
    );
  }
}

double _statisticsTextScale(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(14) / 14;

class _StatisticsContent extends StatelessWidget {
  const _StatisticsContent({
    required this.stats,
    required this.anime,
    required this.accountFormat,
    super.key,
  });

  final AniListUserStatistics stats;
  final bool anime;
  final String? accountFormat;

  @override
  Widget build(BuildContext context) {
    final scores = StatisticsScores.fromAniList(stats.scores, accountFormat);
    final byLength = stats.lengths.where((row) => row.count > 0).toList()
      ..sort((a, b) => _lengthOrder(a.label).compareTo(_lengthOrder(b.label)));
    final statuses = _rankedStatistics(stats.statuses);
    final formats = _rankedStatistics(stats.formats);
    final countries = _rankedStatistics(stats.countries);
    final score = scores.buckets.isEmpty ? null : _ScoreSection(scores: scores);
    final length = byLength.isEmpty
        ? null
        : _LengthSection(rows: byLength, anime: anime);
    final status = statuses.isEmpty
        ? null
        : _StatusSection(rows: statuses, anime: anime);
    final format = formats.isEmpty
        ? null
        : _RankedSection(
            title: 'Formats',
            rows: formats,
            label: (row) =>
                _categoryLabel(context, mediaFormatLabel(row.label)),
          );
    final country = countries.isEmpty
        ? null
        : _RankedSection(
            title: 'Countries',
            rows: countries,
            label: (row) =>
                _categoryLabel(context, mediaCountryLabel(row.label)),
          );
    final trends = [?score, ?length];
    final categories = [?status, ?format, ?country];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _StatisticsSummary(stats: stats, anime: anime),
        const SizedBox(height: 28),
        LayoutBuilder(
          builder: (context, box) {
            if (trends.isEmpty && categories.isEmpty) {
              return Text(
                context.t('No data available yet.'),
                style: Theme.of(context).textTheme.bodyMedium,
              );
            }
            if (box.maxWidth >= 820 * _statisticsTextScale(context) &&
                trends.isNotEmpty &&
                categories.isNotEmpty) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 5,
                    child: _StatisticsSections(children: trends),
                  ),
                  const SizedBox(width: 38),
                  Expanded(
                    flex: 3,
                    child: _StatisticsSections(children: categories),
                  ),
                ],
              );
            }
            return _StatisticsSections(
              children: [?score, ?status, ?length, ?format, ?country],
            );
          },
        ),
      ],
    );
  }
}

class _StatisticsSections extends StatelessWidget {
  const _StatisticsSections({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 28,
    children: children,
  );
}

class _StatisticsSummary extends StatelessWidget {
  const _StatisticsSummary({required this.stats, required this.anime});
  final AniListUserStatistics stats;
  final bool anime;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final locale = Localizations.localeOf(context).toString();
    final whole = NumberFormat.decimalPattern(locale);
    final decimal = NumberFormat('#,##0.0', locale);
    final metrics = [
      (
        label: anime ? 'Total Anime' : 'Total Manga',
        value: whole.format(stats.count),
        unit: '',
      ),
      (
        label: anime ? 'Episodes Watched' : 'Chapters Read',
        value: whole.format(anime ? stats.episodesWatched : stats.chaptersRead),
        unit: '',
      ),
      (
        label: anime ? 'Days Watched' : 'Volumes Read',
        value: anime
            ? decimal.format(stats.minutesWatched / 1440)
            : whole.format(stats.volumesRead),
        unit: '',
      ),
      if (stats.meanScore > 0)
        (
          label: 'Mean Score',
          value: decimal.format(stats.meanScore),
          unit: '/100',
        ),
    ];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Padding(
        padding: EdgeInsets.all(_statisticsTextScale(context) > 1.35 ? 13 : 18),
        child: LayoutBuilder(
          builder: (context, box) {
            final scale = _statisticsTextScale(context);
            final columns = box.maxWidth >= 570 * scale
                ? metrics.length
                : box.maxWidth >= 212 * scale
                ? 2
                : 1;
            const gap = 14.0;
            final width = (box.maxWidth - gap * (columns - 1)) / columns;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: gap,
                  runSpacing: 14,
                  children: [
                    for (final (index, item) in metrics.indexed)
                      SizedBox(
                        width: width,
                        child: _StatisticsMetric(
                          label: context.t(item.label),
                          value: item.value,
                          unit: item.unit,
                          lead: index == 0,
                        ),
                      ),
                  ],
                ),
                if (stats.meanScore > 0) ...[
                  const SizedBox(height: 12),
                  Text(
                    '${context.t('Standard Deviation')} ${decimal.format(stats.standardDeviation)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _StatisticsMetric extends StatelessWidget {
  const _StatisticsMetric({
    required this.label,
    required this.value,
    required this.unit,
    required this.lead,
  });
  final String label;
  final String value;
  final String unit;
  final bool lead;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 3,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              Text(
                value,
                style: theme.textTheme.headlineLarge?.copyWith(
                  fontSize: lead ? 40 : 34,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.65,
                  height: 1.05,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (unit.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    unit,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatisticsSection extends StatelessWidget {
  const _StatisticsSection({
    required this.title,
    this.description,
    required this.child,
  });
  final String title;
  final String? description;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            context.t(title),
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: -.2,
            ),
          ),
        ),
        if (description != null) ...[
          const SizedBox(height: 3),
          Text(
            description!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 12),
        child,
      ],
    );
  }
}

typedef _Bar = ({String label, int count, String? detail});

class _ScoreSection extends StatelessWidget {
  const _ScoreSection({required this.scores});
  final StatisticsScores scores;

  @override
  Widget build(BuildContext context) {
    final scale = scores.scale;
    final number = NumberFormat(
      '0.#',
      Localizations.localeOf(context).toString(),
    );
    return _StatisticsSection(
      title: 'Score Distribution',
      description: scale == null
          ? context.t('Rated titles')
          : context.tf('Score out of {max} · Titles', {
              'max': number.format(scale),
            }),
      child: LayoutBuilder(
        builder: (context, box) {
          final width = box.maxWidth / _statisticsTextScale(context);
          final entries = scores.buckets;
          final step = scale == 100
              ? (width < 450 ? 20 : 10)
              : scale == 10 && entries.any((row) => row.score % 1 != 0)
              ? 1
              : 0;
          final colors = Theme.of(context).colorScheme;
          final whole = NumberFormat.decimalPattern(
            Localizations.localeOf(context).toString(),
          );
          final bins = <_Bar>[];
          if (step > 0 && scale != null) {
            for (var end = step; end <= scale; end += step) {
              final lower = end - step;
              final covered = entries.where(
                (row) => row.score > lower && row.score <= end,
              );
              final label = step == 1
                  ? number.format(end)
                  : '${number.format(lower + 1)}–${number.format(end)}';
              bins.add((
                label: label,
                count: covered.fold(0, (sum, row) => sum + row.count),
                detail: covered
                    .map(
                      (row) =>
                          '${number.format(row.score)} · ${whole.format(row.count)}',
                    )
                    .join('\n'),
              ));
            }
          } else if (scale != null && scale <= 10) {
            for (var score = 1; score <= scale; score++) {
              bins.add((
                label: number.format(score),
                count: entries
                    .where((row) => row.score == score)
                    .fold(0, (sum, row) => sum + row.count),
                detail: null,
              ));
            }
          } else {
            bins.addAll(
              entries.map(
                (row) => (
                  label: number.format(row.score),
                  count: row.count,
                  detail: null,
                ),
              ),
            );
          }
          return _VerticalStatisticsChart(
            key: const ValueKey('statistics-score-histogram'),
            bars: bins,
            color: colors.primary,
            compact: width < 480,
          );
        },
      ),
    );
  }
}

class _LengthSection extends StatelessWidget {
  const _LengthSection({required this.rows, required this.anime});
  final List<AniListStatisticValue> rows;
  final bool anime;

  @override
  Widget build(BuildContext context) {
    final locale = Localizations.localeOf(context).toString();
    final number = NumberFormat('0.0', locale);
    final colors = Theme.of(context).colorScheme;
    return _StatisticsSection(
      title: anime ? 'Episode count' : 'Chapter count',
      description: context.t('Titles by length'),
      child: _VerticalStatisticsChart(
        key: const ValueKey('statistics-length-chart'),
        bars: [
          for (final row in rows)
            (
              label: _lengthLabel(context, row.label),
              count: row.count,
              detail: row.meanScore > 0
                  ? '${context.t('Mean Score')} ${number.format(row.meanScore)}'
                  : null,
            ),
        ],
        color: Color.lerp(colors.primary, colors.onSurface, .24)!,
        compact: true,
      ),
    );
  }
}

class _VerticalStatisticsChart extends StatelessWidget {
  const _VerticalStatisticsChart({
    required this.bars,
    required this.color,
    required this.compact,
    super.key,
  });
  final List<_Bar> bars;
  final Color color;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final digits = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toString(),
    );
    final compactDigits = NumberFormat.compact(
      locale: Localizations.localeOf(context).toString(),
    );
    final scale = _niceStatisticsMaximum(
      bars.fold(1, (largest, bar) => math.max(largest, bar.count)),
    );
    final textScale = _statisticsTextScale(context);
    final plotHeight = compact ? 128.0 : 154.0;
    final axisStyle = theme.textTheme.labelSmall?.copyWith(
      fontSize: 11,
      color: colors.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final ticks = [scale, scale ~/ 2, 0];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: SizedBox(
            width: 30 * textScale,
            height: plotHeight + 16,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final tick in ticks)
                  Text(compactDigits.format(tick), style: axisStyle),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final minSlot = (compact ? 38 : 42) * textScale;
              final width = math.max(box.maxWidth, bars.length * minSlot);
              final body = SizedBox(
                width: width,
                child: Stack(
                  children: [
                    Positioned(
                      top: 20,
                      left: 0,
                      right: 0,
                      child: SizedBox(
                        height: plotHeight + 1,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            for (final _ in ticks)
                              Divider(
                                height: 1,
                                thickness: 1,
                                color: colors.outlineVariant.withValues(
                                  alpha: .55,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final bar in bars)
                          Expanded(
                            child: _StatisticsBar(
                              bar: bar,
                              height: plotHeight,
                              fraction: bar.count / scale,
                              color: color,
                              axisStyle: axisStyle,
                              count: digits.format(bar.count),
                              showCount:
                                  bars.length <= 10 &&
                                  bars.length * 36 * textScale <= width,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              );
              return width <= box.maxWidth
                  ? body
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.only(bottom: 8),
                      child: body,
                    );
            },
          ),
        ),
      ],
    );
  }
}

class _StatisticsBar extends StatelessWidget {
  const _StatisticsBar({
    required this.bar,
    required this.height,
    required this.fraction,
    required this.color,
    required this.axisStyle,
    required this.count,
    required this.showCount,
  });
  final _Bar bar;
  final double height;
  final double fraction;
  final Color color;
  final TextStyle? axisStyle;
  final String count;
  final bool showCount;

  @override
  Widget build(BuildContext context) {
    final readout = '${bar.label} · $count ${context.t('Titles')}';
    final barHeight = bar.count == 0 ? 0.0 : math.max(3.0, height * fraction);
    final rawDetail = bar.detail;
    final details = rawDetail == null || rawDetail.isEmpty
        ? readout
        : '$readout\n$rawDetail';
    return Semantics(
      label: details,
      child: ExcludeSemantics(
        child: Tooltip(
          message: details,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Column(
              children: [
                SizedBox(
                  height: height + 20,
                  width: double.infinity,
                  child: Stack(
                    alignment: Alignment.bottomCenter,
                    children: [
                      if (bar.count > 0)
                        Positioned(
                          bottom: 0,
                          left: 0,
                          right: 0,
                          child: FractionallySizedBox(
                            widthFactor: .70,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 36),
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: color,
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(4),
                                    ),
                                  ),
                                  child: SizedBox(
                                    width: double.infinity,
                                    height: barHeight,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (showCount && bar.count > 0)
                        Positioned(
                          bottom: barHeight + 3,
                          left: 0,
                          right: 0,
                          child: Text(
                            count,
                            style: axisStyle,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  bar.label,
                  style: axisStyle,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

int _niceStatisticsMaximum(int actual) {
  var magnitude = 1;
  while (magnitude * 80 <= actual) {
    magnitude *= 10;
  }
  final step =
      magnitude *
      (actual > magnitude * 32
          ? 5
          : actual > magnitude * 12
          ? 2
          : 1);
  final interval = step * 2;
  return ((actual + interval - 1) ~/ interval) * interval;
}

class _StatusSection extends StatelessWidget {
  const _StatusSection({required this.rows, required this.anime});
  final List<AniListStatisticValue> rows;
  final bool anime;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final locale = Localizations.localeOf(context).toString();
    final number = NumberFormat.decimalPattern(locale);
    final mean = NumberFormat('0.0', locale);
    final total = rows.fold(0, (int sum, row) => sum + row.count);
    final series = [
      for (final (index, row) in rows.indexed)
        (
          count: row.count,
          name: _statusLabel(context, row.label, anime),
          color: _statusColor(colors, row.label, index),
          mean: row.meanScore,
        ),
    ];
    final center = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          NumberFormat.compact(locale: locale).format(total),
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
          maxLines: 1,
        ),
        Text(
          context.t('Titles'),
          style: theme.textTheme.labelSmall,
          maxLines: 1,
        ),
      ],
    );
    final ring = Semantics(
      label: '${number.format(total)} ${context.t('Titles')}',
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: 116 * math.min(_statisticsTextScale(context), 1.35),
          child: CustomPaint(
            painter: _StatusRingPainter(
              values: series.map((row) => row.count).toList(),
              colors: series.map((row) => row.color).toList(),
              total: total,
            ),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(15),
                child: FittedBox(fit: BoxFit.scaleDown, child: center),
              ),
            ),
          ),
        ),
      ),
    );
    final legend = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final entry in series)
          Tooltip(
            message: [
              '${entry.name} · ${number.format(entry.count)}',
              if (entry.mean > 0)
                '${context.t('Mean Score')} ${mean.format(entry.mean)}',
            ].join('\n'),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: entry.color,
                      shape: const CircleBorder(),
                    ),
                    child: const SizedBox.square(dimension: 8),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(entry.name, style: theme.textTheme.bodySmall),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    number.format(entry.count),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurface,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
    return _StatisticsSection(
      title: 'Statuses',
      child: LayoutBuilder(
        builder: (context, box) {
          final sideBySide =
              box.maxWidth >= 290 * _statisticsTextScale(context);
          return sideBySide
              ? Row(
                  children: [
                    ring,
                    const SizedBox(width: 18),
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: 205 * _statisticsTextScale(context),
                          ),
                          child: legend,
                        ),
                      ),
                    ),
                  ],
                )
              : Column(children: [ring, const SizedBox(height: 12), legend]);
        },
      ),
    );
  }
}

class _StatusRingPainter extends CustomPainter {
  const _StatusRingPainter({
    required this.values,
    required this.colors,
    required this.total,
  });
  final List<int> values;
  final List<Color> colors;
  final int total;

  @override
  void paint(Canvas canvas, Size size) {
    const circle = 2 * math.pi;
    const stroke = 12.0;
    final bounds = Offset.zero & size;
    var start = -math.pi / 2;
    for (final (index, amount) in values.indexed) {
      final sweep = circle * amount / total;
      final gap = values.length == 1 ? 0.0 : math.min(.052, sweep * .28);
      canvas.drawArc(
        bounds.deflate(stroke / 2),
        start + gap / 2,
        sweep - gap,
        false,
        Paint()
          ..color = colors[index]
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke,
      );
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _StatusRingPainter oldDelegate) =>
      oldDelegate.values != values ||
      oldDelegate.colors != colors ||
      oldDelegate.total != total;
}

Color _statusColor(ColorScheme scheme, String raw, int index) {
  final base = HSLColor.fromColor(scheme.primary);
  final offset = switch (raw.trim().toUpperCase()) {
    'COMPLETED' => 0.0,
    'CURRENT' => 66.0,
    'PLANNING' => 285.0,
    'DROPPED' => 155.0,
    'PAUSED' => 205.0,
    'REPEATING' => 116.0,
    _ => (index * 59.0) % 360,
  };
  return base
      .withHue((base.hue + offset) % 360)
      .withSaturation(base.saturation.clamp(.37, .67))
      .withLightness(scheme.brightness == Brightness.dark ? .67 : .46)
      .toColor();
}

class _RankedSection extends StatefulWidget {
  const _RankedSection({
    required this.title,
    required this.rows,
    required this.label,
  });
  final String title;
  final List<AniListStatisticValue> rows;
  final String Function(AniListStatisticValue) label;

  @override
  State<_RankedSection> createState() => _RankedSectionState();
}

class _RankedSectionState extends State<_RankedSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final locale = Localizations.localeOf(context).toString();
    final count = NumberFormat.decimalPattern(locale);
    final mean = NumberFormat('0.0', locale);
    final max = widget.rows.first.count;
    final visible = _expanded ? widget.rows : widget.rows.take(6);
    return _StatisticsSection(
      title: widget.title,
      child: LayoutBuilder(
        builder: (context, box) {
          final labelWidth = math.min(
            box.maxWidth * .40,
            112 * _statisticsTextScale(context),
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final row in visible)
                Padding(
                  padding: const EdgeInsets.only(bottom: 7),
                  child: Tooltip(
                    message: [
                      '${widget.label(row)} · ${count.format(row.count)} ${context.t('Titles')}',
                      if (row.meanScore > 0)
                        '${context.t('Mean Score')} ${mean.format(row.meanScore)}',
                    ].join('\n'),
                    child: Row(
                      children: [
                        SizedBox(
                          width: labelWidth,
                          child: Text(
                            widget.label(row),
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 5,
                          child: ExcludeSemantics(
                            child: LinearProgressIndicator(
                              value: row.count / max,
                              minHeight: 4,
                              borderRadius: BorderRadius.circular(4),
                              color: Color.lerp(
                                colors.primary,
                                colors.onSurfaceVariant,
                                .28,
                              ),
                              backgroundColor: colors.surfaceContainerHigh,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        ConstrainedBox(
                          constraints: const BoxConstraints(minWidth: 24),
                          child: Text(
                            count.format(row.count),
                            textAlign: TextAlign.end,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurface,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (widget.rows.length > 6)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    onPressed: () => setState(() => _expanded = !_expanded),
                    child: Text(
                      context.t(_expanded ? 'Show less' : 'Show more'),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

List<AniListStatisticValue> _rankedStatistics(
  List<AniListStatisticValue> input,
) => input.where((row) => row.count > 0).toList()
  ..sort((a, b) {
    final comparison = b.count.compareTo(a.count);
    return comparison == 0 ? a.label.compareTo(b.label) : comparison;
  });

final _lengthNumber = RegExp(r'\d+');
final _lengthHyphen = RegExp(r'(\d)\s*-\s*(?=\d)');

int _lengthOrder(String raw) =>
    int.tryParse(_lengthNumber.stringMatch(raw) ?? '') ?? (1 << 30);

String _lengthLabel(BuildContext context, String raw) =>
    _lengthNumber.hasMatch(raw)
    ? raw.replaceAllMapped(_lengthHyphen, (m) => '${m[1]}–')
    : _categoryLabel(context, raw);

String _categoryLabel(BuildContext context, String raw) => context.t(
  raw.trim().isEmpty || raw == '—' || raw.toLowerCase() == 'unknown'
      ? 'Unspecified'
      : raw,
);

String _statusLabel(BuildContext context, String raw, bool anime) =>
    _categoryLabel(context, switch (raw.trim().toUpperCase()) {
      'COMPLETED' => 'Completed',
      'CURRENT' => anime ? 'Watching' : 'Reading',
      'PLANNING' => 'Planning',
      'DROPPED' => 'Dropped',
      'PAUSED' => 'Paused',
      'REPEATING' => anime ? 'Rewatching' : 'Rereading',
      _ => mediaStatusOrFallback(raw),
    });
