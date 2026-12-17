import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'reader_document.dart';

/// Convert markup to inert text runs. No DOM, style or addon code is mounted.
List<NovelBlock> parseNovel(String markup, Uri? Function(String) image) {
  if (markup.length > 500000) throw const FormatException();
  final result = <NovelBlock>[];
  var runs = <NovelRun>[];
  var kind = 'p';
  String? anchor;
  var nodes = 0, length = 0;
  void flush() {
    if (runs.isNotEmpty && runs.any((r) => r.text.trim().isNotEmpty)) {
      result.add(NovelBlock(runs, kind: kind, anchor: anchor));
    }
    runs = [];
    length = 0;
    anchor = null;
    kind = 'p';
    if (result.length > 5000) throw const FormatException();
  }

  void walk(Node node, int depth, bool bold, bool italic, String? target) {
    if (++nodes > 40000 || depth > 48) throw const FormatException();
    if (node is Text) {
      final text = node.data.replaceAll(RegExp(r'\s+'), ' ');
      if (text.trim().isEmpty && runs.isEmpty) return;
      length += text.length;
      if (length > 64000) throw const FormatException();
      runs.add(NovelRun(text, bold: bold, italic: italic, target: target));
      return;
    }
    if (node is! Element) return;
    final tag = node.localName;
    if (const {
          'script',
          'iframe',
          'style',
          'object',
          'svg',
          'form',
          'embed',
          'template',
          'noscript',
          'video',
          'audio',
          'math',
          'head',
        }.contains(tag) ||
        node.attributes.containsKey('hidden')) {
      return;
    }
    if (tag == 'img') {
      flush();
      final src = image(node.attributes['src'] ?? '');
      final alt = node.attributes['alt'] ?? '';
      if (src != null || alt.isNotEmpty) {
        result.add(NovelBlock([NovelRun(alt)], image: src));
      }
      return;
    }
    if (tag == 'br') {
      flush();
      return;
    }
    final heading = const {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'}.contains(tag);
    final block =
        heading ||
        const {
          'p',
          'blockquote',
          'li',
          'div',
          'aside',
          'hr',
          'section',
        }.contains(tag);
    if (block) {
      flush();
      kind = heading ? 'heading' : tag!;
      if (tag == 'li') runs.add(const NovelRun('• '));
      if (tag == 'hr') runs.add(const NovelRun('⁕ ⁕ ⁕'));
    }
    anchor ??= node.id.isEmpty ? null : node.id;
    final href = node.attributes['href'];
    if (tag == 'a' &&
        href != null &&
        href.startsWith('#') &&
        href.length <= 256) {
      target = href.substring(1);
    }
    for (final child in node.nodes) {
      walk(
        child,
        depth + 1,
        bold || tag == 'strong' || tag == 'b',
        italic || tag == 'em' || tag == 'i',
        target,
      );
    }
    if (block) flush();
  }

  for (final child in html.parseFragment(markup).nodes) {
    walk(child, 0, false, false, null);
  }
  flush();
  return result;
}
