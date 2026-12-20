import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../core/security/app_secure_storage.dart';
import '../../core/utils/serial_async_executor.dart';
import 'inbox_event.dart';

final nativePushProvider = Provider((ref) {
  final controller = NativePushController();
  ref.onDispose(controller.dispose);
  return controller;
});

String _randomId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

class PushDevice {
  PushDevice({
    required String address,
    required String key,
    required this.viewer,
    String? device,
    this.ready = false,
    this.events = const {},
    this.renewed = 0,
  }) : origin = validate(address),
       _key = key,
       id = device ?? _randomId() {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(id) ||
        viewer <= 0) {
      throw const FormatException();
    }
  }
  final String origin, _key, id;
  final int viewer, renewed;
  final bool ready;
  final Set<InboxEvent> events;
  static String validate(String url) {
    const label = r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?';
    if (!RegExp('^https://$label[.]$label[.]workers[.]dev/?\$').hasMatch(url)) {
      throw const FormatException();
    }
    return Uri.parse(url).origin;
  }

  PushDevice copy({bool? ready, Set<InboxEvent>? events, int? renewed}) =>
      PushDevice(
        address: origin,
        key: _key,
        device: id,
        viewer: viewer,
        ready: ready ?? this.ready,
        events: events ?? this.events,
        renewed: renewed ?? this.renewed,
      );

  String _encode() => jsonEncode({
    'origin': origin,
    'key': _key,
    'device': id,
    'viewer': viewer,
    'ready': ready,
    'events': events.map((e) => e.code).toList(),
    'renewed': renewed,
  });
  factory PushDevice._decode(String raw) {
    final d = jsonDecode(raw) as Map;
    return PushDevice(
      address: d['origin'],
      key: d['key'],
      device: d['device'],
      viewer: d['viewer'],
      ready: d['ready'],
      events: InboxEvent.alerts((d['events'] as List).cast<String>()),
      renewed: d['renewed'],
    );
  }

  static int _last = 0;
  Future<int> send(
    String action, {
    Set<InboxEvent>? events,
    http.Client? transport,
  }) async {
    final url = Uri.parse('$origin/v1/$action');
    _last = max(_last + 1, DateTime.now().millisecondsSinceEpoch);
    final body = jsonEncode({
      'device': id,
      'time': _last,
      'nonce': _randomId(),
      if (action == 'watch')
        'inbox': {
          'viewer': viewer,
          'types': [
            for (final e in InboxEvent.values)
              if (e != InboxEvent.airing && events!.contains(e)) e.code,
          ],
        },
    });
    final hmac = Hmac(sha256, utf8.encode(_key));
    final signature = hmac.convert(utf8.encode('POST\n$url\n$body'));
    final request = http.Request('POST', url)
      ..followRedirects = false
      ..headers.addAll({
        'Content-Type': 'application/json',
        'Origin': 'https://mirushin.emp0ry.com',
        'X-Push-Signature': signature.toString(),
      })
      ..bodyBytes = utf8.encode(body);
    final client = transport ?? http.Client();
    try {
      final result = await client
          .send(request)
          .timeout(const Duration(seconds: 12));
      if (action == 'pair' && result.statusCode == 200) {
        final data =
            jsonDecode(
                  await result.stream.bytesToString().timeout(
                    const Duration(seconds: 4),
                  ),
                )
                as Map;
        final key = data['publicKey'];
        if (key is! String ||
            !RegExp(r'^[A-Za-z0-9_-]{87}$').hasMatch(key) ||
            data['proof'] !=
                hmac
                    .convert(utf8.encode('paired\n$signature\n$key'))
                    .toString()) {
          throw const FormatException();
        }
      } else {
        await result.stream.drain<void>().timeout(const Duration(seconds: 4));
      }
      return result.statusCode;
    } finally {
      if (transport == null) client.close();
    }
  }
}

// Serialize account changes, explicit edits, and lease renewals so an old
// request can never re-enable a registration after sign-out.
class NativePushController extends ValueNotifier<PushDevice?> {
  NativePushController({this.storage = const AppSecureStorage()}) : super(null);
  final AppSecureStorage storage;
  final _queue = SerialAsyncExecutor();
  int? _viewer;
  bool _loaded = false;
  bool _disposed = false;
  bool failed = false;
  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> _save(PushDevice? device) async {
    await storage.writePushDevice(device?._encode() ?? '');
    if (!_disposed) {
      failed = false;
      value = device;
    }
  }

  Future<void> activate(int? viewer) {
    _viewer = viewer;
    return _queue
        .run(() async {
          if (!_loaded) {
            final raw = await storage.readPushDevice();
            if (_disposed) return;
            if (raw != null && raw.isNotEmpty) value = PushDevice._decode(raw);
            _loaded = true;
          }
          final device = value;
          if (_disposed) return;
          if (device == null) {
            if (failed) {
              failed = false;
              notifyListeners();
            }
            return;
          }
          if (device.viewer != _viewer) {
            final status = await device.send('disconnect');
            if ([204, 409, 410].contains(status)) {
              await _save(null);
            } else {
              throw StateError('Disconnect');
            }
          } else if (!device.ready ||
              (device.events.isEmpty &&
                  DateTime.now().millisecondsSinceEpoch - device.renewed >=
                      const Duration(hours: 12).inMilliseconds)) {
            final status = await device.send('check');
            if (status == 204) {
              await _save(
                device.copy(
                  ready: true,
                  renewed: DateTime.now().millisecondsSinceEpoch,
                ),
              );
            } else if (status != 410 && status != 425) {
              throw StateError('Check');
            }
            if (status == 410) await _save(null);
          } else if (device.events.isNotEmpty &&
              DateTime.now().millisecondsSinceEpoch - device.renewed >=
                  const Duration(hours: 12).inMilliseconds) {
            final status = await device.send('watch', events: device.events);
            if (status == 410) {
              await _save(null);
              return;
            }
            if (status != 204) throw StateError('Renew');
            await _save(
              device.copy(renewed: DateTime.now().millisecondsSinceEpoch),
            );
          }
          if (failed && !_disposed) {
            failed = false;
            notifyListeners();
          }
        })
        .catchError((Object _) {
          if (!_disposed) {
            failed = true;
            notifyListeners();
          }
        });
  }

  Future<bool> connect(int viewer, String address, String key) => _queue.run(
    () async {
      if (viewer != _viewer || !_loaded || _disposed) return false;
      final old = value;
      if (old != null && old.viewer != viewer) return false;
      if (old != null &&
          key.isEmpty &&
          old.origin == PushDevice.validate(address)) {
        return await old.send('pair') == 200 && await old.send('check') == 204;
      }
      final next = PushDevice(viewer: viewer, address: address, key: key);
      if (await next.send('pair') != 200 || await next.send('begin') != 204) {
        return false;
      }
      try {
        if (old != null &&
            ![204, 409, 410].contains(await old.send('disconnect'))) {
          throw StateError('Disconnect');
        }
        if (viewer != _viewer) throw StateError('Account changed');
        await _save(next);
        return true;
      } on Object {
        await next.send('disconnect');
        rethrow;
      }
    },
  );

  Future<bool> change(PushDevice device, Set<InboxEvent> selection) =>
      _queue.run(() async {
        if (device != value ||
            !device.ready ||
            device.viewer != _viewer ||
            _disposed) {
          return false;
        }
        Future<int> schedule(Set<InboxEvent> events) =>
            device.send(events.isEmpty ? 'cancel' : 'watch', events: events);
        if (await schedule(selection) != 204) return false;
        try {
          await _save(
            device.copy(
              events: Set.of(selection),
              renewed: DateTime.now().millisecondsSinceEpoch,
            ),
          );
        } on Object {
          await schedule(device.events);
          rethrow;
        }
        return true;
      });

  Future<bool> disconnect(PushDevice device) => _queue.run(() async {
    if (device != value || _disposed) return false;
    if (![204, 409, 410].contains(await device.send('disconnect'))) {
      return false;
    }
    await _save(null);
    return true;
  });
}
