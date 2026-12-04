import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/icons/mingcute_icons.dart';
import '../../../shared/models/media_item.dart';
import '../../settings/application/settings_state.dart';
import '../application/anilist_favorite_provider.dart';
import '../domain/tracking_sync_models.dart';

class AniListFavoriteButton extends ConsumerStatefulWidget {
  const AniListFavoriteButton({
    required this.item,
    this.onImage = false,
    super.key,
  });

  final MediaItem item;
  final bool onImage;

  @override
  ConsumerState<AniListFavoriteButton> createState() =>
      _AniListFavoriteButtonState();
}

class _AniListFavoriteButtonState extends ConsumerState<AniListFavoriteButton> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final MediaIdentity identity = MediaIdentity.fromExternalIds(
      widget.item.externalIds,
      mediaId: widget.item.id,
    );
    final int? mediaId = aniListMediaIdOf(widget.item);
    final String token = ref.watch(
      settingsProvider.select(
        (SettingsState settings) => settings.anilistAccessToken.trim(),
      ),
    );
    if (identity.anilistId == null &&
        identity.malId == null &&
        identity.shikimoriId == null) {
      return const SizedBox.shrink();
    }

    final bool itemFavourite = aniListItemIsFavourite(widget.item);
    final bool? localFavourite = ref.watch(
      anilistFavoriteProvider.select(
        (values) => localFavoriteFor(values, identity),
      ),
    );
    final bool? serverFavourite =
        mediaId == null ||
            token.isEmpty ||
            localFavourite != null ||
            widget.item.externalIds.containsKey('anilist_is_favourite')
        ? null
        : ref
              .watch(anilistMediaFavoriteStatusProvider(mediaId))
              .maybeWhen(data: (bool? value) => value, orElse: () => null);
    final bool baseFavourite = serverFavourite ?? itemFavourite;
    final bool favourite = localFavourite ?? baseFavourite;
    final Color iconColor = favourite
        ? Colors.redAccent.shade100
        : widget.onImage
        ? Colors.white
        : Theme.of(context).colorScheme.onSurface;

    return IconButton(
      key: ValueKey<String>('tracker-favorite-${identity.localId}'),
      tooltip: context.t(favourite ? 'Remove favorite' : 'Add favorite'),
      onPressed: _busy
          ? null
          : () async {
              setState(() => _busy = true);
              try {
                await ref
                    .read(anilistFavoriteProvider.notifier)
                    .toggle(item: widget.item, current: favourite);
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        context.t('AniList favorite update failed'),
                      ),
                    ),
                  );
                }
              } finally {
                if (mounted) setState(() => _busy = false);
              }
            },
      // The local desired state is applied before network delivery. Keep that
      // heart visible while the durable journal syncs instead of hiding the
      // successful optimistic change behind a long network spinner.
      icon: Icon(
        favourite ? MingCuteIcons.heartFill : MingCuteIcons.heart,
        color: iconColor,
      ),
    );
  }
}
