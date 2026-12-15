import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/network/request_cancellation_scope.dart';
import 'package:mirushin/features/library/data/google_drive_cloud_replica.dart';

void main() {
  late Dio dio;
  late CancelToken cancel;
  late GoogleDriveCloudReplica replica;
  setUp(() {
    dio = Dio();
    cancel = CancelToken();
    replica = GoogleDriveCloudReplica(
      accessToken: 'fixture',
      dio: dio,
      cancelToken: cancel,
      compactPlaybackOnly: true,
    );
    addTearDown(() => dio.close(force: true));
  });
  test(
    'read-only account preview only lists app data, without media reads or writes',
    () async {
      int calls = 0;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, handler) {
            calls++;
            expect(req.method, 'GET');
            expect(req.uri.path, endsWith('/files'));
            expect(req.queryParameters['spaces'], 'appDataFolder');
            expect(req.queryParameters['alt'], isNull);
            handler.resolve(
              Response(
                requestOptions: req,
                data: {
                  'files': [
                    {'name': 'mirushin.snapshot', 'id': 'qa', 'size': '250'},
                    {'name': 'other', 'id': 'outside', 'size': '450'},
                  ],
                },
              ),
            );
          },
        ),
      );
      expect(await replica.inspectBackup(), (files: 1, bytes: 250));
      expect(calls, 1);
    },
  );
  void serve(Stream<Uint8List> stream, {int? length}) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (req, handler) {
          if (req.uri.path.endsWith('/files')) {
            handler.resolve(
              Response(
                requestOptions: req,
                data: {
                  'files': [
                    {
                      'name': 'mirushin.legacy.playback.qa.v1.json',
                      'id': 'snapshot',
                      'size': '4',
                    },
                  ],
                },
              ),
            );
            return;
          }
          expect(req.responseType, ResponseType.stream);
          handler.resolve(
            Response(
              requestOptions: req,
              headers: Headers.fromMap({
                if (length != null) Headers.contentLengthHeader: ['$length'],
              }),
              data: ResponseBody(stream, 200),
            ),
          );
        },
      ),
    );
  }

  test('split UTF-8 is decoded without corrupting a valid manifest', () async {
    final body = utf8.encode(
      jsonEncode({
        'deliveryLedger': {
          'film': {'owner': '読みました'},
        },
      }),
    );
    serve(Stream.fromIterable(body.map((b) => Uint8List.fromList([b]))));
    final ledger = await replica.readDeliveryLedger(manifestFileId: 'manifest');
    expect(ledger['film']?['owner'], '読みました');
  });
  test(
    'oversized advertised length cancels without reading the body',
    () async {
      final controller = StreamController<Uint8List>();
      serve(controller.stream, length: 64 * 1024 * 1024 + 1);
      await expectLater(
        replica.readDeliveryLedger(manifestFileId: 'manifest'),
        throwsFormatException,
      );
      expect(controller.hasListener, isFalse);
      await controller.close();
    },
  );
  test(
    'compact playback enforces the listed byte budget even when the server understates length',
    () async {
      var emitted = 0;
      Stream<Uint8List> chunks() async* {
        for (int i = 0; i < 32; i++) {
          emitted++;
          yield utf8.encode('あ');
        }
      }

      serve(chunks(), length: 1);
      await expectLater(
        replica.pullPlaybackSnapshots(excluding: {}),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'reason',
            contains('restore limit'),
          ),
        ),
      );
      expect(emitted, 2);
    },
  );
  test('cancellation stays connected after a response has started', () async {
    final first = Completer<void>();
    final proceed = Completer<void>();
    Stream<Uint8List> chunks() async* {
      yield utf8.encode('{');
      first.complete();
      await proceed.future;
      yield utf8.encode('}');
    }

    serve(chunks());
    final scope = RequestCancellationScope.linkedTo(cancel);
    final request = replica.readDeliveryLedger(manifestFileId: 'manifest');
    await first.future;
    expect(scope.activeRequestCount, 1);
    cancel.cancel();
    proceed.complete();
    await expectLater(request, throwsA(isA<DioException>()));
    expect(scope.activeRequestCount, 0);
  });
}
