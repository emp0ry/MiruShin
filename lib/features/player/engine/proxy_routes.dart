import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show mapEquals;

typedef ProxyTarget = ({Uri uri, Map<String, String> headers});

/// Short, session-local addresses keep signed paths and headers out of request
/// lines. Native HTTP clients may silently truncate long request targets.
class ProxyRoutes {
  final _random = Random.secure();
  final _snapshots = <Map<String, String>>[];
  final _roots = <String>{};
  final _targets = <String, ProxyTarget>{};
  final _children = <ProxyTarget, String>{};
  static const _maxChildren = 65536;

  String _id() => base64UrlEncode(
    List.generate(16, (_) => _random.nextInt(256)),
  ).replaceAll('=', '');

  void clear() {
    _snapshots.clear();
    _roots.clear();
    _targets.clear();
    _children.clear();
  }

  // Share snapshots for playlist refreshes. Map equality is identity based.
  Map<String, String> snapshot(Map<String, String> headers) {
    for (final existing in _snapshots) {
      if (mapEquals(existing, headers)) return existing;
    }
    final copy = Map<String, String>.unmodifiable(headers);
    if (_snapshots.length == 16) _snapshots.removeAt(0);
    _snapshots.add(copy);
    return copy;
  }

  /// A child can point to another CDN. Never send origin credentials there.
  Map<String, String> childHeaders(
    Uri parent,
    Uri child,
    Map<String, String> headers,
  ) {
    if (parent.origin == child.origin) return headers;
    bool credential(String k) => const {
      'cookie',
      'authorization',
      'proxy-authorization',
    }.contains(k.toLowerCase());
    if (!headers.keys.any(credential)) return headers;
    return snapshot({
      for (final e in headers.entries)
        if (!credential(e.key)) e.key: e.value,
    });
  }

  bool isRoot(Uri uri) => _roots.contains(uri.queryParameters['id']);

  /// A root must stay valid for the whole playback. Repeated live playlists
  /// reuse their children and retire old segments instead of growing forever.
  String register(Uri uri, Map<String, String> headers, {bool root = false}) {
    final target = (uri: uri, headers: headers);
    if (root) {
      final id = _id();
      _roots.add(id);
      _targets[id] = target;
      return id;
    }
    final id = _children.remove(target) ?? _id();
    _children[target] = id;
    _targets[id] = target;
    if (_children.length > _maxChildren) {
      _targets.remove(_children.remove(_children.keys.first));
    }
    return id;
  }

  late final String _variable = '__dash_${_id()}_';
  late final RegExp _placeholder = RegExp(
    RegExp.escape(_variable) + r'(\d+)__',
  );
  static final _template = RegExp(
    r'\$(?:RepresentationID|Bandwidth|Number|Time|SubNumber)(?:%0\d+d)?\$',
  );
  static final _argument = RegExp(r'^[\w.-]{1,256}$');

  /// Leave DASH variables visible to the demuxer. Store everything else,
  /// including the original query and percent escapes, behind an opaque id.
  String dashTemplate(
    Uri manifest,
    Uri base,
    String resource,
    Map<String, String> headers,
  ) {
    final variables = <String>[];
    final path = resource.replaceAllMapped(_template, (m) {
      final i = variables.length;
      variables.add(m[0]!);
      return '$_variable${i}__';
    });
    final target = base.resolve(path);
    if (target.scheme != 'https' && target.scheme != 'http') {
      throw const FormatException('Unsupported DASH resource scheme.');
    }
    final id = register(target, childHeaders(manifest, target, headers));
    final suffix = StringBuffer(id);
    for (var i = 0; i < variables.length; i++) {
      suffix.write('&v$i=${variables[i]}');
    }
    return suffix.toString();
  }

  ProxyTarget? resolve(Uri local) {
    final query = local.queryParameters;
    final target = _targets[query['id']];
    if (target == null || !target.uri.toString().contains(_variable)) {
      return target;
    }
    var valid = true;
    final result = target.uri.toString().replaceAllMapped(_placeholder, (m) {
      final value = query['v${m[1]}'];
      if (value == null ||
          !_argument.hasMatch(value) ||
          value == '.' ||
          value == '..') {
        valid = false;
        return '';
      }
      return value;
    });
    if (!valid) return null;
    final resolved = Uri.tryParse(result);
    if (resolved == null || resolved.origin != target.uri.origin) return null;
    return (uri: resolved, headers: target.headers);
  }
}
