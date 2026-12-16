import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/presentation/addon_artwork.dart';

void main() {
  const manifest =
      'https://addons.example.org/package/manifest.json?key=private';
  String icon(Object? raw) => webAddonIconUrl(raw, manifestUrl: manifest);

  test('accepts public HTTPS icons with or without a file extension', () {
    expect(
      icon(' https://media.example.org/avatar?size=64 '),
      'https://media.example.org/avatar?size=64',
    );
    expect(icon('logo.png'), 'https://addons.example.org/package/logo.png');
    expect(icon('/logo.png'), 'https://addons.example.org/logo.png');
    expect(
      icon('//cdn.example.org/logo.svg'),
      'https://cdn.example.org/logo.svg',
    );
  });

  test(
    'does not turn invalid icons into requests for credentials or local resources',
    () {
      for (final value in <Object?>[
        null,
        123,
        '',
        '  ',
        '?size=32',
        '#logo',
        'data:text/html,invalid',
        'javascript:void(0)',
        'http://cdn.example.org/icon.png',
        'https://login:password@cdn.example.org/icon.png',
        'https://localhost/logo',
        '//printer.local/icon',
        'https://127.0.0.1/logo',
        'https://[::1]/icon',
        'https://192.168.1.10/logo',
      ]) {
        expect(icon(value), isEmpty, reason: value.toString());
      }
      expect(webAddonIconUrl('logo.png'), isEmpty);
    },
  );
}
