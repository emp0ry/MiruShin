import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mirushin/features/library/data/drive_media_download.dart';

void main() {
  late CancelToken token;
  setUp(() => token = CancelToken());
  Future<({String body, String? etag})> receive(
    Stream<List<int>> body, {
    int status = 200,
    int? length,
    Duration? timeout,
  }) => streamDriveMedia(
    client: MockClient.streaming((req, _) async {
      expect(req.url.host, 'www.googleapis.com');
      expect(req.followRedirects, isFalse);
      expect(req.url.queryParameters, {'alt': 'media'});
      return http.StreamedResponse(
        body,
        status,
        headers: {'etag': 'test-etag'},
        contentLength: length,
      );
    }),
    fileId: 'doc_1',
    accessToken: 'fixture',
    token: token,
    limit: 10,
    timeout: timeout ?? const Duration(seconds: 2),
  );

  test('browser media stream preserves split UTF8 and ETag', () async {
    expect(
      await receive(Stream.fromIterable(utf8.encode('読語').map((b) => [b]))),
      (body: '読語', etag: 'test-etag'),
    );
  });
  test('oversized header and understated decoded stream are stopped', () async {
    await expectLater(
      receive(const Stream.empty(), length: 11),
      throwsFormatException,
    );
    var count = 0;
    Stream<List<int>> chunks() async* {
      for (int i = 0; i < 100; i++) {
        count++;
        yield [65, 65, 65, 65];
      }
    }

    await expectLater(receive(chunks(), length: 1), throwsFormatException);
    expect(count, 3);
  });
  test(
    'authentication failure retains HTTP status without forwarding headers',
    () async {
      await expectLater(
        receive(const Stream.empty(), status: 401),
        throwsA(
          isA<DioException>()
              .having((e) => e.response?.statusCode, 'status', 401)
              .having((e) => e.requestOptions.headers, 'headers', isEmpty),
        ),
      );
    },
  );
  test('a stalled stream is cancelled', () async {
    final controller = StreamController<List<int>>();
    await expectLater(
      receive(controller.stream, timeout: const Duration(milliseconds: 50)),
      throwsA(isA<TimeoutException>()),
    );
    expect(controller.hasListener, isFalse);
    await controller.close();
  });
  test('cancel while transferring prevents partial restore', () async {
    Stream<List<int>> chunks() async* {
      yield [65];
      token.cancel();
      yield [66];
    }

    await expectLater(
      receive(chunks()),
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
  });
}
