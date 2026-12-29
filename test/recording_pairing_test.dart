import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/recording_pairing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('rv1126/platform');
  const pairing = RecordingPairing(channel: channel);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  int? state;
  Object? failure;
  setUp(() {
    state = 10;
    failure = null;
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (failure != null) throw failure!;
      return state;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  for (final entry in {
    10: RecordingBondState.none,
    11: RecordingBondState.bonding,
  }.entries) {
    test(
      'preflight ${entry.value.name} rejects without auto pairing or CONTROL',
      () async {
        state = entry.key;
        await expectLater(
          pairing.requireBond('20:E4:00:00:00:01'),
          throwsA(
            isA<RecordingPairingRequiredException>()
                .having((e) => e.state, 'state', entry.value)
                .having((e) => e.toString(), 'instructions', contains('未发送')),
          ),
        );
        expect(calls.map((c) => c.method), ['recordingBondState']);
        expect(calls.single.arguments, {'address': '20:E4:00:00:00:01'});
      },
    );
  }
  test(
    'BONDED passes hint only without issuing pairing or any command',
    () async {
      state = 12;
      await pairing.requireBond('20:E4:00:00:00:01');
      expect(calls.map((c) => c.method), ['recordingBondState']);
      expect(recordingPairRepairAdvice, contains('不保证 BLE 密钥有效'));
      expect(recordingPairRepairAdvice, contains('仅此手机'));
    },
  );
  test('unknown native state safely refuses a write', () async {
    state = 99;
    await expectLater(
      pairing.requireBond('20:E4:00:00:00:01'),
      throwsA(isA<RecordingPairingCheckException>()),
    );
  });
  test(
    'permission failure is not-attempted, preserving actionable reason',
    () async {
      failure = PlatformException(code: 'pair_permission', message: '需要附近设备权限');
      await expectLater(
        pairing.requireBond('20:E4:00:00:00:01'),
        throwsA(
          isA<RecordingPairingCheckException>().having(
            (e) => e.toString(),
            'reason',
            contains('附近设备权限'),
          ),
        ),
      );
    },
  );
  test('missing native helper never falls back to insecure write', () async {
    messenger.setMockMethodCallHandler(channel, null);
    await expectLater(
      pairing.requireBond('20:E4:00:00:00:01'),
      throwsA(isA<RecordingPairingCheckException>()),
    );
  });
  test(
    'explicit pairing request is separate; it never dispatches CONTROL',
    () async {
      state = 12;
      expect(
        await pairing.requestPairing('20:E4:00:00:00:01'),
        RecordingBondState.bonded,
      );
      expect(calls.map((c) => c.method), ['requestRecordingPairing']);
    },
  );
  test('explicit system pairing failure does not retry', () async {
    failure = PlatformException(code: 'pair_timeout', message: '等待系统配对超时');
    await expectLater(
      pairing.requestPairing('20:E4:00:00:00:01'),
      throwsA(isA<PlatformException>()),
    );
    expect(calls.length, 1);
  });
}
