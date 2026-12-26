import 'dart:async';
import 'dart:convert';

import 'package:app_links/app_links.dart';
import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

import '../../../core/content/distribution_profile.dart';
import '../../../core/security/app_secure_storage.dart';
import '../../addons/application/legacy_js_source_providers.dart';
import '../../library/application/canonical_library_repository.dart';
import '../../player/application/discord_connection.dart';
import '../../player/application/player_settings.dart';
import '../../player/data/discord_mobile_presence.dart';
import '../../player/domain/player_models.dart';
import '../../settings/application/settings_state.dart';
import '../../settings/data/workspace_preferences_store.dart';
import '../../watch_party/application/watch_party_connection_settings.dart';
import '../data/mirushin_id_client.dart';
import 'automatic_connections.dart';
import 'connection_transfer.dart';
import 'library_view_settings.dart';
import 'portable_choice.dart';
import 'portable_journal.dart';
import 'public_addon.dart';

final mirushinIdConfigProvider = Provider((ref) => MirushinIdConfig.current);

final mirushinIdProvider = Provider<MirushinIdController?>((ref) {
  final config = ref.watch(mirushinIdConfigProvider);
  if (!config.isConfigured) return null;

  final settings = ref.read(settingsProvider.notifier);
  final controller = MirushinIdController(
    MirushinIdClient(config),
    settings,
    () => ref.read(settingsProvider),
  );
  final automatic = AutomaticConnections(
    controller.client,
    ref.read(connectionTransferProvider),
  );
  controller.automatic = automatic;
  final party = AutomaticConnections(
    controller.client,
    ref.read(connectionTransferProvider),
    kind: ConnectionScope.party,
  );
  controller.partyAutomatic = party;
  if (kIsWeb) {
    controller.pushAutomatic = AutomaticConnections(
      controller.client,
      ref.read(connectionTransferProvider),
      kind: ConnectionScope.webPush,
    );
  }
  if (DiscordMobilePresence.isSupported) {
    final discord = controller.discordAutomatic = AutomaticConnections(
      controller.client,
      ref.read(connectionTransferProvider),
      kind: ConnectionScope.discord,
    );
    ref.listen(discordConnectionProvider.select((d) => d.session), (_, _) {
      discord.changed();
    });
    ref.listen(settingsProvider.select((s) => s.discordRpcEnabled), (_, _) {
      discord.changed();
    });
  }
  ref.listen(watchPartyConnectionSettingsProvider, (_, next) {
    if (next.hasValue) party.changed();
  });
  controller.workspace = () =>
      ref.read(libraryWorkspaceScopeProvider).workspaceId;
  controller.openTabs = () => ref.read(libraryTabsProvider);
  controller.invalidateLanguages = () =>
      ref.invalidate(legacyJsSourceLanguagesProvider);
  controller.invalidateLibrary = () =>
      ref.read(workspacePreferencesRevisionProvider.notifier).changed();
  ref.listen(
    libraryWorkspaceScopeProvider.select((s) => s.workspaceId),
    (_, _) => controller.viewsChanged(),
  );
  ref.listen(libraryTabsProvider, (_, _) => controller.viewsChanged());
  ref.listen(
    workspacePreferencesRevisionProvider,
    (_, _) => controller.viewsChanged(),
  );
  ref.listen(legacyJsSourceLanguagesProvider, (previous, _) {
    if (previous?.isNotEmpty == true) controller.viewsChanged();
  });
  controller.invalidatePlayer = () => ref.invalidate(playerSettingsProvider);
  ref.listen(playerSettingsProvider, (previous, next) {
    controller.playerChanged(previous?.value, next.value);
  });
  ref.listen(settingsProvider, (previous, next) {
    if (previous != null &&
        automatic.enabled &&
        _connectionSettings(previous) != _connectionSettings(next)) {
      automatic.changed();
    }
    if (previous?.appLocale != next.appLocale ||
        previous?.metadataLocale != next.metadataLocale ||
        previous?.anilistTitleLanguage != next.anilistTitleLanguage ||
        previous?.anilistLibraryDefaultPage != next.anilistLibraryDefaultPage) {
      controller.portableChanged();
      controller.viewsChanged();
    }
    if (previous != null &&
        !portableSettingsEqual(
          portableSettings(previous),
          portableSettings(next),
        )) {
      controller.localSettingsChanged();
    }
  });
  final lifecycle = AppLifecycleListener(
    onResume: controller.resume,
    onPause: controller.pause,
    // Hidden browser tabs do not enter the mobile paused state.
    onHide: controller.pause,
  );
  ref.onDispose(() {
    lifecycle.dispose();
    controller.dispose();
  });
  unawaited(controller.initialize());
  return controller;
});

// Ignore appearance, browsing and player edits when scheduling credential sync.
Record _connectionSettings(SettingsState s) => (
  s.anilistAccessToken,
  s.anilistViewerId,
  s.anilistSavedAccounts,
  s.anilistMobileClientId,
  s.anilistDesktopClientId,
  s.malAccessToken,
  s.malRefreshToken,
  s.malUseCustomCredentials,
  s.malCustomClientIdDesktop,
  s.malCustomClientIdMobile,
  s.shikimoriAccessToken,
  s.shikimoriRefreshToken,
  s.shikimoriUseCustomCredentials,
  s.shikimoriCustomClientId,
  s.shikimoriCustomClientSecret,
  s.tmdbReadAccessToken,
  s.tmdbUseCustomKey,
  s.fanartTvApiKey,
  s.tvdbApiKey,
  s.tvdbSubscriberPin,
  s.tvdbEnabled,
);

const _defaultSettings = SettingsState();

Map<String, Object?> portableSettings(SettingsState settings) => {
  if (settings.themeMode != _defaultSettings.themeMode)
    'theme': settings.themeMode.name,
  if (settings.startupPage != _defaultSettings.startupPage)
    'startup': settings.startupPage.name,
  if (settings.compactMode) 'compact': true,
  // The server accepts only true, so a missing value always means off, even
  // though compact cards are on by default.
  if (settings.compactCards) 'cards': true,
  if (settings.accentColor != _defaultSettings.accentColor)
    'accent': (settings.accentColor.toARGB32() | 0xff000000).toRadixString(16),
};

Map<String, Object?> preferenceDelta(
  Map<String, Object?> baseline,
  Map<String, Object?> current,
) => {
  for (final key in {...baseline.keys, ...current.keys})
    if (baseline[key] != current[key]) key: current[key],
};

bool portableSettingsEqual(
  Map<String, Object?> left,
  Map<String, Object?> right,
) => preferenceDelta(left, right).isEmpty;

enum _WriteResult { portable, settings, quotaReached }

class MirushinIdController extends ChangeNotifier {
  MirushinIdController(
    this.client,
    this._settings,
    this._readSettings, {
    Future<String?> Function()? readAddonRegistry,
  }) : _readAddonRegistry =
           readAddonRegistry ?? const AppSecureStorage().readAddonRegistry;

  static const _cacheKey = 'mirushinId.sync.v1';
  static const _debounce = Duration(seconds: 8);
  static const _writeInterval = Duration(minutes: 3);
  static const _ageRevalidationInterval = Duration(minutes: 15);

  final MirushinIdClient client;
  final SettingsController _settings;
  final SettingsState Function() _readSettings;
  final Future<String?> Function() _readAddonRegistry;

  SharedPreferences? _preferences;
  StreamSubscription<AuthState>? _authEvents;
  StreamSubscription<Uri>? _links;
  Timer? _timer;
  Timer? _ageSessionExpiry;
  Timer? _ageRecheck;
  DateTime? _lastPull;
  DateTime? _writeAfter;
  bool _preferSettings = false;
  bool _applying = false;
  Completer<void>? _activeRefresh;
  int _syncEpoch = 0;
  bool _syncAgain = false;
  bool _disposed = false;
  bool _foreground = true;
  bool _resumeWrite = false;
  bool _restoringViews = false;
  Timer? _syncCheck;
  String Function()? workspace;
  Set<String> Function()? openTabs;
  VoidCallback? invalidateLanguages;
  VoidCallback? invalidateLibrary;
  bool get viewsEnabled => syncEnabled && _cache()?['viewBaseline'] is Map;
  String? _owner;

  AutomaticConnections? automatic,
      partyAutomatic,
      pushAutomatic,
      discordAutomatic;
  Iterable<AutomaticConnections> get _connectionSyncs => [
    ?automatic,
    ?partyAutomatic,
    ?pushAutomatic,
    ?discordAutomatic,
  ];
  PortableJournal? _journal;
  VoidCallback? invalidatePlayer;
  bool get portableEnabled =>
      syncEnabled && _journal?.enabled == true && user?.id == _journal?.owner;
  bool get extendedPortable => account?['portable_extensions'] == 1;
  PortableJournal? _confirmedJournal;
  String? preferredSource(String? key) =>
      key != null && portableEnabled ? resumeSource(_journal!.view[key]) : null;
  bool get choicesEnabled =>
      portableEnabled && extendedPortable && account?['portable_choices'] == 1;
  PortableChoice? choice(String? key) =>
      choicesEnabled ? _journal!.choice(key) : null;
  Map<String, PortableChoice> get choices =>
      choicesEnabled ? _journal!.choices : const {};
  bool get portableConflict => _journal?.conflict == true;
  bool get hasPending => _journal?.dirty == true;
  bool get canShareAddons =>
      portableEnabled &&
      _journal!.expanded &&
      account?['public_addons'] == true;
  List<AddonHint> get unmatchedHints =>
      canShareAddons ? _journal!.unmatchedHints : const [];
  List<PublicAddon> get publicAddons =>
      canShareAddons ? _journal!.publicAddons : const [];

  Future<void> savePublicAddon(
    PublicAddon item,
    String owner, {
    required bool remove,
  }) async {
    if (!canShareAddons || owner != user?.id) return;
    final journal = _journal!;
    await journal.savePublicAddon(item, remove: remove);
    if (!identical(_journal, journal) || !canShareAddons) return;
    _notify();
    portableChanged();
  }

  int get missingAddons => _journal?.missingAddons ?? 0;
  Map<String, Object?> get resumes => portableEnabled
      ? (_journal!.view..removeWhere((k, v) => !k.startsWith('r.')))
      : {};
  bool initializing = true;

  /// Whether newer data of the account may arrive any moment.
  bool get syncing => initializing || _activeRefresh != null;

  DateTime? get lastSyncTime {
    if (!syncEnabled) return null;
    final cache = _cache();
    if (cache?['owner'] != user?.id) return null;
    final time = cache?['lastSync'];
    return time is String ? DateTime.tryParse(time)?.toLocal() : null;
  }

  bool syncEnabled = false;
  bool syncError = false;
  bool storageError = false;
  Map<String, dynamic>? account;
  User? get user => client.user;
  bool get knownMinor =>
      user != null && _owner == user?.id && account?['age'] == 'underage';
  bool get adultEligible =>
      !initializing &&
      !syncError &&
      _lastPull != null &&
      clock.now().difference(_lastPull!) < _ageRevalidationInterval &&
      user?.emailConfirmedAt != null &&
      (client.auth.currentSession?.expiresAt ?? 0) * 1000 >
          clock.now().millisecondsSinceEpoch &&
      _owner == user?.id &&
      account?['age'] == 'adult_self_attested';
  bool _tmdbAdultOptIn = false;
  bool get tmdbAdultOptIn => adultEligible && _tmdbAdultOptIn;

  void setTmdbAdultOptIn(bool enabled) {
    _tmdbAdultOptIn = enabled && adultEligible;
    final owner = _owner;
    if (owner != null && DistributionProfile.current.remembersAdultOptIn) {
      unawaited(_rememberAdultOptIn(owner, _tmdbAdultOptIn));
    }
    _scheduleAgeRecheck();
    _notify();
  }

  String _adultPreferenceKey(String owner) =>
      'mirushinId.adultMetadata.${DistributionProfile.current.name}.'
      '${sha256.convert(utf8.encode(owner))}';

  Future<void> _rememberAdultOptIn(String owner, bool enabled) async {
    try {
      final key = _adultPreferenceKey(owner);
      if (enabled) {
        await _preferences?.setBool(key, true);
      } else {
        await _preferences?.remove(key);
      }
    } on Exception {
      // The current choice remains in memory if local preferences cannot save.
    }
  }

  void _scheduleAgeRecheck() {
    _ageRecheck?.cancel();
    final pull = _lastPull;
    if (account?['age'] != 'adult_self_attested' ||
        !_foreground ||
        pull == null) {
      return;
    }
    final delay = pull.add(_ageRevalidationInterval).difference(clock.now());
    _ageRecheck = Timer(delay, () {
      _notify();
      unawaited(refresh());
    });
  }

  Future<void> initialize() async {
    _authEvents = client.auth.onAuthStateChange.listen(
      (event) {
        _watchAgeSessionExpiry();
        // The originating tab owns persistence. Another tab may already
        // have signed out by the time a broadcast is delivered.
        if (event.event != AuthChangeEvent.initialSession &&
            !event.fromBroadcast) {
          _safePersist();
        }
        // initialize() reconciles the restored owner once storage is ready.
        if (initializing) return;
        if (_owner == user?.id) {
          for (final sync in _connectionSyncs) {
            unawaited(sync.bind());
          }
          _notify();
          return;
        }
        _accountChanged();
      },
      onError: (Object error, StackTrace stack) {
        storageError = true;
        _notify();
      },
    );
    if (!kIsWeb &&
        (client.config.supportsGoogle ||
            client.config.captchaPage.isNotEmpty)) {
      // Share the router's broadcast stream. Subscribing to uriLinkStream
      // separately replaces its handler on the same native EventChannel.
      final links = AppLinks().stringLinkStream.map(Uri.parse);
      _links = links.listen((uri) {
        unawaited(
          client.handleLink(uri).catchError((Object error) {
            syncError = true;
            _notify();
          }),
        );
      }, onError: (Object error, StackTrace stack) {});
    }
    try {
      _preferences = await SharedPreferences.getInstance();
      await client.restore();
    } on Object {
      storageError = true;
    } finally {
      initializing = false;
      if (!_disposed) {
        _watchAgeSessionExpiry();
        _accountChanged();
      }
    }
  }

  void _accountChanged() {
    _resumeWrite = false;
    _syncCheck?.cancel();
    _syncEpoch++;
    final previous = _owner;
    _owner = user?.id;
    for (final sync in _connectionSyncs) {
      unawaited(sync.bind());
    }
    if (previous != null && previous != _owner) {
      // Never interpret another profile's local changes as pending edits.
      unawaited(_preferences?.remove(_cacheKey));
    }
    final owner = _owner;
    _confirmedJournal = null;
    _journal = null;
    _writeAfter = null;
    _preferSettings = false;
    if (owner != null && _preferences != null) {
      try {
        _journal = PortableJournal(_preferences!, owner)..restore();
        final saved = _preferences!.getString(_deadlineKey(owner));
        final deadline = saved == null ? null : DateTime.tryParse(saved);
        // A clock correction or a bad local value must not stall sync forever.
        if (deadline != null &&
            deadline.difference(clock.now()) <= const Duration(hours: 1)) {
          _writeAfter = deadline;
        }
      } on Object {
        storageError = true;
      }
    }
    _tmdbAdultOptIn =
        owner != null &&
        DistributionProfile.current.remembersAdultOptIn &&
        _preferences?.getBool(_adultPreferenceKey(owner)) == true;
    _ageRecheck?.cancel();
    account = null;
    syncError = false;
    _lastPull = null;
    _timer?.cancel();
    syncEnabled = _owner != null && _cache()?['owner'] == _owner;
    _notify();
    if (_owner == null) {
      client.auth.stopAutoRefresh();
    } else if (_foreground) {
      client.auth.startAutoRefresh();
      unawaited(refresh());
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _watchAgeSessionExpiry() {
    _ageSessionExpiry?.cancel();
    final seconds = client.auth.currentSession?.expiresAt;
    if (seconds == null) return;
    final expires = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    final remaining = expires.difference(clock.now());
    if (remaining > Duration.zero) {
      _ageSessionExpiry = Timer(remaining, () {
        _notify();
      });
    }
  }

  void _safePersist() => unawaited(_persist());

  Future<void> _persist() async {
    try {
      await client.saveSession();
    } on Object {
      storageError = true;
      _notify();
    }
  }

  // Do not return from explicit Web sign-out until the local deletion has
  // committed, even when the remote logout request itself failed.
  Future<void> signOut() async {
    try {
      await Future.wait(_connectionSyncs.map((sync) => sync.disable()));
    } on Object {
      storageError = true;
    }
    try {
      await client.auth.signOut().timeout(MirushinIdClient.requestTimeout);
    } finally {
      if (kIsWeb && client.auth.currentSession == null) await _persist();
    }
  }

  Map<String, dynamic>? _cache() {
    final raw = _preferences?.getString(_cacheKey);
    if (raw == null) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } on Object {
      return null;
    }
  }

  Future<void> setSyncEnabled(bool enabled) async {
    final owner = user?.id;
    final prefs = _preferences;
    if (owner == null || prefs == null) return;
    _syncEpoch++;
    if (!enabled) {
      _syncCheck?.cancel();
      syncEnabled = false;
      final old = _journal;
      await old?.disable();
      if (_disposed || user?.id != owner || !identical(_journal, old)) return;
      _journal = PortableJournal(prefs, owner);
    }
    if (enabled) {
      await prefs.setString(_cacheKey, jsonEncode({'owner': owner}));
    } else {
      _timer?.cancel();
      await prefs.remove(_cacheKey);
    }
    if (_disposed || user?.id != owner) return;
    syncEnabled = enabled;
    _notify();
    if (enabled) await refresh();
  }

  Future<void> setViewSync(bool enabled) async {
    final cache = _cache();
    if (!syncEnabled || cache == null || cache['owner'] != user?.id) return;
    _syncEpoch++;
    _syncCheck?.cancel();
    if (enabled) {
      cache['viewBaseline'] = <String, Object?>{};
    } else {
      cache.remove('viewBaseline');
    }
    await _preferences!.setString(_cacheKey, jsonEncode(cache));
    _notify();
    if (enabled) {
      await refresh();
    } else {
      _scheduleSyncCheck();
    }
  }

  void viewsChanged() {
    if (!_disposed && !_restoringViews && viewsEnabled) _schedule();
  }

  void _scheduleSyncCheck() {
    _syncCheck?.cancel();
    if (_disposed || !_foreground || (!viewsEnabled && !portableEnabled)) {
      return;
    }
    _syncCheck = Timer(_writeInterval, () => unawaited(refresh()));
  }

  Future<void> setPortable(bool enabled) async {
    final owner = user?.id;
    if (owner == null || !syncEnabled || _preferences == null) return;
    _syncEpoch++;
    final journal = PortableJournal(_preferences!, owner);
    _journal = journal;
    if (enabled) {
      if (account?['portable_enabled'] != true) return;
      // A clean device first adopts the remote fields.
      await journal.persist();
      await refresh();
    } else {
      await journal.disable();
      _scheduleSyncCheck();
    }
    _notify();
  }

  ResumePoint? resumePoint(String? key) =>
      portableEnabled ? _journal!.resume(key) : null;
  Future<void> recordPoint(
    String? key,
    ResumePoint? point, {
    String? sourceHint,
    PortablePlace? place,
  }) => _record(
    (journal) => journal.checkpoint(
      key,
      point,
      sourceHint: extendedPortable ? sourceHint : null,
      place: choicesEnabled ? place : null,
    ),
  );

  Future<void> recordChoice(String? key, PortableChoice choice) async {
    if (choicesEnabled) {
      await _record((journal) => journal.saveChoice(key, choice));
    }
  }

  /// Removes everything the cloud knows about the place in one title.
  Future<void> forget(String? key) async {
    await recordPoint(key, null);
    if (choicesEnabled) {
      await _record((journal) => journal.saveChoice(key, null));
    }
  }

  Future<void> _record(Future<bool> Function(PortableJournal) write) async {
    if (!portableEnabled) return;
    try {
      if (await write(_journal!)) {
        portableChanged();
        _notify();
      }
    } on Object {
      storageError = true;
      _notify();
    }
  }

  void playerChanged(PlayerSettings? before, PlayerSettings? after) {
    if (before == null || after == null || !portableEnabled) return;
    final extended = extendedPortable;
    if (!mapEquals(
      portablePlayerSettings(before, extended: extended),
      portablePlayerSettings(after, extended: extended),
    )) {
      portableChanged();
    }
  }

  void portableChanged() {
    if (portableEnabled &&
        !_disposed &&
        !_applying &&
        _timer?.isActive != true) {
      _schedule();
    }
  }

  Future<void> _syncPortable(
    String owner,
    int epoch, {
    required bool hasScopedAniList,
    required bool settingsFirst,
  }) async {
    final j = _journal;
    final prefs = _preferences;
    bool sameJournal() =>
        j != null &&
        identical(j, _journal) &&
        !_disposed &&
        user?.id == owner &&
        portableEnabled;
    bool valid() => _syncEpoch == epoch && sameJournal();
    if (j == null || prefs == null || !valid()) return;
    j.useServerVersion(account?['portable_version']);
    final addons = addonFingerprints(await _readAddonRegistry());
    if (!valid()) return;
    final extended = extendedPortable;
    final choices = choicesEnabled;
    PortableDoc local() => {
      ...readPortableMedia(
        prefs,
        _readSettings().appLocale?.languageCode,
        extended: extended,
      ),
      if (extended) ...{
        'metadataLanguage':
            _readSettings().metadataLocale?.languageCode ?? 'system',
        if (const {
          'ENGLISH',
          'ROMAJI',
          'NATIVE',
          'RUSSIAN',
        }.contains(_readSettings().anilistTitleLanguage))
          'titleLanguage': _readSettings().anilistTitleLanguage,
        'libraryPage': _readSettings().anilistLibraryDefaultPage.name,
      },
      ...addons,
    };
    final before = local();
    j.capture(before);
    // Only skip after this process has validated a complete snapshot. A
    // restored preferences file is never authority for a cloud revision.
    if (extended &&
        identical(j, _confirmedJournal) &&
        !j.dirty &&
        account?['portable_revision'] == j.revision) {
      return;
    }
    await j.persist();
    if (!valid()) return;
    var result = await client.portable(
      owner,
      extended: extended,
      choices: choices,
      activity: j.expanded ? const [] : null,
    );
    if (!valid()) return;
    final doc = Map<String, Object?>.from(result['doc'] as Map);
    final rev = result['revision'] as int;
    final sent = j.pending;
    final patch = j.changes(doc, rev);
    if (!choices) patch.removeWhere((key, _) => key.startsWith('c.'));
    // Pulls can run while uploads are throttled. Accept unrelated cloud
    // changes, but never acknowledge or overwrite a deferred local patch.
    final deferred = patch.isNotEmpty && (settingsFirst || !_canWrite);
    if (deferred) {
      sent.removeWhere((key, _) => patch.containsKey(key));
    } else if (patch.isNotEmpty) {
      result = await client.portable(
        owner,
        expected: rev,
        extended: extended,
        choices: choices,
        changes: patch,
        activity: j.expanded ? j.activityFor(patch) : null,
      );
      await _delayWrites(owner, _WriteResult.portable);
      if (!sameJournal()) return;
    }
    final remote = Map<String, Object?>.from(result['doc'] as Map);
    final raw = prefs.getString(portablePlayerKey);
    final player = raw == null
        ? <String, dynamic>{}
        : jsonDecode(raw) as Map<String, dynamic>;
    bool changed = false;
    String? reader;
    final current = local();
    final applied = Map<String, Object?>.of(before);
    _applying = true;
    try {
      for (final e in remote.entries) {
        final k = e.key;
        if (!valid()) break;
        if (k.startsWith('a.') ||
            k.startsWith('r.') ||
            k.startsWith('c.') ||
            (deferred && patch.containsKey(k)) ||
            !before.containsKey(k) ||
            current[k] != before[k] ||
            current[k] == e.value) {
          continue;
        }
        // The legacy portable document is shared across trackers. Never
        // let its copy overwrite a per-account value during the same sync.
        if (hasScopedAniList && (k == 'titleLanguage' || k == 'libraryPage')) {
          continue;
        }
        if (k == 'language') {
          _settings.setAppLocale(
            e.value == 'system' ? null : Locale(e.value as String),
          );
        } else if (extended && k == 'metadataLanguage') {
          _settings.setMetadataLocale(
            e.value == 'system' ? null : Locale(e.value as String),
          );
        } else if (extended && k == 'titleLanguage') {
          _settings.setAniListTitleLanguage(e.value as String);
        } else if (extended && k == 'libraryPage') {
          _settings.setAniListLibraryDefaultPage(
            AniListLibraryDefaultPage.values.byName(e.value as String),
          );
        } else if (k == 'reader') {
          reader = e.value as String;
        } else if (mediaFields.contains(k) ||
            (extended && extendedPlayerFields.contains(k)) ||
            const {
              'preferredQuality',
              'preferredVoiceover',
              'preferredSubtitleLanguage',
            }.contains(k)) {
          player[k] = e.value;
          changed = true;
        }
        applied[k] = e.value;
      }
      // Enqueue both preference writes without a gap after reading the
      // player snapshot. A later local volume or speed change must win.
      if (valid() && (changed || reader != null)) {
        final saved = await Future.wait([
          if (reader != null) prefs.setString(readerDirectionKey, reader),
          if (changed) prefs.setString(portablePlayerKey, jsonEncode(player)),
        ]);
        if (saved.contains(false)) {
          throw StateError('Media settings unavailable');
        }
        if (changed && valid()) invalidatePlayer?.call();
      }
      // A view toggle invalidates the settings snapshot, but an accepted
      // write still belongs to this journal. Without its revision, our next
      // pull would mistake our own upload for a conflicting device edit.
      if (valid() || (sameJournal() && !deferred && patch.isNotEmpty)) {
        await j.accept(
          remote,
          result['revision'] as int,
          sent,
          applied,
          recent: result['recent'],
        );
        if (valid() && extended) {
          _confirmedJournal = j;
        } else if (sameJournal() && !valid()) {
          _confirmedJournal = null;
          _syncAgain = true;
        }
      }
    } finally {
      _applying = false;
    }
    if (valid() && (j.dirty || !portableSettingsEqual(current, before))) {
      portableChanged();
    }
  }

  void localSettingsChanged() {
    if (syncEnabled && !_applying) _schedule();
  }

  // Settings, library views and portable progress consume the same server
  // quota. Enforce it at the write sites, including refresh and shutdown.
  String _deadlineKey(String owner) =>
      'mirushinId.writeAfter.v1.${sha256.convert(utf8.encode(owner))}';

  bool get _canWrite => _writeAfter?.isAfter(clock.now()) != true;

  Future<void> _delayWrites(String owner, _WriteResult result) async {
    final now = clock.now().toUtc();
    // PT429 can come from another device using the same account. The server
    // resets its counter at the start of each hour.
    final limited = result == _WriteResult.quotaReached;
    final deadline = limited
        ? DateTime.utc(now.year, now.month, now.day, now.hour + 1)
        : now.add(_writeInterval);
    if (_owner == owner) {
      _writeAfter = deadline;
      if (!limited) _preferSettings = result == _WriteResult.portable;
    }
    try {
      if (!await _preferences!.setString(
        _deadlineKey(owner),
        deadline.toIso8601String(),
      )) {
        storageError = true;
      }
    } on Object {
      // Keep the in-memory limit even when the device cannot persist it.
      storageError = true;
    }
  }

  void _schedule() {
    if (!_foreground) {
      _resumeWrite = true;
      return;
    }
    _timer?.cancel();
    final remaining = _writeAfter?.difference(clock.now());
    final delay = remaining != null && remaining > _debounce
        ? remaining
        : _debounce;
    _timer = Timer(delay, () => unawaited(refresh()));
  }

  // Keep the durable journal if the OS suspends us or the network is down.
  // The timeout bounds the exit handshake. The request can finish normally
  // if the process stays alive.
  Future<void> flushPending() async {
    if (_disposed || !portableEnabled || initializing) return;
    final pending = hasPending || _timer?.isActive == true || _resumeWrite;
    final operation = pending && _canWrite ? refresh() : _activeRefresh?.future;
    await operation?.timeout(
      const Duration(milliseconds: 1200),
      onTimeout: () {},
    );
  }

  // Reuse a recent pull or an in-flight request. Offline playback must still
  // get its cached position without waiting for the full network timeout.
  Future<void> refreshForResume() async {
    if (_disposed || !_foreground || !portableEnabled) return;
    final current = _activeRefresh?.future;
    final pull = _lastPull;
    if (current == null &&
        pull != null &&
        clock.now().difference(pull) < _debounce) {
      return;
    }
    await (current ?? refresh()).timeout(
      const Duration(seconds: 1),
      onTimeout: () {},
    );
  }

  void pause() {
    if (!_foreground || _disposed) return;
    _foreground = false;
    for (final sync in _connectionSyncs) {
      sync.pause();
    }
    _resumeWrite = _resumeWrite || _timer?.isActive == true;
    unawaited(flushPending());
    _syncCheck?.cancel();
    _timer?.cancel();
    _ageRecheck?.cancel();
    client.auth.stopAutoRefresh();
  }

  // A login popup can finish while the host tab is hidden. Reconcile from
  // the SDK both on foregrounding and at the end of an explicit UI action,
  // without depending on delivery order of the asynchronous auth stream.
  void reconcileSession() {
    if (_disposed || initializing) return;
    if (_owner != user?.id) {
      _watchAgeSessionExpiry();
      _safePersist();
      _accountChanged();
    } else {
      _notify();
    }
  }

  void resume() {
    if (_disposed) return;
    _foreground = true;
    for (final sync in _connectionSyncs) {
      sync.resume();
    }
    if (_owner != user?.id && !initializing) {
      reconcileSession();
      return;
    }
    reconcileSession();
    _scheduleAgeRecheck();
    if (user != null) client.auth.startAutoRefresh();
    _scheduleSyncCheck();
    if (_resumeWrite && syncEnabled) _schedule();
    _resumeWrite = false;
    if (hasPending) portableChanged();
    final lastPull = _lastPull;
    if (lastPull == null ||
        clock.now().difference(lastPull) >= const Duration(minutes: 1)) {
      unawaited(refresh());
    } else if (_cache()?['baseline'] case final Map baseline when syncEnabled) {
      if (!portableSettingsEqual(
        Map<String, Object?>.from(baseline),
        portableSettings(_readSettings()),
      )) {
        _schedule();
      }
    }
  }

  Future<void> refresh() async {
    if (user == null || initializing || _disposed) return;
    final running = _activeRefresh;
    if (running != null) {
      _syncAgain = true;
      return running.future;
    }
    // A manual sync or a pull at the end of the write interval also
    // covers the timers already scheduled for this snapshot.
    _syncCheck?.cancel();
    _timer?.cancel();
    _resumeWrite = false;
    final done = _activeRefresh = Completer<void>();
    try {
      do {
        _syncAgain = false;
        final owner = user?.id;
        if (owner == null) break;
        try {
          await _settings.ready;
          for (var attempt = 0; attempt < 2 && !_disposed; attempt++) {
            try {
              await _sync(owner);
              break;
            } on PostgrestException catch (error) {
              if (error.code == 'PT429') {
                await _delayWrites(owner, _WriteResult.quotaReached);
                if (!_disposed && user?.id == owner && syncEnabled) _schedule();
              }
              if (attempt == 1 || error.code != 'PT409') rethrow;
            }
          }
          if (user?.id == owner) syncError = false;
        } on Object {
          if (user?.id == owner) {
            syncError = true;
            _ageRecheck?.cancel();
          }
        }
      } while (_syncAgain && !_disposed);
    } finally {
      _activeRefresh = null;
      done.complete();
      _scheduleSyncCheck();
      _notify();
    }
  }

  Future<void> _sync(String owner) async {
    if (user?.id != owner) return;
    final epoch = _syncEpoch;
    final local = portableSettings(_readSettings());
    final prefs = _preferences;
    final scope = workspace?.call();
    final views = viewsEnabled && prefs != null && scope != null
        ? LibraryViewSettings(
            prefs,
            owner,
            scope,
            openTabs?.call() ?? {},
            includeAniList: true,
          )
        : null;
    ViewValues initial = {};
    if (views != null) {
      await writeLibraryPreferences(() async {
        initial = views.read();
      });
      if (_disposed || user?.id != owner || epoch != _syncEpoch) return;
    }
    final snapshot = await client.account();
    if (_disposed || user?.id != owner || epoch != _syncEpoch) return;
    _lastPull = clock.now();
    account = snapshot;
    if (snapshot['age'] != 'adult_self_attested' && _tmdbAdultOptIn) {
      _tmdbAdultOptIn = false;
      if (DistributionProfile.current.remembersAdultOptIn) {
        unawaited(_rememberAdultOptIn(owner, false));
      }
    }
    _scheduleAgeRecheck();
    if (!syncEnabled || snapshot['settings_enabled'] != true) return;

    var remote = Map<String, Object?>.from(snapshot['settings'] as Map);
    final revision = snapshot['revision'] as int;
    final cache = _cache();
    final baseline = cache?['owner'] == owner ? (cache?['baseline']) : null;
    final proposed = baseline is Map
        ? preferenceDelta(Map<String, Object?>.from(baseline), local)
        : revision == 0
        ? local
        : const <String, Object?>{};
    final delta = Map<String, Object?>.of(proposed)
      ..removeWhere(
        (key, value) =>
            remote[key] == value ||
            (baseline is Map && baseline[key] != remote[key]),
      );

    final savedViews = cache?['viewBaseline'];
    final viewBaseline = savedViews is Map ? ViewValues.from(savedViews) : null;
    var cloud = snapshot['view_settings'];
    if (snapshot['anilist_views'] != 1 && views != null) {
      initial.removeWhere((k, _) => views.aniField(k) != null);
    }
    if (views != null &&
        viewBaseline != null &&
        cloud is Map &&
        workspace?.call() == scope) {
      delta.addAll(
        views.changes(viewBaseline, initial, ViewValues.from(cloud)),
      );
    }

    if (portableEnabled && snapshot['portable_enabled'] == true) {
      await _syncPortable(
        owner,
        epoch,
        // Alternate when both queues stay busy, so neither one starves.
        settingsFirst: delta.isNotEmpty && _preferSettings,
        hasScopedAniList:
            views != null &&
            snapshot['anilist_views'] == 1 &&
            scope!.startsWith('anilist:'),
      );
      if (_disposed || user?.id != owner || epoch != _syncEpoch) return;
    }

    if (delta.isNotEmpty) {
      if (!_canWrite) {
        _schedule();
        return;
      }
      final accepted = await client.updateSettings(owner, revision, delta);
      await _delayWrites(owner, _WriteResult.settings);
      if (_disposed || user?.id != owner || !syncEnabled) return;
      cloud = accepted['view_settings'];
      remote = Map<String, Object?>.from(accepted['settings'] as Map);
      if (epoch != _syncEpoch) {
        // Keep the new consent and any newer edits. Only advance the
        // baselines of keys that this request successfully wrote.
        final latest = _cache();
        if (latest == null || latest['owner'] != owner) return;
        // The first upload has no previous baseline. View consent, in
        // contrast, must never be recreated by a late response.
        latest['baseline'] ??= Map.of(remote);
        for (final key in delta.keys) {
          final view = views?.handles(key) == true;
          final values = latest[view ? 'viewBaseline' : 'baseline'];
          final source = view ? cloud : remote;
          if (values is! Map || source is! Map) continue;
          if (source.containsKey(key)) {
            values[key] = source[key];
          } else {
            values.remove(key);
          }
        }
        await prefs?.setString(_cacheKey, jsonEncode(latest));
        _syncAgain = true;
        return;
      }
    }

    final current = portableSettings(_readSettings());
    final duringSync = preferenceDelta(local, current);
    final updates = preferenceDelta(current, remote);
    updates.removeWhere((key, _) => duringSync.containsKey(key));
    _apply(updates);
    bool valid() => !_disposed && epoch == _syncEpoch && user?.id == owner;
    if (views != null &&
        viewBaseline != null &&
        cloud is Map &&
        workspace?.call() == scope) {
      final next = ViewValues.from(cloud);
      await writeLibraryPreferences(() async {
        bool libraryChanged = false;
        bool languagesChanged = false;
        for (final key in {...initial.keys, ...next.keys}) {
          if (!valid() || workspace?.call() != scope) return;
          if (!views.handles(key) || next[key] == initial[key]) continue;
          // A user edit while the request was in flight wins on the next pass.
          if (views.readField(key) != initial[key]) continue;
          await views.apply(key, next[key]);
          if (!valid() || workspace?.call() != scope) return;
          final field = views.aniField(key);
          if (field == 'aniLanguage' && next[key] is String) {
            _settings.setAniListTitleLanguage(next[key] as String);
          } else if (field == 'aniPage' && next[key] is String) {
            _settings.setAniListLibraryDefaultPage(
              AniListLibraryDefaultPage.values.byName(next[key] as String),
            );
          } else if (field == 'aniProgress') {
            invalidatePlayer?.call();
          }
          if (key == 'searchLanguages') {
            languagesChanged = true;
          } else {
            libraryChanged = true;
          }
        }
        if (!valid()) return;
        viewBaseline.removeWhere((key, _) => views.handles(key));
        viewBaseline.addEntries(
          next.entries.where((e) => views.handles(e.key)),
        );
        _restoringViews = true;
        try {
          if (languagesChanged) invalidateLanguages?.call();
          if (libraryChanged) invalidateLibrary?.call();
        } finally {
          _restoringViews = false;
        }
      });
    }
    if (!valid()) return;
    await _preferences?.setString(
      _cacheKey,
      jsonEncode({
        'owner': owner,
        'baseline': remote,
        'viewBaseline': ?viewBaseline,
        if (!portableEnabled ||
            (snapshot['portable_enabled'] == true && !hasPending))
          'lastSync': clock.now().toUtc().toIso8601String()
        else
          'lastSync': ?cache?['lastSync'],
      }),
    );
    if (!_disposed &&
        _foreground &&
        epoch == _syncEpoch &&
        duringSync.isNotEmpty) {
      _schedule();
    }
  }

  void _apply(Map<String, Object?> updates) {
    _applying = true;
    try {
      for (final entry in updates.entries) {
        switch (entry.key) {
          case 'theme':
            _settings.setThemeMode(
              AppThemeMode.values.byName(entry.value as String? ?? 'system'),
            );
          case 'startup':
            _settings.setStartupPage(
              AppStartupPage.fromName(entry.value as String?),
            );
          case 'compact':
            _settings.setCompactMode(entry.value == true);
          case 'cards':
            _settings.setCompactCards(entry.value == true);
          case 'accent':
            final value = entry.value as String?;
            _settings.setAccentColor(
              value == null
                  ? _defaultSettings.accentColor
                  : Color(int.parse(value, radix: 16)),
            );
        }
      }
    } finally {
      _applying = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _syncCheck?.cancel();
    for (final sync in _connectionSyncs) {
      sync.dispose();
    }
    _timer?.cancel();
    _ageSessionExpiry?.cancel();
    _ageRecheck?.cancel();
    unawaited(_links?.cancel());
    unawaited(_authEvents?.cancel());
    unawaited(client.dispose());
    super.dispose();
  }
}
