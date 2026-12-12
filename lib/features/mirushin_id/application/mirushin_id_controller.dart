import 'dart:async';
import 'dart:convert';

import 'package:app_links/app_links.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';

import '../../../core/content/distribution_profile.dart';
import '../../settings/application/settings_state.dart';
import '../data/mirushin_id_client.dart';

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
  ref.listen(settingsProvider, (previous, next) {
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
  );
  ref.onDispose(() {
    lifecycle.dispose();
    controller.dispose();
  });
  unawaited(controller.initialize());
  return controller;
});

const _defaultSettings = SettingsState();

Map<String, Object?> portableSettings(SettingsState settings) => {
  if (settings.themeMode != _defaultSettings.themeMode)
    'theme': settings.themeMode.name,
  if (settings.startupPage != _defaultSettings.startupPage)
    'startup': settings.startupPage.name,
  if (settings.compactMode) 'compact': true,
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

class MirushinIdController extends ChangeNotifier {
  MirushinIdController(this.client, this._settings, this._readSettings);

  static const _cacheKey = 'mirushinId.sync.v1';
  static const _debounce = Duration(seconds: 8);
  static const _writeInterval = Duration(minutes: 3);
  static const _ageRevalidationInterval = Duration(minutes: 15);

  final MirushinIdClient client;
  final SettingsController _settings;
  final SettingsState Function() _readSettings;

  SharedPreferences? _preferences;
  StreamSubscription<AuthState>? _authEvents;
  StreamSubscription<Uri>? _links;
  Timer? _timer;
  Timer? _ageSessionExpiry;
  Timer? _ageRecheck;
  DateTime? _lastPull;
  DateTime? _lastWrite;
  bool _applying = false;
  bool _syncRunning = false;
  bool _syncAgain = false;
  bool _disposed = false;
  bool _foreground = true;
  String? _owner;

  bool initializing = true;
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
      DateTime.now().difference(_lastPull!) < _ageRevalidationInterval &&
      user?.emailConfirmedAt != null &&
      (client.auth.currentSession?.expiresAt ?? 0) * 1000 >
          DateTime.now().millisecondsSinceEpoch &&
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
    final delay = pull.add(_ageRevalidationInterval).difference(DateTime.now());
    _ageRecheck = Timer(delay, () {
      _notify();
      unawaited(refresh());
    });
  }

  Future<void> initialize() async {
    _authEvents = client.auth.onAuthStateChange.listen(
      (event) {
        _watchAgeSessionExpiry();
        if (event.event != AuthChangeEvent.initialSession) _safePersist();
        if (_owner == user?.id) {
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
      _links = AppLinks().uriLinkStream.listen((uri) {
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
    _owner = user?.id;
    final owner = _owner;
    _tmdbAdultOptIn =
        owner != null &&
        DistributionProfile.current.remembersAdultOptIn &&
        _preferences?.getBool(_adultPreferenceKey(owner)) == true;
    _ageRecheck?.cancel();
    account = null;
    syncError = false;
    _lastPull = null;
    _lastWrite = null;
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
    final remaining = expires.difference(DateTime.now());
    if (remaining > Duration.zero) {
      _ageSessionExpiry = Timer(remaining, () {
        _notify();
      });
    }
  }

  void _safePersist() {
    unawaited(
      client.saveSession().catchError((Object error) {
        storageError = true;
        _notify();
      }),
    );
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

  void localSettingsChanged() {
    if (syncEnabled && !_applying) _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    final remaining = _lastWrite
        ?.add(_writeInterval)
        .difference(DateTime.now());
    final delay = remaining != null && remaining > _debounce
        ? remaining
        : _debounce;
    _timer = Timer(delay, () => unawaited(refresh()));
  }

  void pause() {
    _foreground = false;
    _timer?.cancel();
    _ageRecheck?.cancel();
    client.auth.stopAutoRefresh();
  }

  void resume() {
    _foreground = true;
    _scheduleAgeRecheck();
    if (user != null) client.auth.startAutoRefresh();
    if (_lastPull == null ||
        DateTime.now().difference(_lastPull!) >= const Duration(minutes: 1)) {
      unawaited(refresh());
    }
  }

  Future<void> refresh() async {
    final owner = user?.id;
    if (owner == null || initializing || _disposed) return;
    if (_syncRunning) {
      _syncAgain = true;
      return;
    }
    _syncRunning = true;
    try {
      await _settings.ready;
      for (var attempt = 0; attempt < 2 && !_disposed; attempt++) {
        try {
          await _sync(owner);
          break;
        } on PostgrestException catch (error) {
          if (attempt == 1 || error.code != 'PT409') rethrow;
        }
      }
      if (user?.id == owner) syncError = false;
    } on Object {
      if (user?.id == owner) {
        syncError = true;
        _ageRecheck?.cancel();
      }
    } finally {
      _syncRunning = false;
      _notify();
      if (_syncAgain && !_disposed) {
        _syncAgain = false;
        unawaited(refresh());
      }
    }
  }

  Future<void> _sync(String owner) async {
    if (user?.id != owner) return;
    final local = portableSettings(_readSettings());
    final snapshot = await client.account();
    if (_disposed || user?.id != owner) return;
    _lastPull = DateTime.now();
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
      ..removeWhere((key, value) => remote[key] == value);

    if (delta.isNotEmpty) {
      final lastWrite = _lastWrite;
      if (lastWrite != null &&
          DateTime.now().difference(lastWrite) < _writeInterval) {
        _schedule();
        return;
      }
      final accepted = await client.updateSettings(owner, revision, delta);
      if (_disposed || user?.id != owner || !syncEnabled) return;
      _lastWrite = DateTime.now();
      remote = Map<String, Object?>.from(accepted['settings'] as Map);
    }

    final current = portableSettings(_readSettings());
    final duringSync = preferenceDelta(local, current);
    final updates = preferenceDelta(current, remote);
    updates.removeWhere((key, _) => duringSync.containsKey(key));
    _apply(updates);
    await _preferences?.setString(
      _cacheKey,
      jsonEncode({'owner': owner, 'baseline': remote}),
    );
    if (duringSync.isNotEmpty) _schedule();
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
    _timer?.cancel();
    _ageSessionExpiry?.cancel();
    _ageRecheck?.cancel();
    unawaited(_links?.cancel());
    unawaited(_authEvents?.cancel());
    unawaited(client.dispose());
    super.dispose();
  }
}
