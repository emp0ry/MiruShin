import 'dart:convert';
import 'dart:io';

const _tupleKeys = [
  'MIRUSHIN_ID_URL',
  'MIRUSHIN_ID_PUBLISHABLE_KEY',
  'MIRUSHIN_ID_CAPTCHA_URL',
];

Map<String, String> mirushinIdBuildDefines(Map<String, String> environment) {
  final tuple = {
    for (final key in _tupleKeys) key: environment[key]?.trim() ?? '',
  };
  if (tuple.values.every((value) => value.isEmpty)) return {};
  if (tuple.values.any((value) => value.isEmpty)) {
    throw const FormatException('Set all three MIRUSHIN_ID public inputs.');
  }
  if (!_publicHttps(tuple['MIRUSHIN_ID_URL']!, challenge: false)) {
    throw const FormatException(
      'MIRUSHIN_ID_URL must be a public HTTPS origin.',
    );
  }
  if (!_publicHttps(tuple['MIRUSHIN_ID_CAPTCHA_URL']!, challenge: true)) {
    throw const FormatException(
      'MIRUSHIN_ID_CAPTCHA_URL must be a public HTTPS challenge page.',
    );
  }
  if (!RegExp(
    r'^sb_publishable_[A-Za-z0-9_-]+$',
  ).hasMatch(tuple['MIRUSHIN_ID_PUBLISHABLE_KEY']!)) {
    throw const FormatException(
      'MIRUSHIN_ID_PUBLISHABLE_KEY must be a Supabase publishable key.',
    );
  }
  final target = environment['MIRUSHIN_ID_ENVIRONMENT']?.trim();
  if (target != null &&
      target.isNotEmpty &&
      target != 'production' &&
      target != 'staging') {
    throw const FormatException(
      'MIRUSHIN_ID_ENVIRONMENT must be production or staging for release builds.',
    );
  }
  final registration = environment['MIRUSHIN_ID_REGISTRATION']?.trim();
  if (registration != null &&
      !const {'', 'true', 'false'}.contains(registration)) {
    throw const FormatException(
      'MIRUSHIN_ID_REGISTRATION must be true or false.',
    );
  }
  final google = environment['MIRUSHIN_ID_GOOGLE']?.trim();
  if (google != null &&
      google.isNotEmpty &&
      google != 'true' &&
      google != 'false') {
    throw const FormatException('MIRUSHIN_ID_GOOGLE must be true or false.');
  }
  return {
    ...tuple,
    if (registration == 'true') 'MIRUSHIN_ID_REGISTRATION': 'true',
    'MIRUSHIN_ID_ENVIRONMENT': target == 'staging' ? 'staging' : 'production',
    'MIRUSHIN_ID_GOOGLE': google == 'true' ? 'true' : 'false',
  };
}

bool _publicHttps(String value, {required bool challenge}) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return false;
  }
  if (!RegExp(
        r'^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*$',
      ).hasMatch(uri.host) ||
      const [
        '.localhost',
        '.local',
        '.test',
        '.invalid',
        '.example',
        '.internal',
      ].any(uri.host.endsWith)) {
    return false;
  }
  return challenge
      ? uri.pathSegments.isNotEmpty && uri.path != '/'
      : uri.path.isEmpty || uri.path == '/';
}

void main() {
  final output = File('.dart_tool/mirushin-id-defines.json');
  if (output.existsSync()) output.deleteSync();
  try {
    final defines = mirushinIdBuildDefines(Platform.environment);
    output.parent.createSync(recursive: true);
    output.writeAsStringSync(jsonEncode(defines));
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  }
}
