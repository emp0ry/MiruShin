import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/glass_card.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/page_heading.dart';
import '../../../core/widgets/section_header.dart';
import '../../../shared/models/calendar_item.dart';
import '../../../shared/models/media_item.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../catalog/presentation/catalog_offline_banner.dart';
import '../../library/application/canonical_library_repository.dart';
import '../../library/application/local_library_provider.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../metadata/application/metadata_providers.dart'
    show localizedCatalogTitle;
import '../../tracking/application/tracker_library_provider.dart';
import '../application/calendar_items_provider.dart';

class CalendarPage extends ConsumerStatefulWidget {
  const CalendarPage({this.initialView, this.initialDate, super.key});

  final String? initialView;
  final String? initialDate;

  @override
  ConsumerState<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends ConsumerState<CalendarPage> {
  late String _view;
  final Set<MediaType> _filters = <MediaType>{};
  bool _libraryOnly = false;
  late DateTime _selectedDate;

  @override
  void initState() {
    super.initState();
    _readView();
  }

  @override
  void didUpdateWidget(CalendarPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialDate != widget.initialDate ||
        oldWidget.initialView != widget.initialView) {
      _readView();
    }
  }

  void _readView() {
    _view = switch (widget.initialView) {
      'week' => 'Week',
      'month' => 'Month',
      _ => 'List',
    };
    final today = DateUtils.dateOnly(DateTime.now());
    final raw = widget.initialDate ?? '';
    final date = DateTime.tryParse(raw);
    _selectedDate =
        date != null &&
            _dayKey(date) == raw &&
            !date.isBefore(today) &&
            !date.isAfter(_calendarEnd(today))
        ? date
        : today;
  }

  String _dayKey(DateTime day) => day.toIso8601String().split('T').first;

  void _select(DateTime day, String view) {
    setState(() {
      _selectedDate = DateUtils.dateOnly(day);
      _view = view;
    });
    updatePageQuery(context, {
      'view': view == 'List' ? null : view.toLowerCase(),
      'date': DateUtils.isSameDay(day, DateTime.now()) ? null : _dayKey(day),
    });
  }

  CalendarRange? _previousRange;
  String? _workspace;
  CatalogMode? _loadedCatalog;
  List<CalendarItem> _lastItems = const [];

  List<CalendarItem> _visibleItems(
    List<CalendarItem> source, {
    required bool filterTypes,
  }) {
    return source.where((CalendarItem item) {
        final bool typeMatches =
            !filterTypes ||
            _filters.isEmpty ||
            _filters.contains(item.mediaItem.type);
        final bool libraryMatches = !_libraryOnly || item.isFromLibrary;
        return typeMatches && libraryMatches;
      }).toList()
      ..sort((CalendarItem a, CalendarItem b) => a.date.compareTo(b.date));
  }

  @override
  Widget build(BuildContext context) {
    final day = DateUtils.dateOnly(_selectedDate);
    final firstWeekDay = MaterialLocalizations.of(context).firstDayOfWeekIndex;
    final offset = (day.weekday % 7 - firstWeekDay + 7) % 7;
    final start = _view == 'Month'
        ? DateTime(day.year, day.month)
        : _view == 'Week'
        ? DateTime(day.year, day.month, day.day - offset)
        : day;
    final end = _view == 'Month'
        ? DateTime(day.year, day.month + 1)
        : DateTime(start.year, start.month, start.day + 7);
    final request = calendarItemsProvider((from: start, to: end));
    final asyncItems = ref.watch(request);
    final mode = ref.watch(catalogModeProvider);
    final workspace = ref.watch(libraryWorkspaceScopeProvider).workspaceId;
    if (_loadedCatalog != mode ||
        _previousRange != (from: start, to: end) ||
        _workspace != workspace) {
      _lastItems = const [];
    }
    _previousRange = (from: start, to: end);
    _workspace = workspace;
    _loadedCatalog = mode;
    if (asyncItems case AsyncData(:final value) when !asyncItems.isLoading) {
      _lastItems = value;
    }
    final local = ref.watch(localLibraryProvider).map((e) => e.mediaItem);
    final tracked = mode == CatalogMode.anilist
        ? ref.watch(trackerLocalAnimeLibraryProvider).asData?.value.folders
        : null;
    Iterable<String> keys(MediaItem m) sync* {
      yield m.id;
      if (m.externalIds['anilist'] case final String id when id.isNotEmpty) {
        yield 'anilist:$id';
      }
      if (m.externalIds['mal'] case final String id when id.isNotEmpty) {
        yield 'mal:${m.externalIds['anilist_type'] == 'MANGA' || m.id.contains(':manga:') ? 'manga' : 'anime'}:$id';
      }
    }

    final saved = {
      ...local.expand(keys),
      if (tracked != null)
        ...tracked.expand((f) => f.entries).expand((e) => keys(e.mediaItem)),
    };
    final policy = ref.watch(metadataContentPolicyProvider);
    final items = _visibleItems([
      for (final item in _lastItems)
        if (policy.allowsMedia(item.mediaItem))
          item
              .withPresentation(
                policy.forDisplay(item.mediaItem),
                neutral: policy.isProviderDesignated(item.mediaItem),
              )
              .withLibraryMembership(
                item.isFromLibrary || keys(item.mediaItem).any(saved.contains),
              ),
    ], filterTypes: mode != CatalogMode.anilist);
    final agenda = _view == 'List'
        ? items
        : items
              .where((item) => DateUtils.isSameDay(item.date, _selectedDate))
              .toList();
    void chooseDate(DateTime day) =>
        _select(day, _view == 'List' ? 'Week' : _view);
    return AdaptivePage(
      onRefresh: () async {
        try {
          final updated = ref.refresh(request.future);
          await updated;
        } catch (_) {
          // The watched provider already displays the retry action.
        }
      },
      child: SingleChildScrollView(
        physics: AdaptivePage.refreshPhysics,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const CatalogOfflineBanner(),
            PageHeading(context.t('Calendar')),
            const SizedBox(height: AppSpacing.lg),
            _CalendarControls(
              selectedDate: _selectedDate,
              view: _view,
              onToday: () => chooseDate(DateTime.now()),
              onDateSelected: chooseDate,
              onViewChanged: (value) => _select(
                value == 'List' ? DateTime.now() : _selectedDate,
                value,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            _CalendarFilters(
              // The anime calendar has a single kind of entry.
              showTypes: mode != CatalogMode.anilist,
              filters: _filters,
              libraryOnly: _libraryOnly,
              onToggleType: (MediaType type) {
                setState(() {
                  if (_filters.contains(type)) {
                    _filters.remove(type);
                  } else {
                    _filters.add(type);
                  }
                });
              },
              onLibraryOnlyChanged: (bool value) =>
                  setState(() => _libraryOnly = value),
            ),
            const SizedBox(height: AppSpacing.xl),
            if (_view == 'List')
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${MaterialLocalizations.of(context).formatShortDate(start)} – ${MaterialLocalizations.of(context).formatShortDate(DateTime(end.year, end.month, end.day - 1))}',
                    ),
                  ),
                  IconButton(
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).previousPageTooltip,
                    icon: const Icon(Icons.chevron_left),
                    onPressed: start.isAfter(DateUtils.dateOnly(DateTime.now()))
                        ? () {
                            final prev = DateTime(
                              start.year,
                              start.month,
                              start.day - 7,
                            );
                            final today = DateUtils.dateOnly(DateTime.now());
                            _select(prev.isBefore(today) ? today : prev, _view);
                          }
                        : null,
                  ),
                  IconButton(
                    tooltip: MaterialLocalizations.of(context).nextPageTooltip,
                    icon: const Icon(Icons.chevron_right),
                    onPressed: end.isAfter(_calendarEnd(DateTime.now()))
                        ? null
                        : () => _select(end, _view),
                  ),
                ],
              ),
            if (_view != 'List')
              _CalendarDates(
                selected: _selectedDate,
                month: _view == 'Month',
                onSelected: (date) => _select(date, _view),
                dates: {
                  for (final item in items) DateUtils.dateOnly(item.date),
                },
              ),
            if (_view != 'List') const SizedBox(height: AppSpacing.xl),
            if (asyncItems.hasError)
              ListTile(
                title: Text(context.t('Could not refresh the calendar.')),
                trailing: TextButton(
                  onPressed: () => ref.invalidate(request),
                  child: Text(context.t('Retry')),
                ),
              ),
            if (asyncItems.isLoading && items.isEmpty)
              const GlassCard(
                child: SizedBox(
                  height: 220,
                  child: Center(child: CircularProgressIndicator()),
                ),
              )
            else if (agenda.isEmpty && !asyncItems.hasError)
              NeutralPlaceholder(
                icon: Icons.event_busy_rounded,
                title: context.t('No scheduled releases'),
                message: context.t('Try another date or change your filters.'),
                height: 260,
              )
            else if (agenda.isNotEmpty)
              _GroupedCalendarList(items: agenda),
          ],
        ),
      ),
    );
  }
}

class _CalendarControls extends StatelessWidget {
  const _CalendarControls({
    required this.selectedDate,
    required this.view,
    required this.onToday,
    required this.onDateSelected,
    required this.onViewChanged,
  });

  final DateTime selectedDate;
  final String view;
  final VoidCallback onToday;
  final ValueChanged<DateTime> onDateSelected;
  final ValueChanged<String> onViewChanged;

  @override
  Widget build(BuildContext context) {
    final DateFormat format = DateFormat.yMMMMd(
      Localizations.localeOf(context).toString(),
    );
    return Wrap(
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.md,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        TextButton.icon(
          onPressed: onToday,
          icon: const Icon(Icons.today_rounded),
          label: Text(context.t('Today')),
        ),
        OutlinedButton.icon(
          onPressed: () async {
            final DateTime? picked = await showDatePicker(
              context: context,
              initialDate:
                  selectedDate.isBefore(DateUtils.dateOnly(DateTime.now()))
                  ? DateTime.now()
                  : selectedDate,
              firstDate: DateUtils.dateOnly(DateTime.now()),
              lastDate: _calendarEnd(DateTime.now()),
            );
            if (picked != null) {
              onDateSelected(picked);
            }
          },
          icon: const Icon(Icons.calendar_month_rounded),
          label: Text(format.format(selectedDate)),
        ),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: <ButtonSegment<String>>[
            ButtonSegment<String>(
              value: 'Month',
              label: Text(context.t('Month')),
            ),
            ButtonSegment<String>(
              value: 'Week',
              label: Text(context.t('Week')),
            ),
            ButtonSegment<String>(
              value: 'List',
              label: Text(context.t('List')),
            ),
          ],
          selected: <String>{view},
          onSelectionChanged: (Set<String> values) =>
              onViewChanged(values.first),
        ),
      ],
    );
  }
}

class _CalendarFilters extends StatelessWidget {
  const _CalendarFilters({
    required this.showTypes,
    required this.filters,
    required this.libraryOnly,
    required this.onToggleType,
    required this.onLibraryOnlyChanged,
  });

  final bool showTypes;
  final Set<MediaType> filters;
  final bool libraryOnly;
  final ValueChanged<MediaType> onToggleType;
  final ValueChanged<bool> onLibraryOnlyChanged;

  @override
  Widget build(BuildContext context) {
    final List<({String label, MediaType type})> types =
        <({String label, MediaType type})>[
          (label: 'Movies', type: MediaType.movie),
          (label: 'Series', type: MediaType.series),
          (label: 'Anime', type: MediaType.anime),
        ];

    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: <Widget>[
        if (showTypes)
          for (final type in types)
            FilterChip(
              label: Text(context.t(type.label)),
              selected: filters.contains(type.type),
              onSelected: (_) => onToggleType(type.type),
            ),
        FilterChip(
          label: Text(context.t('Library Only')),
          selected: libraryOnly,
          onSelected: onLibraryOnlyChanged,
        ),
      ],
    );
  }
}

DateTime _calendarEnd(DateTime today) =>
    DateTime(today.year, today.month + 3, today.day);

class _CalendarDates extends StatelessWidget {
  const _CalendarDates({
    required this.selected,
    required this.month,
    required this.dates,
    required this.onSelected,
  });
  final DateTime selected;
  final bool month;
  final Set<DateTime> dates;
  final ValueChanged<DateTime> onSelected;

  @override
  Widget build(BuildContext context) {
    final local = MaterialLocalizations.of(context);
    final theme = Theme.of(context);
    final first = month
        ? DateTime(selected.year, selected.month)
        : DateUtils.dateOnly(selected);
    final offset = (first.weekday % 7 - local.firstDayOfWeekIndex + 7) % 7;
    final start = DateTime(first.year, first.month, first.day - offset);
    final int weeks = month
        ? ((offset + DateUtils.getDaysInMonth(first.year, first.month)) / 7)
              .ceil()
        : 1;
    DateTime page(int delta) {
      if (!month) {
        return DateTime(
          selected.year,
          selected.month,
          selected.day + 7 * delta,
        );
      }
      final next = DateTime(selected.year, selected.month + delta);
      return DateTime(
        next.year,
        next.month,
        selected.day.clamp(1, DateUtils.getDaysInMonth(next.year, next.month)),
      );
    }

    final now = DateUtils.dateOnly(DateTime.now());
    final last = _calendarEnd(now);
    bool available(DateTime day) => !day.isBefore(now) && !day.isAfter(last);
    DateTime bounded(DateTime day) => day.isBefore(now)
        ? now
        : day.isAfter(last)
        ? last
        : day;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                local.formatMonthYear(selected),
                style: theme.textTheme.titleLarge,
              ),
            ),
            IconButton(
              tooltip: local.previousPageTooltip,
              onPressed:
                  selected.isAfter(now) && !DateUtils.isSameDay(selected, now)
                  ? () => onSelected(bounded(page(-1)))
                  : null,
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            IconButton(
              tooltip: local.nextPageTooltip,
              onPressed: selected.isBefore(last)
                  ? () => onSelected(bounded(page(1)))
                  : null,
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            for (int i = 0; i < 7; i++)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Text(
                    local.narrowWeekdays[(local.firstDayOfWeekIndex + i) % 7],
                    textAlign: TextAlign.center,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
          ],
        ),
        for (int week = 0; week < weeks; week++)
          Row(
            children: [
              for (int i = 0; i < 7; i++)
                Expanded(
                  child: Builder(
                    builder: (context) {
                      final day = DateTime(
                        start.year,
                        start.month,
                        start.day + week * 7 + i,
                      );
                      final bool active = DateUtils.isSameDay(day, selected);
                      final bool today = DateUtils.isSameDay(day, now);
                      final bool scheduled = dates.contains(day);
                      final bool inMonth =
                          !month || day.month == selected.month;
                      final color = !available(day)
                          ? theme.disabledColor
                          : active
                          ? theme.colorScheme.onPrimary
                          : today
                          ? theme.colorScheme.primary
                          : inMonth
                          ? theme.colorScheme.onSurface
                          : theme.colorScheme.onSurfaceVariant;
                      return Semantics(
                        button: true,
                        selected: active,
                        label: local.formatFullDate(day),
                        value: scheduled
                            ? context.t('Scheduled releases')
                            : null,
                        child: InkWell(
                          onTap: available(day) ? () => onSelected(day) : null,
                          child: ExcludeSemantics(
                            child: Container(
                              alignment: Alignment.center,
                              constraints: const BoxConstraints(minHeight: 46),
                              decoration: BoxDecoration(
                                color: active
                                    ? theme.colorScheme.primary
                                    : null,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    local.formatDecimal(day.day),
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: color,
                                      fontWeight: active || today
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Container(
                                    width: 4,
                                    height: 4,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: scheduled
                                          ? color
                                          : Colors.transparent,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        const SizedBox(height: 4),
      ],
    );
  }
}

class _GroupedCalendarList extends StatelessWidget {
  const _GroupedCalendarList({required this.items});

  final List<CalendarItem> items;

  @override
  Widget build(BuildContext context) {
    final Map<DateTime, List<CalendarItem>> groups =
        <DateTime, List<CalendarItem>>{};
    for (final CalendarItem item in items) {
      final DateTime day = DateTime(
        item.date.year,
        item.date.month,
        item.date.day,
      );
      groups.putIfAbsent(day, () => <CalendarItem>[]).add(item);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: groups.entries
          .map(
            (MapEntry<DateTime, List<CalendarItem>> group) => Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xl),
              child: _CalendarDayGroup(date: group.key, items: group.value),
            ),
          )
          .toList(),
    );
  }
}

class _CalendarDayGroup extends ConsumerWidget {
  const _CalendarDayGroup({required this.date, required this.items});

  final DateTime date;
  final List<CalendarItem> items;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final CatalogMode mode = ref.watch(catalogModeProvider);
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final DateFormat dayFormat = DateFormat.yMMMMEEEEd(
      Localizations.localeOf(context).toString(),
    );
    final DateTime now = DateTime.now();
    bool aired(CalendarItem item) =>
        item.type == CalendarItemType.animeAiring && item.date.isBefore(now);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionHeader(title: dayFormat.format(date)),
        for (final item in items) ...[
          InkWell(
            onTap: () => context.push(
              AppRoutes.mediaDetailsPath(item.mediaItem.id),
              extra: item.mediaItem,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: SizedBox(
                      width: 44,
                      height: 63,
                      child: item.mediaItem.posterUrl.isEmpty
                          ? ColoredBox(color: palette.surfaceSoftColor)
                          : CachedNetworkImage(
                              imageUrl: item.mediaItem.posterUrl,
                              fit: BoxFit.cover,
                              errorWidget: (_, _, _) =>
                                  ColoredBox(color: palette.surfaceSoftColor),
                            ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AppText(
                          localizedCatalogTitle(
                            ref,
                            item.mediaItem,
                            fallback: context.l10n.numbered(item.title),
                          ),
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(
                                color: aired(item)
                                    ? palette.textMutedColor
                                    : null,
                              ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          [
                            if (item.type == CalendarItemType.animeAiring)
                              MaterialLocalizations.of(context).formatTimeOfDay(
                                TimeOfDay.fromDateTime(item.date.toLocal()),
                                alwaysUse24HourFormat:
                                    MediaQuery.alwaysUse24HourFormatOf(context),
                              )
                            else
                              context.t(item.type.label),
                            if (mode != CatalogMode.anilist)
                              context.t(item.mediaItem.type.labelKey),
                            if (aired(item)) context.t('Aired'),
                            if (item.isFromLibrary) context.t('Library'),
                          ].join(' · '),
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 17,
                    color: palette.textMutedColor,
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}
