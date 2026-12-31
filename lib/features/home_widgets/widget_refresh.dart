part of 'widget_bridge.dart';

int _visibleMask(Set<HomeKind> active, WidgetPrefs prefs) => active.fold<int>(
  0,
  (mask, kind) =>
      prefs[kind]?.private == true ? mask : mask | (1 << kind.index),
);

// Prioritise one hero per widget before filling the rest of each shelf.
Set<String> _artworkIds(WidgetData data) {
  final rows = data.values
      .cast<WidgetData>()
      .map((card) => card['items'] as List)
      .toList();
  return <String>{
    for (var index = 0; index < 12; index++)
      for (final row in rows)
        if (row.length > index && row[index]['image'] != '')
          row[index]['image'] as String,
  }.take(18).toSet();
}

Future<bool> _saveWidgets(
  String json,
  Map<String, Uint8List> images, {
  required bool force,
}) async =>
    await _hostReply(
      homeWidgetChannel.invokeMethod<bool>('update', {
        'json': json,
        'images': images,
        'force': force,
      }),
    ) ==
    true;

// Both a suspended UI engine and a short-lived background engine use the
// normal widget providers. Neither can rely on a frame, a resume event or
// the UI debounce timer to finish the write before the OS reclaims it.
Future<bool> _refreshInPlace(
  Ref ref,
  bool russian,
  bool Function()? current,
  bool headless,
) async {
  var cancelled = false;
  bool live() => !cancelled && ref.mounted && (current?.call() ?? true);
  final subscriptions = <void Function()>[];
  var outOfTime = false;
  final sourcesDeadline = Timer(
    const Duration(seconds: 4),
    () => outOfTime = true,
  );

  Future<bool> run() async {
    ref.invalidate(activeWidgetsProvider);
    subscriptions.add(ref.listen(widgetTargetsProvider, (_, _) {}).close);
    try {
      await ref.read(activeWidgetsProvider.future);
    } on Object {
      // The Mac gallery can fail even when manual updates are enabled.
      if (defaultTargetPlatform != TargetPlatform.macOS) rethrow;
    }
    if (!live()) return false;
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      await ref.read(macWidgetUpdatesProvider.future);
      if (!live()) return false;
    }
    final active = ref.read(widgetTargetsProvider).asData?.value;
    if (active == null || !active.any((k) => k != HomeKind.shortcuts)) {
      return false;
    }
    final prefs = await ref.read(widgetPrefsProvider.future);
    if (!live()) return false;
    final access = await ref.read(widgetAccessProvider.future);
    if (!live()) return false;
    // Capture the settled policy, including the user's saved visibility settings.
    await ref.read(contentSafetyPreferencesProvider.future);
    if (!live()) return false;
    subscriptions.add(ref.listen(_widgetIdentityProvider, (_, _) {}).close);
    final identity = ref.read(_widgetIdentityProvider);
    bool valid() =>
        live() &&
        ref.read(_widgetIdentityProvider) == identity &&
        ref.read(widgetPrefsProvider).asData?.value == prefs &&
        ref.read(widgetAccessProvider).asData?.value == access &&
        setEquals(ref.read(widgetTargetsProvider).asData?.value, active);
    _refreshSources(ref);
    final source = homeSnapshotProvider((
      mask: _visibleMask(active, prefs),
      russian: russian,
    ));
    ref.invalidate(source);
    final subscription = ref.listen(source, (_, _) {});
    subscriptions.add(subscription.close);
    var snapshot = subscription.read();
    // Explicit reads also flush dependencies when Riverpod's frame scheduler
    // is paused. Do not replace an existing card with a loading placeholder.
    while (snapshot.waitingForLibrary || snapshot.pendingSources.isNotEmpty) {
      if (outOfTime) break;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (!valid()) return false;
      snapshot = subscription.read();
    }
    if (snapshot.waitingForLibrary || snapshot.libraryError || !valid()) {
      return false;
    }
    // The UI can reuse incomplete cards in its verified privacy scope.
    // A headless engine lacks session-only policy signals. Its fallback keys
    // can differ, so it must not overwrite a complete snapshot on failure.
    if (headless &&
        (snapshot.pendingSources.isNotEmpty ||
            snapshot.failedSources.isNotEmpty)) {
      return false;
    }
    if (active
        .where((k) => k != HomeKind.shortcuts)
        .every(
          (k) =>
              snapshot.pendingSources.contains(k) ||
              snapshot.failedSources.contains(k),
        )) {
      return false;
    }
    final data = snapshot.build(
      active,
      prefs,
      scope: (
        workspace: identity.workspace.workspaceId,
        owner: identity.owner,
        viewer: identity.viewer,
      ),
    );
    final images = <String, Uint8List>{};
    // Existing referenced artwork is retained by the native snapshot store.
    // Give new hero images a short opportunity to join this same write.
    await Future.wait(
      _artworkIds(data).take(4).map((id) async {
        final image = await artworkThumbnail(snapshot.artwork[id]!);
        if (image != null && live()) images[id] = image;
      }),
    ).timeout(const Duration(milliseconds: 1200), onTimeout: () => []);
    if (!valid() || !identical(subscription.read(), snapshot)) return false;
    final commitLinks = access.prepare(identity.owner, data);
    if (!await _saveWidgets(jsonEncode(data), Map.of(images), force: true)) {
      return false;
    }
    if (!valid()) return false;
    return commitLinks();
  }

  try {
    return await run().timeout(const Duration(seconds: 6));
  } on Object {
    // A failed lookup, locked storage or a slow network leaves the last
    // verified snapshot intact. Never fall back to launching the activity.
    return false;
  } finally {
    cancelled = true;
    sourcesDeadline.cancel();
    for (final close in subscriptions.reversed) {
      close();
    }
  }
}
