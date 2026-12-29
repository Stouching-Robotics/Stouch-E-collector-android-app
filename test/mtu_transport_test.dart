import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/ble_transport.dart';
import 'package:rv1126_monitor/mtu_negotiation.dart';
import 'package:rv1126_monitor/protocol.dart';

class _Service extends Fake implements Service {
  _Service(this.characteristics);

  @override
  final Uuid id = Uuid.parse(serviceUuid);

  @override
  final String deviceId = 'board';

  @override
  final List<Characteristic> characteristics;

  @override
  String toString() => 'Service($id)';
}

class _Characteristic extends Fake implements Characteristic {
  _Characteristic({
    required this.id,
    required this.owner,
    required this.isReadable,
    required this.isNotifiable,
  });

  final _Ble owner;

  @override
  final Uuid id;

  @override
  late final Service service;

  @override
  final bool isReadable;

  @override
  final bool isNotifiable;

  @override
  final bool isIndicatable = false;

  @override
  final bool isWritableWithResponse = false;

  @override
  final bool isWritableWithoutResponse = false;

  @override
  Future<List<int>> read() {
    owner.calls.add('info');
    return owner.info();
  }

  @override
  Stream<List<int>> subscribe() {
    owner.calls.add('subscribe');
    return owner.notifications.stream;
  }

  @override
  String toString() => 'Characteristic($id)';
}

class _Ble extends Fake implements FlutterReactiveBle {
  final calls = <String>[];
  final notifications = StreamController<List<int>>.broadcast();
  final connectionUpdates = StreamController<ConnectionStateUpdate>.broadcast();
  bool autoAck = true;
  late final _Service service;

  _Ble() {
    final info = _Characteristic(
      id: Uuid.parse(infoUuid),
      owner: this,
      isReadable: true,
      isNotifiable: false,
    );
    final event = _Characteristic(
      id: Uuid.parse(eventUuid),
      owner: this,
      isReadable: false,
      isNotifiable: true,
    );
    service = _Service([event, info]);
    info.service = service;
    event.service = service;
  }

  @override
  Stream<ConnectionStateUpdate> get connectedDeviceStream =>
      connectionUpdates.stream;

  void ack() => connectionUpdates.add(
    ConnectionStateUpdate(
      deviceId: 'board',
      connectionState: DeviceConnectionState.disconnected,
      failure: null,
    ),
  );
  final links = <StreamController<ConnectionStateUpdate>>[];
  Future<int> Function() mtu = () async => 247;
  Future<List<int>> Function() info = () async => [255];
  Completer<void>? cancelGate;

  @override
  Stream<ConnectionStateUpdate> connectToDevice({
    required String id,
    Map<Uuid, List<Uuid>>? servicesWithCharacteristicsToDiscover,
    Duration? connectionTimeout,
  }) {
    calls.add('connect');
    final link = StreamController<ConnectionStateUpdate>(
      onCancel: () async {
        calls.add('cancel');
        await cancelGate?.future;
        calls.add('canceled');
        if (autoAck) ack();
      },
    );
    links.add(link);
    link.add(
      ConnectionStateUpdate(
        deviceId: id,
        connectionState: DeviceConnectionState.connected,
        failure: null,
      ),
    );
    return link.stream;
  }

  @override
  Future<int> requestMtu({required String deviceId, required int mtu}) {
    calls.add('mtu:$mtu');
    return this.mtu();
  }

  @override
  Future<List<Service>> getDiscoveredServices(String deviceId) async {
    calls.add('services');
    return [service];
  }

  @override
  Future<void> deinitialize() async {
    await notifications.close();
    await connectionUpdates.close();
    for (final link in links) {
      await link.close();
    }
  }
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('transport condition did not settle');
}

void main() {
  late _Ble ble;
  late AndroidBleTransport transport;
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    ble = _Ble();
    transport = AndroidBleTransport(
      ble: ble,
      mtuPolicy: MtuNegotiationPolicy(
        requestTimeout: const Duration(milliseconds: 20),
        probeTimeout: const Duration(milliseconds: 20),
      ),
    );
  });
  tearDown(() async {
    if (ble.cancelGate != null && !ble.cancelGate!.isCompleted) {
      ble.cancelGate!.complete();
    }
    await transport.dispose();
    debugDefaultTargetPlatformOverride = null;
  });

  test('request517 then ignored INFO read BEFORE CCCD; no CONTROL', () async {
    await transport.connect('board');
    expect(ble.calls, ['connect', 'services', 'mtu:517', 'info', 'subscribe']);
    expect(transport.actualMtu, 247);
    expect(transport.safeMtu, 247);
    await transport.disconnect();
    expect(transport.actualMtu, null);
    expect(transport.safeMtu, 23);
  });
  test('settled MTU failure does not block subscription or retry', () async {
    ble.mtu = () async => throw StateError('request rejected');
    await transport.connect('board');
    expect(ble.calls, ['connect', 'services', 'mtu:517', 'subscribe']);
    expect(transport.safeMtu, 23);
  });
  test('settled INFO failure remains old-board compatible', () async {
    ble.info = () async => throw StateError('read failed');
    await transport.connect('board');
    expect(ble.calls, ['connect', 'services', 'mtu:517', 'info', 'subscribe']);
    expect(transport.safeMtu, 23);
  });
  for (final timeoutStage in ['mtu', 'info']) {
    test(
      '$timeoutStage watchdog cancels native GATT before fresh fallback CCCD',
      () async {
        final mtuGate = Completer<int>(), infoGate = Completer<List<int>>();
        if (timeoutStage == 'mtu') ble.mtu = () => mtuGate.future;
        if (timeoutStage == 'info') ble.info = () => infoGate.future;
        ble.autoAck = false;
        final canceled = ble.cancelGate = Completer<void>();
        final task = transport.connect('board');
        await _until(() => ble.calls.contains('cancel'));
        expect(ble.calls.where((c) => c == 'connect').length, 1);
        expect(ble.calls, isNot(contains('subscribe')));
        canceled.complete();
        await _until(() => ble.calls.contains('canceled'));
        expect(ble.calls, isNot(contains('subscribe')));
        expect(ble.calls.where((c) => c == 'connect').length, 1);
        ble.autoAck = true;
        ble.ack(); // Only the native disconnect ACK releases the GATT fence.
        await task;
        expect(
          ble.calls,
          timeoutStage == 'mtu'
              ? [
                  'connect',
                  'services',
                  'mtu:517',
                  'cancel',
                  'canceled',
                  'connect',
                  'services',
                  'subscribe',
                ]
              : [
                  'connect',
                  'services',
                  'mtu:517',
                  'info',
                  'cancel',
                  'canceled',
                  'connect',
                  'services',
                  'subscribe',
                ],
        );
        expect(transport.safeMtu, 23);
        expect(transport.actualMtu, null);
        if (timeoutStage == 'mtu') mtuGate.complete(517);
        if (timeoutStage == 'info') infoGate.complete([0]);
        await Future<void>.delayed(Duration.zero);
        expect(transport.safeMtu, 23);
      },
    );
  }
  test(
    'manual disconnect during MTU wakes connect; no late probe/subscription',
    () async {
      final gate = Completer<int>();
      ble.mtu = () => gate.future;
      final task = transport.connect('board');
      await _until(() => ble.calls.contains('mtu:517'));
      await transport.disconnect();
      await task;
      gate.complete(517);
      await Future<void>.delayed(Duration.zero);
      expect(ble.calls, [
        'connect',
        'services',
        'mtu:517',
        'cancel',
        'canceled',
      ]);
      expect(transport.safeMtu, 23);
    },
  );
  test(
    'missing native disconnect ACK fails visibly without queueing fallback',
    () async {
      final gate = Completer<int>();
      ble.mtu = () => gate.future;
      ble.autoAck = false;
      await expectLater(
        transport.connect('board'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('旧连接断开未确认'),
          ),
        ),
      );
      expect(ble.calls.where((c) => c == 'connect').length, 1);
      expect(ble.calls, isNot(contains('subscribe')));
      expect(transport.safeMtu, 23);
      ble.autoAck = true;
      ble.ack();
      gate.complete(517);
    },
  );

  test('same device reconnect ignores previous late MTU completion', () async {
    final gate = Completer<int>();
    ble.mtu = () => gate.future;
    final old = transport.connect('board');
    await _until(() => ble.calls.contains('mtu:517'));
    ble.mtu = () async => 185;
    ble.autoAck = false;
    final successor = transport.connect('board');
    await _until(() => ble.calls.contains('canceled'));
    await old; // Canceled setup wakes without waiting for native ACK.
    expect(ble.calls.where((c) => c == 'connect').length, 1);
    expect(ble.calls, isNot(contains('subscribe')));
    ble.autoAck = true;
    ble.ack();
    await successor;
    gate.complete(517);
    await Future<void>.delayed(Duration.zero);
    expect(transport.actualMtu, 185);
    expect(transport.safeMtu, 185);
    expect(ble.calls.where((c) => c == 'subscribe').length, 1);
  });

  test(
    'manual disconnect during INFO waits for native ACK without late CCCD',
    () async {
      final gate = Completer<List<int>>();
      ble.info = () => gate.future;
      final task = transport.connect('board');
      await _until(() => ble.calls.contains('info'));
      ble.autoAck = false;
      final disconnected = transport.disconnect();
      await _until(() => ble.calls.contains('canceled'));
      await task;
      expect(ble.calls, isNot(contains('subscribe')));
      ble.autoAck = true;
      ble.ack();
      await disconnected;
      gate.completeError(StateError('late native read failure'));
      await Future<void>.delayed(Duration.zero);
      expect(transport.actualMtu, null);
      expect(transport.safeMtu, 23);
    },
  );

  test(
    'native disconnect during INFO never subscribes or upgrades MTU',
    () async {
      final gate = Completer<List<int>>();
      ble.info = () => gate.future;
      final task = transport.connect('board');
      final failure = expectLater(task, throwsStateError);
      await _until(() => ble.calls.contains('info'));
      ble.links.single.add(
        ConnectionStateUpdate(
          deviceId: 'board',
          connectionState: DeviceConnectionState.disconnected,
          failure: null,
        ),
      );
      await failure;
      gate.complete([0]);
      await Future<void>.delayed(Duration.zero);
      expect(ble.calls, isNot(contains('subscribe')));
      expect(transport.safeMtu, 23);
    },
  );
}
