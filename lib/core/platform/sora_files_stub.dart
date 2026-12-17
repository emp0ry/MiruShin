// Native builds use the application's support directory.
Future<String?> read(String path) => throw UnsupportedError('Web only');
Future<Map<String, String>> snapshot() => throw UnsupportedError('Web only');
Future<void> commit(
  Map<String, String> files, {
  bool replace = false,
  String? removeAddon,
}) => throw UnsupportedError('Web only');
