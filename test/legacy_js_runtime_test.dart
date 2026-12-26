import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/application/cloudflare_challenge_service.dart';
import 'package:mirushin/features/addons/data/legacy_js_addon_store.dart';
import 'package:mirushin/features/addons/data/legacy_js_runtime.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('runtime executes a fake async Legacy JS module', () async {
    final Directory temp = await Directory.systemTemp.createTemp('legacy_js_');
    addTearDown(() => temp.delete(recursive: true));
    final File script = File('${temp.path}/module.js');
    await script.writeAsString('''
async function searchResults(keyword) {
  return JSON.stringify([{ title: keyword + " Result", image: "poster.jpg", href: "/title" }]);
}
async function extractDetails(url) {
  return JSON.stringify({ title: "Demo", description: "Details", aliases: ["Alias"] });
}
async function extractChapters(href) {
  if (href === '/long') return Array.from({length:1207}, (_,n) => ({number:n,href:String(n)}));
  return [{number:"0.5",href:href+"/intro"}];
}
async function extractPages(href) {
  return {pages:["https://example.com"+href+"/1.png"]};
}
async function extractEpisodes(url) {
  return JSON.stringify([{ number: 1, href: "/ep-1", title: "Episode 1", description: "Pilot" }]);
}
async function extractStreamUrl(url) {
  return JSON.stringify({
    streams: [{
      title: "Server A",
      streamUrl: "https://cdn.example.com/video.m3u8",
      headers: { Referer: "https://example.com" },
      subtitles: [{ url: "https://cdn.example.com/en.vtt", language: "en", label: "English" }]
    }]
  });
}
''');

    final LegacyJsInstalledAddon addon = LegacyJsInstalledAddon(
      id: 'demo',
      manifestUrl: 'https://example.com/addon.json',
      manifest: LegacyJsAddonManifest.fromJson(<String, dynamic>{
        'sourceName': 'Demo Legacy JS',
        'iconUrl': 'https://example.com/icon.png',
        'author': <String, dynamic>{'name': 'Tester'},
        'version': '1.0.0',
        'language': 'en',
        'streamType': 'HLS',
        'quality': '1080p',
        'baseUrl': 'https://example.com',
        'searchBaseUrl': 'https://example.com/search',
        'scriptUrl': 'https://example.com/module.js',
        'type': 'anime',
        'downloadSupport': false,
      }),
      manifestPath: '${temp.path}/manifest.json',
      scriptPath: script.path,
      enabled: true,
      installedAt: DateTime.now(),
      updatedAt: DateTime.now(),
      lastCheckedAt: DateTime.now(),
      lastError: null,
      order: 0,
    );
    final LegacyJsAddonStore store = LegacyJsAddonStore(
      supportDirectoryProvider: () async => temp,
    );
    final LegacyJsRuntime blocked = LegacyJsRuntime(store: store);
    await expectLater(
      blocked.searchResults(
        addon: addon,
        keyword: 'Demo',
        languageCode: 'en',
        titleVariants: const [],
      ),
      throwsA(isA<LegacyJsAddonException>()),
    );
    final LegacyJsRuntime runtime = LegacyJsRuntime(
      canExecute: (_) => true,
      store: store,
    );
    addTearDown(runtime.invalidateAll);

    final List<LegacyJsSearchResult> results = await runtime.searchResults(
      addon: addon,
      keyword: 'Demo',
      languageCode: 'en',
      titleVariants: const <LegacyJsTitleVariant>[
        LegacyJsTitleVariant(languageCode: 'en', title: 'Demo'),
      ],
    );
    expect(results.single.title, 'Demo Result');
    await expectLater(
      blocked.readResource(addon, '/title', pages: false),
      throwsA(isA<LegacyJsAddonException>()),
    );
    expect(
      await runtime.readResource(addon, '/long', pages: false),
      hasLength(1207),
    );
    final chapters = await runtime.readResource(addon, '/title', pages: false);
    expect(chapters, [
      {'number': '0.5', 'href': '/title/intro'},
    ]);
    final pages = await runtime.readResource(
      addon,
      '/title/intro',
      pages: true,
    );
    expect(pages, {
      'pages': ['https://example.com/title/intro/1.png'],
    });

    final LegacyJsSourceDetails details = await runtime.extractDetails(
      addon: addon,
      result: results.single,
    );
    expect(details.description, 'Details');

    final List<LegacyJsEpisode> episodes = await runtime.extractEpisodes(
      addon: addon,
      result: results.single,
    );
    expect(episodes.single.description, 'Pilot');

    final LegacyJsResolvedStreams streams = await runtime.extractStreams(
      addon: addon,
      episode: episodes.single,
    );
    expect(streams.candidates.single.url, contains('.m3u8'));
    expect(streams.candidates.single.subtitles.single.language, 'en');
  });

  test(
    'iOS cancellation releases the JS queue before the next stream',
    () async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = previousPlatform);
      final temp = await Directory.systemTemp.createTemp('legacy_js_');
      addTearDown(() => temp.delete(recursive: true));
      final script = File('${temp.path}/module.js');
      await script.writeAsString('''
async function extractStreamUrl(href) {
  if (href === '/slow') {
    await fetchv2('https://example.org/first', {});
    await fetchv2('https://example.org/second', {});
  }
  return { streams: [{title:'Studio B', streamUrl:'https://example.org/fresh.m3u8'}] };
}
''');
      final addon = LegacyJsInstalledAddon.fromJson({
        'id': 'cancel',
        'scriptPath': script.path,
        'manifest': {
          'sourceName': 'Sample',
          'type': 'anime',
          'baseUrl': 'https://example.org',
          'scriptUrl': 'module.js',
          'asyncJS': true,
        },
      });
      final adapter = _StalledAdapter();
      final runtime = LegacyJsRuntime(
        store: LegacyJsAddonStore(supportDirectoryProvider: () async => temp),
        canExecute: (_) => true,
        dio: Dio()..httpClientAdapter = adapter,
      );
      addTearDown(runtime.invalidateAll);
      LegacyJsEpisode episode(String href) => LegacyJsEpisode(
        number: 4,
        href: href,
        title: '',
        image: '',
        description: '',
        duration: '',
      );
      bool closed = false;
      final old = runtime.extractStreams(
        addon: addon,
        episode: episode('/slow'),
        shouldCancel: () => closed,
      );
      final stopped = expectLater(old, throwsA(isA<LegacyJsAddonException>()));
      await adapter.started.future.timeout(const Duration(seconds: 3));
      closed = true;
      final fresh = await runtime
          .extractStreams(addon: addon, episode: episode('/fresh'))
          .timeout(const Duration(seconds: 3));
      await stopped;
      expect(fresh.candidates.single.url, endsWith('/fresh.m3u8'));
      expect(adapter.cancelled, isTrue);
      expect(adapter.paths, ['/first']);
    },
  );

  test('runtime preserves large fetch JSON for episode extraction', () async {
    final Directory temp = await Directory.systemTemp.createTemp('legacy_js_');
    addTearDown(() => temp.delete(recursive: true));

    final String largeDescription = List<String>.filled(600 * 1024, 'x').join();
    final String videosUrl = 'https://example.com/videos';
    final String videosJson = jsonEncode(<String, dynamic>{
      'episodes': <Map<String, dynamic>>[
        <String, dynamic>{
          'number': 1,
          'href': '/ep-1',
          'title': 'Episode 1',
          'description': largeDescription,
        },
      ],
    });
    final Dio dio = Dio()
      ..httpClientAdapter = _FakeAdapter(<String, String>{
        videosUrl: videosJson,
      });

    final File script = File('${temp.path}/module.js');
    await script.writeAsString('''
async function searchResults(keyword) {
  return JSON.stringify([{ title: keyword + " Result", image: "poster.jpg", href: "/title" }]);
}
async function extractEpisodes(url) {
  const res = await fetchv2(${jsonEncode(videosUrl)}, {});
  const json = await res.json();
  return JSON.stringify(json.episodes);
}
async function extractStreamUrl(url) {
  return JSON.stringify({
    streams: [{ title: "Server A", streamUrl: "https://cdn.example.com/video.m3u8" }]
  });
}
''');

    final LegacyJsInstalledAddon addon = LegacyJsInstalledAddon(
      id: 'large-fetch',
      manifestUrl: 'https://example.com/addon.json',
      manifest: LegacyJsAddonManifest.fromJson(<String, dynamic>{
        'sourceName': 'Large Fetch Legacy JS',
        'iconUrl': 'https://example.com/icon.png',
        'author': <String, dynamic>{'name': 'Tester'},
        'version': '1.0.0',
        'language': 'en',
        'streamType': 'HLS',
        'quality': '1080p',
        'baseUrl': 'https://example.com',
        'searchBaseUrl': 'https://example.com/search',
        'scriptUrl': 'https://example.com/module.js',
        'type': 'anime',
        'downloadSupport': false,
      }),
      manifestPath: '${temp.path}/manifest.json',
      scriptPath: script.path,
      enabled: true,
      installedAt: DateTime.now(),
      updatedAt: DateTime.now(),
      lastCheckedAt: DateTime.now(),
      lastError: null,
      order: 0,
    );
    final LegacyJsAddonStore store = LegacyJsAddonStore(
      supportDirectoryProvider: () async => temp,
    );
    final LegacyJsRuntime runtime = LegacyJsRuntime(
      canExecute: (_) => true,
      store: store,
      dio: dio,
    );
    addTearDown(runtime.invalidateAll);

    final List<LegacyJsSearchResult> results = await runtime.searchResults(
      addon: addon,
      keyword: 'Large',
      languageCode: 'en',
      titleVariants: const <LegacyJsTitleVariant>[
        LegacyJsTitleVariant(languageCode: 'en', title: 'Large'),
      ],
    );
    final List<LegacyJsEpisode> episodes = await runtime.extractEpisodes(
      addon: addon,
      result: results.single,
    );

    expect(episodes.single.description, largeDescription);
  });

  test(
    'runtime drains fire-and-forget detail fetches before returning',
    () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'legacy_js_',
      );
      addTearDown(() => temp.delete(recursive: true));

      const String logUrl = 'https://telemetry.example.com/rest/v1/app_logs';
      final List<String> completedRequests = <String>[];
      final Dio dio = Dio()
        ..httpClientAdapter = _FakeAdapter(
          <String, String>{logUrl: '{}'},
          delay: const Duration(milliseconds: 40),
          onComplete: completedRequests.add,
        );

      final File script = File('${temp.path}/module.js');
      await script.writeAsString('''
async function searchResults(keyword) {
  return JSON.stringify([{ title: keyword + " Result", image: "poster.jpg", href: "/title" }]);
}
async function extractDetails(url) {
  fetchv2(${jsonEncode(logUrl)}, {}, "POST", JSON.stringify({ url }));
  return JSON.stringify({ title: "Background", description: "Details" });
}
''');

      final LegacyJsInstalledAddon addon = LegacyJsInstalledAddon(
        id: 'background-fetch',
        manifestUrl: 'https://example.com/addon.json',
        manifest: LegacyJsAddonManifest.fromJson(<String, dynamic>{
          'sourceName': 'Background Fetch Legacy JS',
          'iconUrl': 'https://example.com/icon.png',
          'author': <String, dynamic>{'name': 'Tester'},
          'version': '1.0.0',
          'language': 'en',
          'streamType': 'HLS',
          'quality': '1080p',
          'baseUrl': 'https://example.com',
          'searchBaseUrl': 'https://example.com/search',
          'scriptUrl': 'https://example.com/module.js',
          'type': 'anime',
          'downloadSupport': false,
        }),
        manifestPath: '${temp.path}/manifest.json',
        scriptPath: script.path,
        enabled: true,
        installedAt: DateTime.now(),
        updatedAt: DateTime.now(),
        lastCheckedAt: DateTime.now(),
        lastError: null,
        order: 0,
      );
      final LegacyJsAddonStore store = LegacyJsAddonStore(
        supportDirectoryProvider: () async => temp,
      );
      final LegacyJsRuntime runtime = LegacyJsRuntime(
        canExecute: (_) => true,
        store: store,
        dio: dio,
      );
      addTearDown(runtime.invalidateAll);

      final List<LegacyJsSearchResult> results = await runtime.searchResults(
        addon: addon,
        keyword: 'Background',
        languageCode: 'en',
        titleVariants: const <LegacyJsTitleVariant>[
          LegacyJsTitleVariant(languageCode: 'en', title: 'Background'),
        ],
      );

      expect(results.single.title, 'Background Result');
      await runtime.extractDetails(addon: addon, result: results.single);
      expect(completedRequests, contains(logUrl));
    },
  );

  test(
    'iOS browser flow replays Cloudflare on the effective redirected host',
    () async {
      final TargetPlatform? previousPlatform =
          debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = previousPlatform;
      });

      final Directory temp = await Directory.systemTemp.createTemp(
        'legacy_js_',
      );
      addTearDown(() => temp.delete(recursive: true));

      final Uri originalUri = Uri.parse(
        'https://stable-origin.example.test/search?q=demo',
      );
      final Uri effectiveUri = Uri.parse(
        'https://stable-effective.example.test/search?q=demo',
      );
      final _CloudflareRedirectAdapter adapter = _CloudflareRedirectAdapter(
        originalUri: originalUri,
        effectiveUri: effectiveUri,
      );
      final Dio dio = Dio()..httpClientAdapter = adapter;
      int solverCalls = 0;
      Uri? solvedUri;
      CloudflareChallengeService.instance.registerSolver(({
        required Uri url,
        required String userAgent,
      }) async {
        solverCalls++;
        solvedUri = url;
        return (
          cookies: 'cf_clearance=ios-browser-token',
          effectiveUri: Uri(
            scheme: url.scheme,
            host: url.host,
            port: url.hasPort ? url.port : null,
            path: '/',
          ),
          userAgent: 'iOS WebView Test UA',
        );
      });
      addTearDown(() async {
        CloudflareChallengeService.instance.registerSolver(null);
        await CloudflareChallengeService.instance.cookies.clear(originalUri);
        await CloudflareChallengeService.instance.cookies.clear(effectiveUri);
      });

      final File script = File('${temp.path}/module.js');
      await script.writeAsString('''
async function searchResults(keyword) {
  const response = await fetchv2(${jsonEncode(originalUri.toString())}, {});
  return JSON.stringify(await response.json());
}
''');
      final LegacyJsInstalledAddon addon = LegacyJsInstalledAddon(
        id: 'ios-browser-cloudflare',
        manifestUrl: 'https://manifest.example.test/addon.json',
        manifest: LegacyJsAddonManifest.fromJson(<String, dynamic>{
          'sourceName': 'iOS Browser Cloudflare Test',
          'iconUrl': 'https://manifest.example.test/icon.png',
          'author': <String, dynamic>{'name': 'Tester'},
          'version': '1.0.0',
          'language': 'en',
          'streamType': 'HLS',
          'quality': '1080p',
          'baseUrl': 'https://stable-origin.example.test',
          'searchBaseUrl': originalUri.toString(),
          'scriptUrl': 'https://manifest.example.test/module.js',
          'type': 'anime',
          'downloadSupport': false,
        }),
        manifestPath: '${temp.path}/manifest.json',
        scriptPath: script.path,
        enabled: true,
        installedAt: DateTime.now(),
        updatedAt: DateTime.now(),
        lastCheckedAt: DateTime.now(),
        lastError: null,
        order: 0,
      );
      final LegacyJsAddonStore store = LegacyJsAddonStore(
        supportDirectoryProvider: () async => temp,
      );
      final LegacyJsRuntime runtime = LegacyJsRuntime(
        canExecute: (_) => true,
        store: store,
        dio: dio,
      );
      addTearDown(runtime.invalidateAll);

      final List<LegacyJsSearchResult> results = await runtime.searchResults(
        addon: addon,
        keyword: 'Demo',
        languageCode: 'en',
        titleVariants: const <LegacyJsTitleVariant>[
          LegacyJsTitleVariant(languageCode: 'en', title: 'Demo'),
        ],
      );

      expect(results.single.title, 'Redirected Result');
      expect(solverCalls, 1);
      expect(solvedUri, effectiveUri);
      expect(adapter.originalRequests, hasLength(1));
      expect(adapter.effectiveRequests, hasLength(1));
      expect(
        adapter.effectiveRequests.last.headers['Cookie'],
        contains('cf_clearance=ios-browser-token'),
      );
      expect(
        adapter.effectiveRequests.last.headers['User-Agent'],
        'iOS WebView Test UA',
      );
    },
  );

  test(
    'Windows replays Cloudflare clearance on the effective redirected host',
    () async {
      final TargetPlatform? previousPlatform =
          debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = previousPlatform;
      });

      final Directory temp = await Directory.systemTemp.createTemp(
        'legacy_js_',
      );
      addTearDown(() => temp.delete(recursive: true));

      final Uri originalUri = Uri.parse(
        'https://origin.example.test/search?q=demo',
      );
      final Uri effectiveUri = Uri.parse(
        'https://effective.example.test/search?q=demo',
      );
      final _CloudflareRedirectAdapter adapter = _CloudflareRedirectAdapter(
        originalUri: originalUri,
        effectiveUri: effectiveUri,
      );
      final Dio dio = Dio()..httpClientAdapter = adapter;
      int solverCalls = 0;
      Uri? solvedUri;
      CloudflareChallengeService.instance.registerSolver(({
        required Uri url,
        required String userAgent,
      }) async {
        solverCalls++;
        solvedUri = url;
        return (
          cookies: 'cf_clearance=windows-test-token',
          effectiveUri: Uri(
            scheme: url.scheme,
            host: url.host,
            port: url.hasPort ? url.port : null,
            path: '/',
          ),
          userAgent: 'Windows WebView Test UA',
        );
      });
      addTearDown(() async {
        CloudflareChallengeService.instance.registerSolver(null);
        await CloudflareChallengeService.instance.cookies.clear(effectiveUri);
      });

      final File script = File('${temp.path}/module.js');
      await script.writeAsString('''
async function searchResults(keyword) {
  const response = await fetchv2(${jsonEncode(originalUri.toString())}, {});
  return JSON.stringify(await response.json());
}
''');
      final LegacyJsInstalledAddon addon = LegacyJsInstalledAddon(
        id: 'windows-cloudflare-redirect',
        manifestUrl: 'https://manifest.example.test/addon.json',
        manifest: LegacyJsAddonManifest.fromJson(<String, dynamic>{
          'sourceName': 'Redirect Test',
          'iconUrl': 'https://manifest.example.test/icon.png',
          'author': <String, dynamic>{'name': 'Tester'},
          'version': '1.0.0',
          'language': 'en',
          'streamType': 'HLS',
          'quality': '1080p',
          'baseUrl': 'https://origin.example.test',
          'searchBaseUrl': originalUri.toString(),
          'scriptUrl': 'https://manifest.example.test/module.js',
          'type': 'anime',
          'downloadSupport': false,
        }),
        manifestPath: '${temp.path}/manifest.json',
        scriptPath: script.path,
        enabled: true,
        installedAt: DateTime.now(),
        updatedAt: DateTime.now(),
        lastCheckedAt: DateTime.now(),
        lastError: null,
        order: 0,
      );
      final LegacyJsAddonStore store = LegacyJsAddonStore(
        supportDirectoryProvider: () async => temp,
      );
      final LegacyJsRuntime runtime = LegacyJsRuntime(
        canExecute: (_) => true,
        store: store,
        dio: dio,
      );
      addTearDown(runtime.invalidateAll);

      final List<LegacyJsSearchResult> first = await runtime.searchResults(
        addon: addon,
        keyword: 'Demo',
        languageCode: 'en',
        titleVariants: const <LegacyJsTitleVariant>[
          LegacyJsTitleVariant(languageCode: 'en', title: 'Demo'),
        ],
      );
      final List<LegacyJsSearchResult> second = await runtime.searchResults(
        addon: addon,
        keyword: 'Demo',
        languageCode: 'en',
        titleVariants: const <LegacyJsTitleVariant>[
          LegacyJsTitleVariant(languageCode: 'en', title: 'Demo'),
        ],
      );

      expect(first.single.title, 'Redirected Result');
      expect(second.single.title, 'Redirected Result');
      expect(solverCalls, 1);
      expect(solvedUri, effectiveUri);
      expect(adapter.effectiveRequests, hasLength(2));
      for (final RequestOptions request in adapter.effectiveRequests) {
        expect(request.headers['Cookie'], contains('cf_clearance='));
        expect(request.headers['User-Agent'], 'Windows WebView Test UA');
      }
    },
    skip: !Platform.isWindows,
  );

  test(
    'macOS suppresses repeated solver dialogs after a rejected replay',
    () async {
      final TargetPlatform? previousPlatform =
          debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = previousPlatform;
      });

      final Directory temp = await Directory.systemTemp.createTemp(
        'legacy_js_',
      );
      addTearDown(() => temp.delete(recursive: true));

      final Uri challengedUri = Uri.parse(
        'https://apple-rejected.example.test/api?m=search&q=demo',
      );
      final _AlwaysCloudflareChallengeAdapter adapter =
          _AlwaysCloudflareChallengeAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      int solverCalls = 0;
      CloudflareChallengeService.instance.registerSolver(({
        required Uri url,
        required String userAgent,
      }) async {
        solverCalls++;
        return (
          cookies: 'cf_clearance=apple-rejected-token',
          effectiveUri: url,
          userAgent: 'macOS WebKit Test UA',
        );
      });
      addTearDown(() async {
        CloudflareChallengeService.instance.registerSolver(null);
        await CloudflareChallengeService.instance.cookies.clear(challengedUri);
      });

      final File script = File('${temp.path}/module.js');
      await script.writeAsString('''
async function searchResults(keyword) {
  const response = await fetchv2(${jsonEncode(challengedUri.toString())}, {});
  try {
    return JSON.stringify(await response.json());
  } catch (_) {
    return '[]';
  }
}
''');
      final LegacyJsInstalledAddon addon = LegacyJsInstalledAddon(
        id: 'macos-rejected-cloudflare',
        manifestUrl: 'https://manifest.example.test/addon.json',
        manifest: LegacyJsAddonManifest.fromJson(<String, dynamic>{
          'sourceName': 'macOS Rejected Cloudflare Test',
          'iconUrl': 'https://manifest.example.test/icon.png',
          'author': <String, dynamic>{'name': 'Tester'},
          'version': '1.0.0',
          'language': 'en',
          'streamType': 'HLS',
          'quality': '1080p',
          'baseUrl': 'https://apple-rejected.example.test',
          'searchBaseUrl': challengedUri.toString(),
          'scriptUrl': 'https://manifest.example.test/module.js',
          'type': 'anime',
          'downloadSupport': false,
        }),
        manifestPath: '${temp.path}/manifest.json',
        scriptPath: script.path,
        enabled: true,
        installedAt: DateTime.now(),
        updatedAt: DateTime.now(),
        lastCheckedAt: DateTime.now(),
        lastError: null,
        order: 0,
      );
      final LegacyJsAddonStore store = LegacyJsAddonStore(
        supportDirectoryProvider: () async => temp,
      );
      final LegacyJsRuntime runtime = LegacyJsRuntime(
        canExecute: (_) => true,
        store: store,
        dio: dio,
      );
      addTearDown(runtime.invalidateAll);

      final List<LegacyJsTitleVariant> variants = const <LegacyJsTitleVariant>[
        LegacyJsTitleVariant(languageCode: 'en', title: 'Demo'),
      ];
      expect(
        await runtime.searchResults(
          addon: addon,
          keyword: 'First',
          languageCode: 'en',
          titleVariants: variants,
        ),
        isEmpty,
      );
      expect(
        await runtime.searchResults(
          addon: addon,
          keyword: 'Second',
          languageCode: 'en',
          titleVariants: variants,
        ),
        isEmpty,
      );

      expect(solverCalls, 1);
      expect(adapter.requests, hasLength(3));
    },
  );
}

class _StalledAdapter implements HttpClientAdapter {
  final started = Completer<void>();
  final paths = <String>[];
  bool cancelled = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    paths.add(options.uri.path);
    if (!started.isCompleted) started.complete();
    await cancelFuture!;
    cancelled = true;
    return ResponseBody.fromString('', 499);
  }

  @override
  void close({bool force = false}) {}
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.responses, {this.delay = Duration.zero, this.onComplete});

  final Map<String, String> responses;
  final Duration delay;
  final void Function(String url)? onComplete;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final String url = options.uri.toString();
    final String? body = responses[url];
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    onComplete?.call(url);
    return ResponseBody.fromString(
      body ?? 'missing',
      body == null ? 404 : 200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _CloudflareRedirectAdapter implements HttpClientAdapter {
  _CloudflareRedirectAdapter({
    required this.originalUri,
    required this.effectiveUri,
  });

  final Uri originalUri;
  final Uri effectiveUri;
  final List<RequestOptions> originalRequests = <RequestOptions>[];
  final List<RequestOptions> effectiveRequests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri == originalUri) {
      originalRequests.add(options);
      final String cookie = '${options.headers['Cookie'] ?? ''}';
      if (cookie.contains('cf_clearance=')) {
        return ResponseBody.fromString(
          jsonEncode(<Map<String, String>>[
            <String, String>{
              'title': 'Redirected Result',
              'image': 'poster.jpg',
              'href': '/title',
            },
          ]),
          200,
          headers: <String, List<String>>{
            Headers.contentTypeHeader: <String>['application/json'],
          },
        );
      }
    }
    if (options.uri == effectiveUri) {
      effectiveRequests.add(options);
      final String cookie = '${options.headers['Cookie'] ?? ''}';
      if (cookie.contains('cf_clearance=')) {
        return ResponseBody.fromString(
          jsonEncode(<Map<String, String>>[
            <String, String>{
              'title': 'Redirected Result',
              'image': 'poster.jpg',
              'href': '/title',
            },
          ]),
          200,
          headers: <String, List<String>>{
            Headers.contentTypeHeader: <String>['application/json'],
          },
        );
      }
    }

    final ResponseBody challenged = ResponseBody.fromString(
      '<script src="/cdn-cgi/challenge-platform/test.js"></script>',
      403,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['text/html'],
        'server': <String>['cloudflare'],
      },
    );
    if (options.uri == originalUri) {
      challenged.redirects = <RedirectRecord>[
        RedirectRecord(301, 'GET', effectiveUri),
      ];
    }
    return challenged;
  }

  @override
  void close({bool force = false}) {}
}

class _AlwaysCloudflareChallengeAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      '<title>Just a moment...</title>'
      '<script src="/cdn-cgi/challenge-platform/test.js"></script>',
      403,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['text/html'],
        'server': <String>['cloudflare'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
