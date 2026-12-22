import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/legacy_js_addon_clipboard.dart';
import '../data/legacy_js_addon_store.dart';
import '../data/legacy_js_runtime.dart';
import '../domain/legacy_js_models.dart';
import 'legacy_addon_access.dart';

final legacyJsAddonStoreProvider = Provider<LegacyJsAddonStore>((Ref ref) {
  return LegacyJsAddonStore();
});

final legacyJsAddonClipboardProvider = Provider<LegacyJsAddonClipboardReader>((
  Ref ref,
) {
  return const LegacyJsAddonClipboardReader();
});

final legacyJsRuntimeProvider = Provider<LegacyJsRuntime>((Ref ref) {
  final LegacyJsRuntime runtime = LegacyJsRuntime(
    store: ref.watch(legacyJsAddonStoreProvider),
    canExecute: (String addonId) =>
        ref.read(legacyAddonAccessProvider).value?.allows(addonId) == true &&
        ref.read(legacyJsAddonsProvider).byId(addonId)?.enabled == true,
  );
  ref.listen(legacyAddonAccessProvider, (previous, next) {
    if (previous?.value?.enabled == true && next.value?.enabled != true) {
      runtime.invalidateAll();
    }
  });
  ref.onDispose(runtime.invalidateAll);
  return runtime;
});

final legacyJsAddonsProvider =
    NotifierProvider<LegacyJsAddonsController, LegacyJsAddonsState>(
      LegacyJsAddonsController.new,
    );

class LegacyJsAddonsState {
  const LegacyJsAddonsState({
    this.installed = const <LegacyJsInstalledAddon>[],
    this.preview,
    this.loading = true,
    this.previewing = false,
    this.updating = false,
    this.autoUpdating = false,
    this.error,
  });

  final List<LegacyJsInstalledAddon> installed;
  final LegacyJsAddonPreview? preview;
  final bool loading;
  final bool previewing;
  final bool updating;
  final bool autoUpdating;
  final String? error;

  List<LegacyJsInstalledAddon> get enabled {
    return installed
        .where((LegacyJsInstalledAddon addon) => addon.enabled)
        .toList(growable: false);
  }

  List<LegacyJsInstalledAddon> get enabledOrdered {
    return installed
        .where((LegacyJsInstalledAddon addon) => addon.enabled)
        .toList(growable: false)
      ..sort(
        (LegacyJsInstalledAddon a, LegacyJsInstalledAddon b) =>
            a.order.compareTo(b.order),
      );
  }

  LegacyJsInstalledAddon? byId(String id) {
    for (final LegacyJsInstalledAddon addon in installed) {
      if (addon.id == id) {
        return addon;
      }
    }
    return null;
  }

  LegacyJsAddonsState copyWith({
    List<LegacyJsInstalledAddon>? installed,
    LegacyJsAddonPreview? preview,
    bool? loading,
    bool? previewing,
    bool? updating,
    bool? autoUpdating,
    String? error,
    bool clearPreview = false,
    bool clearError = false,
  }) {
    return LegacyJsAddonsState(
      installed: installed ?? this.installed,
      preview: clearPreview ? null : preview ?? this.preview,
      loading: loading ?? this.loading,
      previewing: previewing ?? this.previewing,
      updating: updating ?? this.updating,
      autoUpdating: autoUpdating ?? this.autoUpdating,
      error: clearError ? null : error ?? this.error,
    );
  }
}

class LegacyJsAddonsController extends Notifier<LegacyJsAddonsState> {
  Future<void>? _pendingLoad;

  @override
  LegacyJsAddonsState build() {
    _pendingLoad = Future.microtask(() => _load(autoUpdate: true));
    return const LegacyJsAddonsState();
  }

  Future<void> ensureLoaded() => _pendingLoad ?? Future.value();

  Future<void> load({bool autoUpdate = false}) =>
      _pendingLoad = _load(autoUpdate: autoUpdate);

  Future<void> _load({required bool autoUpdate}) async {
    if (!ref.mounted) return;
    state = state.copyWith(loading: true, clearError: true);
    try {
      final LegacyJsAddonStore store = ref.read(legacyJsAddonStoreProvider);
      final List<LegacyJsInstalledAddon> installed = await store
          .loadInstalled();
      if (!ref.mounted) return;
      state = state.copyWith(installed: installed, loading: false);
      if (!kIsWeb && autoUpdate && installed.isNotEmpty && _legacyEnabled) {
        unawaited(autoUpdateStale());
      }
    } on Object catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(loading: false, error: _friendlyError(error));
    }
  }

  Future<LegacyJsAddonPreview?> previewFromUrl(String url) async {
    state = state.copyWith(previewing: true, clearError: true);
    try {
      final LegacyJsAddonPreview preview = await ref
          .read(legacyJsAddonStoreProvider)
          .previewFromUrl(url);
      state = state.copyWith(preview: preview, previewing: false);
      return preview;
    } on Object catch (error) {
      state = state.copyWith(
        previewing: false,
        error: _friendlyError(error),
        clearPreview: true,
      );
      return null;
    }
  }

  Future<LegacyJsAddonPreview?> previewFromLocalFiles(
    LegacyJsLocalAddonFiles files,
  ) async {
    state = state.copyWith(previewing: true, clearError: true);
    try {
      final LegacyJsAddonPreview preview = await ref
          .read(legacyJsAddonStoreProvider)
          .previewFromLocalFiles(files);
      state = state.copyWith(preview: preview, previewing: false);
      return preview;
    } on Object catch (error) {
      state = state.copyWith(
        previewing: false,
        error: _friendlyError(error),
        clearPreview: true,
      );
      return null;
    }
  }

  Future<LegacyJsInstalledAddon?> installPreview(
    LegacyJsAddonPreview preview, {
    required bool acknowledged,
  }) async {
    state = state.copyWith(updating: true, clearError: true);
    try {
      _requireConsent(acknowledged);
      final LegacyJsInstalledAddon addon = await ref
          .read(legacyJsAddonStoreProvider)
          .installFromPreview(preview);
      await ref.read(legacyAddonAccessProvider.notifier).acknowledge([
        addon.id,
      ]);
      ref.read(legacyJsRuntimeProvider).invalidate(addon.id);
      await load();
      state = state.copyWith(updating: false, clearPreview: true);
      return addon;
    } on Object catch (error) {
      state = state.copyWith(updating: false, error: _friendlyError(error));
      return null;
    }
  }

  /// Previews and installs an addon directly from a manifest (or script) URL in
  /// one step. Used by the Sources browser where the URL is already known.
  Future<LegacyJsInstalledAddon?> installFromUrl(
    String url, {
    required bool acknowledged,
  }) async {
    state = state.copyWith(updating: true, clearError: true);
    try {
      _requireConsent(acknowledged);
      final LegacyJsAddonStore store = ref.read(legacyJsAddonStoreProvider);
      final LegacyJsAddonPreview preview = await store.previewFromUrl(url);
      final LegacyJsInstalledAddon addon = await store.installFromPreview(
        preview,
      );
      await ref.read(legacyAddonAccessProvider.notifier).acknowledge([
        addon.id,
      ]);
      ref.read(legacyJsRuntimeProvider).invalidate(addon.id);
      await load();
      state = state.copyWith(updating: false, clearPreview: true);
      return addon;
    } on Object catch (error) {
      state = state.copyWith(updating: false, error: _friendlyError(error));
      return null;
    }
  }

  Future<void> setEnabled(String id, bool enabled) async {
    final LegacyJsAddonStore store = ref.read(legacyJsAddonStoreProvider);
    final LegacyJsInstalledAddon addon = await store.setEnabled(id, enabled);
    ref.read(legacyJsRuntimeProvider).invalidate(id);
    _patch(addon);
  }

  Future<void> updateAddon(String id) async {
    final LegacyJsInstalledAddon? addon = state.byId(id);
    if (addon == null) {
      return;
    }
    state = state.copyWith(updating: true, clearError: true);
    try {
      final LegacyJsInstalledAddon updated = await ref
          .read(legacyJsAddonStoreProvider)
          .update(addon);
      ref.read(legacyJsRuntimeProvider).invalidate(id);
      _patch(updated);
    } finally {
      state = state.copyWith(updating: false);
    }
  }

  Future<void> updateAll() async {
    if (!_legacyEnabled) return;
    state = state.copyWith(updating: true, clearError: true);
    try {
      final List<LegacyJsInstalledAddon> updated = await ref
          .read(legacyJsAddonStoreProvider)
          .updateAll(enabledOnly: true);
      ref.read(legacyJsRuntimeProvider).invalidateAll();
      state = state.copyWith(installed: updated, updating: false);
    } on Object catch (error) {
      state = state.copyWith(updating: false, error: _friendlyError(error));
    }
  }

  Future<String> exportInstalledJson() {
    return ref.read(legacyJsAddonStoreProvider).exportInstalledJson();
  }

  Future<LegacyJsAddonImportResult> importInstalledJson(String raw) async {
    state = state.copyWith(updating: true, clearError: true);
    try {
      final LegacyJsAddonImportResult result = await ref
          .read(legacyJsAddonStoreProvider)
          .importInstalledJson(raw);
      ref.read(legacyJsRuntimeProvider).invalidateAll();
      final List<LegacyJsInstalledAddon> installed = await ref
          .read(legacyJsAddonStoreProvider)
          .loadInstalled();
      state = state.copyWith(
        installed: installed,
        updating: false,
        error: result.hasFailures ? result.failures.take(3).join('\n') : null,
        clearError: !result.hasFailures,
      );
      return result;
    } on Object catch (error) {
      state = state.copyWith(updating: false, error: _friendlyError(error));
      rethrow;
    }
  }

  Future<void> autoUpdateStale() async {
    if (state.autoUpdating || !_legacyEnabled) {
      return;
    }
    state = state.copyWith(autoUpdating: true);
    try {
      final List<LegacyJsInstalledAddon> updated = await ref
          .read(legacyJsAddonStoreProvider)
          .updateAll(onlyStale: true, enabledOnly: true);
      ref.read(legacyJsRuntimeProvider).invalidateAll();
      state = state.copyWith(installed: updated, autoUpdating: false);
    } on Object catch (error) {
      state = state.copyWith(autoUpdating: false, error: _friendlyError(error));
    }
  }

  Future<void> reorder(int oldIndex, int newIndex) async {
    await ref.read(legacyJsAddonStoreProvider).reorder(oldIndex, newIndex);
    await load();
  }

  Future<void> remove(String id) async {
    state = state.copyWith(updating: true, clearError: true);
    try {
      await ref.read(legacyJsAddonStoreProvider).remove(id);
      ref.read(legacyJsRuntimeProvider).invalidate(id);
      final List<LegacyJsInstalledAddon> installed = await ref
          .read(legacyJsAddonStoreProvider)
          .loadInstalled();
      state = state.copyWith(installed: installed, updating: false);
    } on Object catch (error) {
      state = state.copyWith(updating: false, error: _friendlyError(error));
    }
  }

  void clearPreview() {
    state = state.copyWith(clearPreview: true, clearError: true);
  }

  void _patch(LegacyJsInstalledAddon addon) {
    final List<LegacyJsInstalledAddon> installed = <LegacyJsInstalledAddon>[
      for (final LegacyJsInstalledAddon current in state.installed)
        current.id == addon.id ? addon : current,
    ];
    state = state.copyWith(installed: installed);
  }

  bool get _legacyEnabled =>
      ref.read(legacyAddonAccessProvider).value?.enabled == true;

  void _requireConsent(bool acknowledged) {
    if (!legacyAddonBuildAvailable || !acknowledged) {
      throw const LegacyJsAddonException(
        'Legacy addon installation requires explicit acknowledgment.',
      );
    }
  }

  String _friendlyError(Object error) {
    if (error is LegacyJsAddonException) {
      return error.message;
    }
    return error.toString();
  }
}
