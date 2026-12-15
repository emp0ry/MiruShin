final _captchaTokenPattern = RegExp(r'^[A-Za-z0-9_.-]{1,2048}$');

bool isMirushinCaptchaToken(String value) =>
    value.length <= 2048 && _captchaTokenPattern.hasMatch(value);
