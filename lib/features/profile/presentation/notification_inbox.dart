import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/app_text.dart';
import '../../../core/widgets/page_back_button.dart';
import '../../../core/widgets/poster_image.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/data/anilist_api_client.dart';

final _count = FutureProvider.autoDispose<int>(
  (ref) => ref.watch(anilistApiClientProvider).unreadNotifications(),
);

final _viewerId = Provider<int?>(
  (ref) => ref.watch(settingsProvider.select((state) => state.anilistViewerId)),
);

final _readIds =
    AsyncNotifierProvider.autoDispose<_ReadNotifications, Set<int>>(
      _ReadNotifications.new,
    );

class _ReadNotifications extends AsyncNotifier<Set<int>> {
  String _key(int accountId) => 'anilist.notificationReadIds.$accountId';

  @override
  Future<Set<int>> build() async {
    final accountId = ref.watch(_viewerId);
    if (accountId == null) return const {};
    final preferences = await SharedPreferences.getInstance();
    return {
      for (final value
          in preferences.getStringList(_key(accountId)) ?? <String>[])
        ?int.tryParse(value),
    };
  }

  Future<void> mark(Iterable<int> ids) async {
    final accountId = ref.read(_viewerId);
    if (accountId == null) return;
    try {
      final loaded = await future;
      if (!ref.mounted || ref.read(_viewerId) != accountId) return;
      final current = state.asData?.value ?? loaded;
      final next = {...current, ...ids};
      if (next.length == current.length) return;
      state = AsyncData(next);
      final preferences = await SharedPreferences.getInstance();
      await preferences.setStringList(
        _key(accountId),
        next.map((id) => '$id').toList(),
      );
    } on Object catch (error) {
      debugPrint('Could not save local notification read state: $error');
    }
  }
}

typedef _InboxBatch = ({List<Map<String, dynamic>> items, bool more});

final _pageCache = Provider.autoDispose<_InboxPageCache>(
  (ref) => _InboxPageCache(ref.watch(anilistApiClientProvider)),
);

class _InboxPageCache {
  _InboxPageCache(this.client);
  final AniListApiClient client;
  final _pages = <int, Future<_InboxBatch>>{};

  Future<_InboxBatch> load(int page) => _pages[page] ?? _request(page);

  Future<_InboxBatch> _request(int page) {
    late final Future<_InboxBatch> request;
    request = Future.sync(() => client.notifications(page)).onError<Object>((
      error,
      stack,
    ) {
      if (identical(_pages[page], request)) _pages.remove(page);
      Error.throwWithStackTrace(error, stack);
    });
    return _pages[page] = request;
  }

  void clear() => _pages.clear();
}

// AniList exposes the unread count and the ordered feed, but no read state
// per notification. Locate local reads in the current unread prefix.
final _unreadWindow = FutureProvider.autoDispose<Set<int>>((ref) async {
  final cache = ref.watch(_pageCache);
  final hasLocalReads = ref.watch(
    _readIds.select((value) => value.asData?.value.isNotEmpty ?? false),
  );
  if (!hasLocalReads) return const {};
  var remaining = await ref.watch(_count.future);
  final ids = <int>{};
  var page = 1;
  while (remaining > 0 && ref.mounted) {
    final batch = await cache.load(page++);
    for (final item in batch.items.take(remaining)) {
      if (item['id'] case final int id) ids.add(id);
    }
    remaining -= batch.items.length;
    if (batch.items.isEmpty || !batch.more) break;
  }
  return ids;
});

class InboxButton extends ConsumerWidget {
  const InboxButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final serverCount = ref.watch(_count).asData?.value ?? 0;
    final read = ref.watch(_readIds).asData?.value ?? const <int>{};
    final window = ref.watch(_unreadWindow).asData?.value ?? const <int>{};
    final count = (serverCount - window.intersection(read).length).clamp(
      0,
      serverCount,
    );
    return IconButton(
      tooltip: context.t('Notifications'),
      icon: Badge.count(
        count: count,
        maxCount: 99,
        largeSize: 15,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        textStyle: Theme.of(
          context,
        ).textTheme.labelSmall?.copyWith(fontSize: 10, letterSpacing: 0),
        isLabelVisible: count > 0,
        child: const Icon(Icons.notifications_outlined, size: 21),
      ),
      onPressed: () => context.push(AppRoutes.notifications),
    );
  }
}

class NotificationInbox extends ConsumerWidget {
  const NotificationInbox({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(settingsProvider.select((s) => s.hasAniListSession))) {
      return AdaptivePage(
        child: Center(child: Text(context.t('AniList not connected'))),
      );
    }

    final client = ref.watch(anilistApiClientProvider);
    return _InboxFeed(key: ObjectKey(client), client: client);
  }
}

class _InboxFeed extends ConsumerStatefulWidget {
  const _InboxFeed({required this.client, super.key});

  final AniListApiClient client;

  @override
  ConsumerState<_InboxFeed> createState() => _InboxFeedState();
}

class _InboxFeedState extends ConsumerState<_InboxFeed> {
  static const double _prefetchThreshold = 280;

  final _scroll = ScrollController(keepScrollOffset: false);
  final _items = <Map<String, dynamic>>[];
  final _ids = <int>{};
  int _nextPage = 1;
  int _generation = 0;
  bool _hasMore = true;
  bool _loading = false;
  bool _loadFailed = false;
  bool _markingRead = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_loadWhenNearEnd);
    ref.read(_pageCache).clear();
    unawaited(_loadNextPage());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _loadWhenNearEnd() {
    if (!mounted || _loading || _loadFailed || !_hasMore) return;
    if (_items.isNotEmpty &&
        (!_scroll.hasClients ||
            !_scroll.position.hasContentDimensions ||
            _scroll.position.extentAfter >= _prefetchThreshold)) {
      return;
    }
    unawaited(_loadNextPage());
  }

  Future<void> _loadNextPage() async {
    if (_loading || !_hasMore) return;
    final int generation = _generation;
    final nextPage = _nextPage;
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final result = await ref.read(_pageCache).load(nextPage);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items.addAll(
          result.items.where((item) {
            final id = item['id'];
            return id is! int || _ids.add(id);
          }),
        );
        _nextPage++;
        _hasMore = result.more;
        _loading = false;
      });
      if (nextPage == 1) ref.invalidate(_unreadWindow);
      // A short or overlapping batch can leave the viewport underfilled.
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadWhenNearEnd());
    } on Object {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  void _refresh() {
    setState(() {
      _generation++;
      _nextPage = 1;
      _hasMore = true;
      _loading = false;
      _items.clear();
      _ids.clear();
    });
    ref.read(_pageCache).clear();
    ref.invalidate(_count);
    ref.invalidate(_unreadWindow);
    unawaited(_loadNextPage());
  }

  Future<void> _markAllRead() async {
    if (_markingRead) return;
    setState(() => _markingRead = true);
    try {
      await widget.client.notifications(1, markRead: true);
      if (mounted) {
        final count = ref.read(_count).asData?.value ?? 0;
        unawaited(
          ref.read(_readIds.notifier).mark([
            for (final item in _items.take(count))
              if (item['id'] case final int id) id,
          ]),
        );
        ref.invalidate(_count);
      }
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.t('Could not update notifications'))),
        );
      }
    } finally {
      if (mounted) setState(() => _markingRead = false);
    }
  }

  Widget _retryButton(BuildContext context) =>
      OutlinedButton(onPressed: _loadNextPage, child: Text(context.t('Retry')));

  Widget _buildFeed(
    BuildContext context,
    int unread,
    Set<int> readIds,
    bool canMarkIndividually,
  ) {
    if (_items.isEmpty) {
      return Center(
        child: _loadFailed
            ? _retryButton(context)
            : _hasMore
            ? const CircularProgressIndicator()
            : Text(context.t('No notifications')),
      );
    }
    return ListView.separated(
      controller: _scroll,
      padding: const EdgeInsets.only(bottom: AppSpacing.lg),
      itemCount: _items.length + (_loading || _loadFailed ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.xs),
      itemBuilder: (context, i) {
        if (i < _items.length) {
          final notice = _InboxNotice(_items[i]);
          final id = notice.id;
          return _NotificationTile(
            notice: notice,
            unread: id != null && i < unread && !readIds.contains(id),
            markRead: id == null || !canMarkIndividually
                ? null
                : () => unawaited(ref.read(_readIds.notifier).mark([id])),
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
          child: Center(
            child: _loadFailed
                ? _retryButton(context)
                : const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(_pageCache);
    final unread = ref.watch(_count).asData?.value ?? 0;
    final readIds = ref.watch(_readIds).asData?.value ?? const <int>{};
    final canMarkIndividually = ref.watch(_viewerId) != null;
    return AdaptivePage(
      maxWidth: 840,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              PageBackButton(
                onPressed: () => goBackOrGo(context, AppRoutes.profile),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    context.t('Notifications'),
                    style: Theme.of(context).textTheme.headlineLarge,
                  ),
                ),
              ),
              IconButton(
                tooltip: context.t('Refresh'),
                icon: const Icon(Icons.refresh_rounded),
                onPressed: _markingRead ? null : _refresh,
              ),
            ],
          ),
          if (unread > 0 || _markingRead)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: AppSpacing.xs),
              child: TextButton.icon(
                icon: const Icon(Icons.done_all_rounded, size: 20),
                label: Text(context.t('Mark all as read')),
                onPressed: _markingRead ? null : _markAllRead,
              ),
            ),
          const SizedBox(height: AppSpacing.sm),
          Expanded(
            child: _buildFeed(context, unread, readIds, canMarkIndividually),
          ),
        ],
      ),
    );
  }
}

class _InboxNotice {
  const _InboxNotice(this.item);
  final Map<String, dynamic> item;

  int? get id => item['id'] is int ? item['id'] as int : null;
  Map? get media => item['media'] as Map?;
  Map? get user => item['user'] as Map?;
  Map? get thread => item['thread'] as Map?;
  bool get isMedia => media != null;
  bool get isCommunity => item['activityId'] is int || thread?['id'] is int;

  String? get subject => [
    (media?['title'] as Map?)?['userPreferred'],
    item['deletedMediaTitle'],
    item['submittedTitle'],
    thread?['title'],
  ].whereType<String>().where((value) => value.trim().isNotEmpty).firstOrNull;

  String event(BuildContext context) => switch (item['type']) {
    'AIRING' => context.tf('Episode {n} aired', {'n': item['episode']}),
    'RELATED_MEDIA_ADDITION' => context.t('Related title added'),
    'MEDIA_DATA_CHANGE' => context.t('Title updated'),
    'MEDIA_MERGE' => context.t('Titles merged'),
    'MEDIA_DELETION' => context.t('Title removed'),
    final type => [
      user?['name'],
      item['context'] ?? type?.toString().toLowerCase().replaceAll('_', ' '),
    ].whereType<String>().join(' ').trim(),
  };

  String? date(BuildContext context) => switch (item['createdAt']) {
    final int timestamp => MaterialLocalizations.of(
      context,
    ).formatMediumDate(DateTime.fromMillisecondsSinceEpoch(timestamp * 1000)),
    _ => null,
  };

  List<String> details(BuildContext context) =>
      {
            if (item['type']
                case 'MEDIA_DATA_CHANGE' ||
                    'MEDIA_MERGE' ||
                    'MEDIA_DELETION' ||
                    'RELATED_MEDIA_ADDITION')
              if (item['context'] case final String text) text,
            if (item['reason'] case final String reason) reason,
            ...((item['deletedMediaTitles'] as List?) ?? [])
                .whereType<String>(),
          }
          .where(
            (value) =>
                value.trim().isNotEmpty &&
                value != event(context) &&
                value != subject,
          )
          .toList();

  String get action => switch (item['type']) {
    'MEDIA_DELETION' => 'Library',
    _ when isMedia => 'Open title',
    _ when isCommunity => 'Open on AniList',
    _ => 'Profile',
  };

  void openDestination(BuildContext context) {
    if (media?['id'] case final int id) {
      context.push(
        AppRoutes.mediaDetailsPath(
          media?['type'] == 'MANGA' ? 'anilist:manga:$id' : 'anilist:$id',
        ),
      );
    } else if (item['activityId'] case final int id) {
      unawaited(launchUrl(Uri.https('anilist.co', '/activity/$id')));
    } else if (thread?['id'] case final int id) {
      unawaited(launchUrl(Uri.https('anilist.co', '/forum/thread/$id')));
    } else if (user?['id'] case final int id) {
      context.push(AppRoutes.profileUserPath(id));
    } else {
      context.go(
        item['type'] == 'MEDIA_DELETION'
            ? AppRoutes.library
            : AppRoutes.profile,
      );
    }
  }

  Widget artwork() => _NotificationArtwork(
    poster: media?['coverImage'] as Map?,
    avatar: user?['avatar'] as Map?,
    hasMedia: isMedia,
    hasUser: user != null,
  );
}

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({
    required this.notice,
    required this.unread,
    required this.markRead,
  });

  final _InboxNotice notice;
  final bool unread;
  final VoidCallback? markRead;

  Future<void> _open(BuildContext context) async {
    markRead?.call();
    final wide = MediaQuery.sizeOf(context).width >= 640;
    final action = wide
        ? showDialog<bool>(
            context: context,
            builder: (context) => Dialog(
              constraints: const BoxConstraints(maxWidth: 500),
              child: _NotificationMessage(notice: notice),
            ),
          )
        : showModalBottomSheet<bool>(
            context: context,
            isScrollControlled: true,
            useRootNavigator: true,
            useSafeArea: true,
            showDragHandle: true,
            builder: (context) => _NotificationMessage(notice: notice),
          );
    if (await action == true && context.mounted) {
      notice.openDestination(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final title = notice.subject;
    final date = notice.date(context);
    final description = [
      if (title != null) notice.event(context),
      ?date,
    ].join(' · ');
    return Material(
      color: unread ? colors.surfaceContainerHigh : colors.surfaceContainerLow,
      borderRadius: AppRadius.all(AppRadius.md),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () => _open(context),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.sm),
                child: Row(
                  children: [
                    notice.artwork(),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AppText(
                            title ?? notice.event(context),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: unread
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                          if (description.isNotEmpty) ...[
                            const SizedBox(height: AppSpacing.xs),
                            Text(description, style: theme.textTheme.bodySmall),
                          ],
                        ],
                      ),
                    ),
                    if (!unread || markRead == null)
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: colors.onSurfaceVariant,
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (unread && markRead != null)
            IconButton(
              tooltip: context.t('Mark as read'),
              color: colors.primary,
              onPressed: markRead,
              icon: const Icon(Icons.done_rounded, size: 19),
            ),
        ],
      ),
    );
  }
}

class _NotificationMessage extends StatelessWidget {
  const _NotificationMessage({required this.notice});
  final _InboxNotice notice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = notice.subject;
    final event = notice.event(context);
    final date = notice.date(context);
    final details = notice.details(context);
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.all(AppSpacing.lg),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                notice.artwork(),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: AppText(
                          title ?? event,
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                      if (date != null) ...[
                        const SizedBox(height: AppSpacing.xs),
                        Text(date, style: theme.textTheme.bodySmall),
                      ],
                    ],
                  ),
                ),
                IconButton(
                  tooltip: context.t('Close'),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            if (title != null) ...[
              const SizedBox(height: AppSpacing.lg),
              Text(event, style: theme.textTheme.titleSmall),
            ],
            for (final detail in details) ...[
              const SizedBox(height: AppSpacing.sm),
              SelectableText(detail, style: theme.textTheme.bodyMedium),
            ],
            const SizedBox(height: AppSpacing.lg),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(context.t(notice.action)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NotificationArtwork extends StatelessWidget {
  const _NotificationArtwork({
    required this.poster,
    required this.avatar,
    required this.hasMedia,
    required this.hasUser,
  });

  final Map? poster;
  final Map? avatar;
  final bool hasMedia;
  final bool hasUser;

  @override
  Widget build(BuildContext context) {
    final photo = hasMedia ? poster : avatar;
    final imageUrl =
        [
              if (hasMedia) ...[
                photo?['extraLarge'],
                photo?['large'],
                photo?['medium'],
              ] else ...[
                photo?['medium'],
                photo?['large'],
              ],
            ]
            .whereType<String>()
            .map((url) => url.trim())
            .firstWhere((url) => url.isNotEmpty, orElse: () => '');
    final scheme = Theme.of(context).colorScheme;
    final Widget placeholder = ColoredBox(
      color: scheme.surfaceContainerHigh,
      child: Center(
        child: Icon(
          hasMedia
              ? Icons.movie_outlined
              : hasUser
              ? Icons.person_outline_rounded
              : Icons.notifications_none_rounded,
          size: 21,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    return ClipRRect(
      borderRadius: AppRadius.all(hasUser && !hasMedia ? 22 : AppRadius.sm),
      child: SizedBox(
        width: 44,
        height: hasMedia ? 64 : 44,
        child: imageUrl.isEmpty
            ? placeholder
            : PosterImage(
                imageUrl: imageUrl,
                placeholder: (_, _) => placeholder,
                errorWidget: (_, _, _) => placeholder,
              ),
      ),
    );
  }
}
