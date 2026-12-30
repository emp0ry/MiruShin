import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/content/content_safety_policy.dart';
import '../../core/content/distribution_profile.dart';
import '../../core/security/app_secure_storage.dart';
import '../../core/utils/settings_preferences.dart';
import '../../shared/models/media_item.dart';
import '../library/application/canonical_library_repository.dart';
import '../metadata/application/metadata_content_policy.dart';
import '../mirushin_id/application/mirushin_id_controller.dart';
import '../mirushin_id/application/portable_journal.dart';
import '../mirushin_id/data/mirushin_id_client.dart';
import '../profile/application/anilist_user_settings_provider.dart';
import '../reader/reader_document.dart';
import '../reader/reader_repository.dart';
import '../settings/application/content_safety_preferences.dart';
import '../settings/application/settings_state.dart';
import '../settings/data/workspace_preferences_store.dart';
import '../tracking/domain/tracker_models.dart';
import '../watch/application/resume_choice.dart';
import 'widget_bridge.dart';

// Do not run the interactive settings migrations, account sync or sign-out
// logic from a second engine. Only read the currently selected workspace.
class _WidgetSettings extends SettingsController {
  _WidgetSettings(this.saved);
  final SettingsState saved;

  @override
  SettingsState build() => saved;

  @override
  Future<void> get ready async {}
}

// A background engine has no live MiruShin ID sync controller. Detect
// missing cross-device progress without importing or enabling cloud data.
class _LocalChoices extends ResumeChoices {
  _LocalChoices(super.owner, this.journal);
  final PortableJournal journal;

  @override
  Future<Map<String, ResumeChoice>> recent(Iterable<MediaItem> library) async {
    final local = await super.recent(library);
    journal.restore();
    final remote = journal.choices;
    if (remote.isEmpty) return local;
    for (final item in library) {
      final choice = remote[resumeTitle(item).key];
      if (choice == null) continue;
      final here = local[item.id];
      if (here == null || here.saved < choice.minute || choice.percent > 0) {
        throw StateError('Synced progress needs a live account');
      }
    }
    return local;
  }
}

Future<bool> refreshSavedWidgets({
  AppSecureStorage storage = const AppSecureStorage(),
}) async {
  final prefs = await SharedPreferences.getInstance();
  final settings = SettingsPreferences(prefs);
  final viewer = settings.readAniListViewerId();
  final owner = settings.readCanonicalLibraryOwnerAniListId() ?? viewer;
  final selected = settings.readSelectedLibraryAniListId() ?? viewer ?? owner;
  final id = viewer ?? selected;
  final workspace = id == null ? 'local' : 'anilist:$id';
  final store = WorkspacePreferencesStore(prefs);
  String? read(String key) => store.read(workspace, key) as String?;
  final saved = SettingsState(
    anilistViewerId: viewer,
    canonicalLibraryOwnerAniListId: owner,
    selectedLibraryAniListId: selected,
    anilistAccessToken: viewer == null
        ? ''
        : await storage.readAniListAccessToken() ?? '',
    anilistExpiresAt: viewer == null
        ? null
        : await storage.readAniListExpiresAt(),
    anilistTitleLanguage:
        read(SettingsPreferences.anilistTitleLanguageKey) ??
        settings.readAniListTitleLanguage(),
    primaryTrackerSource: TrackerSource.fromName(
      settings.readPrimaryTrackerSource(),
    ),
    malViewerId: settings.readMalViewerId(),
    shikimoriViewerId: settings.readShikimoriViewerId(),
  );
  if (viewer != null && !saved.hasAniListSession) return false;
  final account = await MirushinIdClient.savedOwner(MirushinIdConfig.current);
  final language =
      read(SettingsPreferences.appLanguageKey) ??
      settings.readAppLanguage() ??
      PlatformDispatcher.instance.locale.languageCode;
  final russian = language.split('-').first == 'ru';
  if (russian) await initializeDateFormatting('ru');
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      settingsProvider.overrideWith(() => _WidgetSettings(saved)),
      mirushinIdProvider.overrideWithValue(null),
      readerOwnerProvider.overrideWithValue(readerId([workspace, account])),
      if (account != null)
        resumeChoicesProvider.overrideWith((ref) {
          final choices = _LocalChoices(
            ref.watch(readerOwnerProvider),
            PortableJournal(prefs, account),
          );
          ref.onDispose(choices.dispose);
          return choices;
        }),
      aniListEffectiveTitleLanguageProvider.overrideWithValue(
        saved.anilistTitleLanguage,
      ),
      contentPreferencesStoreProvider.overrideWithValue(prefs),
      // Session-only age signals must never be inferred by a background task.
      metadataContentPolicyProvider.overrideWith((ref) {
        final choices = ref
            .watch(contentSafetyPreferencesProvider)
            .requireValue;
        return ContentSafetyPolicy(
          knownMinor:
              account != null ||
              DistributionProfile.current.hasNativeAgeProvider,
          showMature: choices.showMature,
          blurSensitiveArtwork: choices.blurSensitiveArtwork,
        );
      }),
    ],
  );
  final databases = container.read(canonicalLibraryDatabaseRegistryProvider);
  try {
    return await container
        .read(widgetRefreshProvider.notifier)
        .refreshInPlace(russian: russian, headless: true);
  } finally {
    container.dispose();
    await databases.closeAll();
  }
}
