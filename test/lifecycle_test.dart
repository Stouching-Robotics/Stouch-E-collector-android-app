import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/ble_transport.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/log_store.dart';
import 'package:rv1126_monitor/protocol.dart';

const _board = NearbyDevice(
  id: 'board',
  name: boardName,
  rssi: -60,
  target: true,
);
Future<void> _turn() => Future<void>.delayed(Duration.zero);
Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 100; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('Lifecycle condition did not settle');
}

class DelayedTransport implements BleTransport {
  final adapter = StreamController<String>.broadcast();
  final disconnectEvents = StreamController<void>.broadcast();
  final data = StreamController<List<int>>.broadcast();
  final scanned = StreamController<NearbyDevice>.broadcast();
  Completer<void>? prepareGate, connectGate, disconnectGate;
  bool emitOnConnect = true, failDisconnect = false;
  int prepares = 0, scans = 0, connects = 0, disconnectCalls = 0, disposals = 0;
  int _epoch = 0;
  @override
  String get adapterState => 'ready';
  @override
  Stream<String> get adapterChanges => adapter.stream;
  @override
  Stream<void> get disconnects => disconnectEvents.stream;
  @override
  Stream<List<int>> get notifications => data.stream;
  @override
  Future<void> prepare() async {
    prepares++;
    await prepareGate?.future;
  }

  @override
  Stream<NearbyDevice> scan() {
    scans++;
    return scanned.stream;
  }

  @override
  Future<void> connect(String id) async {
    final epoch = ++_epoch;
    connects++;
    await connectGate?.future;
    if (epoch == _epoch && emitOnConnect) emit(connects);
  }

  void emit(int seq) {
    if (data.isClosed) return;
    for (final frame in encodeFrames(sampleStatus(seq), seq)) {
      data.add(frame);
    }
  }

  @override
  Future<void> writeControl(List<int> value) async {}

  void drop() => disconnectEvents.add(null);
  @override
  Future<void> disconnect() async {
    ++_epoch;
    disconnectCalls++;
    await disconnectGate?.future;
    if (failDisconnect) throw StateError('cleanup failed');
  }

  @override
  Future<void> dispose() async {
    ++_epoch;
    disposals++;
    await adapter.close();
    await disconnectEvents.close();
    await data.close();
    await scanned.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DelayedTransport transport;
  late MonitorController controller;
  setUp(() {
    transport = DelayedTransport();
    controller = MonitorController(
      transport: transport,
      retryDelay: const Duration(milliseconds: 2),
      firstRecordTimeout: const Duration(seconds: 30),
    );
  });
  tearDown(() async {
    for (final gate in [
      transport.prepareGate,
      transport.connectGate,
      transport.disconnectGate,
    ]) {
      if (gate != null && !gate.isCompleted) gate.complete();
    }
    await controller.shutdown();
    controller.dispose();
  });

  test(
    'scan claims state before prepare; stop invalidates both pending taps',
    () async {
      final gate = transport.prepareGate = Completer<void>();
      final scan = controller.scan();
      expect(controller.scanning, true);
      await controller.scan();
      expect(transport.prepares, 1);
      await controller.stopScan();
      gate.complete();
      await scan;
      expect(transport.scans, 0);
      expect(controller.scanning, false);
    },
  );

  test(
    'connect invalidates pending scan preparation and prevents double connect',
    () async {
      final gate = transport.prepareGate = Completer<void>();
      final scan = controller.scan();
      final connect = controller.connect(_board);
      final duplicate = controller.connect(_board);
      expect(controller.connecting, true);
      await duplicate;
      await _turn();
      gate.complete();
      await Future.wait([scan, connect]);
      expect(transport.scans, 0);
      expect(transport.connects, 1);
      expect(controller.connected, true);
    },
  );

  test('shutdown cannot resurrect a pending scan', () async {
    final gate = transport.prepareGate = Completer<void>();
    final scan = controller.scan();
    await controller.shutdown();
    gate.complete();
    await scan;
    expect(transport.scans, 0);
    expect(transport.disposals, 1);
    expect(controller.scanning, false);
  });

  test(
    'manual disconnect cancels pending prepare without waiting for it',
    () async {
      final gate = transport.prepareGate = Completer<void>();
      final connect = controller.connect(_board);
      await _until(() => transport.prepares == 1);
      await controller.disconnect();
      await connect.timeout(const Duration(seconds: 1));
      gate.complete();
      await _turn();
      expect(transport.connects, 0);
      expect(controller.connected, false);
      expect(controller.connecting, false);
    },
  );

  test(
    'manual disconnect cancels delayed connect and ignores late notifications',
    () async {
      final gate = transport.connectGate = Completer<void>();
      final connect = controller.connect(_board);
      await _until(() => transport.connects == 1);
      await controller.disconnect();
      await connect.timeout(const Duration(seconds: 1));
      gate.complete();
      transport.emit(99);
      await _turn();
      expect(controller.connected, false);
      expect(controller.records, 0);
    },
  );

  test(
    'canceling wait for first record finishes promptly without timeout errors',
    () async {
      transport.emitOnConnect = false;
      final connect = controller.connect(_board);
      await _until(() => transport.connects == 1);
      await _turn();
      await controller.disconnect();
      await connect.timeout(const Duration(seconds: 1));
      expect(controller.connected, false);
      expect(controller.message, isNot(contains('TimeoutException')));
    },
  );

  test(
    'reconnect toggle waits for cleanup and repeated true starts once',
    () async {
      await controller.connect(_board);
      final gate = transport.disconnectGate = Completer<void>();
      transport.drop();
      await _until(() => transport.disconnectCalls == 1);
      controller.setAutoReconnect(false);
      controller.setAutoReconnect(true);
      controller.setAutoReconnect(true);
      transport.emit(88); // Backoff must not ingest queued data.
      await _turn();
      expect(controller.records, 1);
      expect(transport.connects, 1);
      gate.complete();
      await _until(() => controller.connected);
      expect(transport.connects, 2);
      expect(controller.reconnects, 1);
    },
  );

  test(
    'a new explicit connect waits for outstanding manual disconnect cleanup',
    () async {
      await controller.connect(_board);
      final gate = transport.disconnectGate = Completer<void>();
      final disconnected = controller.disconnect();
      final connect = controller.connect(_board);
      await _turn();
      expect(transport.connects, 1);
      gate.complete();
      await Future.wait([disconnected, connect]);
      expect(controller.connected, true);
      expect(controller.phase, '已连接');
      expect(transport.connects, 2);
    },
  );

  test(
    'shutdown is one future and cleanup failure does not skip transport disposal',
    () async {
      await controller.connect(_board);
      final gate = transport.disconnectGate = Completer<void>();
      transport.failDisconnect = true;
      final disconnected = controller.disconnect();
      final first = controller.shutdown();
      final second = controller.shutdown();
      expect(identical(first, second), true);
      expect(transport.disposals, 0);
      gate.complete();
      await Future.wait([disconnected, first, second]);
      expect(transport.disposals, 1);
    },
  );

  test('real transport notifications cannot contaminate simulation', () async {
    await controller.setSimulated(true);
    await controller.scan();
    await controller.connect(controller.devices.first);
    final records = controller.records;
    transport.emit(999);
    await _turn();
    expect(controller.records, records);
    expect(controller.status!.seq, isNot(999));
  });

  test(
    'delayed logging start cannot re-enable logging after mode switch',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'rv1126_lifecycle_mode_',
      );
      final gate = Completer<Directory>();
      var requested = false;
      final store = SessionLog(
        directoryProvider: () {
          requested = true;
          return gate.future;
        },
      );
      final monitor = MonitorController(
        transport: DelayedTransport(),
        logStore: store,
      );
      try {
        final started = monitor.setLogging(true);
        await _until(() => requested);
        final switched = monitor.setSimulated(true);
        expect(monitor.logging, false);
        gate.complete(directory);
        await Future.wait([started, switched]);
        expect(monitor.simulated, true);
        expect(monitor.logging, false);
        await monitor.setLogging(true);
        expect(monitor.logging, true);
        expect(monitor.logPath, contains('SIM_'));
      } finally {
        if (!gate.isCompleted) gate.complete(directory);
        await monitor.shutdown();
        monitor.dispose();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'stop and shutdown wait for delayed logging start without resurrection',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'rv1126_lifecycle_stop_',
      );
      final gate = Completer<Directory>();
      var requested = false;
      final store = SessionLog(
        directoryProvider: () {
          requested = true;
          return gate.future;
        },
      );
      final delayed = DelayedTransport();
      final monitor = MonitorController(transport: delayed, logStore: store);
      try {
        final started = monitor.setLogging(true);
        await _until(() => requested);
        final stopped = monitor.setLogging(false);
        final shutdown = monitor.shutdown();
        gate.complete(directory);
        await Future.wait([started, stopped, shutdown]);
        expect(monitor.logging, false);
        expect(delayed.disposals, 1);
        await monitor.setLogging(true);
        expect(monitor.logging, false);
      } finally {
        if (!gate.isCompleted) gate.complete(directory);
        await monitor.shutdown();
        monitor.dispose();
        await directory.delete(recursive: true);
      }
    },
  );
}
