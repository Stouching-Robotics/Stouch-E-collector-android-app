import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'package:rv1126_monitor/status_presentation.dart';

void main() {
  test('常驻运行时的每个状态都有明确中文显示', () {
    const states = {
      'WAIT_DEVICES': '等待设备',
      'CLEANING': '清理设备连接中',
      'INITIALIZING': '设备初始化中',
      'READY': '就绪',
      'BASELINE': '采集触觉基线中',
      'FAULT': '设备运行故障',
      'ARMING': '准备录制中',
      'RECORDING': '正在录制',
      'FLUSHING': '保存中',
      'IDLE': '待机',
    };
    for (final state in states.entries) {
      expect(
        recordingStatusLabel(BoardStatus.fromJson({'state': state.key})),
        state.value,
      );
    }
    expect(recordingStatusLabel(null), '尚未收到录制状态');
    expect(
      recordingStatusLabel(BoardStatus.fromJson({'state': 'NEW_STATE'})),
      '未识别的录制状态',
    );
  });

  test('服务兜底报文不能表示设备已检测或已断开', () {
    final status = BoardStatus.fromJson({
      'state': 'WAIT_DEVICES',
      'state_source': 'unavailable',
    });
    expect(recordingStatusLabel(status), '等待设备运行时就绪');
    expect(runtimeStatusHint(status), contains('设备状态服务未就绪'));
    expect(
      deviceRoleStatusLabel({'connected': false}, sourceUnavailable: true),
      '尚未检测',
    );
    expect(deviceRoleStatusLabel(null), '尚未检测');
    expect(deviceRoleStatusLabel({}), '尚未检测');
    expect(deviceRoleStatusLabel({'connected': 'false'}), '尚未检测');
    expect(deviceRoleStatusLabel({'state': 'not_checked'}), '尚未检测');
  });

  test('明确未连接与已连接待初始化不再混为未知', () {
    expect(deviceRoleStatusLabel({'connected': false}), '未连接');
    expect(deviceRoleStatusLabel({'connected': true}), '已连接');
    expect(
      deviceRoleStatusLabel({'connected': true, 'ready': false}),
      '已连接，未就绪',
    );
    expect(deviceRoleStatusLabel({'state': 'INITIALIZING'}), '初始化中');
  });

  test('缺SD只影响录制许可，不能改变已上报的角色连接事实', () {
    final status = BoardStatus.fromJson({
      'state': 'WAIT_DEVICES',
      'state_source': 'runtime',
      'sd': {'mounted': false},
      'devices': {
        'gripper1': {'connected': true},
        'gripper2': {'connected': false},
        'ego': {'state': 'not_checked'},
      },
    });
    expect(status.sdMounted, false);
    expect(status.deviceStatusUnavailable, false);
    expect(deviceRoleStatusLabel(status.gripper1), '已连接');
    expect(deviceRoleStatusLabel(status.gripper2), '未连接');
    expect(deviceRoleStatusLabel(status.ego), '尚未检测');
  });
}
