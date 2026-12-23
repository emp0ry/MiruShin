import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/models/media_item.dart';
import '../../addons/application/addon_capabilities.dart';
import '../../addons/application/legacy_addon_access.dart';
import '../../addons/application/legacy_js_addons_provider.dart';
import '../../addons/application/legacy_js_source_providers.dart';
import '../../addons/application/universal_addons.dart';
import '../../addons/domain/legacy_js_models.dart';
import '../../addons/presentation/network_source_row.dart';
import '../../mirushin_id/application/portable_choice.dart';
import '../application/resume_choice.dart';

/// The choice made last on any device, with an addon this one has.
///
/// Without that addon it is the last choice made here.
Future<ResumeChoice?> readResumeChoice(WidgetRef ref, MediaItem item) async {
  final choices = ref.read(resumeChoicesProvider);
  final choice = await choices.latest(resumeTitle(item));
  if (choice == null || choice.addon.isNotEmpty) return choice;
  final hint = choice.hint?.addon;
  if (!ref.context.mounted) return null;
  final network = await ref.read(universalAddonsProvider.future);
  for (final addon in network) {
    if (networkAddonHint(addon.key) == hint) {
      return choice.copyWith(addon: addon.key, addonName: addon.manifest.name);
    }
  }
  if (!ref.context.mounted) return null;
  final access = await ref.read(legacyAddonAccessProvider.future);
  if (!ref.context.mounted) return null;
  if (access.addonIds.any(access.allows)) {
    await ref.read(legacyJsAddonsProvider.notifier).ensureLoaded();
    if (!ref.context.mounted) return null;
    for (final addon in ref.read(legacyJsAddonsProvider).enabledOrdered) {
      if (legacyAddonHint(addon.id) == hint) {
        return choice.copyWith(
          addon: addon.id,
          addonName: addon.manifest.sourceName,
          legacy: true,
        );
      }
    }
  }
  return choices.read(item.type, item.id);
}

/// Searches the addon of [choice] for the title that another device opened.
///
/// Only the very same title is accepted, not one with a similar name. Null
/// when the addon does not show it.
Future<ResumeChoice?> findResumeTitle(
  WidgetRef ref,
  ResumeChoice choice,
  MediaItem item,
) async {
  if (!choice.titleMissing) return choice;
  final hint = choice.hint!.title;
  try {
    if (!choice.isLegacy) {
      final addon = (await ref.read(
        universalAddonsProvider.future,
      )).where((addon) => addon.key == choice.addon).firstOrNull;
      if (addon == null || !ref.context.mounted) return null;
      final found = (await _once(
        ref,
        networkTitlesProvider((addon: addon, item: item, query: null)),
      )).where((title) => choiceHint(title.media.id) == hint).firstOrNull;
      return found == null
          ? null
          : choice.copyWith(title: found.media, extended: found.extended);
    }
    final request = LegacyJsSourceSearchRequest(
      media: item,
      languageCodes: await _languages(ref),
      addonId: choice.addon,
    );
    if (!ref.context.mounted) return null;
    final bundle = await _once(
      ref,
      isReadingMedia(item)
          ? legacyJsReaderSearchProvider(request)
          : legacyJsSourceSearchProvider(request),
    );
    final match = bundle.results
        .where((result) => choiceHint(result.href) == hint)
        .firstOrNull;
    return match == null ? null : choice.copyWith(match: match);
  } on Object {
    return null; // The usual search shows what is wrong with the addon.
  }
}

/// Reads a provider that nothing on the page listens to yet.
Future<T> _once<T>(WidgetRef ref, FutureProvider<T> provider) async {
  final subscription = ref.listenManual(provider.future, (_, _) {});
  try {
    return await subscription.read().timeout(const Duration(seconds: 15));
  } finally {
    subscription.close();
  }
}

Future<List<String>> _languages(WidgetRef ref) async {
  final ready = Completer<List<String>>();
  final subscription = ref.listenManual(legacyJsSourceLanguagesProvider, (
    _,
    languages,
  ) {
    if (languages.isNotEmpty && !ready.isCompleted) ready.complete(languages);
  }, fireImmediately: true);
  try {
    return await ready.future.timeout(const Duration(seconds: 3));
  } finally {
    subscription.close();
  }
}
