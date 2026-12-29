import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/baseline_control.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/glove_init.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'package:rv1126_monitor/recording_control.dart';
import 'fake_transport.dart';

Map<String, dynamic> baselineReport({
  bool busy = false,
  int leftFrames = 0,
  int rightFrames = 0,
  bool saved = false,
}) => {
  'version': 1,
  'supported': true,
  'busy': busy,
  'target_frames': 10,
  'left': <String, dynamic>{
    'present': true,
    'serial': 'STOUCH-L-001',
    'frames': leftFrames,
    'saved': saved,
  },
  'right': <String, dynamic>{
    'present': true,
    'serial': 'STOUCH-R-002',
    'frames': rightFrames,
    'saved': saved,
  },
};
Map<String, dynamic> baselineControl({Map<String, dynamic>? baseline}) => {
  'version': 1,
  'supported': true,
  'glove_init': sampleGloveInit(),
  'adc_baseline': baseline ?? baselineReport(),
  'results': <Map<String, dynamic>>[],
};
String baselineWriteId(List<int> bytes) =>
    bytes.skip(2).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
const baselineBoard = NearbyDevice(
  id: 'board',
  name: boardName,
  rssi: -50,
  target: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'baseline strict metadata and persisted state does not invent frames',
    () {
      final report = baselineReport(saved: true);
      final value = AdcBaselineControl.fromJson(report);
      expect(value.supported, true);
      expect(value.left.frames, 0);
      expect(value.anySaved, true);
      expect(value.left.label, '已保存');
      expect(AdcBaselineControl.fromJson(null).supported, false);
      expect(AdcBaselineControl.fromJson({'supported': true}).supported, false);
      for (final serial in [
        ' ',
        'contains space',
        'SN/../../file',
        'SN中文',
        'x' * 64,
      ]) {
        final malformed = baselineReport();
        (malformed['left'] as Map)['serial'] = serial;
        expect(AdcBaselineControl.fromJson(malformed).supported, false);
      }
      for (final serial in ['A', 'x' * 63, 'STOUCH-L_001']) {
        final allowed = baselineReport();
        (allowed['left'] as Map)['serial'] = serial;
        expect(AdcBaselineControl.fromJson(allowed).supported, true);
      }
      final matrixMetadata = baselineReport();
      (matrixMetadata['left'] as Map)['frames'] = List.filled(256, 0);
      expect(AdcBaselineControl.fromJson(matrixMetadata).supported, false);
      final handArray = baselineReport();
      (handArray['left'] as Map)['adc'] = List.filled(256, 0);
      expect(AdcBaselineControl.fromJson(handArray).supported, false);
      final topArray = baselineReport()..['mean'] = List.filled(256, 0);
      expect(AdcBaselineControl.fromJson(topArray).supported, false);
    },
  );
  for (final change in <Map<String, dynamic>>[
    {'version': 1.0},
    {'version': 2},
    {'supported': 'true'},
    {'supported': false},
    {'busy': 0},
    {'target_frames': 10.0},
    {'target_frames': 9},
  ]) {
    test('baseline fails closed on capability $change', () {
      expect(
        AdcBaselineControl.fromJson(baselineReport()..addAll(change)).supported,
        false,
      );
    });
  }
  for (final change in <Map<String, dynamic>>[
    {'present': 1},
    {'serial': ''},
    {'frames': 10.0},
    {'frames': 11},
    {'saved': 'false'},
  ]) {
    test('baseline fails closed on hand $change', () {
      final report = baselineReport();
      (report['left'] as Map).addAll(change);
      expect(AdcBaselineControl.fromJson(report).supported, false);
    });
  }
  test(
    'CONTROL encoder maps baseline op3 and rejects unknown action and bad IDs',
    () {
      final id = List.generate(8, (i) => i);
      expect(encodeControlCommand('baseline', id), [1, 3, ...id]);
      expect(encodeControlCommand('start', id).take(2), [1, 1]);
      expect(encodeControlCommand('stop', id).take(2), [1, 2]);
      expect(() => encodeControlCommand('unknown', id), throwsArgumentError);
      expect(() => encodeControlCommand('baseline', [1]), throwsArgumentError);
      expect(
        () => encodeControlCommand('baseline', List.filled(8, 256)),
        throwsArgumentError,
      );
    },
  );

  group('baseline controller', () {
    late FakeTransport transport;
    late MonitorController c;
    var seq = 1;
    setUp(() {
      seq = 1;
      transport = FakeTransport()..initialControl = baselineControl();
      c = MonitorController(
        transport: transport,
        commandTimeout: const Duration(milliseconds: 80),
        retryDelay: const Duration(milliseconds: 1),
      );
    });
    tearDown(() async {
      await c.shutdown();
      c.dispose();
    });
    Future<void> emit({
      String state = 'IDLE',
      Map<String, dynamic>? report,
      List<Map<String, dynamic>> results = const [],
    }) async {
      final record = sampleStatus(++seq)
        ..['state'] = state
        ..['control'] = {...(report ?? baselineControl()), 'results': results};
      transport.emitJson(record);
      await Future<void>.delayed(Duration.zero);
    }

    Map<String, dynamic> ack({
      Object ok = true,
      String code = 'baseline_saved',
      String? id,
      String action = 'baseline',
    }) => {
      'id': id ?? baselineWriteId(transport.writes.last),
      'action': action,
      'ok': ok,
      'code': code,
    };
    test(
      'old board disables baseline but preserves magnetic recording policy',
      () async {
        transport.initialControl = baselineControl()..remove('adc_baseline');
        await c.connect(baselineBoard);
        expect(c.canCollectBaseline, false);
        expect(c.canStartRecording, true);
        await c.collectBaseline();
        expect(transport.writes, isEmpty);
        expect(c.baselineExplanation, '此设备暂不支持触觉基线');
      },
    );
    test(
      'baseline independent of initializing magnetics never bypasses START gate',
      () async {
        final gate = sampleGloveInit()
          ..addAll({'can_record': false, 'reason': 'initializing'});
        transport.initialControl = {...baselineControl(), 'glove_init': gate};
        await c.connect(baselineBoard);
        expect(c.canCollectBaseline, true);
        expect(c.canStartRecording, false);
        await c.startRecording();
        final command = c.collectBaseline();
        expect(transport.writes.single.length, 10);
        expect(transport.writes.single.take(2), [1, 3]);
        await emit(report: transport.initialControl, results: [ack()]);
        await command;
        expect(c.canStartRecording, false);
        expect(c.commandResult!.message, contains('触觉基线已保存'));
        expect(c.commandResult!.message, isNot(contains('停止录制')));
      },
    );
    test(
      'shared pending and native busy mutually exclude all actions',
      () async {
        await c.connect(baselineBoard);
        final command = c.collectBaseline();
        await c.collectBaseline();
        await c.startRecording();
        await c.stopRecording();
        expect(transport.writes, hasLength(1));
        expect(c.canCollectBaseline, false);
        await emit(
          report: baselineControl(
            baseline: baselineReport(busy: true, leftFrames: 3, rightFrames: 7),
          ),
        );
        expect(c.adcBaseline.left.frames, 3);
        expect(c.adcBaseline.right.frames, 7);
        await emit(
          report: baselineControl(baseline: baselineReport(busy: true)),
          results: [ack()],
        );
        await command;
        expect(c.canStartRecording, false);
        expect(c.canCollectBaseline, false);
        await emit(
          state: 'RECORDING',
          report: baselineControl(baseline: baselineReport(busy: true)),
        );
        expect(c.canStopRecording, false);
        final malformed = baselineReport(busy: true)..['target_frames'] = '10';
        await emit(report: baselineControl(baseline: malformed));
        expect(c.canStartRecording, false);
      },
    );
    test('START pending prevents baseline ownership', () async {
      await c.connect(baselineBoard);
      final command = c.startRecording();
      await c.collectBaseline();
      expect(transport.writes.single.take(2), [1, 1]);
      await emit(
        state: 'RECORDING',
        results: [ack(action: 'start', code: 'started')],
      );
      await command;
      expect(c.canCollectBaseline, false);
    });
    test(
      'IDLE fresh link fixture SIM and serial preconditions rechecked',
      () async {
        await c.connect(baselineBoard);
        for (final state in [
          'RECORDING',
          'BOOT_CALIB',
          'FLUSHING',
          'ERROR',
          'idle',
        ]) {
          await emit(state: state);
          await c.collectBaseline();
          expect(c.canCollectBaseline, false);
        }
        await emit();
        c.lastReceived = DateTime.now().subtract(const Duration(seconds: 3));
        await c.collectBaseline();
        expect(c.canCollectBaseline, false);
        final noGloves = baselineReport();
        for (final side in ['left', 'right']) {
          noGloves[side] = {
            'present': false,
            'serial': '',
            'frames': 0,
            'saved': false,
          };
        }
        await emit(report: baselineControl(baseline: noGloves));
        expect(c.canCollectBaseline, false);
        final mismatched = sampleStatus(++seq)..['control'] = baselineControl();
        (mismatched['gloves'] as Map)['left'] = {
          'connected': true,
          'serial': '',
        };
        transport.emitJson(mismatched);
        await Future<void>.delayed(Duration.zero);
        expect(c.canCollectBaseline, false);
        await c.collectBaseline();
        final different = baselineReport();
        (different['left'] as Map)['serial'] = 'different-SN';
        await emit(report: baselineControl(baseline: different));
        expect(c.canCollectBaseline, false);
        final emptySerial = baselineReport();
        (emptySerial['left'] as Map)['serial'] = '';
        await emit(report: baselineControl(baseline: emptySerial));
        expect(c.canCollectBaseline, false);
        transport.emitJson(
          sampleStatus(++seq)
            ..['control'] = baselineControl()
            ..['_test_sender'] = {'payload': 'fixture'},
        );
        await Future<void>.delayed(Duration.zero);
        await c.collectBaseline();
        expect(c.canCollectBaseline, false);
        expect(transport.writes, isEmpty);
        await c.setSimulated(true);
        await c.scan();
        await c.connect(c.devices.first);
        expect(c.canCollectBaseline, false);
        await c.collectBaseline();
        expect(transport.writes, isEmpty);
      },
    );
    test(
      'only exact ID action boolean and explicit saved code confirm commit; repeat new ID',
      () async {
        await c.connect(baselineBoard);
        final command = c.collectBaseline();
        await emit(
          results: [
            ack(id: '0000000000000000'),
            ack(action: 'stop'),
            ack(ok: 'true'),
            ack(code: 'ok'),
          ],
        );
        expect(c.commandPending, true);
        await emit(
          report: baselineControl(
            baseline: baselineReport(
              leftFrames: 10,
              rightFrames: 10,
              saved: true,
            ),
          ),
        );
        expect(c.commandPending, true);
        await emit(results: [ack()]);
        await command;
        expect(c.commandResult!.ok, true);
        final id = c.commandResult!.id;
        final repeat = c.collectBaseline();
        expect(c.pendingCommand!.id, isNot(id));
        await emit(results: [ack(id: id)]);
        expect(c.commandPending, true);
        await emit(results: [ack()]);
        await repeat;
        expect(transport.writes, hasLength(2));
      },
    );
    test('capture all ten is not success when persistence fails', () async {
      await c.connect(baselineBoard);
      for (final code in [
        'baseline_no_gloves',
        'baseline_timeout',
        'baseline_identity_changed',
        'baseline_storage_error',
        'busy',
      ]) {
        final command = c.collectBaseline();
        await emit(
          report: baselineControl(
            baseline: baselineReport(leftFrames: 10, rightFrames: 10),
          ),
          results: [ack(ok: false, code: code)],
        );
        await command;
        expect(c.commandResult!.ok, false);
        expect(c.commandResult!.code, code);
        expect(
          c.commandResult!.message,
          contains(baselineResultExplanation(code)),
        );
        expect(c.commandPending, false);
      }
      expect(transport.writes, hasLength(5));
    });
    test(
      'timeout remains unknown ignores late saved ack and never auto retries',
      () async {
        await c.connect(baselineBoard);
        await c.collectBaseline();
        expect(c.commandResult!.ok, null);
        expect(c.commandResult!.message, contains('不自动重发'));
        final result = c.commandResult;
        await emit(results: [ack()]);
        expect(identical(c.commandResult, result), true);
        await c.disconnect();
        await c.connect(baselineBoard);
        await emit(results: [ack()]);
        expect(transport.writes, hasLength(1));
      },
    );
    test(
      'disconnect unknown result survives automatic reconnect without replay',
      () async {
        await c.connect(baselineBoard);
        final command = c.collectBaseline();
        transport.drop();
        await command;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(c.connected, true);
        expect(c.commandResult!.ok, null);
        expect(c.commandResult!.action, 'baseline');
        expect(transport.writes, hasLength(1));
        await emit(results: [ack()]);
        expect(c.commandResult!.ok, null);
      },
    );
  });
}
