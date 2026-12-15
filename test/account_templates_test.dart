import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart';

void main() {
  for (final name in [
    'confirmation',
    'recovery',
    'reauthentication',
    'email-change',
    'invite',
    'magic-link',
    'email-changed',
    'password-changed',
  ]) {
    test('MiruShin mail preserves $name verification semantics', () {
      final source = File('supabase/templates/$name.html').readAsStringSync();
      expect(
        File('supabase/config.toml').readAsStringSync(),
        contains('content_path = "./supabase/templates/$name.html"'),
      );
      final document = parse(source);
      final code = const {
        'confirmation',
        'recovery',
        'reauthentication',
      }.contains(name);
      final link = const {
        'invite',
        'magic-link',
        'email-change',
      }.contains(name);
      expect('{{ .Token }}'.allMatches(source), hasLength(code ? 1 : 0));
      expect(
        '{{ .ConfirmationURL }}'.allMatches(source),
        hasLength(link ? 1 : 0),
      );
      expect(document.body!.text, contains('新'));
      expect(document.querySelector('table[role="presentation"]'), isNotNull);
      expect(document.querySelectorAll('script,form,iframe'), isEmpty);
      expect(
        document.querySelectorAll('a[href="mailto:support@emp0ry.com"]'),
        hasLength(1),
      );
      if (link) {
        expect(
          document.querySelectorAll('a[href="{{ .ConfirmationURL }}"]'),
          hasLength(1),
        );
      }
      if (code) expect(document.body!.text, contains('{{ .Token }}'));
      expect(document.querySelector('[lang=ru]'), isNotNull);
      expect(document.querySelector('[lang=ja]'), isNotNull);
    });
  }
}
