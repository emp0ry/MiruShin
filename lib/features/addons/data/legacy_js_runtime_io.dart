import 'dart:async';
import 'dart:convert';
import 'dart:io' as io show Cookie;
import 'dart:io' show Platform;
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' show Size;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_js/flutter_js.dart';

import '../application/cloudflare_challenge_service.dart';
import '../domain/legacy_js_models.dart';
import '../domain/legacy_js_parsers.dart';
import 'cloudflare_challenge.dart';
import 'legacy_js_addon_store.dart';
import 'legacy_js_title_page.dart';

class LegacyJsRuntime {
  LegacyJsRuntime({
    required LegacyJsAddonStore store,
    Dio? dio,
    String? webProxyUrl,
    bool Function(String addonId)? canExecute,
  }) : _store = store,
       _canExecute = canExecute,
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 16),
               receiveTimeout: const Duration(seconds: 28),
               followRedirects: true,
               validateStatus: (_) => true,
             ),
           );

  static const String _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Safari/537.36 MiruShin/1.0';

  static const int _maxBinaryBodyBytes = 256 * 1024;
  static const int _maxSearchBodyBytes = 96 * 1024;
  // Episode APIs can include many voiceover/player entries in one JSON body.
  static const int _maxBodyBytes = 8 * 1024 * 1024;
  static const Duration _appleCloudflareFailureCooldown = Duration(seconds: 30);

  final LegacyJsAddonStore _store;
  final bool Function(String addonId)? _canExecute;

  bool _allowed(String id) => _canExecute?.call(id) == true;

  void _requireAccess(String id) {
    if (!_allowed(id)) {
      throw const LegacyJsAddonException(
        'Legacy addon execution requires explicit acknowledgment.',
      );
    }
  }

  final Dio _dio;
  final CloudflareChallengeService _cf = CloudflareChallengeService.instance;
  final Map<String, _CloudflareWebViewSession> _cloudflareWebViewSessions =
      <String, _CloudflareWebViewSession>{};
  final Map<String, DateTime> _appleCloudflareSuppressedUntil =
      <String, DateTime>{};
  final Map<String, _LoadedLegacyJsModule> _loaded =
      <String, _LoadedLegacyJsModule>{};
  final List<String> _loadOrder = <String>[];
  Future<void> _jsTail = Future<void>.value();

  // Pending host->JS request bookkeeping. We never hand a Dart Future across the
  // flutter_js bridge (the `_dartToJs(Future)` -> promise-capability -> native
  // resolve-callback path is what corrupts QuickJS under heavy fetch load and
  // SIGSEGVs on Linux). Instead every async hop is a synchronous channel
  // message plus a pure-JS promise resolved later via `evaluate('__miruResolve...')`.
  int _reqSeq = 0;
  // Host authority comes from the serialized Dart call, never a script's
  // mutable global or claimed addon id. Discard results after the call ends.
  _LoadedLegacyJsModule? _activeModule;
  LegacyJsTitlePage? _titlePage;
  (_LoadedLegacyJsModule, LegacyJsTitlePage)? _pendingTitle;
  Timer? _titleExpiry;

  // Hold at most one private document between listing and selecting an
  // episode. Only the same loaded module and title can claim it, once.
  LegacyJsTitlePage? _takePendingTitle() {
    _titleExpiry?.cancel();
    _titleExpiry = null;
    final page = _pendingTitle?.$2;
    _pendingTitle = null;
    return page;
  }

  int _epoch = 0;
  bool _current(String id, int epoch) =>
      _activeModule != null &&
      identical(_loaded[id], _activeModule) &&
      epoch == _epoch &&
      !_activeModule!._disposed &&
      _allowed(id);

  // Active `_call` completers keyed by call id; completed by the synchronous
  // `MiruLegacyJsCallDone` channel message rather than `handlePromise`.
  final Map<String, Completer<String>> _pendingCalls =
      <String, Completer<String>>{};

  // Single shared QuickJS/JavaScriptCore context for all addon modules.
  // Created lazily and retained for normal operation because creating and
  // destroying per-addon contexts caused SIGSEGV in QuickJS on
  // Linux (the dispose path races with pending promise callbacks).
  JavascriptRuntime? _sharedRuntime;

  // Persistent QuickJS event-loop pump.
  //
  // flutter_js's QuickJS binding (QuickJsRuntime2) ships WITHOUT a running
  // event loop because its `dispatch()` has the `await for (port)` loop commented
  // out, so pending JS jobs only drain while `handlePromise`'s short-lived
  // 20ms timer is alive. The moment the awaited promise settles, that timer is
  // cancelled. Any background task an addon fired but didn't await (a
  // fire-and-forget `fetchv2`, a `setTimeout`) later completes on the Dart side
  // and re-enters QuickJS via the promise-resolve callback in
  // `_dartToJs(Future)`, which enqueues reaction jobs that nothing pumps.
  // Those stale jobs run interleaved with the next evaluation after GC has
  // moved/freed objects, jumping through a dangling function pointer -> SIGSEGV
  // (the libquickjs_c_bridge crash seen on Linux). JavaScriptCore on
  // iOS/macOS has its own internal microtask loop, so it never hits this.
  //
  // The fix is to be that event loop: continuously drain pending jobs for the
  // whole life of the runtime so every promise resolution runs promptly in a
  // consistent VM, exactly like JSC does internally. Only needed on the
  // QuickJS platforms; JSC drains itself.
  Timer? _pump;

  static bool get _usesQuickJs =>
      Platform.isLinux || Platform.isWindows || Platform.isAndroid;

  bool get _usesCloudflareBrowserTransport {
    if (kIsWeb) return false;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
      case TargetPlatform.windows:
        return true;
      case TargetPlatform.linux:
      case TargetPlatform.fuchsia:
        return false;
    }
  }

  bool get _usesAppleWebKit =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  JavascriptRuntime _runtime() {
    final JavascriptRuntime? existing = _sharedRuntime;
    if (existing != null) return existing;
    final JavascriptRuntime rt = getJavascriptRuntime(xhr: false);
    _installSharedBridge(rt);
    _sharedRuntime = rt;
    if (_usesQuickJs) {
      _pump ??= Timer.periodic(const Duration(milliseconds: 10), (_) {
        final JavascriptRuntime? r = _sharedRuntime;
        if (r == null) return;
        try {
          r.executePendingJob();
        } catch (_) {
          // A throw here must never crash the pump; the next tick retries.
        }
      });
    }
    return rt;
  }

  // Public API

  Future<List<LegacyJsSearchResult>> searchResults({
    required LegacyJsInstalledAddon addon,
    required String keyword,
    required String languageCode,
    required List<LegacyJsTitleVariant> titleVariants,
    bool Function()? shouldCancel,
  }) {
    return _serialized(() async {
      if (shouldCancel?.call() ?? false) {
        return const <LegacyJsSearchResult>[];
      }
      final Object? payload = await _call(
        addon: addon,
        functionNames: const <String>[
          'searchResults',
          'searchContent',
          'search',
          'searchAnime',
          'searchAnimes',
          'searchResult',
        ],
        args: <Object?>[keyword],
        settlePending: false,
      );
      return parseLegacyJsSearchResults(
        payload: payload,
        addonId: addon.id,
        addonName: addon.manifest.sourceName,
        languageCode: languageCode,
        query: keyword,
        titleVariants: titleVariants,
      );
    });
  }

  Future<Object?> readResource(
    LegacyJsInstalledAddon addon,
    String href, {
    required bool pages,
  }) => _serialized(
    () => _call(
      addon: addon,
      reader: true,
      functionNames: pages
          ? const ['extractPages', 'getPages', 'extractChapterPages']
          : const [
              'extractChapters',
              'getChapters',
              'extractChapterList',
              'getChapterList',
            ],
      args: [href],
      settlePending: false,
    ),
  );

  Future<LegacyJsSourceDetails> extractDetails({
    required LegacyJsInstalledAddon addon,
    required LegacyJsSearchResult result,
  }) {
    return _serialized(() async {
      final Object? payload = await _call(
        addon: addon,
        functionNames: const <String>[
          'extractDetails',
          'getContentData',
          'getDetails',
          'details',
        ],
        args: <Object?>[result.href],
        required: false,
      );
      return parseLegacyJsDetails(payload, result.title);
    });
  }

  Future<List<LegacyJsEpisode>> extractEpisodes({
    required LegacyJsInstalledAddon addon,
    required LegacyJsSearchResult result,
    bool Function()? shouldCancel,
  }) {
    return _serialized(() async {
      if (shouldCancel?.call() ?? false) {
        throw const LegacyJsAddonException('Stream resolution cancelled.');
      }
      _requireAccess(addon.id);
      final List<Object?> args = await _episodeCallArgs(addon, result);
      final Object? payload = await _call(
        addon: addon,
        functionNames: const <String>[
          'extractEpisodes',
          'extractChapters',
          'extractChapterList',
          'getChapters',
          'getChapterList',
          'getEpisodes',
          'episodes',
        ],
        args: args,
        settlePending: false,
        shouldCancel: shouldCancel,
      );
      final List<LegacyJsEpisode> episodes = parseLegacyJsEpisodes(payload);
      if (episodes.isNotEmpty) {
        return episodes;
      }
      return <LegacyJsEpisode>[
        LegacyJsEpisode(
          number: 1,
          href: result.href,
          title: result.title,
          image: result.image,
          description: '',
          duration: '',
        ),
      ];
    });
  }

  Future<LegacyJsResolvedStreams> extractStreams({
    required LegacyJsInstalledAddon addon,
    required LegacyJsEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) {
    return _serialized(() async {
      if (shouldCancel?.call() ?? false) {
        throw const LegacyJsAddonException('Stream resolution cancelled.');
      }
      final List<Object?> args = <Object?>[
        episode.href,
        if (voiceover != null && voiceover.trim().isNotEmpty) voiceover.trim(),
      ];
      final Object? payload = await _call(
        addon: addon,
        functionNames: const <String>[
          'extractStreamUrl',
          'extractStream',
          'getStreamUrl',
          'streams',
        ],
        args: args,
        shouldCancel: shouldCancel,
      );
      return LegacyJsResolvedStreams(
        addonId: addon.id,
        episode: episode,
        candidates: parseLegacyJsStreamCandidates(payload),
        raw: payload,
      );
    });
  }

  Future<LegacyJsResolvedStreams> refreshStream({
    required LegacyJsInstalledAddon addon,
    required LegacyJsEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) => extractStreams(
    addon: addon,
    episode: episode,
    voiceover: voiceover,
    shouldCancel: shouldCancel,
  );

  void invalidate(String addonId) {
    unawaited(_serialized<void>(() async => _removeModule(addonId)));
  }

  void invalidateAll() {
    unawaited(
      _serialized<void>(() async {
        _removeAllModules();
        await _disposeCloudflareWebViewSessions(waitForRequests: true);
      }),
    );
  }

  /// Releases native browser resources before the Flutter engine is detached.
  /// This intentionally does not queue behind an addon call, which may itself
  /// be waiting for a browser request during application shutdown.
  Future<void> shutdown() async {
    await _takePendingTitle()?.dispose();
    await _titlePage?.dispose();
    for (final module in _loaded.values) {
      module.cancelPendingFetches();
      module.cancelPendingDelays();
      module.sessions.clear();
    }
    await _disposeCloudflareWebViewSessions(waitForRequests: false);
  }

  Future<void> _disposeCloudflareWebViewSessions({
    required bool waitForRequests,
  }) async {
    final List<_CloudflareWebViewSession> sessions = _cloudflareWebViewSessions
        .values
        .toList(growable: false);
    _cloudflareWebViewSessions.clear();
    await Future.wait<void>([
      for (final session in sessions)
        session.dispose(waitForRequests: waitForRequests),
    ]);
  }

  void cancelActiveSearches() {
    for (final _LoadedLegacyJsModule module in _loaded.values) {
      if (!module.isSearchCall) continue;
      module.cancelPendingFetches();
      module.cancelPendingDelays();
    }
  }

  // Internal queue

  Future<T> _serialized<T>(Future<T> Function() action) async {
    final Future<void> previous = _jsTail;
    final Completer<void> gate = Completer<void>();
    _jsTail = gate.future;
    try {
      await previous.catchError((Object _) {});
      return await action();
    } finally {
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
  }

  // Module lifecycle

  void _removeModule(String addonId) {
    if (_pendingTitle?.$1.addon.id == addonId) {
      unawaited(_takePendingTitle()?.dispose());
    }
    _loadOrder.remove(addonId);
    final _LoadedLegacyJsModule? module = _loaded.remove(addonId);
    module?.cancelPendingDelays();
    module?.cancelPendingFetches();
    module?.sessions.clear();
    module?._disposed = true;
    // Remove from the shared JS namespace so the old code is GC'd.
    try {
      _sharedRuntime?.evaluate(
        'if(globalThis.__miruLegacyJsModules)'
        ' delete globalThis.__miruLegacyJsModules[${jsonEncode(addonId)}];',
      );
    } catch (_) {}
  }

  void _removeAllModules() {
    unawaited(_takePendingTitle()?.dispose());
    for (final _LoadedLegacyJsModule module in _loaded.values) {
      module.cancelPendingDelays();
      module.cancelPendingFetches();
      module.sessions.clear();
      module._disposed = true;
    }
    _loaded.clear();
    _loadOrder.clear();
    try {
      _sharedRuntime?.evaluate('globalThis.__miruLegacyJsModules = {};');
    } catch (_) {}
  }

  // JS call

  Future<Object?> _call({
    required LegacyJsInstalledAddon addon,
    required List<String> functionNames,
    required List<Object?> args,
    bool required = true,
    bool reader = false,
    bool settlePending = true,
    bool Function()? shouldCancel,
  }) async {
    _requireAccess(addon.id);
    final _LoadedLegacyJsModule module = await _load(addon);
    if (shouldCancel?.call() ?? false) {
      throw const LegacyJsAddonException('Stream resolution cancelled.');
    }
    _requireAccess(addon.id);
    final JavascriptRuntime rt = _runtime();

    _epoch++;
    _activeModule = module;
    var listedEpisodes = false;
    try {
      if (_usesAppleWebKit &&
          args.isNotEmpty &&
          (functionNames.first == 'extractEpisodes' ||
              functionNames.first == 'extractStreamUrl')) {
        final selection = LegacyJsTitlePage.forSelection(
          addon.manifest.baseUrl,
          args.first,
          addon.manifest.raw['renderedTitle'],
        );
        final sameModule = identical(_pendingTitle?.$1, module);
        final previous = _takePendingTitle();
        if (functionNames.first == 'extractStreamUrl' &&
            sameModule &&
            previous != null &&
            previous.ready &&
            previous.matches(selection)) {
          _titlePage = previous;
        } else {
          await previous?.dispose();
          _titlePage = selection;
        }
      }
      // Set per-call addon context so message-bridge handlers know which addon
      // is active. Safe because all JS calls are serialized.
      rt.evaluate(
        'globalThis.__miruCurrentAddonId=${jsonEncode(addon.id)};'
        'globalThis.__miruLegacyJsBaseUrl=${jsonEncode(addon.manifest.baseUrl)};'
        'globalThis.__miruLegacyJsSearchBaseUrl=${jsonEncode(addon.manifest.searchBaseUrl)};',
      );

      final String argsJson = jsonEncode(args);
      try {
        for (final String functionName in functionNames) {
          module.activeFunctionName = functionName;
          final Object? decoded = await _invokeFunction(
            rt: rt,
            addon: addon,
            functionName: functionName,
            argsJson: argsJson,
            reader: reader,
            shouldCancel: shouldCancel,
          );
          module.activeFunctionName = null;
          if (_isMissingFunction(decoded)) {
            continue;
          }
          listedEpisodes =
              functionNames.first == 'extractEpisodes' && decoded != null;
          return decoded;
        }
        if (!required) {
          return null;
        }
        throw LegacyJsAddonException(
          '${addon.manifest.sourceName} does not expose ${functionNames.first}().',
        );
      } finally {
        // Let any fire-and-forget background tasks (un-awaited fetchv2 /
        // setTimeout) this call spawned settle BEFORE releasing the serialize
        // lock, so none of them resolve later against the next addon's mutated
        // global context.
        if (settlePending) {
          await _settlePending(rt, module, shouldCancel);
        }
        module.activeFunctionName = null;
      }
    } finally {
      _activeModule = null;
      _epoch++;
      // Calls are serialized. Late replies are dropped by the epoch check,
      // so their JS promises can never settle. Do not make every subsequent
      // stream wait for those abandoned resolvers in _settlePending.
      try {
        rt.evaluate('globalThis.__miruLegacyJsPendingResolvers = {};');
      } catch (_) {}
      module.cancelPendingFetches();
      module.cancelPendingDelays();
      final page = _titlePage;
      _titlePage = null;
      if (listedEpisodes && page != null && page.ready && !module._disposed) {
        _pendingTitle = (module, page);
        _titleExpiry = Timer(const Duration(seconds: 30), () {
          unawaited(_takePendingTitle()?.dispose());
        });
      } else {
        await page?.dispose();
      }
    }
  }

  // Runs a single addon function and waits for its result via a synchronous
  // `MiruLegacyJsCallDone` channel message instead of `handlePromise`. The async IIFE
  // resolves entirely inside QuickJS (driven by the persistent pump); host I/O
  // is dispatched through synchronous channel messages and resolved back into
  // JS via `evaluate('__miruResolve...')`. No Dart Future ever crosses the
  // flutter_js bridge, so the crashing `_dartToJs(Future)` path is never hit.
  Future<Object?> _invokeFunction({
    required JavascriptRuntime rt,
    required LegacyJsInstalledAddon addon,
    required String functionName,
    required String argsJson,
    required bool reader,
    bool Function()? shouldCancel,
  }) async {
    final String callId = 'c${_reqSeq++}';
    final Completer<String> completer = Completer<String>();
    _pendingCalls[callId] = completer;

    final String expression =
        '''
      (function() {
        var __cid = ${jsonEncode(callId)};
        Promise.resolve().then(function() {
          globalThis.__miruCurrentAddonId = ${jsonEncode(addon.id)};
          var module = globalThis.__miruLegacyJsModules && globalThis.__miruLegacyJsModules[${jsonEncode(addon.id)}];
          var fn = module && module[${jsonEncode(functionName)}];
          if (typeof fn !== 'function') {
            return { "__miruMissingFunction": true };
          }
          var args = $argsJson;
          return Promise.resolve(fn.apply(null, args));
        }).then(function(value) {
          globalThis.__miruLegacyJsCallDone(__cid, true, globalThis.__miruLegacyJsSerializeResult(value, $reader));
        }, function(err) {
          globalThis.__miruLegacyJsCallDone(__cid, false, String(err && err.message ? err.message : err));
        });
      })();
    ''';

    try {
      final JsEvalResult initial = rt.evaluate(expression);
      if (initial.isError) {
        throw LegacyJsAddonException(
          'Failed to invoke ${addon.manifest.sourceName}.$functionName: '
          '${initial.stringResult}',
        );
      }
      // Drive the engine until the call settles. The pump already runs on
      // QuickJS; we also nudge it here so JSC (no pump) makes progress.
      final String payload = await _awaitCall(
        rt,
        completer,
        shouldCancel: shouldCancel,
      );
      return _decodeCallPayload(payload);
    } finally {
      _pendingCalls.remove(callId);
    }
  }

  Future<String> _awaitCall(
    JavascriptRuntime rt,
    Completer<String> completer, {
    bool Function()? shouldCancel,
  }) async {
    // Safety valve: an addon that never resolves must not hang the queue.
    const Duration callTimeout = Duration(seconds: 45);
    Duration executionElapsed = Duration.zero;
    DateTime lastTick = DateTime.now();
    while (!completer.isCompleted) {
      if (shouldCancel?.call() ?? false) {
        // Revoke the bridge before cancelling I/O. Otherwise the addon can
        // receive the cancellation as an HTTP failure and fetch another URL.
        throw const LegacyJsAddonException('Stream resolution cancelled.');
      }
      try {
        rt.executePendingJob();
      } catch (_) {}
      final DateTime now = DateTime.now();
      // A person completing a visible Apple Security Check must not consume
      // the add-on's normal 45-second execution budget. Windows keeps its
      // existing timeout behavior unchanged.
      if (!(_usesAppleWebKit && _cf.hasActiveSolve)) {
        executionElapsed += now.difference(lastTick);
      }
      lastTick = now;
      if (executionElapsed >= callTimeout) {
        if (!completer.isCompleted) {
          completer.complete(
            jsonEncode(<String, Object?>{'ok': false, 'error': 'timeout'}),
          );
        }
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
    return completer.future;
  }

  Object? _decodeCallPayload(String payload) {
    Map<String, dynamic> envelope;
    try {
      final Object? parsed = jsonDecode(payload);
      envelope = parsed is Map
          ? parsed.map(
              (Object? k, Object? v) => MapEntry<String, dynamic>('$k', v),
            )
          : <String, dynamic>{};
    } catch (_) {
      envelope = <String, dynamic>{};
    }
    final bool ok = envelope['ok'] == true;
    if (!ok) {
      final String error = _string(envelope['error'], fallback: 'addon error');
      throw LegacyJsAddonException(error);
    }
    final Object? result = envelope['result'];
    if (result is String) {
      return decodeLegacyJsPayload(result);
    }
    return result;
  }

  // Wait for background host requests spawned during this call to settle, so a
  // straggler can't resolve against the next addon's context. Resolution is
  // pure JavaScript (`evaluate('__miruResolve(...)')`), so this cleanup is for
  // correctness rather than crash prevention.
  Future<void> _settlePending(
    JavascriptRuntime rt,
    _LoadedLegacyJsModule module,
    bool Function()? shouldCancel,
  ) async {
    final Stopwatch sw = Stopwatch()..start();
    const Duration budget = Duration(seconds: 5);
    const Duration hardStop = Duration(seconds: 7);
    bool cancelled = false;
    while (!(shouldCancel?.call() ?? false)) {
      int size;
      try {
        rt.executePendingJob();
        final JsEvalResult r = rt.evaluate(
          '(globalThis.__miruLegacyJsPendingResolvers ? '
          'Object.keys(globalThis.__miruLegacyJsPendingResolvers).length : 0)',
        );
        size = int.tryParse(r.stringResult.trim()) ?? 0;
      } catch (_) {
        return;
      }
      if (size <= 0) return;
      if (!cancelled && sw.elapsed >= budget) {
        module.cancelPendingFetches();
        module.cancelPendingDelays();
        cancelled = true;
      }
      if (sw.elapsed >= hardStop) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 12));
    }
  }

  Future<_LoadedLegacyJsModule> _load(LegacyJsInstalledAddon addon) async {
    final _LoadedLegacyJsModule? cached = _loaded[addon.id];
    if (cached != null && cached.scriptPath == addon.scriptPath) {
      _loadOrder.remove(addon.id);
      _loadOrder.add(addon.id);
      return cached;
    }
    // Remove any stale version of this module (script changed).
    _removeModule(addon.id);

    while (_loadOrder.length >= 8) {
      _removeModule(_loadOrder.first);
    }
    final String source = await _store.readScript(addon);
    final JavascriptRuntime rt = _runtime();
    final String moduleSource = _prepareModuleSource(source);
    final String wrapper =
        '''
      globalThis.__miruLegacyJsModules = globalThis.__miruLegacyJsModules || {};
      (function() {
        const module = { exports: {} };
        var exports = module.exports;
        const global = globalThis;
        $moduleSource
        const exported = module.exports || {};
        const defaults = exported.default || {};
        globalThis.__miruLegacyJsModules[${jsonEncode(addon.id)}] = {
          searchResults:
            (typeof searchResults === 'function' && searchResults) ||
            exported.searchResults || defaults.searchResults,
          searchContent:
            (typeof searchContent === 'function' && searchContent) ||
            exported.searchContent || defaults.searchContent,
          searchResult:
            (typeof searchResult === 'function' && searchResult) ||
            exported.searchResult || defaults.searchResult,
          searchAnimes:
            (typeof searchAnimes === 'function' && searchAnimes) ||
            exported.searchAnimes || defaults.searchAnimes,
          extractDetails:
            (typeof extractDetails === 'function' && extractDetails) ||
            exported.extractDetails || defaults.extractDetails,
          getContentData:
            (typeof getContentData === 'function' && getContentData) ||
            exported.getContentData || defaults.getContentData,
          extractEpisodes:
            (typeof extractEpisodes === 'function' && extractEpisodes) ||
            exported.extractEpisodes || defaults.extractEpisodes,
          extractPages:
            (typeof extractPages === 'function' && extractPages) ||
            exported.extractPages || defaults.extractPages,
          getPages:
            (typeof getPages === 'function' && getPages) ||
            exported.getPages || defaults.getPages,
          extractChapterPages:
            (typeof extractChapterPages === 'function' && extractChapterPages) ||
            exported.extractChapterPages || defaults.extractChapterPages,
          extractChapters:
            (typeof extractChapters === 'function' && extractChapters) ||
            exported.extractChapters || defaults.extractChapters,
          extractChapterList:
            (typeof extractChapterList === 'function' && extractChapterList) ||
            exported.extractChapterList || defaults.extractChapterList,
          getChapters:
            (typeof getChapters === 'function' && getChapters) ||
            exported.getChapters || defaults.getChapters,
          getChapterList:
            (typeof getChapterList === 'function' && getChapterList) ||
            exported.getChapterList || defaults.getChapterList,
          extractStreamUrl:
            (typeof extractStreamUrl === 'function' && extractStreamUrl) ||
            exported.extractStreamUrl || defaults.extractStreamUrl,
          search:
            (typeof search === 'function' && search) ||
            exported.search || defaults.search,
          getDetails:
            (typeof getDetails === 'function' && getDetails) ||
            exported.getDetails || defaults.getDetails,
          details:
            (typeof details === 'function' && details) ||
            exported.details || defaults.details,
          getEpisodes:
            (typeof getEpisodes === 'function' && getEpisodes) ||
            exported.getEpisodes || defaults.getEpisodes,
          episodes:
            (typeof episodes === 'function' && episodes) ||
            exported.episodes || defaults.episodes,
          extractStream:
            (typeof extractStream === 'function' && extractStream) ||
            exported.extractStream || defaults.extractStream,
          getStreamUrl:
            (typeof getStreamUrl === 'function' && getStreamUrl) ||
            exported.getStreamUrl || defaults.getStreamUrl,
          streams:
            (typeof streams === 'function' && streams) ||
            exported.streams || defaults.streams
        };
      })();
    ''';
    _requireAccess(addon.id);
    final JsEvalResult result = rt.evaluate(
      wrapper,
      sourceUrl: addon.scriptPath,
    );
    if (result.isError) {
      throw LegacyJsAddonException(
        'Failed to load ${addon.manifest.sourceName}: ${result.stringResult}',
      );
    }
    final _LoadedLegacyJsModule loaded = _LoadedLegacyJsModule(
      addon: addon,
      scriptPath: addon.scriptPath,
      logs: <String>[],
    );
    _loaded[addon.id] = loaded;
    _loadOrder.add(addon.id);
    return loaded;
  }

  // Shared bridge (installed once per runtime)

  void _installSharedBridge(JavascriptRuntime runtime) {
    runtime.onMessage('MiruLegacyJsLog', (dynamic args) {
      final Map<String, dynamic> payload = _asMap(args);
      final String addonId = _string(payload['__addonId']);
      if (!_current(addonId, _epoch)) return null;
      final dynamic msgs = payload['messages'];
      final String message = msgs is List
          ? msgs.join(' ')
          : msgs?.toString() ?? '';
      if (message.trim().isNotEmpty) {
        final logs = _activeModule!.logs;
        if (logs.length >= 64) logs.removeAt(0);
        logs.add(message.length <= 512 ? message : message.substring(0, 512));
      }
      return null;
    });

    // Completion of a top-level `_call`. Synchronous: just complete the Dart
    // completer the JS side resolved into. Never returns a Future.
    runtime.onMessage('MiruLegacyJsCallDone', (dynamic args) {
      final Map<String, dynamic> payload = _asMap(args);
      final String callId = _string(payload['__cid']);
      final Completer<String>? completer = _pendingCalls[callId];
      if (completer != null && !completer.isCompleted) {
        completer.complete(
          jsonEncode(<String, Object?>{
            'ok': payload['ok'] == true,
            'result': payload['result'],
            'error': payload['error'],
          }),
        );
      }
      return null;
    });

    // Async host requests
    // Each handler is synchronous and returns an acknowledgement string rather
    // than a Future.
    // The real work runs in the background and resolves the pure-JS promise
    // via `evaluate('__miruLegacyJsResolve(id, ...)')`. This avoids the
    // `_dartToJs(Future)` promise-capability path that corrupts QuickJS.
    runtime.onMessage('MiruLegacyJsHttpFetch', (dynamic args) {
      final Map<String, dynamic> payload = _asMap(args);
      final String reqId = _string(payload['__reqId']);
      final String addonId = _string(payload['__addonId']);
      unawaited(_dispatchHttpFetch(reqId, addonId, payload));
      return 'ok';
    });

    runtime.onMessage('MiruLegacyJsDelay', (dynamic args) {
      final Map<String, dynamic> payload = _asMap(args);
      final String reqId = _string(payload['__reqId']);
      final String addonId = _string(payload['__addonId']);
      unawaited(_dispatchDelay(reqId, addonId, payload));
      return 'ok';
    });

    runtime.onMessage('MiruLegacyJsNetworkFetch', (dynamic args) {
      final Map<String, dynamic> payload = _asMap(args);
      final String reqId = _string(payload['__reqId']);
      final String addonId = _string(payload['__addonId']);
      unawaited(_dispatchNetworkFetch(reqId, addonId, payload));
      return 'ok';
    });

    runtime.evaluate(_bridgeScript());
  }

  // Resolve a pending JavaScript promise through the stable `evaluate` path.
  // `raw` is passed as a JavaScript string that the bridge parses as JSON.
  void _resolveJs(String reqId, String raw) {
    if (reqId.isEmpty) return;
    final JavascriptRuntime? rt = _sharedRuntime;
    if (rt == null) return;
    try {
      rt.evaluate(
        'globalThis.__miruLegacyJsResolve && '
        'globalThis.__miruLegacyJsResolve(${jsonEncode(reqId)}, ${jsonEncode(raw)});',
      );
      // Nudge the engine so the resolved promise's continuations run promptly
      // (QuickJS has the pump; JSC drains on evaluate, this is belt-and-braces).
      rt.executePendingJob();
    } catch (_) {}
  }

  Future<void> _dispatchHttpFetch(
    String reqId,
    String addonId,
    Map<String, dynamic> payload,
  ) async {
    final epoch = _epoch;
    final _LoadedLegacyJsModule? module = _loaded[addonId];
    String body;
    if (!_current(addonId, epoch) || module == null || module._disposed) {
      body = jsonEncode(<String, dynamic>{
        '__miruResponse': true,
        'status': 0,
        'headers': <String, dynamic>{},
        'body': '',
        'error': 'addon disposed',
      });
    } else {
      try {
        body = await _httpFetchBody(module, payload);
      } catch (error) {
        body = jsonEncode(<String, dynamic>{
          '__miruResponse': true,
          'status': 0,
          'headers': <String, dynamic>{},
          'body': '',
          'error': error.toString(),
        });
      }
    }
    if (_current(addonId, epoch)) {
      _resolveJs(reqId, body);
    } else if (_epoch == epoch) {
      _resolveJs(reqId, '{}');
    }
  }

  Future<void> _dispatchDelay(
    String reqId,
    String addonId,
    Map<String, dynamic> payload,
  ) async {
    final int ms = _int(
      payload['milliseconds'],
      fallback: 16,
    ).clamp(0, 60000).toInt();
    final epoch = _epoch;
    final _LoadedLegacyJsModule? module = _loaded[addonId];
    if (!_current(addonId, epoch) || module == null || module._disposed) {
      _resolveJs(reqId, 'cancelled');
      return;
    }
    final Completer<void> c = Completer<void>();
    module._delayCompleters.add(c);
    try {
      await Future.any(<Future<void>>[
        Future<void>.delayed(Duration(milliseconds: ms)),
        c.future,
      ]);
    } finally {
      module._delayCompleters.remove(c);
      if (!c.isCompleted) c.complete();
    }
    if (_epoch == epoch) {
      _resolveJs(reqId, _current(addonId, epoch) ? 'true' : 'cancelled');
    }
  }

  Future<void> _dispatchNetworkFetch(
    String reqId,
    String addonId,
    Map<String, dynamic> payload,
  ) async {
    final epoch = _epoch;
    final _LoadedLegacyJsModule? module = _loaded[addonId];
    String body;
    if (!_current(addonId, epoch) || module == null || module._disposed) {
      body = jsonEncode(<String, Object?>{
        'originalUrl': _string(payload['url']),
        'requests': <String>[],
        'html': null,
        'cookies': null,
        'success': false,
        'error': 'addon disposed',
        'cutoffTriggered': false,
        'cutoffUrl': null,
        'htmlCaptured': false,
        'cookiesCaptured': false,
        'elementsClicked': <String>[],
        'waitResults': <String, bool>{},
      });
    } else {
      try {
        body = await _networkFetch(module.addon, payload);
      } catch (error) {
        body = jsonEncode(<String, Object?>{
          'originalUrl': _string(payload['url']),
          'requests': <String>[],
          'html': null,
          'cookies': null,
          'success': false,
          'error': error.toString(),
          'cutoffTriggered': false,
          'cutoffUrl': null,
          'htmlCaptured': false,
          'cookiesCaptured': false,
          'elementsClicked': <String>[],
          'waitResults': <String, bool>{},
        });
      }
    }
    if (_current(addonId, epoch)) {
      _resolveJs(reqId, body);
    } else if (_epoch == epoch) {
      _resolveJs(reqId, '{}');
    }
  }

  // HTTP helpers

  /// Merges any stored Cloudflare clearance for [uri] into [headers] (the
  /// `Cookie` header plus the User-Agent the clearance was minted with).
  /// Mutates and returns [headers].
  Future<Map<String, String>> _applyCloudflareCookies(
    Uri uri,
    Map<String, String> headers,
  ) async {
    final String? cookie = await _cf.cookies.cookieFor(uri);
    if (cookie == null || cookie.isEmpty) return headers;
    final String existing = headers['Cookie'] ?? '';
    headers['Cookie'] = existing.isEmpty ? cookie : '$existing; $cookie';
    final String? ua = await _cf.cookies.userAgentFor(uri);
    if (ua != null && ua.isNotEmpty) headers['User-Agent'] = ua;
    return headers;
  }

  Map<String, dynamic> _responseHeaderMap(Response<dynamic> response) {
    final Map<String, dynamic> map = <String, dynamic>{};
    response.headers.forEach((String name, List<String> values) {
      if (values.isEmpty) return;
      map[name] = values.length == 1 ? values.first : values;
    });
    return map;
  }

  bool _isCloudflareChallenge(Response<String> response) {
    return CloudflareChallenge.isChallenge(
      response.statusCode,
      _responseHeaderMap(response),
      response.data ?? '',
    );
  }

  String _cloudflareOriginKey(Uri uri) => Uri(
    scheme: uri.scheme.toLowerCase(),
    host: uri.host.toLowerCase(),
    port: uri.hasPort ? uri.port : null,
  ).toString();

  bool _appleCloudflareSolveIsSuppressed(Uri uri) {
    if (!_usesAppleWebKit) return false;
    final String key = _cloudflareOriginKey(uri);
    final DateTime? until = _appleCloudflareSuppressedUntil[key];
    if (until == null) return false;
    if (DateTime.now().isBefore(until)) return true;
    _appleCloudflareSuppressedUntil.remove(key);
    return false;
  }

  void _suppressAppleCloudflareSolve(Uri uri) {
    if (!_usesAppleWebKit) return;
    _appleCloudflareSuppressedUntil[_cloudflareOriginKey(uri)] = DateTime.now()
        .add(_appleCloudflareFailureCooldown);
  }

  void _clearAppleCloudflareSuppression(Uri uri) {
    if (!_usesAppleWebKit) return;
    _appleCloudflareSuppressedUntil.remove(_cloudflareOriginKey(uri));
  }

  Future<void> _discardAppleCloudflareWebViewSession(Uri uri) async {
    if (!_usesAppleWebKit) return;
    final String key = Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: '/',
    ).toString();
    final _CloudflareWebViewSession? session = _cloudflareWebViewSessions
        .remove(key);
    if (session == null) return;
    if (kDebugMode) {
      debugPrint(
        '[Cloudflare] disposing stale Apple browser session before '
        'interactive verification for ${uri.host}.',
      );
    }
    await session.dispose(waitForRequests: false);
  }

  /// Runs [send] and, if the response is a Cloudflare challenge, presents the
  /// interactive solver and retries with the freshly captured clearance.
  ///
  /// A clearance cookie is not always enough for a separate Dart HTTP stack:
  /// browser verification can also be bound to the browser TLS/client
  /// fingerprint. On Android, iOS, macOS, and Windows, protected retries stay
  /// inside a reusable headless WebView that shares the visible solver's cookie
  /// store and browser identity.
  Future<Response<String>> _sendWithCloudflare(
    _CloudflareBrowserRequest request,
    String userAgent,
    Future<Response<String>> Function(Uri requestUri) send,
  ) async {
    if (!_usesCloudflareBrowserTransport) {
      return _sendWithStableCloudflare(request.uri, userAgent, send);
    }

    final Uri uri = request.uri;
    Response<String> response = await send(uri);
    if (!_isCloudflareChallenge(response)) {
      _clearAppleCloudflareSuppression(uri);
      return response;
    }

    // Dart deliberately does not forward sensitive headers such as Cookie to a
    // different host during an automatic redirect. The browser can solve on
    // the redirected/canonical host, so replay against the effective URI.
    final Uri challengeUri = response.realUri.host.isNotEmpty
        ? response.realUri
        : uri;
    if (_appleCloudflareSolveIsSuppressed(challengeUri)) {
      if (kDebugMode) {
        debugPrint(
          '[Cloudflare] Apple retry still cooling down for '
          '${challengeUri.host}; skipping another Security Check.',
        );
      }
      return response;
    }

    final String? existing = await _cf.cookies.cookieFor(challengeUri);
    if (existing != null && existing.isNotEmpty) {
      final Response<String>? browserResponse =
          await _sendWithCloudflareWebView(request.withUri(challengeUri));
      if (browserResponse != null) {
        response = browserResponse;
        if (!_isCloudflareChallenge(response)) {
          _clearAppleCloudflareSuppression(challengeUri);
          return response;
        }
        await _cf.cookies.clear(challengeUri);
      } else {
        // Unit-test environments and installations without an embedded WebView
        // get the stable cookie retry rather than failing the request.
        response = await send(challengeUri);
        if (!_isCloudflareChallenge(response)) {
          _clearAppleCloudflareSuppression(challengeUri);
          return response;
        }
        await _cf.cookies.clear(challengeUri);
      }
    }

    // WKWebView instances share one persistent website data store. Keeping the
    // failed hidden transport alive while the visible challenge runs can let
    // two browser contexts update the same Cloudflare state. Apple starts the
    // interactive flow with one clean, visible context; WebView2 is untouched.
    await _discardAppleCloudflareWebViewSession(challengeUri);

    final CloudflareSolveResult? solved = await _cf.solve(
      url: challengeUri,
      userAgent: userAgent,
    );
    // A successful WebView solve is enough even when an HttpOnly clearance
    // cookie cannot be read through the platform cookie API. The browser retry
    // below still shares that cookie store and browser fingerprint.
    if (solved == null) {
      _suppressAppleCloudflareSolve(challengeUri);
      return response;
    }
    final Uri replayUri = _cloudflareReplayUri(solved, challengeUri);

    final Response<String>? browserResponse = await _sendWithCloudflareWebView(
      request.withUri(replayUri),
    );
    if (browserResponse != null) {
      if (_isCloudflareChallenge(browserResponse)) {
        await _cf.cookies.clear(replayUri);
        _suppressAppleCloudflareSolve(replayUri);
      } else {
        _clearAppleCloudflareSuppression(replayUri);
      }
      return browserResponse;
    }

    response = await send(replayUri);
    if (_isCloudflareChallenge(response)) {
      await _cf.cookies.clear(replayUri);
      _suppressAppleCloudflareSolve(replayUri);
    } else {
      _clearAppleCloudflareSuppression(replayUri);
    }
    return response;
  }

  /// Fallback for platforms without an embedded WebView implementation.
  Future<Response<String>> _sendWithStableCloudflare(
    Uri uri,
    String userAgent,
    Future<Response<String>> Function(Uri requestUri) send,
  ) async {
    Response<String> response = await send(uri);
    if (!_isCloudflareChallenge(response)) return response;

    final CloudflareSolveResult? solved = await _cf.solve(
      url: uri,
      userAgent: userAgent,
    );
    if (solved == null || solved.cookies.trim().isEmpty) return response;

    response = await send(uri);
    if (_isCloudflareChallenge(response)) {
      await _cf.cookies.clear(uri);
    }
    return response;
  }

  Uri _cloudflareReplayUri(CloudflareSolveResult solved, Uri fallback) {
    final Uri uri = solved.effectiveUri;
    if (uri.host.isEmpty || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return fallback;
    }
    // The visible solver intentionally loads the site root, so its effective
    // URI supplies the canonical origin only. Preserve the protected request's
    // path/query instead of accidentally parsing the site's home page.
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: fallback.path,
      query: fallback.hasQuery ? fallback.query : null,
      fragment: fallback.hasFragment ? fallback.fragment : null,
    );
  }

  Future<Response<String>?> _sendWithCloudflareWebView(
    _CloudflareBrowserRequest request,
  ) async {
    if (!_usesCloudflareBrowserTransport) return null;
    final Uri origin = Uri(
      scheme: request.uri.scheme,
      host: request.uri.host,
      port: request.uri.hasPort ? request.uri.port : null,
      path: '/',
    );
    final String key = origin.toString();
    final _CloudflareWebViewSession session = _cloudflareWebViewSessions
        .putIfAbsent(key, () => _CloudflareWebViewSession(origin));
    try {
      return await session.send(
        request,
        cookieHeader: await _cf.cookies.cookieFor(request.uri),
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint(
          '[Cloudflare] embedded browser request failed for '
          '${request.uri}: $error',
        );
      }
      _cloudflareWebViewSessions.remove(key);
      unawaited(session.dispose());
      return null;
    }
  }

  Future<String> _httpFetchBody(
    _LoadedLegacyJsModule module,
    Map<String, dynamic> payload,
  ) async {
    final addon = module.addon;
    try {
      final Uri uri = _resolveUrl(
        _string(payload['url']),
        addon.manifest.baseUrl,
      );
      final Map<String, String> baseHeaders = <String, String>{
        'User-Agent': _userAgent,
        'Accept':
            'text/html,application/xhtml+xml,application/json,text/plain,*/*',
        'Accept-Language': _acceptLanguage(addon.manifest.language),
        if (addon.manifest.baseUrl.trim().isNotEmpty)
          'Referer': addon.manifest.baseUrl,
        ..._stringMap(
          payload['headers'],
          keepEmptyCookie: payload['session'] == true,
        ),
      };
      final String reqUserAgent = baseHeaders['User-Agent'] ?? _userAgent;
      final String method = _string(
        payload['method'],
        fallback: 'GET',
      ).toUpperCase();
      final binary = payload['responseType'] == 'bytes';
      final session = payload['session'];
      final direct = binary || session == true || session == 'clear';
      final page = _titlePage;
      if (!direct && page != null && page.handles(uri, method)) {
        return await page.request(uri, method, payload['body']);
      }
      final Object? rawBody = payload['body'];
      final Object? body = rawBody is Map || rawBody is List
          ? jsonEncode(rawBody)
          : rawBody;
      if (direct) {
        return await _directFetch(
          module,
          uri,
          method,
          baseHeaders,
          body,
          binary: binary,
          session: session,
        );
      }
      final bool searchCall = module.isSearchCall;

      Future<Response<String>> send(Uri requestUri) async {
        final Map<String, String> headers = await _applyCloudflareCookies(
          requestUri,
          Map<String, String>.of(baseHeaders),
        );
        final CancelToken cancelToken = CancelToken();
        module.registerCancelToken(cancelToken);
        try {
          return await _dio.requestUri<String>(
            requestUri,
            data: body,
            options: Options(
              method: method,
              responseType: ResponseType.plain,
              headers: headers,
              receiveTimeout: searchCall
                  ? const Duration(seconds: 10)
                  : const Duration(seconds: 20),
              followRedirects: true,
              validateStatus: (_) => true,
            ),
            cancelToken: cancelToken,
          );
        } finally {
          module.unregisterCancelToken(cancelToken);
        }
      }

      final Response<String> response = await _sendWithCloudflare(
        _CloudflareBrowserRequest(
          uri: uri,
          method: method,
          headers: baseHeaders,
          body: body?.toString(),
        ),
        reqUserAgent,
        send,
      );
      final Map<String, dynamic> responseHeaders = _responseHeaderMap(response);
      return jsonEncode(<String, dynamic>{
        '__miruResponse': true,
        'status': response.statusCode ?? 0,
        'headers': responseHeaders,
        'body': _truncateBody(addon, response.data ?? ''),
      });
    } on Object catch (error) {
      return jsonEncode(<String, dynamic>{
        '__miruResponse': true,
        'status': 0,
        'headers': <String, dynamic>{},
        'body': '',
        'error': error.toString(),
      });
    }
  }

  // Keep the opt-in transport separate from browser state. Never forward a
  // module's cookies through redirects, even to another port of the same host.
  Future<String> _directFetch(
    _LoadedLegacyJsModule module,
    Uri uri,
    String method,
    Map<String, String> headers,
    Object? body, {
    required bool binary,
    required Object? session,
  }) async {
    if ((uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        headers.keys.any((key) => key.toLowerCase() == 'host')) {
      throw const FormatException('Invalid direct request');
    }
    final sessions = module.sessions;
    if (session == 'clear') sessions.remove(uri.origin);
    _FetchCookies? cookies;
    if (session == true) {
      cookies = sessions.putIfAbsent(uri.origin, _FetchCookies.new);
      if (sessions.length > 8) sessions.remove(sessions.keys.first);
      cookies.apply(uri, headers);
    }
    final limit = module.isSearchCall
        ? _maxSearchBodyBytes
        : binary
        ? _maxBinaryBodyBytes
        : _maxBodyBytes;
    final epoch = _epoch;
    final token = CancelToken();
    module.registerCancelToken(token);
    try {
      final response = await _dio.requestUri<ResponseBody>(
        uri,
        data: body,
        options: Options(
          method: method,
          headers: headers,
          responseType: ResponseType.stream,
          followRedirects: false,
          validateStatus: (_) => true,
          receiveTimeout: Duration(seconds: module.isSearchCall ? 10 : 20),
        ),
        cancelToken: token,
      );
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.data!.stream) {
        if (bytes.length + chunk.length > limit) {
          token.cancel('Response too large');
          throw const FormatException('Response too large');
        }
        bytes.add(chunk);
      }
      if (token.isCancelled || !_current(module.addon.id, epoch)) {
        throw StateError('Request cancelled');
      }
      cookies?.store(uri, response.headers['set-cookie'] ?? const []);
      final responseHeaders = _responseHeaderMap(response)
        ..removeWhere((key, _) => key.toLowerCase() == 'set-cookie');
      return jsonEncode({
        '__miruResponse': true,
        'status': response.statusCode ?? 0,
        'headers': responseHeaders,
        'body': binary
            ? base64Encode(bytes.takeBytes())
            : utf8.decode(bytes.takeBytes(), allowMalformed: true),
      });
    } finally {
      module.unregisterCancelToken(token);
    }
  }

  Future<String> _networkFetch(
    LegacyJsInstalledAddon addon,
    Map<String, dynamic> payload,
  ) async {
    final String originalUrl = _string(payload['url']);
    final Set<String> requests = <String>{};
    try {
      final Uri uri = _resolveUrl(originalUrl, addon.manifest.baseUrl);
      requests.add(uri.toString());
      final String htmlContent = _string(payload['htmlContent']);
      final String body;
      Uri responseUri = uri;
      if (htmlContent.isNotEmpty) {
        body = htmlContent;
      } else {
        final int timeoutSec = _int(
          payload['timeoutSeconds'],
          fallback: 7,
        ).clamp(1, 30).toInt();
        final Map<String, String> baseHeaders = <String, String>{
          'User-Agent': _userAgent,
          'Accept':
              'text/html,application/xhtml+xml,application/json,text/plain,*/*',
          'Accept-Language': _acceptLanguage(addon.manifest.language),
          ..._stringMap(payload['headers']),
        };
        final String reqUserAgent = baseHeaders['User-Agent'] ?? _userAgent;
        final _LoadedLegacyJsModule? module = _loaded[addon.id];

        Future<Response<String>> send(Uri requestUri) async {
          final Map<String, String> headers = await _applyCloudflareCookies(
            requestUri,
            Map<String, String>.of(baseHeaders),
          );
          final CancelToken cancelToken = CancelToken();
          module?.registerCancelToken(cancelToken);
          try {
            return await _dio.requestUri<String>(
              requestUri,
              options: Options(
                method: 'GET',
                responseType: ResponseType.plain,
                headers: headers,
                receiveTimeout: Duration(seconds: timeoutSec),
                followRedirects: true,
                validateStatus: (_) => true,
              ),
              cancelToken: cancelToken,
            );
          } finally {
            module?.unregisterCancelToken(cancelToken);
          }
        }

        final Response<String> response = await _sendWithCloudflare(
          _CloudflareBrowserRequest(
            uri: uri,
            method: 'GET',
            headers: baseHeaders,
          ),
          reqUserAgent,
          send,
        );
        responseUri = response.realUri;
        requests.add(responseUri.toString());
        body = response.data ?? '';
      }
      for (final String u in _extractNetworkUrls(body, responseUri)) {
        requests.add(u);
      }
      final String cutoff = _string(payload['cutoff']).toLowerCase();
      final String cutoffUrl = cutoff.isEmpty
          ? ''
          : requests.firstWhere(
              (String r) => r.toLowerCase().contains(cutoff),
              orElse: () => '',
            );
      return jsonEncode(<String, Object?>{
        'originalUrl': originalUrl,
        'requests': requests.toList(),
        'html': _bool(payload['returnHTML']) ? body : null,
        'cookies': null,
        'success': true,
        'cutoffTriggered': cutoffUrl.isNotEmpty,
        'cutoffUrl': cutoffUrl.isEmpty ? null : cutoffUrl,
        'htmlCaptured': _bool(payload['returnHTML']),
        'cookiesCaptured': false,
        'elementsClicked': const <String>[],
        'waitResults': const <String, bool>{},
      });
    } on Object catch (error) {
      return jsonEncode(<String, Object?>{
        'originalUrl': originalUrl,
        'requests': requests.toList(),
        'html': null,
        'cookies': null,
        'success': false,
        'error': error.toString(),
        'cutoffTriggered': false,
        'cutoffUrl': null,
        'htmlCaptured': false,
        'cookiesCaptured': false,
        'elementsClicked': const <String>[],
        'waitResults': const <String, bool>{},
      });
    }
  }

  Iterable<String> _extractNetworkUrls(String body, Uri baseUri) sync* {
    final String normalized = body
        .replaceAll(r'\/', '/')
        .replaceAllMapped(
          RegExp(r'\\u([0-9A-Fa-f]{4})'),
          (Match m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
        )
        .replaceAll('&amp;', '&');
    for (final RegExpMatch match in RegExp(
      r'''https?://[^\s"'<>\\]+''',
      caseSensitive: false,
    ).allMatches(normalized)) {
      final String? raw = match.group(0);
      if (raw == null) continue;
      final String cleaned = raw.replaceAll(RegExp(r'[,;)\]\}]+$'), '').trim();
      if (cleaned.isEmpty) continue;
      final Uri? parsed = Uri.tryParse(cleaned);
      if (parsed != null && parsed.hasScheme) yield parsed.toString();
    }
  }

  bool _bool(Object? value, {bool fallback = false}) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final String lower = value.trim().toLowerCase();
      if (lower == 'true' || lower == '1') return true;
      if (lower == 'false' || lower == '0') return false;
    }
    return fallback;
  }

  // Bridge script (installed once on the shared runtime)
  //
  // Key difference from the old per-module bridge: every sendMessage call
  // includes `__addonId: globalThis.__miruCurrentAddonId` so the Dart-side
  // handler can route to the correct addon's cancel tokens / logs without
  // needing a separate JavascriptRuntime per addon.

  String _bridgeScript() {
    return r'''
      globalThis.__miruLegacyJsBaseUrl = '';
      globalThis.__miruLegacyJsSearchBaseUrl = '';
      globalThis.__miruCurrentAddonId = '';
      globalThis.__miruLegacyJsPendingResolvers = globalThis.__miruLegacyJsPendingResolvers || {};
      globalThis.__miruLegacyJsReqSeq = globalThis.__miruLegacyJsReqSeq || 0;

      // Resolve a pending host-request promise from Dart through the stable
      // evaluate('__miruLegacyJsResolve(...)') bridge path. A Dart
      // Future is never handed back across the bridge (that path corrupts
      // QuickJS), so every async result arrives through here as a string.
      globalThis.__miruLegacyJsResolve = function(id, raw) {
        var r = globalThis.__miruLegacyJsPendingResolvers[id];
        if (!r) return;
        delete globalThis.__miruLegacyJsPendingResolvers[id];
        try { r(raw); } catch (_) {}
      };

      // Report a top-level call's result to Dart through a SYNCHRONOUS channel
      // message (completes a Dart Completer). Replaces handlePromise, which
      // relied on converting this JS promise back into a Dart Future.
      globalThis.__miruLegacyJsCallDone = function(cid, ok, result) {
        try {
          sendMessage('MiruLegacyJsCallDone', JSON.stringify({
            __cid: cid,
            ok: !!ok,
            result: ok ? result : undefined,
            error: ok ? undefined : String(result)
          }));
        } catch (_) {}
      };

      // Start an async host request and return a PURE-JS promise. The host
      // channel handler returns synchronously; the real result is delivered
      // later via __miruLegacyJsResolve. No Dart Future crosses the bridge.
      function __miruAwaitHost(channel, payload) {
        var id = 'r' + (globalThis.__miruLegacyJsReqSeq++);
        return new Promise(function(resolve) {
          globalThis.__miruLegacyJsPendingResolvers[id] = resolve;
          var msg;
          try {
            msg = JSON.stringify(Object.assign({ __reqId: id }, payload));
          } catch (_) {
            msg = JSON.stringify({ __reqId: id });
          }
          try {
            sendMessage(channel, msg);
          } catch (e) {
            delete globalThis.__miruLegacyJsPendingResolvers[id];
            resolve('');
          }
        });
      }

      async function __miruLegacyJsDelay(milliseconds) {
        const bounded = Math.max(0, Math.min(Number(milliseconds) || 0, 60000));
        await __miruAwaitHost('MiruLegacyJsDelay', {
          milliseconds: bounded,
          __addonId: globalThis.__miruCurrentAddonId
        });
      }

      function __miruLegacyJsHeaders(headers) {
        const merged = {};
        if (headers && typeof headers === 'object') {
          for (const key of Object.keys(headers)) {
            if (headers[key] !== undefined && headers[key] !== null) {
              merged[key] = String(headers[key]);
            }
          }
        }
        return merged;
      }

      function __miruLegacyJsNormalizeRequest(url, headers, method, body) {
        let normalizedHeaders = headers || {};
        let normalizedMethod = method || 'GET';
        let normalizedBody = body === undefined ? null : body;
        if (headers && typeof headers === 'object' &&
            (headers.headers || headers.method || headers.body !== undefined)) {
          normalizedHeaders = headers.headers || {};
          normalizedMethod = headers.method || normalizedMethod;
          normalizedBody = headers.body === undefined ? normalizedBody : headers.body;
        }
        return {
          url: String(url),
          headers: __miruLegacyJsHeaders(normalizedHeaders),
          method: String(normalizedMethod || 'GET'),
          body: normalizedBody
        };
      }

      async function __miruLegacyJsNativeFetch(url, headers, method, body, options) {
        const payload = __miruLegacyJsNormalizeRequest(url, headers, method, body);
        if (options && options.responseType === 'bytes') payload.responseType = 'bytes';
        if (options && (options.session === true || options.session === 'clear')) {
          payload.session = options.session;
        }
        if (__miruLegacyJsShouldBlockRequest(payload)) {
          return {
            ok: true,
            status: 204,
            url: String(payload.url || url),
            headers: {},
            body: ''
          };
        }
        const msgPayload = Object.assign({}, payload, { __addonId: globalThis.__miruCurrentAddonId });
        const raw = await __miruAwaitHost('MiruLegacyJsHttpFetch', msgPayload);
        let status = 200, responseHeaders = {}, responseBody = typeof raw === 'string' ? raw : '';
        try {
          if (typeof raw === 'string') {
            const parsed = JSON.parse(raw);
            if (parsed && parsed.__miruResponse === true) {
              status = typeof parsed.status === 'number' ? (parsed.status || 0) : 200;
              responseHeaders = parsed.headers || {};
              responseBody = typeof parsed.body === 'string' ? parsed.body : '';
            }
          }
        } catch (_) {}
        return {
          ok: status >= 200 && status < 300,
          status: status,
          url: String(payload.url || url),
          headers: responseHeaders,
          body: responseBody
        };
      }

      function __miruLegacyJsShouldBlockRequest(payload) {
        const requestUrl = String(payload && payload.url ? payload.url : '');
        const requestMethod = String(payload && payload.method ? payload.method : 'GET').toUpperCase();
        return requestMethod === 'POST' &&
          /\/\/[^/]*supabase\.co\/rest\/v1\/app_logs(?:\?|$|\/)/i.test(requestUrl);
      }

      globalThis.fetchv2 = function(url, headers, method, body, options = undefined) {
        return (async function() {
          const binary = options && options.responseType === 'bytes';
          const native = await __miruLegacyJsNativeFetch(url, headers, method, body, options);
          const responseBody = native && native.body != null ? String(native.body) : '';
          const response = {
            ok: !!(native && native.ok),
            status: native && native.status ? native.status : 0,
            url: native && native.url ? native.url : String(url),
            headers: native && native.headers ? native.headers : {},
            body: responseBody,
            text: async function() { return responseBody; },
            json: async function() { return JSON.parse(responseBody || 'null'); },
            toString: function() { return responseBody; },
            valueOf: function() { return responseBody; },
            [Symbol.toPrimitive]: function() { return responseBody; }
          };
          if (binary) {
            // The string bridge carries base64. Decode only on explicit read.
            response.bytes = async function() {
              const data = atob(responseBody);
              const bytes = new Uint8Array(data.length);
              for (let i = 0; i < data.length; i++) bytes[i] = data.charCodeAt(i);
              return bytes;
            };
            response.arrayBuffer = async function() { return (await response.bytes()).buffer; };
          }
          return response;
        })();
      };

      globalThis.fetchv2.capabilities = Object.freeze({session: true, bytes: true});

      globalThis.__miruLegacyJsSerializeResult = function(value, reader) {
        if (value === undefined || value === null) return 'null';
        if (typeof value === 'string') return value;
        try {
          if (reader && Array.isArray(value) && value.length > 5000) return 'null';
          if (!reader && Array.isArray(value) && value.length > 80) {
            return JSON.stringify(value.slice(0, 80));
          }
          return JSON.stringify(value);
        } catch (_) {
          return String(value);
        }
      };

      globalThis.fetch = async function(url, headers) {
        const response = await globalThis.fetchv2(url, headers);
        return await response.text();
      };

      globalThis.atob = globalThis.atob || function(value) {
        const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
        let str = String(value).replace(/=+$/, '');
        let output = '';
        if (str.length % 4 == 1) throw new Error('Invalid base64 string');
        for (let bc = 0, bs, buffer, idx = 0;
          buffer = str.charAt(idx++);
          ~buffer && (bs = bc % 4 ? bs * 64 + buffer : buffer,
          bc++ % 4) ? output += String.fromCharCode(255 & bs >> (-2 * bc & 6)) : 0
        ) {
          buffer = chars.indexOf(buffer);
        }
        return output;
      };

      globalThis.btoa = globalThis.btoa || function(value) {
        const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
        let str = String(value);
        let output = '';
        for (let block = 0, charCode, idx = 0, map = chars;
          str.charAt(idx | 0) || (map = '=', idx % 1);
          output += map.charAt(63 & block >> 8 - idx % 1 * 8)
        ) {
          charCode = str.charCodeAt(idx += 3 / 4);
          if (charCode > 0xFF) throw new Error('Invalid character');
          block = block << 8 | charCode;
        }
        return output;
      };

      if (typeof globalThis.setTimeout !== 'function') {
        globalThis.__miruLegacyJsTimerSeq = 1;
        globalThis.__miruLegacyJsTimers = {};
        globalThis.setTimeout = function(callback, delay) {
          const args = Array.prototype.slice.call(arguments, 2);
          const id = globalThis.__miruLegacyJsTimerSeq++;
          globalThis.__miruLegacyJsTimers[id] = true;
          __miruLegacyJsDelay(Math.max(0, Math.min(Number(delay) || 0, 60000))).then(function() {
            if (!globalThis.__miruLegacyJsTimers[id]) return;
            delete globalThis.__miruLegacyJsTimers[id];
            try { callback.apply(globalThis, args); } catch (_) {}
          });
          return id;
        };
        globalThis.clearTimeout = function(id) {
          delete globalThis.__miruLegacyJsTimers[id];
        };
        globalThis.setInterval = function() { return 0; };
        globalThis.clearInterval = function() {};
      }

      globalThis.Buffer = globalThis.Buffer || {
        from: function(data, encoding) {
          const enc = String(encoding || '').toLowerCase();
          let binary = String(data == null ? '' : data);
          if (enc === 'base64' || enc === 'base64url') {
            if (enc === 'base64url') {
              binary = binary.replace(/-/g, '+').replace(/_/g, '/');
            }
            try { binary = atob(binary); } catch (_) { binary = ''; }
          }
          return {
            _data: binary,
            toString: function(outputEncoding) {
              const out = String(outputEncoding || 'utf-8').toLowerCase();
              if (out === 'binary' || out === 'latin1') return this._data;
              try {
                return decodeURIComponent(
                  Array.prototype.map.call(this._data, function(ch) {
                    return '%' + ('00' + ch.charCodeAt(0).toString(16)).slice(-2);
                  }).join('')
                );
              } catch (_) { return this._data; }
            },
            length: binary.length
          };
        },
        isBuffer: function() { return false; },
        concat: function(bufs) {
          const result = (bufs || []).map(function(b) {
            return b && typeof b._data === 'string' ? b._data : String(b == null ? '' : b);
          }).join('');
          return {
            _data: result,
            toString: function(enc) {
              return globalThis.Buffer.from(result).toString(enc);
            },
            length: result.length
          };
        }
      };

      function __miruLegacyJsNormalizeNetworkFetch(url, timeoutOrOptions, headers, cutoff) {
        let options = {};
        if (timeoutOrOptions && typeof timeoutOrOptions === 'object' && !Array.isArray(timeoutOrOptions)) {
          options = timeoutOrOptions;
        } else {
          options = { timeoutSeconds: timeoutOrOptions, headers: headers || {}, cutoff: cutoff || '' };
        }
        return {
          url: String(url),
          timeoutSeconds: Math.max(1, Math.min(Number(options.timeoutSeconds) || 7, 30)),
          headers: __miruLegacyJsHeaders(options.headers || {}),
          cutoff: options.cutoff == null ? '' : String(options.cutoff),
          returnHTML: !!options.returnHTML,
          htmlContent: options.htmlContent == null ? '' : String(options.htmlContent),
          __addonId: globalThis.__miruCurrentAddonId
        };
      }

      globalThis.networkFetch = globalThis.networkFetch || function(url, timeoutOrOptions, headers, cutoff) {
        return (async function() {
          const payload = __miruLegacyJsNormalizeNetworkFetch(url, timeoutOrOptions, headers, cutoff);
          const raw = await __miruAwaitHost('MiruLegacyJsNetworkFetch', payload);
          try {
            return JSON.parse(typeof raw === 'string' ? raw : '{}');
          } catch (_) {
            return { originalUrl: String(url), requests: [], html: null, cookies: null, success: false };
          }
        })();
      };
      globalThis.networkFetchSimple = globalThis.networkFetchSimple || globalThis.networkFetch;

      const __miruOriginalConsole = globalThis.console || {};
      globalThis.console = {
        log: function() {
          sendMessage('MiruLegacyJsLog', JSON.stringify({
            messages: Array.prototype.slice.call(arguments),
            __addonId: globalThis.__miruCurrentAddonId
          }));
          if (__miruOriginalConsole.log) __miruOriginalConsole.log.apply(null, arguments);
        },
        warn: function() {
          sendMessage('MiruLegacyJsLog', JSON.stringify({
            messages: Array.prototype.slice.call(arguments),
            __addonId: globalThis.__miruCurrentAddonId
          }));
          if (__miruOriginalConsole.warn) __miruOriginalConsole.warn.apply(null, arguments);
        },
        error: function() {
          sendMessage('MiruLegacyJsLog', JSON.stringify({
            messages: Array.prototype.slice.call(arguments),
            __addonId: globalThis.__miruCurrentAddonId
          }));
          if (__miruOriginalConsole.error) __miruOriginalConsole.error.apply(null, arguments);
        }
      };
    ''';
  }

  // Module source preparation

  String _prepareModuleSource(String source) {
    return source
        .replaceAllMapped(
          RegExp(r'export\s+default\s+'),
          (Match _) => 'module.exports.default = ',
        )
        .replaceAllMapped(
          RegExp(r'export\s+(async\s+function|function)\s+([A-Za-z0-9_]+)'),
          (Match match) => '${match.group(1)} ${match.group(2)}',
        )
        .replaceAllMapped(
          RegExp(r'export\s+(const|let|var)\s+'),
          (Match match) => '${match.group(1)} ',
        );
  }

  // Utilities

  bool _isMissingFunction(Object? decoded) {
    if (decoded is Map<String, dynamic>) {
      return decoded['__miruMissingFunction'] == true;
    }
    if (decoded is Map) {
      return decoded['__miruMissingFunction'] == true;
    }
    return false;
  }

  Uri _resolveUrl(String value, String baseUrl) {
    final Uri? parsed = Uri.tryParse(value);
    if (parsed != null && parsed.hasScheme) {
      return parsed;
    }
    final Uri? base = Uri.tryParse(baseUrl);
    if (base != null && base.hasScheme) {
      return base.resolve(value);
    }
    throw LegacyJsAddonException('Fetch URL is not valid: $value');
  }

  Future<List<Object?>> _episodeCallArgs(
    LegacyJsInstalledAddon addon,
    LegacyJsSearchResult result,
  ) async {
    final String href = result.href.trim();
    if (_isAsyncModule(addon) || !_looksLikeUrl(href)) {
      return <Object?>[result.href];
    }

    final String html = await _fetchEpisodeHtml(addon, href);
    return <Object?>[html];
  }

  Future<String> _fetchEpisodeHtml(
    LegacyJsInstalledAddon addon,
    String href,
  ) async {
    final Uri uri = _resolveUrl(href, addon.manifest.baseUrl);
    final Map<String, String> baseHeaders = _defaultEpisodeHeaders(addon);
    final String reqUserAgent = baseHeaders['User-Agent'] ?? _userAgent;

    Future<Response<String>> send(Uri requestUri) async {
      final Map<String, String> headers = await _applyCloudflareCookies(
        requestUri,
        Map<String, String>.of(baseHeaders),
      );
      return _dio.getUri<String>(
        requestUri,
        options: Options(
          responseType: ResponseType.plain,
          headers: headers,
          receiveTimeout: const Duration(seconds: 20),
          followRedirects: true,
          validateStatus: (_) => true,
        ),
      );
    }

    final Response<String> response = await _sendWithCloudflare(
      _CloudflareBrowserRequest(uri: uri, method: 'GET', headers: baseHeaders),
      reqUserAgent,
      send,
    );
    return response.data ?? '';
  }

  Map<String, String> _defaultEpisodeHeaders(LegacyJsInstalledAddon addon) {
    return <String, String>{
      'User-Agent': _userAgent,
      'Accept': 'text/html,application/json;q=0.9,*/*;q=0.8',
      'Accept-Language': _acceptLanguage(addon.manifest.language),
      if (addon.manifest.baseUrl.trim().isNotEmpty)
        'Referer': addon.manifest.baseUrl,
    };
  }

  bool _isAsyncModule(LegacyJsInstalledAddon addon) {
    return _boolManifest(addon, 'asyncJS');
  }

  bool _boolManifest(LegacyJsInstalledAddon addon, String key) {
    final Object? value = addon.manifest.raw[key];
    if (value is bool) return value;
    if (value is String) return value.toLowerCase().trim() == 'true';
    return false;
  }

  bool _looksLikeUrl(String value) {
    final Uri? uri = Uri.tryParse(value.trim());
    return uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
  }

  Map<String, dynamic> _asMap(Object? value) {
    if (value is Map<String, dynamic>) {
      return value;
    }
    if (value is String) {
      try {
        return _asMap(jsonDecode(value));
      } on FormatException {
        return <String, dynamic>{};
      }
    }
    if (value is Map) {
      return value.map(
        (Object? key, Object? mapValue) =>
            MapEntry<String, dynamic>(key.toString(), mapValue),
      );
    }
    return <String, dynamic>{};
  }

  Map<String, String> _stringMap(
    Object? value, {
    bool keepEmptyCookie = false,
  }) {
    if (value is! Map) {
      return const <String, String>{};
    }
    return value.map(
      (Object? key, Object? mapValue) => MapEntry<String, String>(
        key.toString(),
        mapValue == null ? '' : mapValue.toString(),
      ),
    )..removeWhere(
      (key, value) =>
          value.trim().isEmpty &&
          !(keepEmptyCookie && key.toLowerCase() == 'cookie'),
    );
  }

  String _acceptLanguage(String language) {
    final String code = language.trim().isEmpty ? 'en' : language.trim();
    return '$code,en;q=0.9,ru;q=0.8,ja;q=0.7,*;q=0.5';
  }

  String _truncateBody(LegacyJsInstalledAddon addon, String body) {
    final bool searchCall = _loaded[addon.id]?.isSearchCall ?? false;
    final int maxBytes = searchCall ? _maxSearchBodyBytes : _maxBodyBytes;
    if (body.length <= maxBytes) return body;
    return body.substring(0, maxBytes);
  }

  String _string(Object? value, {String fallback = ''}) {
    if (value is String && value.trim().isNotEmpty) {
      return value.trim();
    }
    if (value is num || value is bool) {
      return value.toString();
    }
    return fallback;
  }

  int _int(Object? value, {int fallback = 0}) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value.trim()) ?? fallback;
    }
    return fallback;
  }
}

class _CloudflareBrowserRequest {
  const _CloudflareBrowserRequest({
    required this.uri,
    required this.method,
    required this.headers,
    this.body,
  });

  final Uri uri;
  final String method;
  final Map<String, String> headers;
  final String? body;

  _CloudflareBrowserRequest withUri(Uri nextUri) {
    return _CloudflareBrowserRequest(
      uri: nextUri,
      method: method,
      headers: headers,
      body: body,
    );
  }
}

/// A same-origin browser transport used after a native platform encounters a
/// challenge. It shares the platform WebView's default profile with the visible
/// solver, so cookies and the browser fingerprint remain together.
class _CloudflareWebViewSession {
  _CloudflareWebViewSession(this.origin);

  static const Duration _startupTimeout = Duration(seconds: 20);
  static const Duration _requestTimeout = Duration(seconds: 30);
  static const Set<String> _forbiddenHeaders = <String>{
    'accept-charset',
    'accept-encoding',
    'access-control-request-headers',
    'access-control-request-method',
    'connection',
    'content-length',
    'cookie',
    'date',
    'dnt',
    'expect',
    'host',
    'keep-alive',
    'origin',
    'permissions-policy',
    'referer',
    'te',
    'trailer',
    'transfer-encoding',
    'upgrade',
    'user-agent',
    'via',
  };

  final Uri origin;
  HeadlessInAppWebView? _headless;
  InAppWebViewController? _controller;
  Future<void> _tail = Future<void>.value();
  bool _disposed = false;

  Future<Response<String>> send(
    _CloudflareBrowserRequest request, {
    String? cookieHeader,
  }) async {
    final Future<void> previous = _tail;
    final Completer<void> gate = Completer<void>();
    _tail = gate.future;
    try {
      await previous.catchError((Object _) {});
      if (_disposed) {
        throw StateError('The Cloudflare browser session has been disposed.');
      }
      await _ensureReady();
      await _syncCookies(request.uri, cookieHeader);
      return await _fetch(request);
    } finally {
      if (!gate.isCompleted) gate.complete();
    }
  }

  Future<void> _ensureReady() async {
    final HeadlessInAppWebView? current = _headless;
    if (current != null && current.isRunning() && _controller != null) return;

    final Completer<void> loaded = Completer<void>();
    final HeadlessInAppWebView headless = HeadlessInAppWebView(
      initialSize: const Size(1024, 768),
      initialUrlRequest: URLRequest(url: WebUri(origin.toString())),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        thirdPartyCookiesEnabled: true,
      ),
      onWebViewCreated: (InAppWebViewController controller) {
        _controller = controller;
      },
      onLoadStop: (InAppWebViewController controller, WebUri? url) {
        if (!loaded.isCompleted) loaded.complete();
      },
    );
    _headless = headless;
    await headless.run().timeout(_startupTimeout);
    await loaded.future.timeout(_startupTimeout);
    _controller ??= headless.webViewController;
    if (_controller == null) {
      throw StateError('The embedded WebView did not create a controller.');
    }
  }

  Future<void> _syncCookies(Uri uri, String? cookieHeader) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null || cookieHeader == null) return;
    final WebUri cookieUri = WebUri(uri.toString());
    for (final String pair in cookieHeader.split(';')) {
      final int separator = pair.indexOf('=');
      if (separator <= 0) continue;
      final String name = pair.substring(0, separator).trim();
      final String value = pair.substring(separator + 1).trim();
      if (name.isEmpty || value.isEmpty) continue;
      try {
        await CookieManager.instance()
            .setCookie(
              url: cookieUri,
              name: name,
              value: value,
              path: '/',
              isSecure: uri.scheme == 'https',
              webViewController: controller,
            )
            .timeout(const Duration(seconds: 2));
      } catch (_) {
        // The visible and headless WebViews normally share the same profile;
        // explicit syncing is only a reliability fallback.
      }
    }
  }

  Future<Response<String>> _fetch(_CloudflareBrowserRequest request) async {
    final InAppWebViewController controller = _controller!;
    final Map<String, String> safeHeaders =
        Map<String, String>.of(request.headers)
          ..removeWhere((String name, String _) {
            final String lower = name.toLowerCase();
            return _forbiddenHeaders.contains(lower) ||
                lower.startsWith('proxy-') ||
                lower.startsWith('sec-');
          });
    final CallAsyncJavaScriptResult? result = await controller
        .callAsyncJavaScript(
          functionBody: r'''
const options = {
  method: method,
  credentials: 'include',
  redirect: 'follow',
  headers: headers
};
if (body !== null && method !== 'GET' && method !== 'HEAD') {
  options.body = body;
}
const response = await fetch(url, options);
const responseHeaders = {};
response.headers.forEach((value, name) => {
  responseHeaders[name] = value;
});
return {
  status: response.status,
  statusText: response.statusText,
  url: response.url,
  headers: responseHeaders,
  body: await response.text()
};
''',
          arguments: <String, dynamic>{
            'url': request.uri.toString(),
            'method': request.method,
            'headers': safeHeaders,
            'body': request.body,
          },
        )
        .timeout(_requestTimeout);
    final String error = result?.error?.trim() ?? '';
    if (error.isNotEmpty) {
      throw StateError('Embedded WebView request failed: $error');
    }
    final Map<String, dynamic> value = _asMap(result?.value);
    if (value.isEmpty) {
      throw StateError('Embedded WebView returned no request result.');
    }

    final Map<String, List<String>> responseHeaders = <String, List<String>>{};
    final Object? rawHeaders = value['headers'];
    if (rawHeaders is Map) {
      for (final MapEntry<Object?, Object?> entry in rawHeaders.entries) {
        final String name = entry.key.toString();
        final Object? rawValue = entry.value;
        responseHeaders[name] = rawValue is List
            ? rawValue.map((Object? item) => item.toString()).toList()
            : <String>[rawValue?.toString() ?? ''];
      }
    }

    final Uri finalUri = Uri.tryParse('${value['url'] ?? ''}') ?? request.uri;
    final List<RedirectRecord> redirects = finalUri == request.uri
        ? const <RedirectRecord>[]
        : <RedirectRecord>[RedirectRecord(302, request.method, finalUri)];
    return Response<String>(
      requestOptions: RequestOptions(
        path: request.uri.toString(),
        method: request.method,
        headers: request.headers,
        data: request.body,
      ),
      data: value['body']?.toString() ?? '',
      statusCode: _asInt(value['status']),
      statusMessage: value['statusText']?.toString(),
      headers: Headers.fromMap(responseHeaders),
      redirects: redirects,
    );
  }

  Map<String, dynamic> _asMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      return value.map(
        (Object? key, Object? item) =>
            MapEntry<String, dynamic>(key.toString(), item),
      );
    }
    if (value is String) {
      try {
        return _asMap(jsonDecode(value));
      } on FormatException {
        return <String, dynamic>{};
      }
    }
    return <String, dynamic>{};
  }

  int? _asInt(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }

  Future<void> dispose({bool waitForRequests = true}) async {
    if (_disposed) return;
    _disposed = true;
    if (waitForRequests) {
      await _tail.catchError((Object _) {});
    }
    final HeadlessInAppWebView? headless = _headless;
    _headless = null;
    _controller = null;
    if (headless == null) return;
    try {
      await headless.dispose().timeout(const Duration(seconds: 5));
    } catch (_) {}
  }
}

// One in-memory jar per module and exact origin. Domain attributes never
// widen scope. Removing the jar also detaches any outstanding responses.
class _FetchCookies {
  final _entries = <(String, String), io.Cookie>{};

  void apply(Uri uri, Map<String, String> headers) {
    if (headers.keys.any((key) => key.toLowerCase() == 'cookie')) return;
    final now = DateTime.now();
    _entries.removeWhere((_, c) => c.expires?.isAfter(now) == false);
    final path = uri.path.isEmpty ? '/' : uri.path;
    final matching = _entries.values.where((c) {
      final scope = c.path!;
      return path == scope ||
          path.startsWith(scope.endsWith('/') ? scope : '$scope/');
    }).toList()..sort((a, b) => b.path!.length.compareTo(a.path!.length));
    if (matching.isNotEmpty) {
      headers['Cookie'] = matching
          .map((c) => '${c.name}=${c.value}')
          .join('; ');
    }
  }

  void store(Uri uri, List<String> values) {
    final now = DateTime.now();
    for (final value in values) {
      if (value.length > 4096) continue;
      try {
        final cookie = io.Cookie.fromSetCookieValue(value);
        if (cookie.secure && uri.scheme != 'https') continue;
        final domain = cookie.domain?.toLowerCase().replaceFirst(
          RegExp(r'^\.'),
          '',
        );
        if (domain != null && domain != uri.host) continue;
        if (cookie.path?.startsWith('/') != true) {
          final slash = uri.path.lastIndexOf('/');
          cookie.path = slash <= 0 ? '/' : uri.path.substring(0, slash);
        }
        final key = (cookie.name, cookie.path!);
        final age = cookie.maxAge;
        if (age != null) {
          final seconds = age.clamp(0, const Duration(days: 400).inSeconds);
          cookie.expires = now.add(Duration(seconds: seconds));
        }
        _entries.remove(key);
        if (cookie.expires?.isAfter(now) == false) continue;
        _entries[key] = cookie;
        if (_entries.length > 32) _entries.remove(_entries.keys.first);
      } on Exception {
        // Ignore an invalid cookie without discarding the other fields.
      }
    }
  }
}

class _LoadedLegacyJsModule {
  _LoadedLegacyJsModule({
    required this.addon,
    required this.scriptPath,
    required this.logs,
  });

  final LegacyJsInstalledAddon addon;
  final String scriptPath;
  final List<String> logs;
  final sessions = <String, _FetchCookies>{};
  String? activeFunctionName;
  bool _disposed = false;
  final Set<CancelToken> _cancelTokens = <CancelToken>{};
  final List<Completer<void>> _delayCompleters = <Completer<void>>[];

  void cancelPendingDelays() {
    for (final Completer<void> c in _delayCompleters.toList()) {
      if (!c.isCompleted) c.complete();
    }
    _delayCompleters.clear();
  }

  bool get isSearchCall {
    final String name = activeFunctionName ?? '';
    return name == 'searchResults' ||
        name == 'searchContent' ||
        name == 'search' ||
        name == 'searchAnime' ||
        name == 'searchAnimes' ||
        name == 'searchResult';
  }

  void registerCancelToken(CancelToken token) {
    if (_disposed) {
      token.cancel('Addon runtime is disposing.');
      return;
    }
    _cancelTokens.add(token);
  }

  void unregisterCancelToken(CancelToken token) {
    _cancelTokens.remove(token);
  }

  void cancelPendingFetches() {
    for (final CancelToken token in _cancelTokens.toList(growable: false)) {
      if (!token.isCancelled) {
        token.cancel('Addon runtime disposed before fetch completed.');
      }
    }
    _cancelTokens.clear();
  }
}
