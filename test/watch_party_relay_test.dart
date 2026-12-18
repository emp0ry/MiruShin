import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/watch_party/application/watch_party_connection_settings.dart';
import 'package:mirushin/features/watch_party/data/relay_api.dart';
import 'package:mirushin/features/watch_party/data/relay_protocol.dart';
import 'package:mirushin/features/watch_party/domain/watch_party_models.dart';
import 'package:mirushin/features/watch_party/domain/watch_party_qr.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Store extends PartyPairingStore {
  String? raw;
  @override
  Future<String?> read() async => raw;
  @override
  Future<void> write(String? value) async {
    raw = value;
  }
}

class _Api extends WatchPartyRelayApi {
  bool fail = false;
  @override
  Future<RelayHealthResult> testConnection(
    String rawUrl,
    String pairingKey,
  ) async {
    if (fail) throw const WatchPartyRelayException('Invalid key');
    WatchPartyRelayApi.validatePairing(Uri.parse(rawUrl), pairingKey);
    return const RelayHealthResult(protocolVersion: 1);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('relay URL policy', () {
    test('normalizes secure endpoints and private development endpoints', () {
      expect(
        WatchPartyRelayUrl.parse('wss://Relay.Example.com/base/').toString(),
        'https://relay.example.com/base',
      );
      expect(
        WatchPartyRelayUrl.parse('http://192.168.1.20:8787/').toString(),
        'http://192.168.1.20:8787',
      );
      expect(
        WatchPartyRelayUrl.parse('ws://localhost:8787').toString(),
        'http://localhost:8787',
      );
    });

    test('rejects unsafe schemes, credentials, and public plaintext URLs', () {
      for (final String value in <String>[
        'file:///tmp/relay',
        'javascript:alert(1)',
        'data:text/plain,no',
        'http://relay.example.com',
        'http://fcloud.example.com',
        'https://user:password@relay.example.com',
        'https://relay.example.com?token=secret',
      ]) {
        expect(() => WatchPartyRelayUrl.parse(value), throwsFormatException);
      }
    });
  });

  test(
    'connection mode defaults safely and persists an explicit relay',
    () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = _Store();
      final api = _Api();
      final overrides = [
        partyPairingStoreProvider.overrideWithValue(store),
        partyRelayApiProvider.overrideWithValue(api),
      ];
      final first = ProviderContainer(overrides: overrides);
      final key = List.generate(64, (i) => (i % 16).toRadixString(16)).join();
      addTearDown(first.dispose);
      expect(
        (await first.read(watchPartyConnectionSettingsProvider.future)).mode,
        WatchPartyConnectionMode.defaultConnection,
      );

      await first
          .read(watchPartyConnectionSettingsProvider.notifier)
          .saveRelay('https://relay.example.com/', key);
      final restored = ProviderContainer(overrides: overrides);
      addTearDown(restored.dispose);
      final WatchPartyConnectionSettings value = await restored.read(
        watchPartyConnectionSettingsProvider.future,
      );
      expect(value.mode, WatchPartyConnectionMode.selfHostedRelay);
      expect(value.relayUrl, 'https://relay.example.com');
      expect(value.paired, isTrue);
      expect(value.toJson().toString(), isNot(contains(key)));
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      final owner = restored.read(
        watchPartyConnectionSettingsProvider.notifier,
      );
      expect(await owner.keyFor(Uri.parse(value.relayUrl!)), key);
      await expectLater(
        owner.keyFor(Uri.parse('https://other.example.com')),
        throwsFormatException,
      );
      await owner.setMode(WatchPartyConnectionMode.defaultConnection);
      expect(
        restored.read(watchPartyConnectionSettingsProvider).value?.paired,
        isTrue,
      );
      expect(await owner.keyFor(Uri.parse(value.relayUrl!)), key);
      await owner.setMode(WatchPartyConnectionMode.selfHostedRelay);
      expect((await owner.capture())?['mode'], 'selfHostedRelay');
      api.fail = true;
      await expectLater(
        owner.saveRelay('https://other.example.com', key),
        throwsA(isA<WatchPartyRelayException>()),
      );
      expect(await owner.keyFor(Uri.parse(value.relayUrl!)), key);
      api.fail = false;
      await expectLater(
        owner.saveRelay('https://other.example.com', key, current: () => false),
        throwsStateError,
      );
      expect(await owner.keyFor(Uri.parse(value.relayUrl!)), key);

      await restored
          .read(watchPartyConnectionSettingsProvider.notifier)
          .resetToDefault();
      expect(await owner.capture(), isNull);
      await expectLater(
        owner.setMode(WatchPartyConnectionMode.selfHostedRelay),
        throwsStateError,
      );
      expect(
        restored.read(watchPartyConnectionSettingsProvider).value?.mode,
        WatchPartyConnectionMode.defaultConnection,
      );
    },
  );

  test('relay invite carries guest routing data but never a host token', () {
    final WatchPartyInvite invite = WatchPartyInvite(
      roomId: 'AbCdEfGhIjKlMnOp',
      mode: WatchPartyConnectionMode.selfHostedRelay,
      relayUrl: Uri.parse('https://relay.example.com'),
      joinToken: 'guest_join_token_1234567890',
    );
    final String encoded = invite.encode();
    expect(
      encoded,
      'https://relay.example.com/join?room=AbCdEfGhIjKlMnOp'
      '&token=guest_join_token_1234567890',
    );
    expect(encoded, contains('guest_join_token_1234567890'));
    expect(encoded, isNot(contains('hostToken')));
    expect(encoded, isNot(contains('relay=')));
    expect(encoded, isNot(contains('transport=')));

    final WatchPartyInvite decoded = WatchPartyInvite.tryParse(encoded)!;
    expect(decoded.isRelay, isTrue);
    expect(decoded.roomId, invite.roomId);
    expect(decoded.relayUrl, invite.relayUrl);
    expect(decoded.joinToken, invite.joinToken);
  });

  test('relay invite preserves a configured base path', () {
    final WatchPartyInvite invite = WatchPartyInvite(
      roomId: 'AbCdEfGhIjKlMnOp',
      mode: WatchPartyConnectionMode.selfHostedRelay,
      relayUrl: Uri.parse('https://relay.example.com/mirushin/relay'),
      joinToken: 'guest_join_token_1234567890',
    );
    final String encoded = invite.encode();
    expect(
      encoded,
      'https://relay.example.com/mirushin/relay/join'
      '?room=AbCdEfGhIjKlMnOp&token=guest_join_token_1234567890',
    );
    expect(WatchPartyInvite.tryParse(encoded)?.relayUrl, invite.relayUrl);
  });

  test('internal bridge and legacy relay invites remain readable', () {
    const String httpsInvite =
        'https://relay.example.com/base/join?room=AbCdEfGhIjKlMnOp'
        '&token=guest_join_token_1234567890';
    final String bridge = Uri(
      scheme: 'mirushin',
      host: 'watch-party',
      path: '/join',
      queryParameters: const <String, String>{'invite': httpsInvite},
    ).toString();
    final WatchPartyInvite bridged = WatchPartyInvite.tryParse(bridge)!;
    expect(bridged.relayUrl.toString(), 'https://relay.example.com/base');

    const String legacy =
        'mirushin:///watch-party/join?room=AbCdEfGhIjKlMnOp'
        '&transport=relay&relay=https%3A%2F%2Frelay.example.com%2Fbase'
        '&token=guest_join_token_1234567890';
    final WatchPartyInvite decodedLegacy = WatchPartyInvite.tryParse(legacy)!;
    expect(decodedLegacy.relayUrl.toString(), 'https://relay.example.com/base');
  });

  test('relay invites reject invalid routes, fields, and extra parameters', () {
    for (final String value in <String>[
      'https://evil.example/watch-party/join?transport=relay&room=AbCdEfGhIjKlMnOp&relay=https%3A%2F%2Frelay.example.com&token=guest_join_token_1234567890',
      'https://relay.example.com/join?room=short&token=guest_join_token_1234567890',
      'https://relay.example.com/join?room=AbCdEfGhIjKlMnOp&token=short',
      'https://relay.example.com/join?room=AbCdEfGhIjKlMnOp&token=guest_join_token_1234567890&hostToken=secret',
      'mirushin://watch-party/join?invite=mirushin%3A%2F%2Fwatch-party%2Fjoin%3Fcode%3DABC123',
    ]) {
      expect(WatchPartyInvite.tryParse(value), isNull, reason: value);
    }
  });

  test('default QR uses the HTTPS opener and legacy payloads still parse', () {
    const String code = 'ABC123';
    expect(
      encodeWatchPartyQr(code),
      'https://mirushin.emp0ry.com/open.html?target='
      'mirushin%3A%2F%2Fwatch-party%2Fjoin%3Fcode%3DABC123',
    );
    final WatchPartyInvite decoded = WatchPartyInvite.tryParse(
      encodeWatchPartyQr(code),
    )!;
    expect(decoded.roomId, code);
    expect(decoded.mode, WatchPartyConnectionMode.defaultConnection);
    expect(
      WatchPartyInvite.tryParse(
        'mirushin://watch-party/join?code=ABC123',
      )?.roomId,
      code,
    );
    expect(decodeWatchPartyQr(encodeWatchPartyQr(code)), code);
  });

  test('room state represents multiple participants and relay host loss', () {
    final WatchPartyRoomState state = WatchPartyRoomState(
      role: WatchPartyRole.guest,
      status: WatchPartyConnectionStatus.reconnecting,
      connectionMode: WatchPartyConnectionMode.selfHostedRelay,
      hostConnected: false,
      participants: <WatchPartyParticipant>[
        const WatchPartyParticipant(
          id: 'host',
          role: WatchPartyRole.host,
          connected: false,
        ),
        for (int index = 1; index <= 4; index++)
          WatchPartyParticipant(
            id: 'guest-$index',
            role: WatchPartyRole.guest,
            connected: true,
          ),
      ],
    );
    expect(
      state.participants.where((participant) => participant.connected),
      hasLength(4),
    );
    expect(state.hostConnected, isFalse);
  });
}
