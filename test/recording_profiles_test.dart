import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/controller.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'package:rv1126_monitor/recording_control.dart';
import 'package:rv1126_monitor/device_roles.dart';
import 'fake_transport.dart';

const board = NearbyDevice(
  id: 'offline-profiles',
  name: boardName,
  rssi: -60,
  target: true,
);
Map<String, dynamic> snapshot(int seq) => {
  'device': boardName,
  'seq': seq,
  'state': 'WAIT_DEVICES',
  'roles_version': 2,
  'runtime_version': 1,
  'state_source': 'runtime',
  'sd': {'mounted': true, 'writable': true},
  'current_take': 'episode_041_noproc',
  'next_take': 'episode_042_noproc',
  'output_root': '/mnt/sdcard/data',
  'path': '/mnt/sdcard/data/episode_041_noproc',
  'selected_profile': 'grippers_ego',
  'control': {'supported': true, 'version': 1, 'profiles': true, 'results': []},
  'devices': {
    'gripper1': {'connected': true, 'ready': false},
    'gripper2': {'connected': false, 'ready': false},
    'ego': {'connected': true, 'ready': true},
    'gloves': {'connected': true, 'ready': true},
  },
  'recording_options': [
    {
      'id': 'grippers_ego',
      'title': '夹爪1＋夹爪2＋ego',
      'ready': false,
      'reason': '夹爪2缺失',
    },
    {'id': 'gloves_ego', 'title': '手套＋ego', 'ready': true, 'reason': ''},
  ],
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('编号角色兼容旧字段，手套绝不作为夹爪', () {
    final old = {
      'devices': {
        'left_gripper': {'connected': true},
        'right_gripper': {'connected': false},
      },
    };
    expect(roleFromStatus(old, DeviceRole.gripper1)['connected'], true);
    expect(roleFromStatus(old, DeviceRole.gripper2)['connected'], false);
    expect(
      roleFromStatus({
        'gloves': {
          'left': {'connected': true},
        },
      }, DeviceRole.gripper1),
      isEmpty,
    );
    expect(DeviceRole.gripper1.label, '夹爪1');
    expect(DeviceRole.gloves.label, '手套');
  });
  test('多个组件异常使用短摘要，明细仍保留在 components', () {
    final status = {
      'devices': {
        'gripper1': {'connected': true, 'ready': false},
      },
      'components': {
        'gripper1/rgb': {
          'connected': false,
          'ready': false,
          'state': 'missing',
        },
        'gripper1/grip': {
          'connected': false,
          'ready': false,
          'state': 'missing',
        },
        'gripper1/yctc': {'connected': true, 'ready': true, 'state': 'ready'},
      },
    };
    final role = roleFromStatus(status, DeviceRole.gripper1);
    expect(role['reason'], '2个组件未连接');
    expect((status['components'] as Map), hasLength(3));
  });
  test('v2组合命令只有白名单，STOP继续使用v1', () {
    expect(
      encodeControlCommand('start', List.filled(8, 0), profile: 'gloves_ego'),
      [2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 4],
    );
    expect(
      encodeControlCommand('select', List.filled(8, 0), profile: 'grippers'),
      [2, 4, 0, 0, 0, 0, 0, 0, 0, 0, 1],
    );
    expect(encodeControlCommand('stop', List.filled(8, 0)), [
      1,
      2,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
    ]);
    expect(
      encodeControlCommand('start', List.filled(8, 0), profile: 'ego').last,
      3,
    );
    expect(
      encodeControlCommand(
        'start',
        List.filled(8, 0),
        profile: 'ego_glove',
      ).last,
      5,
    );
    expect(
      encodeControlCommand(
        'start',
        List.filled(8, 0),
        profile: 'ego_finger',
      ).last,
      6,
    );
    for (final profile in recordingProfileCodes.keys) {
      expect(
        isValidControlPacket(
          encodeControlCommand('start', List.filled(8, 0), profile: profile),
        ),
        isTrue,
        reason: profile,
      );
    }
    expect(
      encodeControlCommand(
        'start',
        List.filled(8, 0),
        profile: 'ego_wrist',
      ).last,
      8,
    );
    expect(isValidControlPacket([2, 1, ...List.filled(8, 0), 7]), isTrue);
    expect(isValidControlPacket([2, 1, ...List.filled(8, 0), 8]), isTrue);
    expect(isValidControlPacket([2, 4, ...List.filled(8, 0), 6]), isTrue);
    expect(isValidControlPacket([2, 1, ...List.filled(8, 0), 9]), isFalse);
    expect(
      () =>
          encodeControlCommand('start', List.filled(8, 0), profile: 'unknown'),
      throwsArgumentError,
    );
  });
  test('所选手套就绪即可开始，未选夹爪缺失不阻止，写响应不是开始成功', () async {
    final transport = FakeTransport();
    final c = MonitorController(transport: transport);
    try {
      await c.connect(board);
      transport.emitJson(snapshot(2));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(c.canStartRecording, false);
      expect(c.displayedTake, 'episode_042_noproc');
      c.chooseRecordingProfile('gloves_ego');
      expect(c.canStartRecording, true);
      expect(c.controlExplanation, contains('开始时由板端切换组合'));
      expect(c.controlExplanation, isNot(contains('夹爪2缺失')));
      final command = c.startRecording();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(transport.writes.single[0], 2);
      expect(transport.writes.single.last, 4);
      expect(c.status?.state, 'WAIT_DEVICES');
      expect(c.commandPending, true);
      final id = c.pendingCommand!.id;
      final ack = snapshot(3)
        ..['control'] = {
          'supported': true,
          'version': 1,
          'profiles': true,
          'results': [
            {'id': id, 'action': 'start', 'ok': true, 'code': 'accepted'},
          ],
        };
      transport.emitJson(ack);
      await command;
      expect(c.status?.state, 'WAIT_DEVICES');
      expect(c.commandResult?.ok, true);
      final live = snapshot(4)
        ..addAll({
          'state': 'RECORDING',
          'selected_profile': 'gloves_ego',
          'current_take': 'episode_042_noproc',
          'path': '/mnt/sdcard/data/episode_042_noproc',
        });
      transport.emitJson(live);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(c.displayedTake, 'episode_042_noproc');
      expect(c.displayedDirectory, '/mnt/sdcard/data/episode_042_noproc');
      c.chooseRecordingProfile('grippers_ego');
      expect(c.selectedProfile, 'gloves_ego');
      expect(c.canStartRecording, false);
      expect(c.canStopRecording, true);
      await c.disconnect();
      expect(c.canStartRecording, false);
      expect(c.canStopRecording, false);
    } finally {
      await c.shutdown();
      c.dispose();
    }
  });
  test('手套/夹爪两个大类会自动映射到底层组合', () async {
    final transport = FakeTransport();
    final c = MonitorController(transport: transport);
    try {
      await c.connect(board);
      transport.emitJson(snapshot(2));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(c.selectedProfileCategory, 'grippers');

      c.chooseRecordingCategory('gloves');
      expect(c.selectedProfileCategory, 'gloves');
      expect(c.selectedProfile, 'gloves_ego');
      expect(c.canStartRecording, true);

      c.chooseRecordingCategory('grippers');
      expect(c.selectedProfileCategory, 'grippers');
      expect(c.selectedProfile, 'grippers_ego');
      expect(c.canStartRecording, false);
    } finally {
      await c.shutdown();
      c.dispose();
    }
  });

  test('首次状态即可把已就绪 ego 自动加入当前夹爪组合', () async {
    final transport = FakeTransport();
    final c = MonitorController(transport: transport);
    try {
      await c.connect(board);
      final data = snapshot(2)
        ..['state'] = 'READY'
        ..['selected_profile'] = 'grippers'
        ..['recording_options'] = <Map<String, dynamic>>[
          {'id': 'grippers', 'title': '夹爪1＋夹爪2', 'ready': true, 'reason': ''},
          {
            'id': 'grippers_ego',
            'title': '夹爪1＋夹爪2＋ego',
            'ready': true,
            'reason': '',
            'ego_source': 'ego/yctc',
          },
        ];
      transport.emitJson(data);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(c.selectedProfileCategory, 'grippers');
      expect(c.selectedProfile, 'grippers_ego');
      expect(c.selectedProfileReady, true);
    } finally {
      await c.shutdown();
      c.dispose();
    }
  });
  test('整合板仅显示实际提供的设备和 ego，切换不触发录制', () async {
    final transport = FakeTransport();
    final c = MonitorController(transport: transport);
    try {
      await c.connect(board);
      final grippers = snapshot(2)
        ..['state'] = 'READY'
        ..['selected_profile'] = 'ego'
        ..['recording_options'] = [
          {'id': 'ego', 'ready': true},
          {'id': 'grippers_ego', 'ready': true},
        ];
      transport.emitJson(grippers);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(c.recordingCategories, ['ego', 'grippers']);
      c.chooseRecordingCategory('grippers');
      expect(c.selectedProfile, 'grippers_ego');
      expect(transport.writes, isEmpty);
      c.chooseRecordingCategory('ego');
      expect(c.selectedProfile, 'ego');
      expect(c.canStartRecording, true);
      expect(transport.writes, isEmpty);

      final finger = snapshot(3)
        ..['device'] = 'ego_newboard'
        ..['state'] = 'IDLE'
        ..remove('runtime_version')
        ..remove('recording_options')
        ..['control'] = {
          'supported': true,
          'version': 1,
          'profiles': true,
          'recording_options': [
            {'id': 'ego', 'ready': true},
            {'id': 'ego_finger', 'ready': false},
          ],
        };
      transport.emitJson(finger);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(c.recordingCategories, ['ego', 'fingers']);
      c.chooseRecordingCategory('fingers');
      expect(c.selectedProfile, 'ego_finger');
      expect(c.canStartRecording, false);
      expect(transport.writes, isEmpty);
    } finally {
      await c.shutdown();
      c.dispose();
    }
  });
  test('单 ego 与指套后端使用 control 内的录制时钟', () async {
    final transport = FakeTransport();
    final c = MonitorController(transport: transport);
    try {
      await c.connect(board);
      transport.emitJson({
        'device': boardName,
        'seq': 2,
        'state': 'RECORDING',
        'control': {
          'supported': true,
          'version': 1,
          'current_take': 1,
          'path': '/mnt/sdcard/rv_collect/001',
          'recording_clock_id': '967:890:8:985052837',
          'recording_elapsed_ms': 12500,
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(c.recordingDuration, '00:00:12');
      expect(transport.writes, isEmpty);
    } finally {
      await c.shutdown();
      c.dispose();
    }
  });
  test('旧v4板端不发送组合扩展；新状态根目录优先于control错误路径', () async {
    final transport = FakeTransport();
    final c = MonitorController(transport: transport);
    try {
      await c.connect(board);
      final data = snapshot(2)..['state'] = 'READY';
      (data['control'] as Map).remove('profiles');
      (data['control'] as Map)['path'] = '/wrong/control/path';
      transport.emitJson(data);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(c.profileSupported, false);
      expect(c.sessionReport['path'], '/mnt/sdcard/data/episode_041_noproc');
    } finally {
      await c.shutdown();
      c.dispose();
    }
  });
}
