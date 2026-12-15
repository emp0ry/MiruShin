import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;

import '../../../core/constants/app_constants.dart';

/// Browser Dio uses an XMLHttpRequest array buffer, even for ResponseType.stream.
/// Use fetch through BrowserClient for media so oversized decoded bodies are
/// rejected while arriving. The client belongs to this one transfer.
Future<({String body, String? etag})> streamDriveMedia({
  required http.Client client,
  required String fileId,
  required String accessToken,
  required CancelToken token,
  required int limit,
  ProgressCallback? onProgress,
  Duration timeout = const Duration(seconds: 45),
}) async {
  final abort = Completer<void>();
  void stop() {
    if (!abort.isCompleted) abort.complete();
  }

  try {
    if (token.isCancelled) throw token.cancelError!;
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(fileId)) {
      throw const FormatException('Invalid Drive file ID.');
    }
    final uri = Uri.parse(
      '${AppConstants.googleDriveApiBaseUrl}/files/$fileId',
    ).replace(queryParameters: {'alt': 'media'});
    final request =
        http.AbortableRequest('GET', uri, abortTrigger: abort.future)
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer $accessToken';
    unawaited(token.whenCancel.then((_) => stop()));
    final response = await client.send(request).timeout(timeout);
    const tooLarge = FormatException('Drive file exceeds the restore limit.');
    final total = response.contentLength;
    if (response.statusCode != 200 || (total != null && total > limit)) {
      stop();
      await response.stream.listen(null, onError: (Object _) {}).cancel();
      if (response.statusCode == 200) throw tooLarge;
      final options = RequestOptions(path: uri.path);
      throw DioException.badResponse(
        statusCode: response.statusCode,
        requestOptions: options,
        response: Response<void>(
          requestOptions: options,
          statusCode: response.statusCode,
        ),
      );
    }
    var received = 0;
    final chunks = response.stream
        .timeout(
          timeout,
          onTimeout: (events) {
            stop();
            events.addError(TimeoutException('Drive transfer stalled.'));
            events.close();
          },
        )
        .map((chunk) {
          if (token.isCancelled) throw token.cancelError!;
          received += chunk.length;
          if (received > limit) {
            stop();
            throw tooLarge;
          }
          onProgress?.call(received, total ?? -1);
          return chunk;
        });
    final body = await utf8.decoder.bind(chunks).join();
    if (token.isCancelled) throw token.cancelError!;
    return (body: body, etag: response.headers['etag']);
  } catch (_) {
    if (token.isCancelled) throw token.cancelError!;
    rethrow;
  } finally {
    stop();
    client.close();
  }
}
