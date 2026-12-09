import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/tracking/data/anilist_oauth_service.dart';

void main() {
  test(
    'checks browser availability without sending a session or a token',
    () async {
      final dio = Dio();
      final login = AniListBrowserLogin(dio: dio);
      var status = 204;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            expect(request.uri.path, '/anilist/token');
            expect(request.data, {'action': 'availability'});
            expect(request.headers['x-mirushin-signature'], isNotEmpty);
            final response = Response<dynamic>(
              requestOptions: request,
              statusCode: status,
            );
            if (status == 204) {
              handler.resolve(response);
            } else {
              handler.reject(
                DioException.badResponse(
                  statusCode: status,
                  requestOptions: request,
                  response: response,
                ),
              );
            }
          },
        ),
      );
      expect(await login.checkAvailability(CancelToken()), isTrue);
      status = 403;
      expect(await login.checkAvailability(CancelToken()), isFalse);
      status = 503;
      expect(await login.checkAvailability(CancelToken()), isFalse);
    },
  );

  test(
    'waits for the original browser session and receives its token',
    () async {
      final dio = Dio();
      final login = AniListBrowserLogin(dio: dio);
      final authorize = login.authorizeUri;
      var polls = 0;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            final fields = Map<String, String>.from(request.data as Map);
            final verifier = fields['verifier']!;
            final challenge = base64Url
                .encode(sha256.convert(utf8.encode(verifier)).bytes)
                .replaceAll('=', '');
            expect(authorize.host, request.uri.host);
            expect(authorize.path, '/anilist/authorize');
            expect(authorize.queryParameters['state'], fields['state']);
            expect(authorize.queryParameters['challenge'], challenge);
            expect(authorize.toString(), isNot(contains(verifier)));
            expect(request.uri.path, '/anilist/token');
            expect(request.headers['x-mirushin-signature'], isNotEmpty);
            handler.resolve(
              Response<dynamic>(
                requestOptions: request,
                statusCode: ++polls == 1 ? 428 : 200,
                data: polls == 1
                    ? {'error': 'authorization_pending'}
                    : {'access_token': 'test-access', 'expires_in': 60},
              ),
            );
          },
        ),
      );
      final result = await login.waitForLogin(
        CancelToken(),
        delay: (_) async {},
      );
      expect(polls, 2);
      expect(result.accessToken, 'test-access');
      expect(result.expiresAt.isAfter(DateTime.now()), isTrue);
    },
  );

  test(
    'identifies an edge rejection so the legacy login can be used',
    () async {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) => handler.resolve(
            Response<dynamic>(
              requestOptions: request,
              statusCode: 403,
              data: '<!doctype html>Forbidden',
            ),
          ),
        ),
      );
      await expectLater(
        AniListBrowserLogin(
          dio: dio,
        ).waitForLogin(CancelToken(), delay: (_) async {}),
        throwsA(
          isA<AniListBrowserLoginException>().having(
            (error) => error.unavailable,
            'unavailable',
            isTrue,
          ),
        ),
      );
    },
  );
}
