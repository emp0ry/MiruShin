import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../domain/relay_url.dart';
import 'relay_protocol.dart';

class RelayRoomCredentials {
  const RelayRoomCredentials({
    required this.roomId,
    required this.hostToken,
    required this.joinToken,
  });

  final String roomId;
  final String hostToken;
  final String joinToken;
}

class WatchPartyRelayApi {
  WatchPartyRelayApi({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  Future<RelayHealthResult> testConnection(
    String rawUrl,
    String pairingKey,
  ) async {
    final Uri relay = WatchPartyRelayUrl.parse(rawUrl);
    validatePairing(relay, pairingKey);
    Response<dynamic> response;
    try {
      response = await _dio.getUri<dynamic>(
        WatchPartyRelayUrl.endpoint(relay, '/health'),
        options: Options(
          receiveTimeout: const Duration(seconds: 8),
          sendTimeout: const Duration(seconds: 8),
        ),
      );
    } on Object {
      throw const WatchPartyRelayException('Relay unreachable.');
    }
    final Map<String, dynamic>? health = _map(response.data);
    if (health == null ||
        health['service'] != WatchPartyRelayProtocol.service) {
      throw const WatchPartyRelayException(
        'This server is not a MiruShin Watch with Friends relay.',
      );
    }
    final int version = (health['protocolVersion'] as num?)?.toInt() ?? -1;
    if (version != WatchPartyRelayProtocol.version) {
      throw const WatchPartyRelayException(
        'This relay uses an unsupported Watch with Friends protocol version.',
        code: 'unsupported_protocol',
      );
    }
    await _signed(relay, '/pair', pairingKey);
    await _probeWebSocket(relay);
    return RelayHealthResult(protocolVersion: version);
  }

  static void validatePairing(Uri relay, String pairingKey) {
    if (relay.scheme != 'https') {
      throw const WatchPartyRelayException('Use HTTPS to pair your Worker.');
    }
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(pairingKey) ||
        pairingKey.split('').toSet().length < 8) {
      throw const WatchPartyRelayException(
        'Enter the 64-character pairing key from your Worker.',
      );
    }
  }

  Future<Map<String, dynamic>> _signed(
    Uri relay,
    String path,
    String key,
  ) async {
    validatePairing(relay, key);
    final endpoint = WatchPartyRelayUrl.endpoint(relay, path);
    final time = DateTime.now().millisecondsSinceEpoch;
    final rng = Random.secure();
    final nonce = List.generate(
      16,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final mac = Hmac(sha256, utf8.encode(key));
    final signature = mac
        .convert(
          utf8.encode(
            [
              WatchPartyRelayProtocol.protocol,
              WatchPartyRelayProtocol.version,
              'POST',
              endpoint.toString(),
              time,
              nonce,
            ].join('\n'),
          ),
        )
        .toString();
    try {
      final result = await _dio
          .postUri<dynamic>(
            endpoint,
            data: {
              'protocol': WatchPartyRelayProtocol.protocol,
              'version': WatchPartyRelayProtocol.version,
              'time': time,
              'nonce': nonce,
            },
            options: Options(
              followRedirects: false,
              contentType: Headers.jsonContentType,
              headers: {'X-Party-Signature': signature},
              receiveTimeout: const Duration(seconds: 10),
              sendTimeout: const Duration(seconds: 10),
            ),
          )
          .timeout(const Duration(seconds: 15));
      final data = _map(result.data);
      if (data == null) {
        throw const WatchPartyRelayException('Invalid Worker response.');
      }
      if (path == '/pair') {
        final expected = mac
            .convert(utf8.encode('paired\n$signature'))
            .toString();
        final actual = data['proof'];
        if (actual is! String || actual.length != expected.length) {
          throw const WatchPartyRelayException(
            'Worker pairing verification failed.',
          );
        }
        var mismatch = 0;
        for (var i = 0; i < actual.length; i++) {
          mismatch |= actual.codeUnitAt(i) ^ expected.codeUnitAt(i);
        }
        if (mismatch != 0) {
          throw const WatchPartyRelayException(
            'Worker pairing verification failed.',
          );
        }
      }
      return data;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        throw const WatchPartyRelayException(
          'Update your Watch with Friends Worker to support pairing.',
        );
      }
      throw WatchPartyRelayException(_relayHttpError(e));
    } on TimeoutException {
      throw const WatchPartyRelayException('Relay unreachable.');
    }
  }

  Future<RelayRoomCredentials> createRoom(Uri relay, String pairingKey) async {
    try {
      final data = await _signed(relay, '/rooms', pairingKey);
      final String roomId = '${data['roomId'] ?? ''}';
      final String hostToken = '${data['hostToken'] ?? ''}';
      final String joinToken = '${data['joinToken'] ?? ''}';
      if (roomId.isEmpty || hostToken.isEmpty || joinToken.isEmpty) {
        throw const WatchPartyRelayException(
          'The relay returned an invalid room.',
        );
      }
      return RelayRoomCredentials(
        roomId: roomId,
        hostToken: hostToken,
        joinToken: joinToken,
      );
    } on WatchPartyRelayException {
      rethrow;
    } on DioException catch (error) {
      throw WatchPartyRelayException(_relayHttpError(error));
    } on Object {
      throw const WatchPartyRelayException('Could not create the relay room.');
    }
  }

  Future<void> _probeWebSocket(Uri relay) async {
    final WebSocketChannel channel = WebSocketChannel.connect(
      WatchPartyRelayUrl.webSocketEndpoint(relay, '/probe'),
    );
    try {
      await channel.ready.timeout(const Duration(seconds: 8));
      final dynamic raw = await channel.stream.first.timeout(
        const Duration(seconds: 8),
      );
      final Map<String, dynamic>? message = raw is String
          ? _map(jsonDecode(raw))
          : null;
      if (message?['type'] != 'probeOk' ||
          message?['v'] != WatchPartyRelayProtocol.version) {
        throw const WatchPartyRelayException(
          'This relay does not provide a compatible WebSocket endpoint.',
        );
      }
    } on WatchPartyRelayException {
      rethrow;
    } on Object {
      throw const WatchPartyRelayException(
        'The relay health check passed, but its WebSocket is unavailable.',
      );
    } finally {
      await channel.sink.close();
    }
  }

  static Map<String, dynamic>? _map(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      return value.map((dynamic key, dynamic item) => MapEntry('$key', item));
    }
    return null;
  }

  static String _relayHttpError(DioException error) {
    final Map<String, dynamic>? data = _map(error.response?.data);
    return switch ('${data?['code'] ?? ''}') {
      'pairing_required' ||
      'invalid_pairing' => 'Worker pairing verification failed.',
      'owner_not_configured' => 'Set the pairing key on your Worker first.',
      'clock' => 'Check your device clock and retry.',
      'room_limit' => 'The relay cannot create another room right now.',
      'rate_limited' => 'The relay is receiving too many room requests.',
      _ => 'Relay unavailable.',
    };
  }
}
