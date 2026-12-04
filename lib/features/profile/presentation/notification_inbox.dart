import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/page_heading.dart';
import '../../../core/widgets/poster_image.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/data/anilist_api_client.dart';

final _count = FutureProvider.autoDispose<int>(
  (ref) => ref.watch(anilistApiClientProvider).unreadNotifications(),
);

class InboxButton extends ConsumerWidget {
  const InboxButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(_count).asData?.value ?? 0;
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
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final result = await widget.client.notifications(_nextPage);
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
    ref.invalidate(_count);
    unawaited(_loadNextPage());
  }

  Future<void> _markAllRead() async {
    setState(() => _markingRead = true);
    try {
      await widget.client.notifications(1, markRead: true);
      if (mounted) ref.invalidate(_count);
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

  Widget _buildFeed(BuildContext context) {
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
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
      itemBuilder: (context, i) {
        if (i < _items.length) return _NotificationTile(item: _items[i]);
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
    final unread = ref.watch(_count).asData?.value ?? 0;
    return AdaptivePage(
      maxWidth: 840,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: BackButton(
              onPressed: () => goBackOrGo(context, AppRoutes.profile),
            ),
          ),
          PageHeading(
            context.t('Notifications'),
            action: IconButton(
              tooltip: context.t('Refresh'),
              icon: const Icon(Icons.refresh),
              onPressed: _refresh,
            ),
          ),
          if (unread > 0) ...[
            OutlinedButton.icon(
              icon: const Icon(Icons.done_all),
              label: Text(context.t('Mark all as read')),
              onPressed: _markingRead ? null : _markAllRead,
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          Expanded(child: _buildFeed(context)),
        ],
      ),
    );
  }
}

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({required this.item});

  final Map<String, dynamic> item;

  void _open(BuildContext context, Map? media, Map? user, Map? thread) {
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

  @override
  Widget build(BuildContext context) {
    final media = item['media'] as Map?;
    final user = item['user'] as Map?;
    final thread = item['thread'] as Map?;
    final type = item['type'];
    final heading = switch (type) {
      'AIRING' => context.tf('Episode {n} aired', {'n': item['episode']}),
      'RELATED_MEDIA_ADDITION' => context.t('Related title added'),
      'MEDIA_DATA_CHANGE' => context.t('Title updated'),
      'MEDIA_MERGE' => context.t('Titles merged'),
      'MEDIA_DELETION' => context.t('Title removed'),
      _ => [
        user?['name'],
        item['context'] ?? type?.toString().toLowerCase().replaceAll('_', ' '),
      ].whereType<String>().join(' ').trim(),
    };
    final details = [
      (media?['title'] as Map?)?['userPreferred'],
      item['deletedMediaTitle'],
      ...(item['deletedMediaTitles'] as List? ?? []),
      item['reason'],
      item['submittedTitle'],
      thread?['title'],
    ].whereType<String>().where((s) => s.isNotEmpty).toSet().join(' · ');
    final timestamp = item['createdAt'] as int?;
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainer,
      borderRadius: AppRadius.all(AppRadius.md),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _open(context, media, user, thread),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            children: [
              _NotificationArtwork(
                poster: media?['coverImage'] as Map?,
                avatar: user?['avatar'] as Map?,
                hasMedia: media != null,
                hasUser: user != null,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(heading, style: theme.textTheme.titleSmall),
                    if (details.isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.xs),
                      Text(details, style: theme.textTheme.bodyMedium),
                    ],
                    if (timestamp != null) ...[
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        MaterialLocalizations.of(context).formatMediumDate(
                          DateTime.fromMillisecondsSinceEpoch(timestamp * 1000),
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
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
