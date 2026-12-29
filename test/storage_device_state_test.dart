// 覆盖真实状态契约：容量门禁、告警去重与缺失设备不能伪装初始化。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'package:rv1126_monitor/status_presentation.dart';
import 'package:rv1126_monitor/controller.dart';
import 'fake_transport.dart';
import 'dashboard_test.dart' as ui;

const board = NearbyDevice(
  id: 'storage-state-test',
  name: boardName,
  rssi: -40,
  target: true,
);
const mib = 1024 * 1024, gib = 1024 * mib;
Map<String, dynamic> report(int seq, int free) => {
  'device': boardName,
  'seq': seq,
  'runtime_version': 1,
  'roles_version': 2,
  'state_source': 'runtime',
  'selected_profile': 'grippers',
  'state': 'READY',
  'sd': {'mounted': true, 'writable': true, 'free_bytes': free},
  'control': {'version': 1, 'supported': true, 'results': []},
  'devices': {
    'gripper1': {'connected': true, 'ready': true},
    'gripper2': {'connected': true, 'ready': true},
  },
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('100MB和1GB的边界明确，缺测或未挂载不伪造空间耗尽', () {
    for (final pair in [
      (gib, false, false),
      (gib - 1, false, true),
      (100 * mib, false, true),
      (100 * mib - 1, true, false),
    ]) {
      final s = BoardStatus.fromJson(report(1, pair.$1));
      expect(s.sdSpaceExhausted, pair.$2);
      expect(s.sdSpaceLow, pair.$3);
    }
    expect(
      BoardStatus.fromJson({
        'sd': {'mounted': true},
      }).sdSpaceNotice,
      isEmpty,
    );
    expect(
      BoardStatus.fromJson({
        'sd': {'mounted': false, 'free_bytes': 0},
      }).sdSpaceNotice,
      isEmpty,
    );
  });
  test('部分缺失优先于初始化，多个缺失使用数量摘要；没有初始化事实不显示待初始化', () {
    final s = BoardStatus.fromJson({
      'devices': {
        'gripper1': {'connected': true, 'ready': false},
      },
      'components': {
        'gripper1/rgb': {
          'connected': false,
          'ready': false,
          'state': 'missing',
        },
        'gripper1/yctc': {
          'connected': false,
          'ready': false,
          'state': 'missing',
        },
        'gripper1/tactile_left': {
          'connected': true,
          'ready': false,
          'state': 'initializing',
        },
      },
    });
    final label = deviceRoleStatusLabel(s.gripper1);
    expect(label, contains('2个组件未连接'));
    expect(label, isNot(contains('RGB相机未连接')));
    expect(label, isNot(contains('YCTC双目未连接')));
    expect(label, isNot(contains('待初始化')));
    expect(label, isNot(contains('初始化中')));
    expect(
      deviceRoleStatusLabel({'connected': true, 'ready': false}),
      '已连接，未就绪',
    );
    expect(
      deviceRoleStatusLabel({
        'connected': true,
        'state': 'waiting_initialization',
      }),
      '待初始化',
    );
    expect(
      deviceRoleStatusLabel({'connected': true, 'state': 'initializing'}),
      '初始化中',
    );
    expect(
      deviceRoleStatusLabel({'connected': false, 'state': 'initializing'}),
      '未连接',
    );
    expect(
      deviceRoleStatusLabel({
        'connected': true,
        'state': 'fault',
        'reason': '左触觉相机：Flash读取失败',
      }),
      '左触觉相机：Flash读取失败',
    );
  });
  test('低于1GB允许开录、100MB以下拒绝；容量同等级更新不反复刷日志', () async {
    final t = FakeTransport();
    final monitor = MonitorController(transport: t);
    try {
      await monitor.connect(board);
      t.emitJson(report(2, gib - 1));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(monitor.canStartRecording, true);
      for (int i = 3; i < 8; i++) {
        t.emitJson(report(i, gib - i));
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(monitor.events.where((s) => s.contains('SD卡空间即将用尽')).length, 1);
      t.emitJson(report(8, 100 * mib - 1));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(monitor.canStartRecording, false);
      expect(monitor.controlExplanation, 'SD卡空间用尽，无法录制');
      t.emitJson(report(9, gib));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(monitor.canStartRecording, true);
      expect(monitor.status!.sdSpaceNotice, isEmpty);
    } finally {
      await monitor.shutdown();
      monitor.dispose();
    }
  });
  ui.dashboardTestWidgets('手机直接显示缺失组件和低空间提示，警告不禁用开始按钮', (tester) async {
    final t = FakeTransport();
    final c = await ui.mountDashboard(
      tester,
      transport: t,
      size: const Size(430, 1200),
    );
    await ui.connectBoard(tester, c);
    final value = report(2, gib - 1);
    t.emitJson(value);
    await tester.pump();
    await tester.pump();
    expect(find.text('SD卡空间即将用尽，请及时清理'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(ui.keyed('record_start_button')).onPressed,
      isNotNull,
    );
    value['seq'] = 3;
    value['state'] = 'WAIT_DEVICES';
    value['devices'] = {
      'gripper1': {'connected': true, 'ready': false},
    };
    value['components'] = {
      'gripper1/rgb': {'connected': false, 'ready': false, 'state': 'missing'},
      'gripper1/yctc': {'connected': true, 'ready': true, 'state': 'ready'},
    };
    t.emitJson(value);
    await tester.pump();
    await tester.pump();
    expect(find.text('RGB相机未连接'), findsWidgets);
    expect(find.text('已连接，待初始化'), findsNothing);
  });
}
