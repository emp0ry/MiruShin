import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:markdown/markdown.dart' as md;

final _aniListOrigin = Uri.https('anilist.co');
final _imageHost = RegExp(r'^[a-z0-9.-]+\.[a-z]{2,}$');
const _escape = HtmlEscape(HtmlEscapeMode.attribute);

Uri? aniListMarkupLink(String? value) {
  if (value == null || value.trim().isEmpty) return null;
  final parsed = Uri.tryParse(value.trim());
  if (parsed == null) return null;
  final uri = _aniListOrigin.resolveUri(parsed);
  if ((uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return uri;
}

Uri? aniListMarkupImage(String? value) {
  if (value == null || value.trim().isEmpty) return null;
  final uri = aniListMarkupLink(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.port != 443 ||
      !_imageHost.hasMatch(uri.host) ||
      uri.host.endsWith('.local') ||
      uri.host.endsWith('.localhost') ||
      uri.host.endsWith('.internal')) {
    return null;
  }
  return uri;
}

class AniListMarkup {
  const AniListMarkup._(
    this.html,
    this.previewText,
    this.isPlainText, [
    this.preview,
  ]);

  factory AniListMarkup.parse(
    String source, {
    String spoilerLabel = 'Spoiler',
    int? previewLines,
  }) {
    final document = html_parser.parseFragment(
      md.markdownToHtml(
        _expandBlocks(source, spoilerLabel),
        extensionSet: md.ExtensionSet.gitHubFlavored,
        inlineSyntaxes: [_AniListImageSyntax(), _SoftBreakSyntax()],
      ),
    );
    _sanitize(document, spoilerLabel);
    if (source.contains('@')) _linkMentions(document);
    final preview = StringBuffer();
    final inline = previewLines == null ? null : StringBuffer();
    _appendPreview(document, preview, inline);
    final elements = document.children;
    final isPlainText =
        elements.isEmpty ||
        (elements.length == 1 &&
            elements.single.localName == 'p' &&
            elements.single.children.isEmpty);
    return AniListMarkup._(
      document.outerHtml,
      preview.toString().replaceAll(RegExp(r'\n{3,}'), '\n\n').trim(),
      isPlainText,
      _richPreview(inline, previewLines),
    );
  }

  final String html;
  final String previewText;
  final bool isPlainText;
  final AniListMarkup? preview;

  // Preserve links in a short bio without building hidden images or spoilers.
  static AniListMarkup? _richPreview(StringBuffer? inline, int? lines) {
    if (inline == null || lines == null) return null;
    final text = inline.toString().trim().replaceAll(RegExp(r'\n{3,}'), '\n\n');
    final rows = text.split('\n');
    final visible = rows.take(lines).join('\n');
    if (!visible.contains('<')) return null;
    final body = visible.replaceAll('\n', '<br>');
    final suffix = rows.length > lines ? '…' : '';
    return AniListMarkup._(
      '<div style="max-lines:$lines;text-overflow:ellipsis">$body$suffix</div>',
      '',
      false,
    );
  }
}

final _blocks = RegExp(
  r'(?<code>```[\s\S]*?```|(?<!`)`[^`\n]+`(?!`))'
  r'|(?<center></?center\s*>)'
  r'|(?<align>(?<!\\)~~~)'
  r'|(?<summary><summary\b[^>]*>[\s\S]*?</summary\s*>)'
  r'|(?<details></?details\b[^>]*>)'
  r'|(?<!\\)~!(?:\{(?<label>[^}\n]*)\})?(?<spoiler>[\s\S]*?)(?<!\\)!~',
  caseSensitive: false,
);

String _expandBlocks(String source, String spoilerLabel) {
  // AniList uses triple tildes for centering. Markdown otherwise treats
  // the first line as a code fence and swallows the rest of the post.
  var centered = false;
  return source.replaceAllMapped(_blocks, (match) {
    final block = match as RegExpMatch;
    if (block.namedGroup('code') case final code?) return code;
    if (block.namedGroup('center') case final center?) {
      return '\n\n$center\n\n';
    }
    if (block.namedGroup('align') != null) {
      centered = !centered;
      return centered ? '\n\n<center>\n\n' : '\n\n</center>\n\n';
    }
    final tag = block.namedGroup('details') ?? block.namedGroup('summary');
    if (tag != null) return '\n\n$tag\n\n';
    final label = block.namedGroup('label')?.trim();
    final title = _escape.convert(
      label == null || label.isEmpty ? spoilerLabel : label,
    );
    final contents = _expandBlocks(block.namedGroup('spoiler')!, spoilerLabel);
    return '\n\n<details><summary>$title</summary>\n\n'
        '$contents\n\n</details>\n\n';
  });
}

class _AniListImageSyntax extends md.InlineSyntax {
  _AniListImageSyntax()
    : super(
        r'(?<![\w])img(?:(\d{1,4})(%)?)?\(([^\s<>"()]+)\)',
        startCharacter: 0x69,
      );

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final uri = aniListMarkupImage(match[3]);
    if (uri == null) return false;
    final image = md.Element.empty('img');
    image.attributes['src'] = _escape.convert(uri.toString());
    if (match[1] case final width?) {
      image.attributes['width'] = '$width${match[2] ?? ''}';
    }
    parser.addNode(image);
    return true;
  }
}

class _SoftBreakSyntax extends md.InlineSyntax {
  _SoftBreakSyntax() : super(r'\n');

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.empty('br'));
    return true;
  }
}

const _blockedTags =
    'script, style, iframe, frame, object, embed, video, audio, source, '
    'svg, math, canvas, form, input, button, textarea, select, link, meta';

const _visibleTags = {
  'a',
  'b',
  'blockquote',
  'br',
  'center',
  'code',
  'dd',
  'del',
  'details',
  'div',
  'dl',
  'dt',
  'em',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'hr',
  'i',
  'img',
  'li',
  'ol',
  'p',
  'pre',
  's',
  'small',
  'span',
  'strong',
  'sub',
  'summary',
  'sup',
  'table',
  'tbody',
  'td',
  'th',
  'thead',
  'tr',
  'u',
  'ul',
};

final _width = RegExp(r'^(\d{1,4})(%?)$');

void _sanitize(dom.DocumentFragment document, String spoilerLabel) {
  for (final element in document.querySelectorAll(_blockedTags)) {
    element.remove();
  }
  for (var element in document.querySelectorAll('*')) {
    final attributes = Map<Object, String>.of(element.attributes);
    element.attributes.clear();
    if (element.localName == 'div' && attributes['rel'] == 'spoiler') {
      final details = dom.Element.tag('details')
        ..nodes.addAll(element.nodes.toList());
      element.replaceWith(details);
      element = details;
    }
    switch (element.localName) {
      case 'a':
        if (aniListMarkupLink(attributes['href']) case final link?) {
          element.attributes['href'] = link.toString();
        }
      case 'img':
        final image = aniListMarkupImage(attributes['src']);
        final alt = attributes['alt']?.trim() ?? '';
        if (image == null) {
          element.replaceWith(dom.Text(alt));
          continue;
        }
        element.attributes['src'] = image.toString();
        if (alt.isNotEmpty) element.attributes['alt'] = alt;
        if (_width.firstMatch(attributes['width']?.trim() ?? '')
            case final width?) {
          final value = int.parse(width[1]!);
          final unit = width[2]!.isEmpty ? 'px' : '%';
          final limit = unit == '%' ? 100 : 720;
          element.attributes['style'] =
              'width:${value.clamp(1, limit)}$unit;max-width:100%';
        }
      case 'details':
        if (!element.children.any((child) => child.localName == 'summary')) {
          element.nodes.insert(
            0,
            dom.Element.tag('summary')..text = spoilerLabel,
          );
        }
    }
    if (!_visibleTags.contains(element.localName)) {
      final parent = element.parentNode;
      for (final child in element.nodes.toList()) {
        parent?.insertBefore(child, element);
      }
      element.remove();
    }
  }
}

final _mention = RegExp(r'(?<![\w@/])@([a-zA-Z0-9_-]+)');

void _linkMentions(dom.Node parent) {
  if (parent is dom.Element &&
      const {'a', 'pre', 'code'}.contains(parent.localName)) {
    return;
  }
  for (final node in parent.nodes.toList()) {
    if (node is! dom.Text) {
      _linkMentions(node);
      continue;
    }
    final text = node.data;
    var start = 0;
    for (final match in _mention.allMatches(text)) {
      parent.insertBefore(dom.Text(text.substring(start, match.start)), node);
      parent.insertBefore(
        dom.Element.tag('a')
          ..attributes['href'] = Uri.https(
            'anilist.co',
            '/user/${match[1]}/',
          ).toString()
          ..text = match[0]!,
        node,
      );
      start = match.end;
    }
    if (start > 0) node.data = text.substring(start);
  }
}

void _appendPreview(dom.Node node, StringBuffer preview, StringBuffer? inline) {
  if (node is dom.Text) {
    preview.write(node.data);
    inline?.write(const HtmlEscape(HtmlEscapeMode.element).convert(node.data));
    return;
  }
  final tag = node is dom.Element ? node.localName : null;
  if (tag == 'details' || tag == 'img') return;
  final link = node is dom.Element && tag == 'a'
      ? node.attributes['href']
      : null;
  final emphasis = const {
    'em',
    'strong',
    'b',
    'i',
    'u',
    'del',
    's',
  }.contains(tag);
  if (link != null) inline?.write('<a href="${_escape.convert(link)}">');
  if (emphasis) inline?.write('<$tag>');
  for (final child in node.nodes) {
    _appendPreview(child, preview, inline);
  }
  if (emphasis) inline?.write('</$tag>');
  if (link != null) inline?.write('</a>');
  if (const {
    'br',
    'div',
    'li',
    'p',
    'hr',
    'blockquote',
    'center',
  }.contains(tag)) {
    preview.writeln();
    inline?.writeln();
  }
}
