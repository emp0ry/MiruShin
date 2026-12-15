import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

// This projection handles markup and formatting only. It never infers
// the classification of a field or work from its words or writing system.
String sanitizeCatalogText(String value, {int maxLength = 240}) {
  if (value.isEmpty) return '';
  final source = String.fromCharCodes(value.runes.take(maxLength * 4));
  var text = source;
  if (_markup.hasMatch(source)) {
    final fragment = html.parseFragment(source);
    for (final node in fragment.querySelectorAll(
      'script, style, iframe, object, embed, template, svg, math, video, audio',
    )) {
      node.remove();
    }
    for (final line in fragment.querySelectorAll('br')) {
      line.replaceWith(dom.Text('\n'));
    }
    text = fragment.text ?? '';
  } else if (source.contains('&')) {
    text = html.parseFragment(source).text ?? '';
  }
  final plain = text.replaceAll(_unsafeFormatting, '').trim();
  return String.fromCharCodes(plain.runes.take(maxLength));
}

final _markup = RegExp(r'<(?:[a-zA-Z][\w:-]*(?=[\s/>])|/|!|\?)');
final _unsafeFormatting = RegExp(
  '[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f'
  '\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]',
);
