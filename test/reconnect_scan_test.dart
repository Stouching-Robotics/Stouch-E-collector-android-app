import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/multi_board_manager.dart';
import 'fake_transport.dart';

const board = NearbyDevice(
  id: 'scan-board',
  name: 'ego_scan',
  rssi: -50,
  target: true,
);

class ScanTransport extends FakeTransport {
  int scans = 0;
  Completer<void>? connectGate;
  @override
  Stream<NearbyDevice> scan() {
    scans++;
    return super.scan();
  }

  @override
  Future<void> connect(String id) async {
    if (connectGate != null) {
      connects++;
      await connectGate!.future;
    } else {
      await super.connect(id);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ScanTransport transport;
  late MonitorController controller;
  late DateTime now;
  setUp(() {
    transport = ScanTransport();
    now = DateTime(2026, 11, 20);
    controller = MonitorController(transport: transport, scanClock: () => now);
  });
  tearDown(() async {
    await controller.shutdown();
    controller.dispose();
  });

  test(
    'scan cancels an unfinished connection before starting discovery',
    () async {
      transport.connectGate = Completer<void>();
      unawaited(controller.connect(board));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.connecting, isTrue);
      await controller.scan();
      expect(transport.disconnectCalls, greaterThan(0));
      expect(transport.scans, 1);
      expect(controller.scanning, isTrue);
      expect(controller.connecting, isFalse);
      transport.connectGate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));
    },
  );

  test(
    'scan budget expires and does not permanently prevent later scans',
    () async {
      for (var i = 0; i < 5; i++) {
        await controller.scan();
        await controller.stopScan();
      }
      await controller.scan();
      expect(transport.scans, 5);
      expect(controller.scanning, isFalse);
      now = now.add(const Duration(seconds: 31));
      await controller.scan();
      expect(transport.scans, 6);
      expect(controller.scanning, isTrue);
    },
  );

  test(
    'cached result is ignored until a fresh advertisement arrives',
    () async {
      await controller.scan();
      transport.scanned.add(board);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.devices, hasLength(1));
      await controller.stopScan();
      await controller.scan();
      transport.scanned.add(board);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.devices, isEmpty);
      now = now.add(const Duration(milliseconds: 700));
      transport.scanned.add(board);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.devices, hasLength(1));
    },
  );

  test('advertisements that stop are removed from an active scan', () async {
    await controller.scan();
    transport.scanned.add(board);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    now = now.add(const Duration(seconds: 9));
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(controller.devices, isEmpty);
  });

  test('lost connection removes its old device row', () async {
    await controller.connect(board);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    controller.devices.add(board);
    transport.drop();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(controller.devices, isEmpty);
  });

  test(
    'auto-reconnect rediscovers changed MAC address by device name after failure',
    () async {
      final macTransport = _MacChangeTransport(
        oldId: 'AA:BB:CC:DD:EE:01',
        newId: '60:48:9C:B6:4E:2B',
        boardName: 'rv1126_84367dfe8f9b7c15',
      );
      final c = MonitorController(
        transport: macTransport,
        retryDelay: const Duration(milliseconds: 20),
        reconnectScanDuration: const Duration(milliseconds: 150),
        firstRecordTimeout: const Duration(milliseconds: 200),
        scanClock: () => now,
      );
      addTearDown(() async {
        await c.shutdown();
        c.dispose();
      });

      const oldBoard = NearbyDevice(
        id: 'AA:BB:CC:DD:EE:01',
        name: 'rv1126_84367dfe8f9b7c15',
        rssi: -45,
        target: true,
      );
      await c.connect(oldBoard);
      expect(c.connected, isTrue);
      expect(c.selected?.id, 'AA:BB:CC:DD:EE:01');

      // Board reboots with a brand-new MAC address; old MAC now fails.
      macTransport.oldMacDead = true;
      macTransport.drop();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(c.connected, isFalse);

      // Wait for first retry (fails on old MAC) + second retry (rediscovers new MAC and connects).
      for (var i = 0; i < 40 && !c.connected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      expect(c.connected, isTrue);
      expect(c.selected?.id, '60:48:9C:B6:4E:2B');
      expect(macTransport.connectedIds, contains('60:48:9C:B6:4E:2B'));
      expect(macTransport.scans, greaterThanOrEqualTo(1));
    },
  );

  test(
    'MultiBoardManager re-keys board slot when same board name reappears with new MAC',
    () async {
      final transports = <FakeTransport>[];
      final manager = MultiBoardManager(
        postScanDelay: Duration.zero,
        transportFactory: () {
          final t = FakeTransport();
          transports.add(t);
          return t;
        },
      );
      addTearDown(manager.dispose);

      const first = NearbyDevice(
        id: 'AA:BB:CC:DD:EE:01',
        name: 'stouch-conllect-941f93',
        rssi: -45,
        target: true,
      );
      const renamedMac = NearbyDevice(
        id: '60:F9:1C:02:E0:34',
        name: 'stouch-conllect-941f93',
        rssi: -44,
        target: true,
      );

      await manager.connectBoard(first);
      expect(manager.boards, hasLength(1));
      expect(manager.activeBoardId, 'AA:BB:CC:DD:EE:01');

      await manager.connectBoard(renamedMac);
      expect(manager.boards, hasLength(1));
      expect(manager.activeBoardId, '60:F9:1C:02:E0:34');
      expect(manager.activeController.selected?.id, '60:F9:1C:02:E0:34');
      expect(manager.activeController.connected, isTrue);
    },
  );
}

class _MacChangeTransport extends FakeTransport {
  _MacChangeTransport({
    required this.oldId,
    required this.newId,
    required this.boardName,
  });
  final String oldId;
  final String newId;
  final String boardName;
  bool oldMacDead = false;
  int scans = 0;
  final connectedIds = <String>[];

  @override
  Stream<NearbyDevice> scan() {
    scans++;
    Future<void>.delayed(const Duration(milliseconds: 15), () {
      if (!scanned.isClosed) {
        scanned.add(
          NearbyDevice(id: newId, name: boardName, rssi: -44, target: true),
        );
      }
    });
    return super.scan();
  }

  @override
  Future<void> connect(String id) async {
    connectedIds.add(id);
    if (oldMacDead && id == oldId) {
      throw TimeoutException('Future not completed');
    }
    await super.connect(id);
  }
}
