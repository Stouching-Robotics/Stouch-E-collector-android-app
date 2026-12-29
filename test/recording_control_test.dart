import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'package:rv1126_monitor/glove_init.dart';
import 'package:rv1126_monitor/recording_control.dart';
import 'package:rv1126_monitor/recording_pairing.dart';
import 'fake_transport.dart';

const board = NearbyDevice(
  id: 'board',
  name: boardName,
  rssi: -50,
  target: true,
);
Future<void> turn() => Future<void>.delayed(Duration.zero);
Map<String, dynamic> control() => {
  'supported': true,
  'version': 1,
  'glove_init': sampleGloveInit(),
  'results': [],
};
String writeId(List<int> bytes) =>
    bytes.skip(2).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeTransport transport;
  late MonitorController c;
  var seq = 1;
  setUp(() {
    seq = 1;
    transport = FakeTransport()..initialControl = control();
    c = MonitorController(
      transport: transport,
      commandTimeout: const Duration(milliseconds: 80),
      retryDelay: const Duration(milliseconds: 1),
    );
  });
  tearDown(() async {
    if (transport.writeGate != null && !transport.writeGate!.isCompleted) {
      transport.writeGate!.complete();
    }
    await c.shutdown();
    c.dispose();
  });
  Future<void> emit({
    String state = 'IDLE',
    List<Map<String, dynamic>> results = const [],
    int? sequence,
    Map<String, dynamic>? report,
  }) async {
    final record = sampleStatus(sequence ?? ++seq);
    record['state'] = state;
    record['control'] =
        report ??
        {
          ...control(),
          'results': results,
          'current_take': 42,
          'path': '/mnt/sdcard/000042',
          'last_error': null,
        };
    transport.emitJson(record);
    await turn();
  }

  Map<String, dynamic> ack({
    bool ok = true,
    String? id,
    String? action,
    String code = 'ok',
    String state = 'RECORDING',
  }) => {
    'id': id ?? writeId(transport.writes.last),
    'action': action ?? 'start',
    'ok': ok,
    'code': code,
    'state': state,
    'current_take': 42,
    'path': '/mnt/sdcard/000042',
    'last_error': ok ? null : 'collector rejected',
  };

  test('短确认只完成匹配请求，不覆盖状态或推进状态序号', () async {
    await c.connect(board);
    final before = c.status!;
    final started = c.startRecording();
    await turn();
    transport.emitJson({
      'device': boardName,
      'kind': 'control_ack',
      'seq': 999,
      'control': {'version': 1, 'results': [ack(code: 'accepted')]},
    });
    await turn();
    await started;
    expect(c.commandResult!.ok, true);
    expect(c.commandResult!.code, 'accepted');
    expect(identical(c.status, before), true);
    expect(c.status!.state, 'IDLE');
    // 后续真实状态仍可更新，短确认没有抢占 seq 或伪造 RECORDING。
    await emit(state: 'RECORDING');
    expect(c.status!.state, 'RECORDING');
  });

  test(
    'ATT success is not success; matching ack + raw state start and stop',
    () async {
      await c.connect(board);
      expect(c.canStartRecording, true);
      final started = c.startRecording();
      expect(c.commandPending, true);
      await turn();
      expect(c.status!.state, 'IDLE');
      expect(c.commandResult, null);
      expect(transport.writes.single.take(2), [1, 1]);
      expect(transport.writes.single.length, 10);
      expect(c.pendingCommand!.id, matches(RegExp(r'^[0-9a-f]{16}$')));
      await emit(state: 'RECORDING', results: [ack()]);
      await started;
      expect(c.commandResult!.ok, true);
      expect(c.canStopRecording, true);
      expect(c.controlReport['current_take'], 42);
      expect(c.commandResult!.report['path'], '/mnt/sdcard/000042');
      final oldId = c.commandResult!.id;
      final stopped = c.stopRecording();
      await emit(
        state: 'IDLE',
        results: [ack(action: 'stop', state: 'IDLE')],
      );
      await stopped;
      expect(transport.writes.last.take(2), [1, 2]);
      expect(c.commandResult!.id, isNot(oldId));
      expect(c.canStartRecording, true);
    },
  );

  for (final code in [
    'busy',
    'sd_error',
    'glove_not_ready',
    'start_failed',
    'flush_error',
    'stop_failed',
    'unavailable',
    'timeout',
    'denied',
    'unsupported',
    'bad_command',
  ]) {
    test('failed collector ack $code retains raw actual state', () async {
      await c.connect(board);
      final command = c.startRecording();
      await emit(results: [ack(ok: false, code: code)]);
      await command;
      expect(c.commandResult!.ok, false);
      expect(c.commandResult!.code, code);
      expect(
        c.commandResult!.message,
        contains(recordingResultExplanation(code)),
      );
      if (code == 'busy') {
        expect(c.commandResult!.message, contains('稍后重新点击'));
        expect(transport.writes.length, 1); // No automatic busy retry.
      }
      expect(c.status!.state, 'IDLE');
      expect(c.commandResult!.report['last_error'], 'collector rejected');
      expect(c.commandResult!.message, contains('collector rejected'));
      final result = c.commandResult;
      await emit();
      expect(identical(c.commandResult, result), true);
    });
  }

  test(
    'one command max, unknown IDs/actions and stale snapshots ignored',
    () async {
      await c.connect(board);
      await emit(sequence: 10);
      final command = c.startRecording();
      await c.startRecording();
      await c.stopRecording();
      expect(transport.writes.length, 1);
      await emit(
        sequence: 11,
        results: [
          ack(id: '0000000000000000'),
          ack(action: 'stop'),
        ],
      );
      expect(c.commandPending, true);
      await emit(sequence: 9, state: 'RECORDING', results: [ack()]);
      expect(c.commandPending, true);
      expect(c.status!.seq, 11);
      await emit(sequence: 12, state: 'RECORDING', results: [ack()]);
      await command;
      expect(c.commandResult!.ok, true);
    },
  );

  test(
    'late ack after timeout and reconnect never replays or changes result',
    () async {
      await c.connect(board);
      await c.startRecording();
      expect(c.commandResult!.ok, null);
      expect(c.commandResult!.message, contains('执行结果未知'));
      final result = c.commandResult;
      final oldAck = ack();
      await emit(state: 'RECORDING', results: [oldAck]);
      expect(identical(c.commandResult, result), true);
      await c.disconnect();
      await c.connect(board);
      await emit(results: [oldAck]);
      expect(transport.writes.length, 1);
      final next = c.startRecording();
      expect(c.pendingCommand!.id, isNot(oldAck['id']));
      await emit(results: [oldAck]);
      expect(c.commandPending, true);
      await emit(state: 'RECORDING', results: [ack()]);
      await next;
    },
  );

  test(
    'disconnect cancels immediately; delayed write failure cannot clobber next ack',
    () async {
      await c.connect(board);
      final gate = transport.writeGate = Completer<void>();
      final first = c.startRecording();
      await c.disconnect();
      await first;
      expect(c.commandResult!.message, contains('不自动重发'));
      transport.writeGate = null;
      await c.connect(board);
      final second = c.startRecording();
      await emit(state: 'RECORDING', results: [ack()]);
      await second;
      final result = c.commandResult;
      transport.writeError = StateError('late failure');
      gate.complete();
      await turn();
      expect(identical(c.commandResult, result), true);
      expect(transport.writes.length, 2);
    },
  );

  test(
    'link drop cancels pending and automatic reconnect sends no command',
    () async {
      await c.connect(board);
      final command = c.startRecording();
      transport.drop();
      await command;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(c.connected, true);
      expect(c.commandResult!.ok, null);
      expect(transport.writes.length, 1);
    },
  );

  test('mode change and shutdown cancel pending without replay', () async {
    await c.connect(board);
    final command = c.startRecording();
    await c.setSimulated(true);
    await command;
    expect(c.commandResult!.message, contains('模式切换'));
    expect(transport.writes.length, 1);
    await c.setSimulated(false);
    await c.connect(board);
    final second = c.startRecording();
    await c.shutdown();
    await second;
    expect(c.commandResult!.message, contains('应用关闭'));
  });

  test(
    'ack races write completion; later GATT error never overrides confirmed ack',
    () async {
      await c.connect(board);
      final gate = transport.writeGate = Completer<void>();
      final command = c.startRecording();
      await emit(state: 'RECORDING', results: [ack()]);
      await command;
      transport.writeError = StateError('GATT late error');
      gate.complete();
      await turn();
      expect(c.commandResult!.ok, true);
    },
  );

  test(
    'write error outcome unknown; unsupported before write is definite',
    () async {
      await c.connect(board);
      transport.writeError = StateError('permission denied');
      await c.startRecording();
      expect(c.commandResult!.ok, null);
      expect(c.commandResult!.message, contains('无需系统配对或板端授权'));
      transport.writeError = const UnsupportedControlException();
      await c.startRecording();
      expect(c.commandResult!.ok, false);
      expect(c.controlSupported, false);
      expect(c.controlExplanation, contains('旧板端不支持'));
    },
  );

  for (final bond in [RecordingBondState.none, RecordingBondState.bonding]) {
    test(
      'pair ${bond.name} clearly not executed and never automatically retries',
      () async {
        await c.connect(board);
        transport.writeError = RecordingPairingRequiredException(bond);
        await c.startRecording();
        expect(c.commandPending, false);
        expect(c.commandResult!.ok, false);
        expect(c.commandResult!.code, 'pair_required');
        expect(c.commandResult!.message, contains('未发送'));
        expect(c.commandResult!.message, isNot(contains('结果未知')));
        final attempts = transport.writes.length;
        await emit();
        await turn();
        expect(transport.writes.length, attempts);
        expect(c.controlSupported, true);
      },
    );
  }
  test(
    'pair preflight failure is definite not executed, not write_failed',
    () async {
      await c.connect(board);
      transport.writeError = const RecordingPairingCheckException('附近设备权限已撤销');
      await c.startRecording();
      expect(c.commandResult!.ok, false);
      expect(c.commandResult!.code, 'pair_check_failed');
      expect(c.commandResult!.message, contains('未发送'));
    },
  );
  test(
    'public firmware guidance preserves unknown outcome and does not require pairing',
    () async {
      await c.connect(board);
      transport.writeError = StateError('ATT insufficient encryption');
      await c.startRecording();
      expect(c.commandResult!.ok, null);
      expect(c.commandResult!.message, contains('无需系统配对或板端授权'));
      expect(c.commandResult!.message, isNot(contains('取消该板的配对')));
      expect(c.commandResult!.message, contains('ATT insufficient encryption'));
      transport.writeError = null;
      final gate = transport.writeGate = Completer<void>();
      final command = c.startRecording();
      await c.disconnect();
      await command;
      expect(c.commandResult!.ok, null);
      expect(c.commandResult!.message, contains('无需系统配对或板端授权'));
      expect(c.commandResult!.message, isNot(contains('取消该板的配对')));
      gate.complete();
    },
  );

  test(
    'old board, fixture, unsupported version and unavailable block all commands',
    () async {
      transport.initialControl = null;
      await c.connect(board);
      expect(c.controlExplanation, contains('旧板端不支持'));
      await c.startRecording();
      expect(transport.writes, isEmpty);
      await emit(report: {'supported': true, 'version': 2});
      expect(c.canStartRecording, false);
      await emit(report: {'supported': false, 'version': 1});
      expect(c.canStartRecording, false);
      final record = sampleStatus(++seq)
        ..['control'] = control()
        ..['_test_sender'] = {'payload': 'fixture'};
      transport.emitJson(record);
      await turn();
      await c.startRecording();
      expect(c.controlExplanation, contains('禁止'));
      expect(transport.writes, isEmpty);
    },
  );

  test(
    'stale >=3s disables both; only exact IDLE/RECORDING allow respective action',
    () async {
      await c.connect(board);
      for (final state in [
        'BOOT_CALIB',
        'FLUSHING',
        'ERROR',
        'READY',
        'unknown',
        'idle',
      ]) {
        await emit(state: state);
        await c.startRecording();
        await c.stopRecording();
        expect(c.canStartRecording, false);
        expect(c.canStopRecording, false);
      }
      await emit(state: 'RECORDING');
      expect(c.canStopRecording, true);
      c.lastReceived = DateTime.now().subtract(const Duration(seconds: 3));
      expect(c.canStopRecording, false);
      await c.stopRecording();
      await emit();
      c.lastReceived = DateTime.now().subtract(const Duration(seconds: 3));
      await c.startRecording();
      expect(transport.writes, isEmpty);
    },
  );

  test(
    'raw state authoritative even when ack snapshot reports another state',
    () async {
      await c.connect(board);
      final command = c.startRecording();
      await emit(results: [ack(state: 'RECORDING')]);
      await command;
      expect(c.commandResult!.ok, true);
      expect(c.status!.state, 'IDLE');
      expect(c.canStopRecording, false);
    },
  );

  test(
    'missing role declaration blocks START preflight, REC STOP remains allowed',
    () async {
      final report = control()..remove('glove_init');
      transport.initialControl = report;
      await c.connect(board);
      // 新板端按角色协议控制；同时缺角色声明与旧门禁时才算协议缺失。
      final undeclared = sampleStatus(++seq)..remove('roles_version');
      undeclared['control'] = report;
      transport.emitJson(undeclared);
      await turn();
      expect(c.canStartRecording, false);
      expect(c.controlExplanation, '板端未声明 ego、夹爪1、夹爪2角色协议，开始录制已禁用');
      await c.startRecording();
      expect(transport.writes, isEmpty);
      expect(c.pendingCommand, null);
      await emit(state: 'RECORDING', report: report);
      expect(c.canStopRecording, true);
      final stopped = c.stopRecording();
      await emit(
        results: [ack(action: 'stop', state: 'IDLE')],
        report: {
          ...report,
          'results': [ack(action: 'stop', state: 'IDLE')],
        },
      );
      await stopped;
      expect(transport.writes.single.take(2), [1, 2]);
      expect(c.commandResult!.ok, true);
    },
  );

  test(
    'START rechecks changed gate; STOP ignores every blocked readiness reason',
    () async {
      await c.connect(board);
      expect(c.canStartRecording, true);
      for (final reason in ['initializing', 'unknown', 'stale', 'unresolved']) {
        final gate = sampleGloveInit()
          ..addAll({'can_record': false, 'reason': reason});
        final report = {...control(), 'glove_init': gate};
        await emit(report: report);
        await c.startRecording();
        expect(c.canStartRecording, false);
        expect(c.commandPending, false);
        expect(transport.writes, isEmpty);
        await emit(state: 'RECORDING', report: report);
        expect(c.canStopRecording, true);
      }
    },
  );

  test(
    'unsupported gate, bad counts and locally aged data block direct START',
    () async {
      await c.connect(board);
      for (final field in [
        {'version': 2},
        {'policy': 'unknown'},
        {'can_record': 'true'},
      ]) {
        await emit(
          report: {
            ...control(),
            'glove_init': sampleGloveInit()..addAll(field),
          },
        );
        await c.startRecording();
        expect(transport.writes, isEmpty);
      }
      final gate = sampleGloveInit();
      (gate['left'] as Map)['age_ms'] = 5000;
      await emit(report: {...control(), 'glove_init': gate});
      c.lastReceived = DateTime.now().subtract(const Duration(milliseconds: 2));
      expect(c.statusFresh, true);
      await c.startRecording();
      expect(c.canStartRecording, false);
      expect(transport.writes, isEmpty);
      (gate['left'] as Map<String, dynamic>).addAll({
        'age_ms': 0,
        'ready_count': 17,
      });
      await emit(report: {...control(), 'glove_init': gate});
      await c.startRecording();
      expect(transport.writes, isEmpty);
    },
  );

  test('no-gloves START is allowed and SIM unresolved never starts', () async {
    transport.initialControl = {
      ...control(),
      'glove_init': sampleGloveInit(scenario: 'missing'),
    };
    await c.connect(board);
    expect(c.canStartRecording, true);
    final started = c.startRecording();
    await emit(state: 'RECORDING', results: [ack()]);
    await started;
    expect(transport.writes, hasLength(1));
    await c.setSimulated(true);
    await c.scan();
    await c.connect(c.devices.first);
    c.setScenario('unassigned');
    expect(c.gloveInit.reason, 'unresolved');
    await c.startRecording();
    expect(c.status!.state, 'IDLE');
    expect(c.commandPending, false);
    c.setScenario('normal');
    expect(c.canStartRecording, true);
  });

  test(
    'simulation confirms start stop and blocks missing SD before dispatch',
    () async {
      await c.setSimulated(true);
      await c.scan();
      await c.connect(c.devices.first);
      await c.startRecording();
      expect(c.status!.state, 'RECORDING');
      expect(c.commandResult!.message, contains('无硬件'));
      expect(c.controlReport['path'], startsWith('/demo/'));
      await c.stopRecording();
      expect(c.status!.state, 'IDLE');
      c.setScenario('missing');
      await c.startRecording();
      // SD不可用在发送前就被拦截，不应伪造一条板端sd_error回执。
      expect(c.canStartRecording, false);
      expect(c.commandPending, false);
      expect(c.controlExplanation, contains('SD 卡未挂载'));
      expect(c.status!.state, 'IDLE');
      expect(transport.writes, isEmpty);
    },
  );
}
