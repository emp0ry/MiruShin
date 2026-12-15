Future<String> openCaptchaWindow(
  Uri page,
  String state,
  Future<void> cancelled,
) => Future.error(UnsupportedError('Web browser required'));

Future<String> openGoogleWindow(
  Uri authorization,
  Uri redirect,
  Future<String> result,
) => Future.error(UnsupportedError('Web browser required'));
