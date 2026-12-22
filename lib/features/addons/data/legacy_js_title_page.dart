import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Size;

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../protocol/addon_urls.dart' show isLocalAddonHost;

/// An opt-in, private browser document for an explicitly selected title.
/// A module can request the rendered HTML and submit a same-origin form.
/// It cannot supply browser code, inject headers or read the cookie store.
class LegacyJsTitlePage {
  LegacyJsTitlePage._(this.title, this.form, this.selector);

  final Uri title;
  final Uri form;
  final String selector;
  HeadlessInAppWebView? _view;
  InAppWebViewController? _controller;
  String? _rendered;
  bool _closed = false;
  bool _busy = false;
  int _posts = 0;

  static LegacyJsTitlePage? forSelection(
    String baseUrl,
    Object? selection,
    Object? config,
  ) {
    if (config is! Map || selection is! String) return null;
    final selector = config['readySelector'];
    final path = config['formPath'];
    if (selector is! String ||
        selector.length > 160 ||
        !selector
            .split(',')
            .every((s) => RegExp(r'^[.#][a-zA-Z0-9_-]+$').hasMatch(s.trim())) ||
        path is! String ||
        !RegExp(r'^/[a-zA-Z0-9_/-]+$').hasMatch(path) ||
        path.startsWith('//')) {
      return null;
    }
    final base = Uri.tryParse(baseUrl);
    final title = Uri.tryParse(selection.split(RegExp(r'[?#]')).first);
    if (base == null ||
        title == null ||
        base.scheme != 'https' ||
        base.host.isEmpty ||
        isLocalAddonHost(base.host) ||
        !RegExp(r'^[a-z0-9.-]+\.[a-z]{2,}$').hasMatch(base.host) ||
        base.userInfo.isNotEmpty ||
        base.port != 443 ||
        title.scheme != 'https' ||
        title.host.isEmpty ||
        title.userInfo.isNotEmpty ||
        title.origin != base.origin ||
        title.pathSegments.isEmpty) {
      return null;
    }
    final form = base.resolve(path);
    if (title == form || form.origin != title.origin) return null;
    return LegacyJsTitlePage._(title, form, selector);
  }

  bool get ready => !_closed && !_busy && _rendered != null;

  bool matches(LegacyJsTitlePage? other) =>
      other != null &&
      title == other.title &&
      form == other.form &&
      selector == other.selector;

  bool handles(Uri uri, String method) =>
      (method == 'GET' && uri == title) || (method == 'POST' && uri == form);

  Future<String> request(Uri uri, String method, Object? body) async {
    if (_busy || _closed || !handles(uri, method)) {
      throw StateError('Unexpected page request');
    }
    _busy = true;
    try {
      if (method == 'GET') {
        final snapshot = _rendered;
        if (snapshot != null) return _response(200, snapshot);
        if (_view != null) throw StateError('Page already requested');
        final html = await _load().timeout(const Duration(seconds: 20));
        if (_closed) throw StateError('Page closed');
        _rendered = html;
        return _response(200, html);
      }
      final controller = _controller;
      if (controller == null ||
          body is! String ||
          body.length > 4096 ||
          ++_posts > 12) {
        throw StateError('Invalid page form');
      }
      final result = await controller
          .callAsyncJavaScript(
            functionBody: r'''
if (location.origin !== origin || location.pathname !== path) return null;
const response = await fetch(url, {
  method: 'POST', mode: 'same-origin', credentials: 'same-origin', redirect: 'error',
  headers: {'Content-Type':'application/x-www-form-urlencoded; charset=UTF-8',
            'X-Requested-With':'XMLHttpRequest', 'Accept':'application/json'},
  body: body
});
const text = await response.text();
if (text.length > 2097152) return null;
return JSON.stringify({status:response.status, text:text});
''',
            arguments: {
              'origin': title.origin,
              'path': title.path,
              'url': form.toString(),
              'body': body,
            },
          )
          .timeout(const Duration(seconds: 8));
      final value = result?.value;
      final data = value is String ? jsonDecode(value) : null;
      if (data is! Map || data['status'] is! int || data['text'] is! String) {
        throw StateError('Invalid page response');
      }
      return _response(data['status'] as int, data['text'] as String);
    } on TimeoutException {
      return _response(408, '');
    } finally {
      _busy = false;
    }
  }

  String _response(int status, String text) =>
      jsonEncode({'__miruResponse': true, 'status': status, 'body': text});

  Future<String> _load() async {
    final view = HeadlessInAppWebView(
      initialSize: const Size(1024, 768),
      initialUrlRequest: URLRequest(url: WebUri(title.toString())),
      initialSettings: InAppWebViewSettings(
        incognito: true,
        mediaPlaybackRequiresUserGesture: true,
        javaScriptCanOpenWindowsAutomatically: false,
        useShouldOverrideUrlLoading: true,
      ),
      shouldOverrideUrlLoading: (_, action) async {
        final to = action.request.url;
        if (_closed ||
            to == null ||
            to.scheme != 'https' ||
            to.host.isEmpty ||
            to.userInfo.isNotEmpty ||
            to.origin != title.origin) {
          return NavigationActionPolicy.CANCEL;
        }
        return NavigationActionPolicy.ALLOW;
      },
      onCreateWindow: (_, _) async => false,
      onPermissionRequest: (_, request) async => PermissionResponse(
        resources: request.resources,
        action: PermissionResponseAction.DENY,
      ),
    );
    _view = view;
    await view.run();
    final controller = view.webViewController;
    if (controller == null) throw StateError('Missing browser');
    // Wait for the actual title, including pages populated after navigation.
    // No site-specific scripts, polling requests or credential hand-off.
    final clock = Stopwatch()..start();
    while (!_closed && clock.elapsed < const Duration(seconds: 18)) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (_closed) break;
      final html = await controller.evaluateJavascript(
        source:
            '''
(() => {
  if (location.origin !== ${jsonEncode(title.origin)} || location.pathname !== ${jsonEncode(title.path)} ||
      document.readyState === "loading" || !document.querySelector(${jsonEncode(selector)})) return "";
  const html = document.documentElement.outerHTML;
  return html.length <= 2097152 ? html : "";
})()
''',
      );
      if (html is String && html.isNotEmpty) {
        _controller = controller;
        return html;
      }
    }
    throw TimeoutException('Title page unavailable');
  }

  Future<void> dispose() async {
    _closed = true;
    _rendered = null;
    final view = _view;
    _controller = null;
    _view = null;
    if (view == null) return;
    try {
      await view.dispose().timeout(const Duration(seconds: 2));
    } on Object {
      // The platform may already have detached during app shutdown.
    }
  }
}
