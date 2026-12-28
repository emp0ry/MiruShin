import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/data/legacy_js_addon_store.dart';
import 'package:mirushin/features/addons/data/legacy_js_runtime.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LegacyJsRuntime runtime;
  late _Adapter adapter;

  LegacyJsInstalledAddon addon(String id) => LegacyJsInstalledAddon.fromJson({
    'id': id,
    'scriptPath': 'module.js',
    'manifest': {
      'sourceName': 'Sample',
      'type': 'anime',
      'baseUrl': 'https://example.invalid',
      'scriptUrl': 'module.js',
      'asyncJS': true,
    },
  });

  setUp(() {
    adapter = _Adapter();
    runtime = LegacyJsRuntime(
      store: _Scripts(),
      canExecute: (_) => true,
      dio: Dio()..httpClientAdapter = adapter,
    );
    addTearDown(runtime.invalidateAll);
  });

  Future<Object?> fetch(
    String url, {
    String id = 'a',
    Object? session = true,
    bool bytes = false,
    String? cookie,
  }) => runtime.readResource(
    addon(id),
    jsonEncode({
      'url': url,
      'options': {'session': session, if (bytes) 'responseType': 'bytes'},
      'headers': {'cOoKiE': ?cookie},
    }),
    pages: true,
  );

  test(
    'binary responses preserve all octets with or without a session',
    () async {
      final data = List.generate(256, (i) => i);
      expect(await fetch('/bytes', bytes: true, session: false), [
        200,
        data,
        data,
        base64Encode(data),
      ]);
      expect(await fetch('/echo'), 'none');
      expect(await fetch('/bytes', bytes: true), [
        200,
        data,
        data,
        base64Encode(data),
      ]);
      expect(await fetch('/echo'), 'id=one');
      expect(await fetch('/echo', session: false), 'none');
      expect(adapter.requests.last.followRedirects, isTrue);
    },
  );

  test(
    'scopes cookies by module, origin and path and honors explicit headers',
    () async {
      expect(await fetch('/sub/set'), 'none');
      expect(await fetch('/sub/echo'), 'path=local; id=one');
      expect(await fetch('/submarine'), 'id=one');
      expect(await fetch('/echo', id: 'b'), 'none');
      expect(await fetch('https://example.invalid:8443/echo'), 'none');
      expect(await fetch('http://example.invalid/echo'), 'none');
      expect(await fetch('https://other.invalid/echo'), 'none');
      expect(await fetch('/echo', cookie: 'manual=two'), 'manual=two');
      expect(await fetch('/echo', cookie: ''), 'none');
      await fetch('http://example.invalid/secure');
      expect(await fetch('http://example.invalid/echo'), 'none');
      expect(await fetch('/redirect'), 302);
      expect(adapter.requests.last.followRedirects, isFalse);
      expect(await fetch('/expire'), 'id=one');
      expect(await fetch('/echo'), 'none');
      expect(await fetch('/sub/echo', session: 'clear'), 'none');
      expect(await fetch('/sub/echo'), 'none');
    },
  );

  test('clear detaches responses already in flight for that origin', () async {
    await fetch('/sub/set');
    expect(await fetch('/race'), 'none');
    expect(await fetch('/echo'), 'none');
  });

  test('invalidation and shutdown drop the loaded module session', () async {
    for (final clear in [
      () async => runtime.invalidate('a'),
      () async => runtime.invalidateAll(),
      runtime.shutdown,
    ]) {
      await fetch('/sub/set');
      expect(await fetch('/echo'), 'id=one');
      await clear();
      expect(await fetch('/echo'), 'none');
    }
  });

  test(
    'oversized streams fail without returning partial bytes or saving cookies',
    () async {
      expect(await fetch('/large', bytes: true), [0, [], [], '']);
      expect(adapter.requests.last.cancelToken!.isCancelled, isTrue);
      expect(await fetch('/echo'), 'none');
    },
  );

  test(
    'search enforces its smaller limit and cancels outstanding requests',
    () async {
      Future<List<String>> search(String url) async {
        final results = await runtime.searchResults(
          addon: addon('a'),
          keyword: url,
          languageCode: 'en',
          titleVariants: const [],
        );
        return results.map((r) => r.title).toList();
      }

      expect(await search('/search'), ['status 0']);
      final stalled = search('/stall');
      await adapter.started.future.timeout(const Duration(seconds: 3));
      runtime.cancelActiveSearches();
      expect(await stalled, ['status 0']);
      expect(adapter.requests.last.cancelToken!.isCancelled, isTrue);
      expect(await fetch('/echo'), 'none');
    },
  );
}

class _Scripts extends LegacyJsAddonStore {
  @override
  Future<String> readScript(LegacyJsInstalledAddon addon) async => '''
async function extractPages(arg) {
  const {url, headers, options} = JSON.parse(arg);
  if (url === '/race') {
    const pending = fetchv2('/pending', {}, 'GET', null, options);
    await fetchv2('/release', {}, 'GET', null, {session:'clear'});
    await pending;
  }
  const r = await fetchv2(url, headers, 'GET', null, options);
  if (options.responseType === 'bytes') {
    return [r.status, Array.from(await r.bytes()), Array.from(new Uint8Array(await r.arrayBuffer())), await r.text()];
  }
  if (r.headers['set-cookie']) throw Error('unexpected cookie disclosure');
  return r.ok ? ((await r.json()).cookie || 'none') : r.status;
}
async function searchResults(url) {
  const r = await fetchv2(url, {}, 'GET', null, {session:true, responseType:'bytes'});
  return [{title:'status '+r.status, href:'/item'}];
}
''';
}

class _Adapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    const set = {
      'set-cookie': ['id=one; Path=/; HttpOnly'],
    };
    switch (options.uri.path) {
      case '/pending':
        await release.future;
        return ResponseBody.fromString('', 200, headers: set);
      case '/release':
        release.complete();
        return ResponseBody.fromString('', 200, headers: set);
      case '/stall':
        started.complete();
        await cancelFuture!;
        return ResponseBody.fromString('', 499);
      case '/redirect':
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['https://other.invalid/echo'],
          },
        );
      case '/bytes':
        return ResponseBody.fromBytes(
          List.generate(256, (i) => i),
          200,
          headers: set,
        );
      case '/large':
      case '/search':
        return ResponseBody(
          Stream.fromIterable([
            Uint8List((options.uri.path == '/large' ? 256 : 96) * 1024),
            Uint8List(1),
          ]),
          200,
          headers: set,
        );
    }
    return ResponseBody.fromString(
      jsonEncode({'cookie': options.headers['cookie'] ?? ''}),
      200,
      headers: switch (options.uri.path) {
        '/secure' => {
          'set-cookie': ['secure=one; Path=/; Secure'],
        },
        '/sub/set' => {
          'set-cookie': [
            ...set['set-cookie']!,
            'path=local',
            'invalid',
            'bad=domain; Domain=other.invalid',
            'old=expired; Expires=Thu, 01 Jan 1970 00:00:00 GMT',
          ],
        },
        '/expire' => {
          'set-cookie': ['id=gone; Path=/; Max-Age=0'],
        },
        _ => {},
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
