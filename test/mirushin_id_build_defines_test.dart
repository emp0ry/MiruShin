import 'package:flutter_test/flutter_test.dart';

import '../tool/write_mirushin_id_defines.dart';

const publicInputs = {
  'MIRUSHIN_ID_URL': 'https://project.supabase.co',
  'MIRUSHIN_ID_PUBLISHABLE_KEY': 'sb_publishable_fixture',
  'MIRUSHIN_ID_CAPTCHA_URL': 'https://mirushin.example.org/challenge.html',
};

void main() {
  test('empty tuple permits a guest-only build', () {
    expect(mirushinIdBuildDefines({}), isEmpty);
  });

  test('a complete public tuple reaches production with Google off', () {
    expect(mirushinIdBuildDefines(publicInputs), {
      ...publicInputs,
      'MIRUSHIN_ID_ENVIRONMENT': 'production',
      'MIRUSHIN_ID_GOOGLE': 'false',
    });
  });

  test('production can enable verified email signup and Google together', () {
    final values = mirushinIdBuildDefines({
      ...publicInputs,
      'MIRUSHIN_ID_REGISTRATION': 'true',
      'MIRUSHIN_ID_GOOGLE': 'true',
    });
    expect(values['MIRUSHIN_ID_ENVIRONMENT'], 'production');
    expect(values['MIRUSHIN_ID_REGISTRATION'], 'true');
    expect(values['MIRUSHIN_ID_GOOGLE'], 'true');
  });

  test('rejects a partial tuple and a non-publishable key', () {
    expect(
      () => mirushinIdBuildDefines({
        'MIRUSHIN_ID_URL': 'https://project.supabase.co',
      }),
      throwsFormatException,
    );
    expect(
      () => mirushinIdBuildDefines({
        ...publicInputs,
        'MIRUSHIN_ID_PUBLISHABLE_KEY': 'private-fixture',
      }),
      throwsFormatException,
    );
  });

  test('rejects invalid endpoints and release toggle values', () {
    for (final entry in {
      'MIRUSHIN_ID_URL': 'http://project.supabase.co',
      'MIRUSHIN_ID_CAPTCHA_URL': 'https://mirushin.local/challenge.html',
      'MIRUSHIN_ID_ENVIRONMENT': 'development',
      'MIRUSHIN_ID_GOOGLE': '1',
      'MIRUSHIN_ID_REGISTRATION': 'yes',
    }.entries) {
      expect(
        () => mirushinIdBuildDefines({...publicInputs, entry.key: entry.value}),
        throwsFormatException,
        reason: entry.key,
      );
    }
  });
}
