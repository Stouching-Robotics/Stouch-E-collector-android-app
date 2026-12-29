import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'dashboard_test.dart' as ui;
import 'fake_transport.dart';

Map<String, dynamic> report(int seq) => {
  'device': boardName,
  'seq': seq,
  'state': 'WAIT_DEVICES',
  'state_source': 'unavailable',
  'selected_profile': 'grippers',
  'sd': {'state': 'not_checked'},
  'devices': {
    for (final role in ['ego', 'gripper1', 'gripper2'])
      role: {'state': 'not_checked'},
  },
  'control': {'version': 1, 'supported': false, 'results': <dynamic>[]},
};

void main() {
  ui.dashboardTestWidgets('缺失运行时状态时显示具体原因，所有控制保持禁用', (tester) async {
    final transport = FakeTransport();
    final c = await ui.mountDashboard(
      tester,
      transport: transport,
      size: const Size(390, 1000),
    );
    await ui.connectBoard(tester, c);
    transport.emitJson(report(2));
    await tester.pump();
    expect(find.text('等待设备运行时就绪'), findsOneWidget);
    expect(find.textContaining('设备状态服务未就绪'), findsOneWidget);
    expect(find.text('未知状态'), findsNothing);
    expect(find.text('未连接/未知'), findsNothing);
    expect(find.text('尚未检测'), findsWidgets);
    expect(c.canStartRecording, false);
    expect(c.canStopRecording, false);
    expect(c.controlExplanation, contains('设备状态服务未就绪'));
    expect(
      tester.widget<FilledButton>(ui.keyed('record_start_button')).onPressed,
      isNull,
    );
    expect(transport.writes, isEmpty);
    // 即使错误报文带有IDLE和supported，也不能绕过“无运行时状态”门禁。
    final contradictory = report(3)
      ..['state'] = 'IDLE'
      ..['roles_version'] = 1
      ..['sd'] = {'mounted': true}
      ..['control'] = {'version': 1, 'supported': true};
    transport.emitJson(contradictory);
    await tester.pump();
    await tester.pump();
    expect(c.canStartRecording, false);
    expect(tester.takeException(), isNull);
  });

  ui.dashboardTestWidgets('没有SD但有实时设备状态时仍显示真实连接事实', (tester) async {
    final transport = FakeTransport();
    final c = await ui.mountDashboard(
      tester,
      transport: transport,
      size: const Size(390, 1000),
    );
    await ui.connectBoard(tester, c);
    final live = report(2)
      ..['state_source'] = 'runtime'
      ..['sd'] = {'mounted': false}
      ..['devices'] = {
        'gripper1': {'connected': true},
        'gripper2': {'connected': false},
        'ego': {'state': 'not_checked'},
      };
    transport.emitJson(live);
    await tester.pump();
    expect(find.text('等待设备'), findsOneWidget);
    expect(find.text('未连接/未知'), findsNothing);
    expect(find.text('已连接'), findsWidgets);
    expect(find.text('未连接'), findsWidgets);
    expect(find.text('录制类型'), findsOneWidget);
    expect(find.text('夹爪录制'), findsOneWidget);
    expect(c.status!.gripper1Connected, true);
    expect(c.canStartRecording, false);
    expect(transport.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  ui.dashboardTestWidgets('初始化和拔插清理状态不会再显示未知', (tester) async {
    final transport = FakeTransport();
    final c = await ui.mountDashboard(tester, transport: transport);
    await ui.connectBoard(tester, c);
    var seq = 2;
    for (final state in {
      'CLEANING': '清理设备连接中',
      'INITIALIZING': '设备初始化中',
      'BASELINE': '采集触觉基线中',
      'FAULT': '设备运行故障',
    }.entries) {
      transport.emitJson(
        report(seq++)
          ..['state_source'] = 'runtime'
          ..['state'] = state.key,
      );
      // 通知流异步送达后再绘制下一帧，避免断言上一帧的文字。
      await tester.pump();
      await tester.pump();
      expect(c.status!.state, state.key);
      expect(find.text(state.value), findsOneWidget);
      expect(find.text('未知状态'), findsNothing);
      expect(c.canStartRecording, false);
      expect(tester.takeException(), isNull);
    }
  });
  ui.dashboardTestWidgets('真实 READY 可录制、ARMING 可取消、SD只读禁录', (tester) async {
    final transport = FakeTransport();
    final c = await ui.mountDashboard(tester, transport: transport);
    await ui.connectBoard(tester, c);
    var seq = 2;
    Map<String, dynamic> native(String state, {bool writable = true}) =>
        report(seq++)
          ..['state_source'] = 'runtime'
          ..['runtime_version'] = 1
          ..['roles_version'] = 1
          ..['state'] = state
          ..['baseline_supported'] = true
          ..['sd'] = {'mounted': true, 'writable': writable}
          ..['control'] = {
            'version': 1,
            'supported': true,
            'results': <dynamic>[],
          }
          ..['devices'] = {
            'gripper1': {'connected': true, 'ready': true},
            'gripper2': {'connected': true, 'ready': true},
            'ego': {'connected': false, 'enabled': false},
          };
    transport.emitJson(native('READY'));
    await tester.pump();
    await tester.pump();
    expect(c.canStartRecording, true);
    expect(c.canCollectBaseline, true);
    expect(c.baselineExplanation, contains('四路触觉图像'));
    expect(find.textContaining('本次未随录'), findsOneWidget);
    transport.emitJson(native('ARMING'));
    await tester.pump();
    await tester.pump();
    expect(c.canStartRecording, false);
    expect(c.canStopRecording, true);
    expect(c.controlExplanation, contains('预热'));
    transport.emitJson(native('READY', writable: false));
    await tester.pump();
    await tester.pump();
    expect(c.canStartRecording, false);
    expect(c.controlExplanation, contains('只读'));
    transport.emitJson(native('READY')..['sd'] = {'mounted': false});
    await tester.pump();
    await tester.pump();
    expect(c.canStartRecording, false);
    expect(c.canCollectBaseline, true); // 基线在项目运行目录，不要求 SD。
    expect(transport.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
