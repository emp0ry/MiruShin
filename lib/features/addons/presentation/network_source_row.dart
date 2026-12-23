import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../shared/models/media_item.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../settings/application/content_safety_preferences.dart';
import '../application/addon_capabilities.dart';
import '../application/addon_shortcut.dart';
import '../application/library_addon_identity.dart';
import '../application/universal_addons.dart';
import '../data/addon_transport.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import '../protocol/media_identity.dart';
import 'addon_artwork.dart';
import 'source_selection_widgets.dart';

typedef NetworkTitle = ({NetworkAddon addon, AddonMedia media, bool extended});

extension NetworkTitleInstallation on NetworkTitle {
  bool availableFrom(NetworkAddon current) =>
      current.enabled &&
      current.key == addon.key &&
      current.url == addon.url &&
      current.allowLocal == addon.allowLocal &&
      (current.canStream(media.type) ||
          (extended && current.canRead(media.type)));
}

typedef _Catalog = ({AddonCatalog catalog, bool extended});
List<_Catalog> _searchable(NetworkAddon addon, MediaItem item) {
  final reading = isReadingMedia(item);
  final types = LibraryAddonIdentity(item, const {}).streamTypes;
  return [
    if (!reading)
      for (final c in addon.manifest.catalogs) (catalog: c, extended: false),
    for (final c in addon.capabilities?.catalogs ?? const <AddonCatalog>[])
      (catalog: c, extended: true),
  ].where((entry) {
    final c = entry.catalog;
    return (reading
            ? addon.canRead(c.type)
            : types.contains(c.type) && addon.canStream(c.type)) &&
        c.extras.containsKey('search') &&
        !c.extras.entries.any((e) => e.key != 'search' && e.value.required);
  }).toList();
}

// Discovery runs alongside Legacy JS. Leave capacity for explicit user actions.
class _DiscoverySlots {
  final _lanes = List.generate(
    kIsWeb && defaultTargetPlatform == TargetPlatform.iOS ? 2 : 4,
    (_) => Future<void>.value(),
  );
  int _next = 0;
  Future<T> run<T>(AddonCancellation cancel, Future<T> Function() load) {
    final index = _next++ % _lanes.length;
    final result = _lanes[index].then((_) {
      cancel.check();
      return load().timeout(
        const Duration(seconds: 8),
        onTimeout: () {
          cancel.cancel();
          throw TimeoutException('Catalog unavailable');
        },
      );
    });
    _lanes[index] = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

final _slots = Provider((_) => _DiscoverySlots());
typedef NetworkTitleRequest = ({
  NetworkAddon addon,
  MediaItem item,
  String? query,
});

/// What [NetworkTitleRequest.addon] finds for a title.
final networkTitlesProvider = FutureProvider.autoDispose
    .family<List<NetworkTitle>, NetworkTitleRequest>((ref, req) async {
      // Some embedded hosts initialize preferences asynchronously. Do not
      // send two searches, or send one before the persisted choice is known.
      if (ref.watch(
        contentSafetyPreferencesProvider.select((s) => s.isLoading),
      )) {
        return const [];
      }
      final content = ref.watch(metadataContentPolicyProvider);
      final policy = AddonContentPolicy.fromPolicy(content);
      final addon = req.addon;
      final item = req.item;
      if (!addon.enabled ||
          !content.allowsInstalledAddonSources(item) ||
          content.requiresSelectedSource(item) ||
          !policy.allowsTransport([addon.rating])) {
        return const [];
      }
      final catalogs = _searchable(addon, item);
      if (catalogs.isEmpty) return const [];
      final cancel = AddonCancellation();
      ref.onDispose(cancel.cancel);
      final slots = ref.read(_slots);
      final library = AddonLibrary(
        ref.watch(addonProtocolProvider),
        addon,
        cancel,
        policy: policy,
      );
      final established = MediaIdentity(
        establishedAddonIds(item),
        scope: 'library',
        id: item.id,
      );
      bool verified(AddonMedia m) =>
          isReadingMedia(item) &&
          addon.canRead(m.type) &&
          established.matches(
            MediaIdentity(m.externalIds, scope: addon.key, id: m.id),
          );
      final aliases =
          <String>{
                if (req.query != null)
                  req.query!
                else ...[
                  item.title,
                  item.originalTitle,
                  ...item.aliases,
                ],
              }
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty && s.length <= 200)
              .take(3);
      final choices = <(String, String, bool), NetworkTitle>{};
      var responded = false;
      for (final query in aliases) {
        for (final c in catalogs.take(3)) {
          cancel.check();
          try {
            final page = await slots.run(
              cancel,
              () => library.catalog(
                c.catalog,
                extended: c.extended,
                matchesLibraryTitle: verified,
                extras: {'search': query},
              ),
            );
            responded = true;
            for (final m in page) {
              if (!isReadingMedia(item) &&
                  !c.extended &&
                  !addon.manifest.supports('meta', m.type, m.id) &&
                  m.videos.isEmpty &&
                  m.type != 'movie') {
                continue;
              }
              choices[(m.type, m.id, c.extended)] = (
                addon: addon,
                media: m,
                extended: c.extended,
              );
              if (choices.length >= 20) break;
            }
          } on AddonException {
            cancel.check();
          }
          if (choices.length >= 20) break;
        }
        if (choices.isNotEmpty) break;
      }
      if (!responded && aliases.isNotEmpty) {
        throw const AddonException('Could not load sources.');
      }
      return choices.values.toList();
    });

/// Reuse the same in-flight queries as the rows. Only verified matches are
/// eligible for the automatic shortcut, even when a manual link was saved.
List<NetworkTitle> verifiedReadingSources(
  WidgetRef ref,
  MediaItem item,
  List<NetworkAddon> sources,
) {
  final ids = MediaIdentity(
    establishedAddonIds(item),
    scope: 'library',
    id: item.id,
  );
  return [
    for (final addon in sources)
      for (final t
          in ref
                  .watch(
                    networkTitlesProvider((
                      addon: addon,
                      item: item,
                      query: null,
                    )),
                  )
                  .value ??
              const <NetworkTitle>[])
        if (t.extended &&
            addon.canRead(t.media.type) &&
            ids.matches(
              MediaIdentity(
                t.media.externalIds,
                scope: addon.key,
                id: t.media.id,
              ),
            ))
          t,
  ];
}

class NetworkSourceRow extends ConsumerStatefulWidget {
  const NetworkSourceRow({
    super.key,
    required this.item,
    required this.addon,
    required this.onPick,
    this.selected = false,
    this.selectedId,
    this.onBrowse,
  });
  final MediaItem item;
  final NetworkAddon addon;
  final ValueChanged<NetworkTitle?> onPick;
  final bool selected;
  final String? selectedId;
  final VoidCallback? onBrowse;
  @override
  ConsumerState<NetworkSourceRow> createState() => _NetworkSourceRowState();
}

class _NetworkSourceRowState extends ConsumerState<NetworkSourceRow> {
  String? _query;
  bool _all = false;
  late final _link = AddonShortcut(
    widget.item.id,
    widget.addon.key,
    widget.addon.url,
  );
  late Future<List<String>?> _saved = _link.read();
  @override
  Widget build(BuildContext context) {
    final addon = widget.addon;
    final item = widget.item;
    final reading = isReadingMedia(item);
    final policy = ref.watch(metadataContentPolicyProvider);
    if (!addon.enabled ||
        !policy.allowsInstalledAddonSources(item) ||
        !AddonContentPolicy.fromPolicy(
          policy,
        ).allowsTransport([addon.rating])) {
      return const SizedBox.shrink();
    }
    final canSearch =
        !policy.requiresSelectedSource(item) &&
        _searchable(addon, item).isNotEmpty;
    final provider = networkTitlesProvider((
      addon: addon,
      item: item,
      query: _query,
    ));
    final page = canSearch
        ? ref.watch(provider)
        : const AsyncData<List<NetworkTitle>>([]);
    final entries = page.value ?? const <NetworkTitle>[];
    final ids = MediaIdentity(
      establishedAddonIds(item),
      scope: 'library',
      id: item.id,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AddonSearchHeader(
          name: addon.manifest.name,
          iconUrl: kIsWeb && !addon.allowLocal
              ? webAddonIconUrl(
                  addon.rawManifest['logo'],
                  manifestUrl: addon.url.toString(),
                )
              : '',
          status: _query,
          onSearch: !canSearch
              ? null
              : (query) => setState(() {
                  _query = query;
                  _all = false;
                }),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (_query != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              icon: const Icon(Icons.close_rounded),
              label: Text(context.t('Automatic')),
              onPressed: () => setState(() {
                _query = null;
                _all = false;
              }),
            ),
          ),
        if (!reading && _query == null)
          SourceResultTile(
            title: item.title,
            image: item.posterUrl,
            subtitle: context.t('Find playable streams'),
            selected: widget.selected && widget.selectedId == null,
            onTap: () => widget.onPick(null),
          ),
        if (page.isLoading) const LinearProgressIndicator(),
        if (page.hasError)
          TextButton.icon(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => ref.invalidate(provider),
            label: Text(context.t('Retry')),
          ),
        if ((_query != null || (reading && canSearch)) &&
            page.hasValue &&
            entries.isEmpty)
          Text(context.t('No results')),
        if (!policy.requiresSelectedSource(item))
          FutureBuilder<List<String>?>(
            future: _saved,
            builder: (context, snapshot) {
              final row = snapshot.data;
              final list = [...entries];
              bool saved(NetworkTitle t) =>
                  row != null &&
                  t.media.type == row[0] &&
                  t.media.id == row[1] &&
                  t.extended == (row[2] == 'x');
              bool matches(NetworkTitle t) => ids.matches(
                MediaIdentity(
                  t.media.externalIds,
                  scope: addon.key,
                  id: t.media.id,
                ),
              );
              final hit = list.where(saved).firstOrNull;
              final sorted = [
                ?hit,
                ...list.where((t) => !saved(t) && matches(t)),
                ...list.where((t) => !saved(t) && !matches(t)),
              ];
              final canRestore =
                  row != null &&
                  _query == null &&
                  hit == null &&
                  _searchable(addon, item).any(
                    (c) =>
                        c.catalog.type == row[0] &&
                        c.extended == (row[2] == 'x'),
                  ) &&
                  (row[2] == 'x' ||
                      addon.manifest.supports('meta', row[0], row[1]));
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (canRestore)
                    SourceResultTile(
                      title: context.t('Open saved match'),
                      selected: widget.selected && widget.selectedId == row[1],
                      onTap: () => widget.onPick((
                        addon: addon,
                        extended: row[2] == 'x',
                        media: AddonMedia(
                          {'type': row[0], 'id': row[1], 'name': row[1]},
                          expectedType: row[0],
                          extended: row[2] == 'x',
                        ),
                      )),
                    ),
                  for (final t in sorted.take(_all ? sorted.length : 5))
                    SourceResultTile(
                      title: t.media.title,
                      subtitle: saved(t)
                          ? context.t('Open saved match')
                          : t.media.release.isEmpty
                          ? null
                          : t.media.release,
                      selected:
                          widget.selected && widget.selectedId == t.media.id,
                      onTap: () {
                        unawaited(
                          _link
                              .save(t.media.type, t.media.id, t.extended)
                              .catchError((Object _) {}),
                        );
                        widget.onPick(t);
                      },
                    ),
                  if (sorted.length > 5)
                    TextButton(
                      onPressed: () => setState(() => _all = !_all),
                      child: Text(
                        _all
                            ? context.t('Show less')
                            : context.tf('Show {count} more', {
                                'count': sorted.length - 5,
                              }),
                      ),
                    ),
                  if (hit != null || canRestore)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        icon: const Icon(Icons.link_off_rounded),
                        label: Text(context.t('Forget match')),
                        onPressed: () async {
                          await _link.remove();
                          if (mounted) {
                            setState(() {
                              _saved = _link.read();
                            });
                          }
                        },
                      ),
                    ),
                ],
              );
            },
          ),
        if (widget.onBrowse != null && entries.isEmpty && !page.isLoading)
          TextButton(
            onPressed: widget.onBrowse,
            child: Text(context.t('Browse reading catalog')),
          ),
      ],
    );
  }
}
