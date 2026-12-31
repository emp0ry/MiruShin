import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/app_routes.dart';
import '../../app/localization/app_localizations.dart';
import '../../core/widgets/adaptive_page.dart';
import '../../core/widgets/custom_color_picker.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/page_heading.dart';
import '../../shared/models/anilist_models.dart';
import '../catalog/application/catalog_mode.dart';
import '../downloads/presentation/downloaded_tab.dart';
import '../profile/application/anilist_profile_provider.dart';
import '../profile/domain/anilist_profile_models.dart';
import 'widget_bridge.dart';
import 'widget_kind.dart';
import 'widget_sources.dart';

bool _ru(BuildContext context) =>
    Localizations.localeOf(context).languageCode == 'ru';

bool get _macOS => defaultTargetPlatform == TargetPlatform.macOS;

String _title(BuildContext context) =>
    context.t(_macOS ? 'Desktop widgets' : 'Home screen widgets');

class HomeWidgetSettingsTile extends StatelessWidget {
  const HomeWidgetSettingsTile({super.key});
  @override
  Widget build(BuildContext context) {
    return GlassCard(
      padding: EdgeInsets.zero,
      child: ListTile(
        leading: const Icon(Icons.widgets_rounded),
        title: Text(_title(context)),
        subtitle: Text(context.t('Themes, statistics and privacy')),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => context.push(AppRoutes.homeWidgets),
      ),
    );
  }
}

class HomeWidgetSettingsPage extends ConsumerWidget {
  const HomeWidgetSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ru = _ru(context);
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final active = ref.watch(activeWidgetsProvider);
    final options = ref.watch(widgetPrefsProvider);
    final colors = Theme.of(context).colorScheme;
    final pinned = active.asData?.value ?? <HomeKind>{};
    return AdaptivePage(
      maxWidth: 780,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          PageHeading(
            _title(context),
            showBackIfPushed: true,
            action: IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: context.t('Refresh'),
              onPressed: () =>
                  ref.read(widgetRefreshProvider.notifier).refresh(),
            ),
          ),
          const SizedBox(height: 16),
          GlassCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(switch (defaultTargetPlatform) {
                      TargetPlatform.macOS => Icons.desktop_mac_rounded,
                      TargetPlatform.iOS => Icons.phone_iphone,
                      _ => Icons.phone_android,
                    }, color: colors.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        context.tf(
                          _macOS
                              ? 'On this Mac · {count}'
                              : 'On your home screen · {count}',
                          {'count': pinned.length},
                        ),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (_macOS)
                  Text(
                    context.t(
                      'Right-click the desktop or open Notification Center. Choose Edit Widgets, find MiruShin and add a widget. Return to MiruShin to refresh it.',
                    ),
                  )
                else
                  Text(
                    ios
                        ? (ru
                              ? 'Удерживайте фон главного экрана, выберите «Изменить» → «Добавить виджет» → MiruShin. Выберите размер для каждого виджета и откройте приложение для обновления.'
                              : 'Touch and hold your Home Screen, choose Edit → Add Widget → MiruShin. Pick a size for each widget and open the app to refresh.')
                        : (ru
                              ? 'Удерживайте фон главного экрана и выберите «Виджеты» → MiruShin. Растяните рамку каждого виджета и откройте приложение для обновления.'
                              : 'Touch and hold your home screen and choose Widgets → MiruShin. Drag the handles to resize each widget and open the app to refresh.'),
                  ),
                if (ios) ...[
                  const SizedBox(height: 10),
                  Text(
                    ru
                        ? 'При установке через SideStore сохраните расширение и зарегистрируйте для него отдельный App ID.'
                        : 'In SideStore keep the extension and register its own App ID.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (_macOS && (pinned.isEmpty || active.hasError)) ...[
                  const SizedBox(height: 8),
                  Text(
                    context.t(
                      'If a widget stays empty, open its settings below and select “Always update this widget”.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if ((!_macOS && active.hasError) ||
                    options.hasError ||
                    ref.watch(widgetWriteFailedProvider)) ...[
                  const SizedBox(height: 10),
                  Text(
                    ios
                        ? (ru
                              ? 'Нет доступа к виджетам. Проверьте подпись расширения и общую App Group.'
                              : 'Widgets unavailable. Check extension signing and the shared App Group.')
                        : context.t('Couldn’t update widgets. Please retry.'),
                    style: TextStyle(color: colors.error),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (options.isLoading) const LinearProgressIndicator(),
          if (options.asData case final prefs?)
            for (final kind in const [
              HomeKind.watch,
              HomeKind.read,
              HomeKind.schedule,
              HomeKind.countdown,
              HomeKind.updates,
              HomeKind.library,
              HomeKind.shortcuts,
              HomeKind.stats,
              HomeKind.animeStats,
              HomeKind.mangaStats,
              HomeKind.activity,
              HomeKind.streak,
              HomeKind.weekly,
              HomeKind.history,
              HomeKind.feed,
              HomeKind.favouriteAnime,
              HomeKind.favouriteManga,
              HomeKind.character,
              HomeKind.favouriteStaff,
              HomeKind.favouriteStudio,
            ]) ...[
              _KindPanel(
                key: ValueKey(kind),
                kind: kind,
                options: prefs.value[kind] ?? const WidgetOptions(),
                pinned: pinned.contains(kind),
              ),
              const SizedBox(height: 8),
            ],
        ],
      ),
    );
  }
}

class _KindPanel extends ConsumerStatefulWidget {
  const _KindPanel({
    super.key,
    required this.kind,
    required this.options,
    required this.pinned,
  });
  final HomeKind kind;
  final WidgetOptions options;
  final bool pinned;
  @override
  ConsumerState<_KindPanel> createState() => _KindState();
}

class _KindState extends ConsumerState<_KindPanel> {
  bool _open = false;
  void _set(WidgetOptions options) =>
      ref.read(widgetPrefsProvider.notifier).save(widget.kind, options);
  @override
  Widget build(BuildContext context) {
    final kind = widget.kind;
    final manual = _macOS
        ? ref.watch(macWidgetUpdatesProvider).asData?.value
        : null;
    final o = widget.options;
    final ru = _ru(context);
    final colors = Theme.of(context).colorScheme;
    final icon = switch (kind) {
      HomeKind.watch => Icons.play_circle_rounded,
      HomeKind.read => Icons.menu_book_rounded,
      HomeKind.library => Icons.collections_bookmark_rounded,
      HomeKind.schedule => Icons.event_rounded,
      HomeKind.updates => Icons.auto_awesome_rounded,
      HomeKind.shortcuts => Icons.bolt_rounded,
      HomeKind.stats => Icons.bar_chart_rounded,
      HomeKind.animeStats => Icons.video_library_rounded,
      HomeKind.mangaStats => Icons.auto_stories_rounded,
      HomeKind.favouriteAnime => Icons.movie_rounded,
      HomeKind.favouriteManga => Icons.collections_bookmark_rounded,
      HomeKind.favouriteStaff => Icons.draw_rounded,
      HomeKind.favouriteStudio => Icons.apartment_rounded,
      HomeKind.activity => Icons.calendar_month_rounded,
      HomeKind.history => Icons.history_rounded,
      HomeKind.streak => Icons.local_fire_department_rounded,
      HomeKind.weekly => Icons.insights_rounded,
      HomeKind.character => Icons.favorite_rounded,
      HomeKind.feed => Icons.people_rounded,
      HomeKind.countdown => Icons.hourglass_bottom_rounded,
    };
    final category = kind.favouriteKind;
    final hint = Theme.of(context).textTheme.bodySmall;
    Widget toggle(String label, bool value, ValueChanged<bool> onChanged) =>
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          value: value,
          onChanged: onChanged,
        );
    return GlassCard(
      padding: EdgeInsets.zero,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        onExpansionChanged: (value) => setState(() => _open = value),
        leading: Icon(
          icon,
          color: widget.pinned ? colors.primary : colors.onSurfaceVariant,
        ),
        title: Text(kind.label(ru)),
        subtitle: o.private
            ? Text(context.t('Private'))
            : widget.pinned
            ? Text(
                ru ? 'На экране' : context.t('Added'),
                style: TextStyle(color: colors.primary),
              )
            : null,
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          _Choice(
            label: ru ? 'Тема' : context.t('Theme'),
            value: o.theme,
            values: {
              WidgetTheme.auto: context.t('System'),
              WidgetTheme.light: context.t('Light'),
              WidgetTheme.dark: context.t('Dark'),
            },
            onChanged: (v) => _set(o.copyWith(theme: v)),
          ),
          _Choice(
            label: context.t('Widget background'),
            value: o.background,
            values: {
              WidgetBackground.artwork: context.t('Automatic'),
              WidgetBackground.solid: context.t('Solid colour'),
              WidgetBackground.transparent:
                  defaultTargetPlatform == TargetPlatform.iOS
                  ? (ru ? 'Прозрачный · iOS' : 'Clear · iOS')
                  : context.t('Transparent'),
            },
            onChanged: (v) => _set(o.copyWith(background: v)),
          ),
          if (o.background == WidgetBackground.solid)
            _WidgetPalette(
              value: o.color,
              onSelected: (rgb) {
                if (mounted) _set(widget.options.copyWith(color: rgb));
              },
            ),
          if (o.background == WidgetBackground.transparent &&
              defaultTargetPlatform == TargetPlatform.iOS)
            Text(
              ru
                  ? 'В iOS 26 и новее удерживайте главный экран, затем выберите «Изменить» → «Настроить» → «Прозрачные». Этот режим применяется ко всему экрану.'
                  : 'On iOS 26 or later, hold the Home Screen and choose Edit → Customize → Clear. This applies to the whole Home Screen.',
              style: hint,
            ),
          if (_macOS && o.background == WidgetBackground.transparent)
            Text(
              context.t('macOS controls the final background opacity.'),
              style: hint,
            ),
          if (kind.supportsFilter)
            _Choice(
              label: ru ? 'Показывать' : 'Show',
              value: o.media,
              values: {
                WidgetMedia.both: ru ? 'Всё' : 'All',
                WidgetMedia.anime: ru ? 'Аниме' : 'Anime',
                WidgetMedia.manga: ru ? 'Мангу' : 'Manga',
              },
              onChanged: (v) => _set(o.copyWith(media: v)),
            ),
          if (kind.isSchedule)
            _Choice(
              label: ru ? 'Источник' : 'Source',
              value: o.schedule,
              values: {
                WidgetSchedule.library: ru
                    ? 'Только библиотека'
                    : 'My library only',
                WidgetSchedule.watching: ru ? 'Только смотрю' : 'Watching only',
                WidgetSchedule.all: ru
                    ? 'Все релизы AniList'
                    : 'All AniList airings',
              },
              onChanged: (v) => _set(o.copyWith(schedule: v)),
            ),
          if (kind == HomeKind.library)
            _Choice(
              label: ru ? 'Список' : 'List',
              value: o.shelf,
              values: {
                WidgetShelf.all: context.t('All'),
                WidgetShelf.current: o.media == WidgetMedia.both
                    ? AniListListStatus.current.combinedLabel(context.t)
                    : context.t(
                        AniListListStatus.current.labelFor(
                          manga: o.media == WidgetMedia.manga,
                        ),
                      ),
                WidgetShelf.planning: context.t(
                  AniListListStatus.planning.label,
                ),
                WidgetShelf.paused: context.t(AniListListStatus.paused.label),
                WidgetShelf.completed: context.t(
                  AniListListStatus.completed.label,
                ),
                WidgetShelf.dropped: context.t(AniListListStatus.dropped.label),
              },
              onChanged: (v) => _set(o.copyWith(shelf: v)),
            ),
          if (kind == HomeKind.shortcuts)
            _Choice(
              label: ru ? 'Первым' : 'First action',
              value: o.shortcut,
              values: {
                WidgetShortcut.search: ru ? 'Поиск' : 'Search',
                WidgetShortcut.library: ru ? 'Библиотека' : 'Library',
                WidgetShortcut.history: ru ? 'История' : 'History',
                WidgetShortcut.downloads: ru ? 'Загрузки' : 'Downloads',
              },
              onChanged: (v) => _set(o.copyWith(shortcut: v)),
            ),
          if (kind == HomeKind.watch ||
              kind == HomeKind.read ||
              kind == HomeKind.feed)
            toggle(
              ru ? 'Только из моей библиотеки' : 'My library only',
              o.libraryOnly,
              (v) => _set(o.copyWith(libraryOnly: v)),
            ),
          if (kind == HomeKind.updates)
            toggle(
              ru ? 'Включить отложенные' : 'Include paused titles',
              o.includePaused,
              (v) => _set(o.copyWith(includePaused: v)),
            ),
          if (kind.isStats || kind == HomeKind.history)
            _Choice(
              label: ru ? 'Период' : 'Period',
              value: o.period,
              values: {
                WidgetPeriod.all: ru ? 'Всё время' : 'All time',
                WidgetPeriod.week: ru ? '7 дней' : '7 days',
                WidgetPeriod.month: ru ? '30 дней' : '30 days',
                WidgetPeriod.year: ru ? '365 дней' : '365 days',
              },
              onChanged: (v) => _set(o.copyWith(period: v)),
            ),
          if (kind.isActivity && o.media == WidgetMedia.both ||
              kind.isStats && o.period == WidgetPeriod.all)
            toggle(
              ru ? 'Учитывать профиль AniList' : 'Use AniList profile',
              o.useProfile,
              (v) => _set(o.copyWith(useProfile: v)),
            ),
          if (kind.isActivity)
            Text(
              o.media == WidgetMedia.both && o.useProfile
                  ? (ru
                        ? 'Дни активности из профиля AniList и журнала MiruShin. Совпадающие дни учитываются один раз.'
                        : 'Uses your AniList activity history and local progress. Each day counts once.')
                  : (ru
                        ? 'Учитывается прогресс на этом устройстве. AniList не делит календарь по типам.'
                        : 'Uses progress on this device. AniList does not split activity days by media type.'),
              style: hint,
            ),
          if (kind.isStats && o.period != WidgetPeriod.all)
            Text(
              ru
                  ? 'За период учитывается прогресс на этом устройстве. Время рассчитано по длительности серий.'
                  : 'Period totals use progress on this device. Watch time is estimated from episode lengths.',
              style: hint,
            ),
          if (_open && category != null && !o.private)
            _FavouritePicker(category: category, options: o, onChanged: _set),
          if (manual != null && (!widget.pinned || manual.contains(kind)))
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(context.t('Always update this widget')),
              subtitle: Text(
                context.t(
                  'Keep this widget updated even if macOS does not report it. Turn this off when you remove the widget.',
                ),
              ),
              value: manual.contains(kind),
              onChanged: (value) => ref
                  .read(macWidgetUpdatesProvider.notifier)
                  .setEnabled(kind, value),
            ),
          if (kind != HomeKind.shortcuts)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(context.t('Hide personal data')),
              subtitle: _macOS
                  ? Text(
                      context.t(
                        'Applies to all copies of this widget. macOS may take a moment to update them.',
                      ),
                    )
                  : null,
              value: o.private,
              onChanged: (v) => _set(o.copyWith(private: v)),
            ),
        ],
      ),
    );
  }
}

class _WidgetPalette extends StatelessWidget {
  const _WidgetPalette({required this.value, required this.onSelected});
  final int value;
  final ValueChanged<int> onSelected;
  static const _presets = [
    0x101014,
    0x191933,
    0x392249,
    0x592536,
    0x123d37,
    0x214568,
    0xe0d4ff,
    0xbcefe9,
    0xffd6b3,
    0xf8f7f4,
  ];

  @override
  Widget build(BuildContext context) {
    final current = Color(0xff000000 | value);
    final hex = '#${value.toRadixString(16).padLeft(6, '0').toUpperCase()}';
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final rgb in _presets)
                Semantics(
                  selected: value == rgb,
                  child: IconButton.filled(
                    tooltip:
                        '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}',
                    onPressed: () => onSelected(rgb),
                    style: IconButton.styleFrom(
                      backgroundColor: Color(0xff000000 | rgb),
                      foregroundColor: current.computeLuminance() > .179
                          ? Colors.black
                          : Colors.white,
                      side: BorderSide(color: colors.outlineVariant),
                    ),
                    icon: Icon(
                      value == rgb ? Icons.check_rounded : null,
                      size: 20,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => showCustomColorPicker(
              context,
              initialColor: current,
              onChanged: (color) => onSelected(color.toARGB32() & 0xffffff),
            ),
            icon: Icon(Icons.circle, color: current),
            label: Text('${context.t('Custom color')} · $hex'),
          ),
        ],
      ),
    );
  }
}

class _FavouritePicker extends ConsumerStatefulWidget {
  const _FavouritePicker({
    required this.category,
    required this.options,
    required this.onChanged,
  });
  final AniListFavouriteKind category;
  final WidgetOptions options;
  final ValueChanged<WidgetOptions> onChanged;

  @override
  ConsumerState<_FavouritePicker> createState() => _FavouritePickerState();
}

class _FavouritePickerState extends ConsumerState<_FavouritePicker> {
  int? _page;

  @override
  Widget build(BuildContext context) {
    final ru = _ru(context);
    final viewer = ref.watch(aniListViewerIdProvider);
    if (viewer == null || !ref.watch(aniListSignedInProvider)) {
      return Text(
        ru
            ? 'Подключите AniList в профиле.'
            : 'Connect AniList in your profile.',
      );
    }
    final options = widget.options;
    final page = _page ?? options.favouritePage;
    final provider = widgetFavouritePageProvider((
      viewer: viewer,
      kind: widget.category,
      page: page,
    ));
    final result = ref.watch(provider);
    if (result.isLoading) return const LinearProgressIndicator();
    if (result.hasError) {
      return TextButton.icon(
        icon: const Icon(Icons.refresh_rounded),
        onPressed: () => ref.invalidate(provider),
        label: Text(ru ? 'Повторить загрузку' : 'Retry loading favourites'),
      );
    }
    final data = result.requireValue;
    final entries = {for (final item in data.items) item.id: item.title};
    final value = options.rotate ? 'daily' : options.favourite;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Choice(
          label: ru ? 'Избранное' : 'Favourite',
          value: value,
          values: {
            '': ru ? 'Первое в списке' : 'First favourite',
            'daily': ru ? 'Менять каждый день' : 'Rotate daily',
            if (options.favourite.isNotEmpty &&
                !entries.containsKey(options.favourite))
              options.favourite: page == options.favouritePage
                  ? (ru ? 'Выберите заново' : 'Select again')
                  : (ru
                        ? 'Выбрано на стр. ${options.favouritePage}'
                        : 'Selected on page ${options.favouritePage}'),
            ...entries,
          },
          onChanged: (id) {
            final automatic = id == 'daily' || id.isEmpty;
            if (automatic) setState(() => _page = 1);
            widget.onChanged(
              options.copyWith(
                favourite: automatic ? '' : id,
                rotate: id == 'daily',
                favouritePage: automatic ? 1 : page,
              ),
            );
          },
        ),
        if (page > 1 || data.hasNextPage)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                onPressed: page == 1
                    ? null
                    : () => setState(() => _page = page - 1),
                tooltip: ru ? 'Назад' : 'Previous page',
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Text(ru ? 'Страница $page' : 'Page $page'),
              IconButton(
                onPressed: !data.hasNextPage
                    ? null
                    : () => setState(() => _page = page + 1),
                tooltip: ru ? 'Далее' : 'Next page',
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          )
        else if (entries.isEmpty)
          Text(
            ru
                ? 'Добавьте избранное на AniList.'
                : 'Add a favourite on AniList.',
          ),
        if (options.rotate)
          Text(
            ru
                ? 'Выбор меняется при обновлении MiruShin из первых 25 в списке.'
                : 'Rotates among the first 25 when MiruShin refreshes.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
  }
}

class _Choice<T extends Object> extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.value,
    required this.values,
    required this.onChanged,
  });
  final String label;
  final T value;
  final Map<T, String> values;
  final ValueChanged<T> onChanged;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(label)),
      Expanded(
        flex: 2,
        child: DropdownButton<T>(
          isExpanded: true,
          value: value,
          items: [
            for (final option in values.entries)
              DropdownMenuItem(
                value: option.key,
                child: Text(option.value, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    ],
  );
}

class WidgetDownloadsPage extends StatelessWidget {
  const WidgetDownloadsPage({super.key});
  @override
  Widget build(BuildContext context) => AdaptivePage(
    child: DefaultTabController(
      length: 3,
      child: Column(
        children: [
          PageHeading(context.t('Downloaded'), showBackIfPushed: true),
          TabBar(
            tabs: [
              Tab(text: context.t('Anime type')),
              Tab(text: context.t('Manga')),
              const Tab(text: 'TMDB'),
            ],
          ),
          const Expanded(
            child: TabBarView(
              children: [
                DownloadedTab(catalog: CatalogMode.anilist),
                DownloadedTab(catalog: CatalogMode.anilist, manga: true),
                DownloadedTab(catalog: CatalogMode.tmdb),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
