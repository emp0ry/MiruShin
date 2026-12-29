import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/app_routes.dart';
import '../../app/localization/app_localizations.dart';
import '../../core/widgets/adaptive_page.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/page_heading.dart';
import '../../core/widgets/poster_image.dart';
import '../catalog/application/catalog_mode.dart';
import '../downloads/presentation/downloaded_tab.dart';
import 'widget_bridge.dart';
import 'widget_kind.dart';
import 'widget_sources.dart';

bool _ru(BuildContext context) =>
    Localizations.localeOf(context).languageCode == 'ru';

class HomeWidgetSettingsTile extends StatelessWidget {
  const HomeWidgetSettingsTile({super.key});
  @override
  Widget build(BuildContext context) {
    final ru = _ru(context);
    return GlassCard(
      padding: EdgeInsets.zero,
      child: ListTile(
        leading: const Icon(Icons.widgets_rounded),
        title: Text(ru ? 'Виджеты' : 'Home screen widgets'),
        subtitle: Text(
          ru
              ? 'Темы, статистика и приватность'
              : 'Themes, statistics and privacy',
        ),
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
            ru ? 'Виджеты' : 'Home screen widgets',
            showBackIfPushed: true,
            action: IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: ru ? 'Обновить' : 'Refresh',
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
                    Icon(
                      ios ? Icons.phone_iphone : Icons.phone_android,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        ru
                            ? 'На главном экране · ${pinned.length}'
                            : 'On your home screen · ${pinned.length}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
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
                if (active.hasError ||
                    options.hasError ||
                    ref.watch(widgetWriteFailedProvider)) ...[
                  const SizedBox(height: 10),
                  Text(
                    ios
                        ? (ru
                              ? 'Нет доступа к виджетам. Проверьте подпись расширения и общую App Group.'
                              : 'Widgets unavailable. Check extension signing and the shared App Group.')
                        : (ru
                              ? 'Не удалось обновить виджеты. Повторите попытку.'
                              : 'Couldn’t update widgets. Please retry.'),
                    style: TextStyle(color: colors.error),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (options.isLoading) const LinearProgressIndicator(),
          if (options.asData case final prefs?)
            for (final kind in HomeKind.values) ...[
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
      HomeKind.activity => Icons.calendar_month_rounded,
      HomeKind.history => Icons.history_rounded,
      HomeKind.streak => Icons.local_fire_department_rounded,
      HomeKind.weekly => Icons.insights_rounded,
      HomeKind.character => Icons.favorite_rounded,
      HomeKind.feed => Icons.people_rounded,
      HomeKind.countdown => Icons.hourglass_bottom_rounded,
    };
    final favourites = _open && kind == HomeKind.character && !o.private
        ? ref.watch(widgetCharactersProvider)
        : null;
    final characters = <String, String>{
      if (favourites != null)
        for (final media in favourites) media.id: media.title,
    };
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
            ? Text(ru ? 'Данные скрыты' : 'Private')
            : widget.pinned
            ? Text(
                ru ? 'На экране' : 'Added',
                style: TextStyle(color: colors.primary),
              )
            : null,
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          _Choice(
            label: ru ? 'Тема' : 'Theme',
            value: o.theme,
            values: {
              WidgetTheme.auto: ru ? 'Системная' : 'System',
              WidgetTheme.light: ru ? 'Светлая' : 'Light',
              WidgetTheme.dark: ru ? 'Тёмная' : 'Dark',
            },
            onChanged: (v) => _set(o.copyWith(theme: v)),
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
          if (kind == HomeKind.stats) ...[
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
            Text(
              ru
                  ? 'Время рассчитано по длительности серий. За выбранный период учитывается прогресс, отмеченный на этом устройстве.'
                  : 'Time is estimated from episode lengths. Period totals use progress recorded on this device.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (kind == HomeKind.character && !o.private)
            if (characters.isNotEmpty)
              _Choice(
                label: ru ? 'Персонаж' : 'Character',
                value: characters.containsKey(o.character) ? o.character : '',
                values: {
                  '': ru ? 'Первый в избранном' : 'First favourite',
                  ...characters,
                },
                onChanged: (v) => _set(o.copyWith(character: v)),
              )
            else
              Text(
                ru
                    ? 'Добавьте персонажа в избранное AniList.'
                    : 'Add a favourite character on AniList.',
              ),
          if (kind != HomeKind.shortcuts)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(ru ? 'Скрывать данные' : 'Hide personal data'),
              value: o.private,
              onChanged: (v) => _set(o.copyWith(private: v)),
            ),
        ],
      ),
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

class WidgetHistoryPage extends ConsumerWidget {
  const WidgetHistoryPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ru = _ru(context);
    final options =
        ref.watch(widgetPrefsProvider).asData?.value[HomeKind.history] ??
        const WidgetOptions();
    final snapshot = ref.watch(
      homeSnapshotProvider((mask: 1 << HomeKind.history.index, russian: ru)),
    );
    final rows = snapshot.history(options);
    return AdaptivePage(
      child: ListView.builder(
        itemCount: rows.isEmpty ? 2 : rows.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return PageHeading(
              HomeKind.history.label(ru),
              showBackIfPushed: true,
            );
          }
          if (rows.isEmpty) {
            return Padding(
              padding: const EdgeInsets.all(24),
              child: Text(ru ? 'Пока пусто' : 'Nothing here yet'),
            );
          }
          final row = rows[index - 1];
          final id = Uri.parse(row['link'] as String).pathSegments.last;
          final url = snapshot.artwork[row['image']];
          return ListTile(
            leading: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 40,
                height: 54,
                child: url == null
                    ? const Icon(Icons.history)
                    : PosterImage(imageUrl: url),
              ),
            ),
            title: Text(
              row['title'] as String,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text("${row['subtitle']}  ·  ${row['detail']}"),
            onTap: () => context.push(AppRoutes.mediaDetailsPath(id)),
          );
        },
      ),
    );
  }
}
