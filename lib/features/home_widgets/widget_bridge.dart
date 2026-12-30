import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/artwork_cache_manager.dart';
import '../library/application/canonical_library_repository.dart';
import '../metadata/application/metadata_content_policy.dart';
import '../profile/application/anilist_profile_provider.dart';
import '../settings/application/content_safety_preferences.dart';
import '../settings/application/settings_state.dart';
import '../watch/application/resume_choice.dart';
import 'widget_data.dart';
import 'widget_kind.dart';
import 'widget_resume.dart';
import 'widget_sources.dart';

export 'widget_kind.dart' show homeWidgetChannel;

part 'widget_refresh.dart';

Future<T> _hostReply<T>(Future<T> reply) =>
    defaultTargetPlatform == TargetPlatform.macOS
    ? reply.timeout(const Duration(seconds: 10))
    : reply;

final activeWidgetsProvider = FutureProvider.autoDispose<Set<HomeKind>>(
  (ref) async {
    if (!supportsHomeWidgets) return {};
    await ref.watch(settingsProvider.notifier).ready;
    if (!ref.mounted) return {};
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      // The desktop gallery can add the first widget without a resume event.
      // Recheck only the installed kinds, leaving the data refresh on its own clock.
      final timer = Timer(const Duration(minutes: 1), ref.invalidateSelf);
      ref.onDispose(timer.cancel);
    }
    final list = await _hostReply(
      homeWidgetChannel.invokeListMethod<String>('active'),
    );
    return HomeKind.values.where((k) => list?.contains(k.name) == true).toSet();
  },
  retry: (count, error) => defaultTargetPlatform == TargetPlatform.macOS
      ? null // One-minute discovery already retries. Let manual updates run now.
      : ProviderContainer.defaultRetry(count, error),
);

// Keep the actual installed count separate from explicitly requested updates.
// Never infer consent to export the entire library from a discovery failure.
final widgetTargetsProvider = Provider.autoDispose<AsyncValue<Set<HomeKind>>>((
  ref,
) {
  final detected = ref.watch(activeWidgetsProvider);
  if (defaultTargetPlatform != TargetPlatform.macOS || !supportsHomeWidgets) {
    return detected;
  }
  final manual = ref.watch(macWidgetUpdatesProvider);
  if (manual.isLoading || detected.isLoading) return const AsyncLoading();
  final enabled = manual.asData?.value;
  if (enabled == null || enabled.isEmpty) return detected;
  // A macOS gallery lookup can fail while manual updates still work. Don't
  // interpret a partial response as removal of the other installed kinds.
  return AsyncData({...?detected.value, ...enabled});
});

final widgetWriteFailedProvider = NotifierProvider<WidgetFailure, bool>(
  WidgetFailure.new,
);

class WidgetFailure extends Notifier<bool> {
  @override
  bool build() => false;
  void report(bool failed) => state = failed;
}

final widgetRefreshProvider = NotifierProvider<WidgetRefresh, int>(
  WidgetRefresh.new,
);

class WidgetRefresh extends Notifier<int> {
  @override
  int build() => 0;
  final _sinceRefresh = Stopwatch()..start();

  Future<bool> refreshInPlace({
    required bool russian,
    bool Function()? current,
    bool headless = false,
  }) => _refreshInPlace(ref, russian, current, headless);

  void refresh({bool force = true}) {
    if (force || _sinceRefresh.elapsed >= const Duration(minutes: 1)) {
      _refreshSources(ref);
      _sinceRefresh.reset();
    }
    ref.invalidate(activeWidgetsProvider);
    ref.invalidate(homeSnapshotProvider);
    if (force) state++;
  }
}

void _refreshSources(Ref ref) {
  final pinned = ref.read(widgetTargetsProvider).asData?.value;
  if (pinned == null || pinned.isEmpty) return;
  final prefs = ref.read(widgetPrefsProvider).asData?.value;
  if (prefs == null) return;
  WidgetOptions options(HomeKind k) => prefs[k] ?? const WidgetOptions();
  final active = pinned.where((k) => !options(k).private);
  if (active.any((k) => options(k).needsEvents(k))) {
    ref.invalidate(widgetEventsProvider);
  }
  if (active.any((k) => options(k).needsProfile(k)) &&
      ref.read(aniListSignedInProvider)) {
    ref.invalidate(aniListViewerProfileProvider);
  }
  if (active.contains(HomeKind.feed) && ref.read(aniListSignedInProvider)) {
    final viewer = ref.read(aniListViewerIdProvider);
    if (viewer != null) {
      ref.invalidate(aniListActivitiesProvider(widgetFeedQuery(viewer)));
    }
  }
  if (active.any((k) => k.favouriteKind != null)) {
    ref.invalidate(widgetFavouritePageProvider);
  }
  if (active.any(
    (k) => k.isSchedule && options(k).schedule == WidgetSchedule.all,
  )) {
    ref.invalidate(widgetCalendarProvider);
  }
}

final _widgetIdentityProvider = Provider.autoDispose(
  (ref) => (
    workspace: ref.watch(libraryWorkspaceScopeProvider),
    owner: ref.watch(resumeChoicesProvider).owner,
    signedIn: ref.watch(aniListSignedInProvider),
    viewer: ref.watch(aniListViewerIdProvider),
    policy: ref.watch(metadataContentPolicyProvider),
  ),
);

class HomeWidgetBridge extends ConsumerStatefulWidget {
  const HomeWidgetBridge({super.key});
  @override
  ConsumerState<HomeWidgetBridge> createState() => _BridgeState();
}

class _BridgeState extends ConsumerState<HomeWidgetBridge> {
  late final AppLifecycleListener lifecycle;
  Timer? _debounce;
  Timer? _clock;
  Object? _scope;
  bool _cleared = false;
  int _version = 0;
  String? _lastJson;
  int? _lastRefresh;
  final _images = <String, Uint8List>{};
  Future<void> _writes = Future.value();
  Future<void> _loads = Future.value();
  void Function()? _pending;
  bool _russian = false;
  Future<bool>? _manual;

  @override
  void initState() {
    super.initState();
    homeWidgetChannel.setMethodCallHandler((call) {
      if (call.method != 'refresh') throw MissingPluginException();
      return _manual ??= _refreshFromHost().whenComplete(() => _manual = null);
    });
    lifecycle = AppLifecycleListener(onResume: _resume, onHide: _hide);
    _scheduleClock();
  }

  Future<bool> _refreshFromHost() async {
    _debounce?.cancel();
    _pending = null;
    final version = ++_version;
    bool current() => mounted && version == _version;
    // A paused app receives platform messages but has no Flutter frames.
    // Drain the previous write before starting this independent refresh.
    try {
      await _writes.timeout(const Duration(seconds: 1));
    } on TimeoutException {
      return false;
    }
    if (!current()) return false;
    retryWidgetReads(ref);
    final refresh = ref.read(widgetRefreshProvider.notifier);
    final saved = await refresh.refreshInPlace(
      russian: _russian,
      current: current,
    );
    // The manual snapshot supersedes the previous automatic write. Keep
    // proof of an established scope if a later gallery lookup fails.
    if (current() && saved) _lastRefresh = null;
    return saved;
  }

  void _resume() {
    _scheduleClock();
    ref.read(widgetRefreshProvider.notifier).refresh(force: false);
  }

  void _scheduleClock() {
    _clock?.cancel();
    _clock = Timer.periodic(const Duration(minutes: 15), (_) {
      if (ref.read(widgetTargetsProvider).asData?.value.isNotEmpty ?? false) {
        ref.read(widgetRefreshProvider.notifier).refresh(force: false);
      }
    });
  }

  void _hide() {
    _clock?.cancel();
    _flush();
  }

  void _flush() {
    _debounce?.cancel();
    final pending = _pending;
    _pending = null;
    pending?.call();
  }

  // Serialise platform writes so an earlier async decode can never republish
  // private artwork after a workspace change or a privacy switch.
  void _write(
    int version,
    String json, {
    bool clear = false,
    bool force = false,
  }) {
    final images = clear
        ? <String, Uint8List>{}
        : Map<String, Uint8List>.of(_images);
    _writes = _writes.then((_) async {
      if (!clear && (!mounted || version != _version)) return;
      try {
        final saved = await _saveWidgets(json, images, force: force);
        if (mounted && version == _version) {
          ref.read(widgetWriteFailedProvider.notifier).report(saved != true);
          if (saved != true) _lastJson = null;
        }
      } on Object {
        if (mounted && version == _version) {
          _lastJson = null;
          ref.read(widgetWriteFailedProvider.notifier).report(true);
        }
      }
    });
  }

  void _clear() {
    _version++;
    _debounce?.cancel();
    _pending = null;
    _lastJson = null;
    _images.clear();
    ref.read(widgetAccessProvider).asData?.value.clear();
    _write(_version, '{}', clear: true);
  }

  void _publish(
    HomeSnapshot snapshot,
    Set<HomeKind> active,
    WidgetPrefs prefs,
    int refresh,
    WidgetCacheScope scope,
  ) {
    final data = snapshot.build(active, prefs, scope: scope);
    ref.read(widgetAccessProvider).requireValue.attach(scope.owner, data);
    final json = jsonEncode(data);
    if (_lastJson == json && _lastRefresh == refresh) return;
    _lastJson = json;
    final force = _lastRefresh != refresh && refresh > 0;
    _lastRefresh = refresh;
    final version = ++_version;
    final ids = _artworkIds(data);
    _images.removeWhere((key, _) => !ids.contains(key));
    _write(version, json, force: force);
    final urls = {for (final key in ids) key: snapshot.artwork[key]!};
    _loads = _loads.then((_) async {
      var changed = false;
      var total = _images.values.fold<int>(0, (n, b) => n + b.length);
      for (final entry in urls.entries) {
        if (!mounted || version != _version) return;
        if (_images.containsKey(entry.key)) continue;
        final image = await _thumbnail(entry.value);
        if (!mounted || version != _version) return;
        if (image == null || total + image.length > 6 * 1024 * 1024) continue;
        total += image.length;
        _images[entry.key] = image;
        if (!changed) _write(version, json);
        changed = true;
      }
      if (changed && urls.length > 1) _write(version, json);
    });
  }

  @override
  Widget build(BuildContext context) {
    _russian = Localizations.localeOf(context).languageCode == 'ru';
    final refresh = ref.watch(widgetRefreshProvider);
    final state = ref.watch(widgetTargetsProvider);
    final active = state.asData?.value;

    final access = ref.watch(widgetAccessProvider);
    final options = ref.watch(widgetPrefsProvider);
    // On cold start the temporary guest profile and default visibility do
    // not represent an account switch. Keep the tapped link valid until the
    // saved settings and the list of installed widgets have loaded.
    if (_scope == null && (state.isLoading || options.isLoading)) {
      return const SizedBox.shrink();
    }
    final identity = ref.watch(_widgetIdentityProvider);
    final scope = (
      identity,
      forPrivacy: HomeKind.values.fold<int>(
        0,
        (mask, k) => options.asData?.value[k]?.private == true
            ? mask | (1 << k.index)
            : mask,
      ),
    );
    final changed = _scope != null && _scope != scope;
    _scope = scope;
    // Discovery failures do not mean removal. Only keep a snapshot when
    // this process has established its owner and visibility settings.
    final unavailable =
        (state.hasError && _lastJson == null) ||
        options.hasError ||
        access.hasError ||
        (!state.isLoading && active?.isEmpty == true);
    if (changed || (unavailable && !_cleared)) {
      _clear();
      _cleared = true;
    }
    _debounce?.cancel();
    _pending = null;
    if (unavailable ||
        state.hasError ||
        active == null ||
        options.asData == null ||
        access.asData == null) {
      return const SizedBox.shrink();
    }
    _cleared = false;
    final prefs = options.requireValue;
    final mask = _visibleMask(active, prefs);
    final source = homeSnapshotProvider((mask: mask, russian: _russian));
    final snapshot = ref.watch(source);
    if (mask != 0) {
      ref.listen(widgetRefreshProvider, (_, _) => retryWidgetReads(ref));
    }
    // The local library supplies the visibility rules for every source.
    // A transient read failure is not an instruction to clear a known scope.
    if (snapshot.waitingForLibrary ||
        (snapshot.libraryError && _lastJson != null)) {
      return const SizedBox.shrink();
    }
    _pending = () {
      // onHide may flush between an account/visibility change and the next
      // Flutter frame. Never stamp an earlier snapshot with the new owner.
      if (_manual != null ||
          ref.read(_widgetIdentityProvider) != identity ||
          ref.read(widgetPrefsProvider).asData?.value != prefs ||
          ref.read(widgetAccessProvider).asData == null ||
          !identical(ref.read(source), snapshot)) {
        return;
      }
      _publish(snapshot, active, prefs, refresh, (
        workspace: identity.workspace.workspaceId,
        owner: identity.owner,
        viewer: identity.viewer,
      ));
    };
    _debounce = Timer(const Duration(milliseconds: 400), _flush);
    return const SizedBox.shrink();
  }

  @override
  void dispose() {
    homeWidgetChannel.setMethodCallHandler(null);
    lifecycle.dispose();
    _debounce?.cancel();
    _clock?.cancel();
    _version++;
    super.dispose();
  }
}

// Decode to a bounded size with the platform codec. Never hand an original,
// multi-megabyte poster or a remote URL to the widget process.
Future<Uint8List?> _thumbnail(String url) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    final file = await miruShinArtworkCacheManager
        .getSingleFile(url)
        .timeout(const Duration(seconds: 4));
    if (await file.length() > 10 * 1024 * 1024) return null;
    buffer = await ui.ImmutableBuffer.fromUint8List(await file.readAsBytes());
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final scale = math.min(
      1.0,
      420 / math.max(descriptor.width, descriptor.height),
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (descriptor.width * scale).round()),
      targetHeight: math.max(1, (descriptor.height * scale).round()),
    );
    image = (await codec.getNextFrame()).image;
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null || bytes.lengthInBytes > 640 * 1024) return null;
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  } on Object {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
