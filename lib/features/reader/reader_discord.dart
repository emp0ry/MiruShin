import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/deep_links/mirushin_deep_link.dart';
import '../../app/localization/app_localizations.dart';
import '../../core/content/content_safety_policy.dart';
import '../../core/widgets/compact_switch.dart';
import '../../shared/models/media_item.dart';
import '../addons/protocol/addon_media.dart' show streamText;
import '../metadata/application/metadata_providers.dart';
import '../player/application/discord_presence.dart';
import '../player/application/player_settings.dart';
import '../player/data/discord_rpc_service.dart';
import '../settings/application/settings_state.dart';

typedef _Manga = ({
  String title,
  String poster,
  String? url,
  num? chapter,
  int? chapters,
});

typedef ReaderDiscord = ({DiscordPresence service, _Manga? manga});

/// Resolve settings and catalog metadata in the source's Consumer. Page
/// classifications only become available when the chapter finishes loading.
ReaderDiscord? readerDiscord(
  WidgetRef ref, {
  required MediaItem? media,
  required String sourceTitle,
  required num? chapter,
  Iterable<ContentRating> ratings = const [],
  bool matched = true,
}) {
  if (!DiscordRpcService.isSupported) return null;
  final service = ref.watch(discordPresenceProvider);
  final ReaderDiscord hidden = (service: service, manga: null);
  final enabled = ref.watch(
    settingsProvider.select((s) => s.discordRpcEnabled),
  );
  final share = ref.watch(
    playerSettingsProvider.select((s) => s.value?.readerDiscordRpcEnabled),
  );
  if (!enabled ||
      share != true ||
      !ContentSafetyPolicy.allowsPublicPresence(
        media?.externalIds ?? const {},
        sourceRatings: ratings,
      )) {
    return hidden;
  }

  // Never publish source links, page URLs, download paths or chapter labels.
  final item =
      matched &&
          media != null &&
          media.isReading &&
          !media.id.startsWith('addon:')
      ? media
      : null;
  final title = item == null
      ? streamText(sourceTitle)
      : localizedCatalogTitle(ref, item).trim();
  if (title == null || title.isEmpty) return hidden;
  final link = item == null
      ? null
      : mirushinMediaLink(
          internalId: item.id,
          mediaType: MediaType.manga,
          externalIds: item.externalIds,
        );
  final manga = (
    title: title,
    poster: item?.posterUrl ?? '',
    url: link?.shareUri.toString(),
    chapter: chapter,
    chapters: item?.episodeCount,
  );
  return (service: service, manga: manga);
}

extension ReaderDiscordPages on ReaderDiscord {
  ReaderDiscord withPageRatings(Iterable<ContentRating> ratings) =>
      ContentSafetyPolicy.allowsPublicPresence(const {}, sourceRatings: ratings)
      ? this
      : (service: service, manga: null);
}

class ReaderDiscordSession {
  ReaderDiscord? _current;
  int? _page;
  DateTime? _startedAt;
  Timer? _refresh;

  void update(ReaderDiscord? next, int? page, int pages) {
    if (next?.manga == null) page = null;
    if (next == _current && page == _page) return;
    if (_current?.service != next?.service) {
      _current?.service.closeReader(this);
    }
    _current = next;
    _page = page;
    _refresh?.cancel();
    final manga = next?.manga;
    if (next == null || manga == null || page == null) {
      _startedAt = null;
      next?.service.reading(this, null);
      return;
    }
    final activity = DiscordRpcPresence(
      title: manga.title,
      mediaType: MediaType.manga,
      posterUrl: manga.poster,
      mediaUrl: manga.url,
      position: Duration.zero,
      duration: Duration.zero,
      reading: (
        chapter: manga.chapter,
        chapters: manga.chapters,
        page: page + 1,
        pages: pages,
        startedAt: _startedAt ??= DateTime.now(),
      ),
    );
    next.service.reading(this, activity);
    // A reader can stay on a single page through a Discord reconnect.
    _refresh = Timer.periodic(const Duration(minutes: 1), (_) {
      next.service.reading(this, activity);
    });
  }

  void dispose() {
    _refresh?.cancel();
    _current?.service.closeReader(this);
  }
}

class ReaderDiscordSwitch extends ConsumerWidget {
  const ReaderDiscordSwitch({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(
      settingsProvider.select((s) => s.discordRpcEnabled),
    );
    final settings = ref.watch(playerSettingsProvider).asData?.value;
    return CompactSwitchTile(
      secondary: const Icon(Icons.hub_rounded),
      title: Text(context.t('Discord RPC')),
      subtitle: Text(
        context.t('Show the manga, chapter and page in your Discord status.'),
      ),
      value: enabled && settings?.readerDiscordRpcEnabled == true,
      onChanged: enabled && settings != null
          ? ref.read(playerSettingsProvider.notifier).setReaderDiscordRpcEnabled
          : null,
    );
  }
}
