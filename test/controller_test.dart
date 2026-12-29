import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/log_store.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'fake_transport.dart';

const board = NearbyDevice(
  id: 'AA:BB:CC:DD:EE:FF',
  name: boardName,
  rssi: -65,
  target: true,
);
Future<void> tick([int milliseconds = 10]) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeTransport transport;
  late MonitorController controller;
  setUp(() {
    transport = FakeTransport();
    controller = MonitorController(
      transport: transport,
      retryDelay: const Duration(milliseconds: 15),
      firstRecordTimeout: const Duration(milliseconds: 25),
      simulationInterval: const Duration(milliseconds: 10),
    );
  });
  tearDown(() async {
    await controller.shutdown();
    controller.dispose();
  });
  test('permission failure is actionable and scan stays stopped', () async {
    transport.failPrepare = true;
    await controller.scan();
    expect(controller.scanning, false);
    expect(controller.message, contains('permission denied'));
  });
  test(
    'scan merges names, marks target, sorts signal and caps history',
    () async {
      await controller.scan();
      transport.scanned.add(board);
      transport.scanned.add(
        const NearbyDevice(
          id: 'other',
          name: 'Other',
          rssi: -40,
          target: false,
        ),
      );
      transport.scanned.add(
        const NearbyDevice(
          id: 'AA:BB:CC:DD:EE:FF',
          name: '未命名设备',
          rssi: -50,
          target: false,
        ),
      );
      await tick();
      expect(controller.devices.first.name, boardName);
      expect(controller.devices.first.target, true);
      expect(controller.devices.first.rssi, -50);
      expect(controller.devices.length, 2);
      await controller.stopScan();
      expect(controller.scanning, false);
    },
  );
  test(
    'connect waits for parsed notify and detects seq gaps and duplicates',
    () async {
      await controller.connect(board);
      expect(controller.connected, true);
      expect(controller.records, 1);
      transport.emit(4);
      await tick();
      expect(controller.missing, 2);
      expect(controller.status?.seq, 4);
      transport.emit(4);
      await tick();
      expect(controller.records, 2);
      expect(controller.frames, greaterThan(50));
    },
  );
  test('常驻服务合并状态版本不误报消息缺口，真实设备状态仍更新', () async {
    await controller.connect(board);
    Map<String, dynamic> native(int seq, {bool ready = true}) => {
      ...sampleStatus(seq),
      'runtime_version': 1,
      'state': ready ? 'READY' : 'INITIALIZING',
      'devices': {
        'gripper1': {'connected': true, 'ready': ready},
        'gripper2': {'connected': true, 'ready': ready},
      },
    };
    transport.emitJson(native(100));
    await tick();
    transport.emitJson(native(124, ready: false));
    await tick();
    expect(controller.missing, 0);
    expect(controller.status?.seq, 124);
    expect(controller.status?.state, 'INITIALIZING');
    expect(controller.status?.gripper1Connected, true);
    expect(controller.events.any((e) => e.contains('序号缺口')), false);
    final records = controller.records;
    transport.emitJson(native(124));
    await tick();
    expect(controller.records, records, reason: '相同版本仍必须去重');
    transport.emitJson(native(1));
    await tick();
    expect(controller.status?.seq, 1, reason: '服务重启后仍接受新的版本');
    expect(controller.missing, 0);
  });
  test('快照版本切回旧监控消息不跨协议统计，后续旧消息缺口仍计数', () async {
    await controller.connect(board);
    transport.emitJson({...sampleStatus(10), 'runtime_version': 1});
    await tick();
    transport.emit(100);
    await tick();
    expect(controller.missing, 0);
    transport.emit(104);
    await tick();
    expect(controller.missing, 3);
    expect(controller.events.any((e) => e.contains('状态消息序号缺口')), true);
  });
  test('快照跳版不误报，但丢失分片仍被检测且下一条完整状态能恢复', () async {
    await controller.connect(board);
    final native = {...sampleStatus(20), 'runtime_version': 1};
    transport.emitJson(native);
    await tick();
    final fragments = encodeFrames({...native, 'seq': 21}, 21);
    for (final frame in fragments.take(fragments.length - 1)) {
      transport.data.add(frame);
    }
    await tick();
    transport.emitJson({...native, 'seq': 30});
    await tick();
    expect(controller.droppedMessages, greaterThan(0));
    expect(controller.status?.seq, 30);
    expect(controller.missing, 0);
  });
  test(
    'unexpected drop reconnects automatically, manual disconnect does not',
    () async {
      await controller.connect(board);
      transport.drop();
      await tick(60);
      expect(controller.connected, true);
      expect(controller.reconnects, 1);
      expect(transport.connects, 2);
      await controller.disconnect();
      transport.drop();
      await tick(50);
      expect(controller.connected, false);
      expect(transport.connects, 2);
    },
  );
  test('auto reconnect disabled really disables retry', () async {
    controller.setAutoReconnect(false);
    await controller.connect(board);
    transport.drop();
    await tick(50);
    expect(controller.connected, false);
    expect(transport.connects, 1);
  });
  test(
    'connection with no notifications times out, no false connected badge',
    () async {
      controller.setAutoReconnect(false);
      transport.sendOnConnect = false;
      await controller.connect(board);
      expect(controller.connected, false);
      expect(controller.phase, '已断开');
      expect(controller.message, contains('TimeoutException'));
    },
  );
  test(
    'subscription errors close session without uncaught async failure',
    () async {
      controller.setAutoReconnect(false);
      await controller.connect(board);
      transport.data.addError(StateError('CCCD failed'));
      await tick();
      expect(controller.connected, false);
      expect(controller.message, contains('CCCD failed'));
    },
  );
  test('malformed JSON is rejected then next good message recovers', () async {
    await controller.connect(board);
    transport.data.add([3, 13, 0, 1, 0xff]);
    await tick();
    expect(controller.records, 1);
    expect(controller.message, contains('无效状态'));
    transport.emit(2);
    await tick();
    expect(controller.records, 2);
  });
  test('board seq reset after reboot is not counted as huge gap', () async {
    await controller.connect(board);
    transport.emit(100);
    await tick();
    final previous = controller.missing;
    transport.emit(1);
    await tick();
    expect(controller.missing, previous);
    expect(controller.status?.seq, 1);
  });
  test(
    'simulation goes through frame parser, supports hotplug and reconnect',
    () async {
      await controller.setSimulated(true);
      await controller.scan();
      await controller.connect(controller.devices.first);
      await tick(30);
      expect(controller.connected, true);
      expect(controller.records, greaterThan(1));
      controller.setScenario('missing');
      expect(controller.status?.sdMounted, false);
      controller.setScenario('recording');
      expect(controller.status?.state, 'RECORDING');
      controller.simulateDrop();
      await tick(60);
      expect(controller.connected, true);
      expect(controller.reconnects, 1);
      expect(transport.connects, 0);
      await controller.setSimulated(false);
      expect(controller.status, null);
      expect(controller.connected, false);
    },
  );
  test(
    'session logger writes matching CSV and JSONL and separates SIM source',
    () async {
      final dir = await Directory.systemTemp.createTemp('rv1126_log_test_');
      final store = SessionLog(directoryProvider: () async => dir);
      final monitor = MonitorController(
        transport: FakeTransport(),
        logStore: store,
        simulationInterval: const Duration(hours: 1),
      );
      try {
        await monitor.setSimulated(true);
        await monitor.setLogging(true);
        await monitor.scan();
        await monitor.connect(monitor.devices.first);
        monitor.setScenario('missing');
        await monitor.setLogging(false);
        final path = monitor.logPath!;
        expect(path, contains('SIM_'));
        final csv = await File('$path/status.csv').readAsLines();
        final jsonl = await File('$path/status.jsonl').readAsLines();
        expect(csv.length, 3);
        expect(jsonl.length, 2);
        final doc = jsonDecode(jsonl.last) as Map<String, dynamic>;
        expect(doc['_source'], 'simulation');
        expect(doc['_host_time'], isNotEmpty);
        expect(doc['sd']['mounted'], false);
        expect(csv.first.split(',').length, 29);
      } finally {
        await monitor.shutdown();
        monitor.dispose();
        await dir.delete(recursive: true);
      }
    },
  );
  test(
    'session logging serializes 500 records with no missing lines',
    () async {
      final dir = await Directory.systemTemp.createTemp('rv1126_log_stress_');
      final store = SessionLog(directoryProvider: () async => dir);
      try {
        await store.start(false);
        await Future.wait(
          List.generate(
            500,
            (i) => store.append(
              BoardStatus.fromJson(sampleStatus(i + 1)),
              DateTime.now(),
              false,
            ),
          ),
        );
        await store.stop();
        final rows = await File('${store.path}/status.jsonl').readAsLines();
        expect(rows.length, 500);
        expect(
          rows.map((row) => jsonDecode(row)['seq']).toList(),
          List.generate(500, (i) => i + 1),
        );
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
}
