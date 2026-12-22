Map<String, dynamic> legacyJsConnection() => const {};
Future<dynamic> legacyJsRequest(
  String op,
  Map<String, dynamic> data, {
  Set<String>? media,
}) => throw UnsupportedError('Legacy Web requires a browser.');
void cancelLegacyJsRequests(String id, bool searches) {}
