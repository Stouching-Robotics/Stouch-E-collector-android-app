import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/ble_transport.dart';

void main() {
  final error = StateError(
    'GenericFailure<CharacteristicValueUpdateError>(code: CharacteristicValueUpdateError.unknown, message: "Cannot write client characteristic config descriptor (code 3) with characteristic UUID 12345678-1234-5678-1234-56789abcdef2")',
  );
  late GattCacheRepairPolicy policy;
  var calls = 0;
  setUp(() {
    policy = GattCacheRepairPolicy();
    calls = 0;
  });
  Future<String?> repair({
    Object? failure,
    String id = 'board',
    bool android = true,
    bool received = false,
    bool written = false,
    bool Function()? current,
    Future<void> Function()? refresh,
    Duration timeout = const Duration(milliseconds: 20),
  }) => policy.repair(
    deviceId: id,
    error: failure ?? error,
    android: android,
    receivedNotification: received,
    controlAttempted: written,
    isCurrent: current ?? () => true,
    refresh:
        refresh ??
        () async {
          calls++;
        },
    timeout: timeout,
  );
  test('only exact EVENT initial CCCD code3 classifier', () {
    expect(GattCacheRepairPolicy.isStaleCccdSetup(error), true);
    for (final other in [
      'ATT insufficient encryption',
      'Cannot write client characteristic config descriptor (code 1) with characteristic UUID 12345678-1234-5678-1234-56789abcdef2',
      'Cannot write client characteristic config descriptor (code 3) with characteristic UUID 12345678-1234-5678-1234-56789abcdef4',
      'GenericFailure unknown code3',
    ]) {
      expect(GattCacheRepairPolicy.isStaleCccdSetup(StateError(other)), false);
    }
  });
  test(
    'refresh once per device; caller gets reconnect advice with original cause',
    () async {
      expect(await repair(), contains('请重新连接'));
      expect(calls, 1);
      expect(await repair(), null);
      expect(calls, 1);
      expect(await repair(id: 'another'), isNotNull);
      expect(calls, 2);
    },
  );
  test(
    'never repair iOS, after notification or after CONTROL attempted',
    () async {
      expect(await repair(android: false), null);
      expect(await repair(received: true), null);
      expect(await repair(written: true), null);
      expect(calls, 0);
      expect(await repair(), isNotNull); // skipped cases don't spend allowance
    },
  );
  test(
    'auth failures and manual disconnect cannot spend repair allowance',
    () async {
      expect(
        await repair(failure: StateError('ATT insufficient encryption')),
        null,
      );
      expect(await repair(current: () => false), null);
      expect(calls, 0);
      expect(await repair(), isNotNull);
    },
  );
  test('OEM refresh failure reported, no repeated attempt', () async {
    final result = await repair(
      refresh: () async {
        calls++;
        throw StateError('refresh denied');
      },
    );
    expect(result, contains('未成功'));
    expect(result, contains('refresh denied'));
    expect(result, contains('code 3'));
    expect(await repair(), null);
    expect(calls, 1);
  });
  test('bounded timeout with no hidden second attempt', () async {
    final gate = Completer<void>();
    final result = await repair(
      refresh: () {
        calls++;
        return gate.future;
      },
    );
    expect(result, contains('TimeoutException'));
    expect(await repair(), null);
    expect(calls, 1);
    gate.complete();
  });
  test('disconnect/reconnect during refresh never touches successor', () async {
    final gate = Completer<void>();
    var current = true;
    final task = repair(
      current: () => current,
      refresh: () {
        calls++;
        return gate.future;
      },
    );
    current = false;
    gate.complete();
    expect(await task, null);
    expect(calls, 1);
  });
  test('concurrent same-device errors share one bounded allowance', () async {
    final gate = Completer<void>();
    final first = repair(
      refresh: () {
        calls++;
        return gate.future;
      },
    );
    expect(await repair(), null);
    gate.complete();
    expect(await first, isNotNull);
    expect(calls, 1);
  });
}
