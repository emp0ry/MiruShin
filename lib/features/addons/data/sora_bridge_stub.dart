Map<String, dynamic> soraConnection() => const {};
Future<dynamic> soraRequest(
  String op,
  Map<String, dynamic> data, {
  Set<String>? media,
}) => throw UnsupportedError('Sora Web requires a browser.');
void cancelSoraRequests(String id, bool searches) {}
